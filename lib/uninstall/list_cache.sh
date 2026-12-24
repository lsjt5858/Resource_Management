#!/bin/bash
# Display-only complete lists. Never used by preview, matching or removal.
set -euo pipefail

readonly MOLE_UNINSTALL_LIST_CACHE_TTL=300
readonly MOLE_UNINSTALL_LIST_REPO_ROOT="$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)"

# A list cache must not redirect writes through a symlink (including ancestors).
uninstall_list_cache_directory() {
    local directory="${_MOLE_UNINSTALL_LIST_CACHE_DIR:-$HOME/.cache/mole}" parent
    [[ "$directory" == /* ]] || return 1
    parent="$directory"
    while [[ "$parent" != / ]]; do
        [[ ! -L "$parent" ]] || return 1
        parent="${parent%/*}"
        [[ -n "$parent" ]] || parent=/
    done
    mkdir -p "$directory" 2> /dev/null || return 1
    [[ -d "$directory" && -O "$directory" && -w "$directory" ]] || return 1
    printf '%s\n' "$directory"
}

# One bounded shallow walk per root; no du, plist parsing or brew-info calls.
# Nanosecond mtime/ctime and inode detect same-second edits and bundle swaps.
# Resources/lproj stamps cover the localized names the scanner actually reads.
uninstall_list_cache_fingerprint() {
    local work="$1" roots="" root path info remaining deadline=$((SECONDS + 30))
    local -a paths=() app_paths=()
    roots=$(uninstall_print_app_search_dirs) || return 1
    printf '%s\n' "$roots" > "$work/roots"
    if [[ ${#_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[@]} -gt 0 ]]; then
        printf '%s\n' "${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[@]}" >> "$work/roots"
    fi
    LC_ALL=C sort -u "$work/roots" -o "$work/roots" || return 1
    : > "$work/nodes"
    while IFS= read -r root; do
        [[ -d "$root" ]] || continue
        [[ ! -L "$root" && -r "$root" && -x "$root" ]] || return 1
        remaining=$((deadline - SECONDS))
        [[ $remaining -gt 0 ]] || return 124
        # Root and intermediate directory stamps also detect nested additions.
        run_with_timeout "$remaining" "$FIND_BSD" "$root" -maxdepth 3 \
            \( -type d -name '.*' ! -iname '*.app' -prune \) -o \
            \( -iname '*.app' -print0 -prune \) -o \
            \( -type d -print0 \) > "$work/walk" 2> /dev/null || return $?
        cat "$work/walk" >> "$work/nodes" || return 1
    done < "$work/roots"

    remaining=$((deadline - SECONDS))
    [[ $remaining -gt 0 ]] || return 124
    # This helper's complete mode rejects partial receipt scans.
    # Only a cold receipt cache pays this budget; subsequent passes reuse its
    # fingerprinted complete inventory instead of repeating per-receipt probes.
    local MOLE_PKG_RECEIPT_SCAN_TIMEOUT="$remaining"
    pkg_receipt_nonstandard_app_paths --require-complete > "$work/receipts" || return $?
    while IFS= read -r path; do
        [[ -d "$path" ]] || continue
        printf '%s\0' "$path" >> "$work/nodes"
    done < "$work/receipts"

    while IFS= read -r -d '' path; do
        [[ $SECONDS -lt $deadline ]] || return 124
        # The existing scanner's row encoding cannot represent these bytes.
        [[ "$path" != *'|'* && "$path" != *$'\n'* ]] || return 1
        paths+=("$path")
        case "$path" in
            *.[aA][pP][pP])
                app_paths+=("$path")
                for info in "$path/Contents" "$path/Contents/Info.plist" "$path/Info.plist" \
                    "$path/Contents/Resources" "$path/Contents/Resources"/*.lproj \
                    "$path/Contents/Resources"/*.lproj/InfoPlist.strings; do
                    [[ $SECONDS -lt $deadline ]] || return 124
                    [[ ! -e "$info" && ! -L "$info" ]] || paths+=("$info")
                done
                ;;
        esac
    done < "$work/nodes"
    : > "$work/candidates"
    if [[ ${#app_paths[@]} -gt 0 ]]; then
        printf '%s\n' "${app_paths[@]}" > "$work/candidates"
    fi

    # Receipt and Caskroom state affect discovery/ownership even if apps stay put.
    for root in "${MOLE_PKG_RECEIPT_DB_DIR:-/var/db/receipts}" /opt/homebrew/Caskroom /usr/local/Caskroom; do
        [[ -d "$root" ]] || continue
        remaining=$((deadline - SECONDS))
        [[ $remaining -gt 0 ]] || return 124
        run_with_timeout "$remaining" "$FIND_BSD" "$root" -maxdepth 3 \
            \( -iname '*.app' -print0 -prune \) -o -print0 \
            > "$work/owners" 2> /dev/null || return $?
        while IFS= read -r -d '' path; do
            [[ $SECONDS -lt $deadline ]] || return 124
            paths+=("$path")
        done < "$work/owners"
    done
    : > "$work/stamps"
    if [[ ${#paths[@]} -gt 0 ]]; then
        remaining=$((deadline - SECONDS))
        [[ $remaining -gt 0 ]] || return 124
        run_with_timeout "$remaining" "$STAT_BSD" -L -f '%Fm|%Fc|%i|%z|%p|%N' "${paths[@]}" > "$work/stamps" 2> /dev/null || return $?
    fi
    LC_ALL=C sort -u "$work/stamps" -o "$work/stamps" || return 1
    {
        printf 'policy|%s|%s|%s|%s\n' "$MOLE_UNINSTALL_LANGUAGE_SIGNATURE" \
            "${MOLE_UNINSTALL_USER_LC_ALL:-}" "${MOLE_UNINSTALL_USER_LC_CTYPE:-}" "${MOLE_UNINSTALL_USER_LANG:-}"
        cksum "$MOLE_UNINSTALL_LIST_REPO_ROOT/bin/uninstall.sh" "$MOLE_UNINSTALL_LIST_REPO_ROOT/lib/uninstall/"*.sh \
            "$MOLE_UNINSTALL_LIST_REPO_ROOT/lib/core/"*.sh || return 1
        command -v brew || true
    } > "$work/policy"
    # Keep per-app signatures together for incremental reuse. Other stamps are
    # still part of the full key but do not force unrelated app metadata probes.
    awk -F'|' '
        FILENAME == ARGV[1] { candidates[$0] = 1; next }
        {
            path = $6
            pos = match(tolower(path), /[.]app(\/|$)/)
            app = pos ? substr(path, 1, pos + 3) : ""
            if (app in candidates) {
                app = substr(path, 1, pos + 3)
                stamps[app] = stamps[app] $0 ";"
                if (app == path) mtime[app] = int($1)
            } else print "node|" $0
        }
        END { for (app in stamps) print "app|" app "|" mtime[app] "|" stamps[app] }
    ' "$work/candidates" "$work/stamps" > "$work/key"
    printf 'policy|%s\n' "$(cksum < "$work/policy")" >> "$work/key"
    LC_ALL=C sort -u "$work/key" -o "$work/key" || return 1
    [[ $SECONDS -lt $deadline ]] || return 124
}

# Single checksummed envelope: header, key rows, complete app rows, rendered body.
# It is data only, never sourced; readers reject torn, expired or linked files.
uninstall_list_cache_read() {
    local cache="$1" work="$2" header schema epoch keys rows checksum extra now mtime
    [[ -f "$cache" && ! -L "$cache" && -O "$cache" ]] || return 1
    [[ $("$STAT_BSD" -f%z "$cache") -le 16777216 ]] || return 1
    IFS= read -r header < "$cache" || return 1
    IFS='|' read -r schema epoch keys rows checksum extra <<< "$header"
    [[ "$schema" == '#mole-list-v1' && "$epoch" =~ ^[0-9]+$ &&
        "$keys" =~ ^[0-9]+$ && "$rows" =~ ^[0-9]+$ && -z "$extra" ]] || return 1
    now=$(get_epoch_seconds)
    mtime=$(get_file_mtime "$cache")
    [[ $((now - epoch)) -ge 0 && $((now - epoch)) -lt $MOLE_UNINSTALL_LIST_CACHE_TTL &&
        $((now - mtime)) -ge 0 && $((now - mtime)) -lt $MOLE_UNINSTALL_LIST_CACHE_TTL ]] || return 1
    awk 'NR > 1' "$cache" > "$work/payload" || return 1
    [[ "$(cksum < "$work/payload")" == "$checksum" ]] || return 1
    awk -v keys="$keys" -v rows="$rows" -v key="$work/old-key" \
        -v row="$work/old-rows" -v body="$work/old-body" '
        NR <= keys { print > key; next }
        NR <= keys + rows { print > row; next }
        { print > body }
        END { if (NR <= keys + rows) exit 1 }
    ' "$work/payload" || return 1
    [[ -s "$work/old-key" && -s "$work/old-body" ]] || return 1
    printf '%s\n' "$epoch" > "$work/old-epoch"
}

uninstall_list_cache_reuse_rows() {
    local work="$1"
    [[ -f "$work/old-key" && -f "$work/old-rows" ]] || return 0
    [[ "$(awk '/^policy[|]/' "$work/key")" == "$(awk '/^policy[|]/' "$work/old-key")" ]] || return 0
    awk -F'|' '
        FILENAME == ARGV[1] { if ($1 == "app") old[$2] = $0; next }
        FILENAME == ARGV[2] { if ($1 == "app" && old[$2] == $0) keep[$2] = 1; next }
        keep[$2] { print }
    ' "$work/old-key" "$work/key" "$work/old-rows" > "$work/reuse"
}

uninstall_list_cache_publish() {
    local cache="$1" work="$2" keys rows temporary epoch
    [[ ! -L "$cache" ]] || return 1
    cat "$work/key" "$work/rows" "$work/body" > "$work/payload" || return 1
    keys=$(wc -l < "$work/key")
    rows=$(wc -l < "$work/rows")
    temporary=$(mktemp "${cache}.XXXXXX") || return 1
    register_temp_file "$temporary"
    epoch=$(get_epoch_seconds)
    # Incremental rebuilds must not renew the age of unchanged size estimates.
    # A busy application root cannot postpone their full refresh indefinitely.
    if [[ -s "$work/reuse" && -r "$work/old-epoch" ]]; then
        IFS= read -r epoch < "$work/old-epoch"
    fi
    {
        printf '#mole-list-v1|%s|%s|%s|%s\n' "$epoch" \
            "${keys//[[:space:]]/}" "${rows//[[:space:]]/}" "$(cksum < "$work/payload")"
        cat "$work/payload"
    } > "$temporary" || return 1
    chmod 600 "$temporary" || return 1
    mv -f "$temporary" "$cache"
}

uninstall_list_apps() {
    uninstall_list_collect_extra_roots
    # These locals are visible to the scanner through Bash dynamic scoping.
    # They disappear before any subsequent non-list scan in the same shell.
    local _MOLE_UNINSTALL_LIST_SCAN=1
    local _MOLE_UNINSTALL_LIST_KEY_FILE="" _MOLE_UNINSTALL_LIST_REUSE_FILE=""
    local _MOLE_UNINSTALL_LIST_ROWS_FILE="" _MOLE_UNINSTALL_LIST_CACHE_COMPLETE=1
    local work directory cache format=json rc=0 probe_rc=0 fingerprint_ok=0
    [[ ! -t 1 ]] || format=text
    directory=$(uninstall_list_cache_directory) || {
        uninstall_list_apps_uncached "$format"
        return $?
    }
    work=$(create_temp_dir) || return 1
    cache="$directory/uninstall_list_v1.$format"
    uninstall_list_cache_fingerprint "$work" > /dev/null || probe_rc=$?
    if [[ $probe_rc -ge 128 ]]; then
        rm -rf "$work" # SAFE: exact private list-cache scratch directory
        return "$probe_rc"
    fi
    [[ $probe_rc -ne 0 ]] || fingerprint_ok=1
    if [[ $fingerprint_ok -eq 1 ]]; then
        if uninstall_list_cache_read "$cache" "$work" && cmp -s "$work/key" "$work/old-key"; then
            cat "$work/old-body"
            rm -rf "$work" # SAFE: exact private list-cache scratch directory
            return 0
        fi
        # A corrupt envelope may have left partial scratch; only a successful
        # read may seed incremental rows.
        if uninstall_list_cache_read "$cache" "$work"; then
            uninstall_list_cache_reuse_rows "$work"
        fi
        _MOLE_UNINSTALL_LIST_KEY_FILE="$work/key"
        _MOLE_UNINSTALL_LIST_REUSE_FILE="$work/reuse"
        _MOLE_UNINSTALL_LIST_ROWS_FILE="$work/rows"
    fi
    uninstall_list_apps_uncached "$format" > "$work/body" || rc=$?
    if [[ $rc -eq 0 ]]; then
        if [[ $fingerprint_ok -eq 1 && $_MOLE_UNINSTALL_LIST_CACHE_COMPLETE -eq 1 && -f "$work/rows" ]]; then
            mkdir "$work/after"
            probe_rc=0
            uninstall_list_cache_fingerprint "$work/after" > /dev/null || probe_rc=$?
            if [[ $probe_rc -ge 128 ]]; then
                rm -rf "$work" # SAFE: exact private list-cache scratch directory
                return "$probe_rc"
            fi
            if [[ $probe_rc -eq 0 ]] && cmp -s "$work/key" "$work/after/key"; then
                uninstall_list_cache_publish "$cache" "$work" || true
            fi
        fi
        cat "$work/body"
    fi
    rm -rf "$work" # SAFE: exact private list-cache scratch directory
    return "$rc"
}
