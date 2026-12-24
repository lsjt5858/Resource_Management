#!/usr/bin/env bats

load helpers/common

setup_file() { mole_test_setup_project_root; }
setup() {
    HOME="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-list-cache.XXXXXX")"
    export HOME TERM=dumb MOLE_TEST_NO_AUTH=1
}
teardown() {
    [[ "$HOME" == "${BATS_TEST_DIRNAME}/tmp-list-cache."* ]] || return 1
    rm -rf "$HOME" # SAFE: test-owned mktemp HOME
}

@test "complete list cache reuses identical JSON without app or size probes" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
first=$(uninstall_list_apps)
second=$(uninstall_list_apps)
[[ "$first" == "$second" && "$second" == *'"name": "First"'* ]] || exit 1
[[ $(wc -l < "$HOME/scans") -eq 1 ]] || exit 1
[[ $(wc -l < "$HOME/resolved") -eq 1 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "list incrementally refreshes a changed plist and reuses the other complete row" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
cache_test_app "$HOME/Applications/Other.app" Other
uninstall_list_apps > "$HOME/first.json"
# Change the plist in the same second, leaving the outer app mtime unchanged.
cache_test_app "$HOME/Applications/First.app" Revised
uninstall_list_apps > "$HOME/second.json"
[[ $(wc -l < "$HOME/scans") -eq 2 ]] || exit 1
[[ $(wc -l < "$HOME/resolved") -eq 3 ]] || exit 1
[[ $(cat "$HOME/second.json") == *'"name": "Revised"'* ]] || exit 1
[[ $(cat "$HOME/second.json") != *'"name": "First"'* ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "list cache discovers nested additions removals and replacement bundles" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
mkdir -p "$HOME/Applications/Group/Tools"
uninstall_list_apps > "$HOME/first.json"
cache_test_app "$HOME/Applications/Group/Tools/New.app" New
uninstall_list_apps > "$HOME/added.json"
[[ $(cat "$HOME/added.json") == *'"name": "New"'* ]] || exit 1
mv "$HOME/Applications/First.app" "$HOME/Removed.app"
uninstall_list_apps > "$HOME/removed.json"
[[ $(cat "$HOME/removed.json") != *'"name": "First"'* ]] || exit 1
cache_test_app "$HOME/Applications/First.app" Replacement
uninstall_list_apps > "$HOME/replaced.json"
[[ $(cat "$HOME/replaced.json") == *'"name": "Replacement"'* ]] || exit 1
[[ $(wc -l < "$HOME/resolved") -eq 3 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "failed and partial fingerprint probes never publish or reuse a list" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
uninstall_list_apps > "$HOME/first.json"
uninstall_list_cache_fingerprint() { printf 'partial\n'; return 124; }
uninstall_list_apps > "$HOME/second.json"
uninstall_list_apps > "$HOME/third.json"
[[ $(wc -l < "$HOME/scans") -eq 3 ]] || exit 1
cmp "$HOME/first.json" "$HOME/second.json" || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "corrupt symlink and expired list caches fall back to a live scan" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
uninstall_list_apps > "$HOME/first.json"
cache="$HOME/.cache/mole/uninstall_list_v1.json"
[[ -s "$cache" ]] || exit 1
printf 'damaged\n' > "$cache"
uninstall_list_apps > "$HOME/second.json"
mv "$cache" "$HOME/target"
ln -s "$HOME/target" "$cache"
uninstall_list_apps > "$HOME/third.json"
[[ -L "$cache" && $(cat "$HOME/target") != damaged ]] || exit 1
rm "$cache" # SAFE: exact test-created link
uninstall_list_apps > "$HOME/fourth.json"
/usr/bin/touch -t 202001010000 "$cache"
uninstall_list_apps > "$HOME/fifth.json"
[[ $(wc -l < "$HOME/scans") -eq 5 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "non-list scans retain live eligibility checks after a cached list" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
uninstall_list_apps > "$HOME/first.json"
_MOLE_UNINSTALL_LIST_SCAN=0
scan_applications > "$HOME/live-path"
[[ $(wc -l < "$HOME/resolved") -eq 2 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "a failed directory producer discards its partial list before caching" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
uninstall_list_apps > "$HOME/first.json"
cat > "$HOME/broken-find" <<'FIND'
#!/bin/bash
printf '%s\0' "$HOME/Applications/First.app"
exit 1
FIND
chmod +x "$HOME/broken-find"
FIND_BSD="$HOME/broken-find"
uninstall_list_apps > "$HOME/second.json"
[[ $(wc -l < "$HOME/scans") -eq 2 ]] || exit 1
cmp "$HOME/first.json" "$HOME/second.json" || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "a shared display cache survives private HOME changes without moving other state" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
export MOLE_UNINSTALL_USER_APPS_DIR="$HOME/Applications"
export _MOLE_UNINSTALL_LIST_CACHE_DIR="$HOME/shared"
export CASE_HOME="$HOME"
for worker in one two; do
    mkdir -p "$CASE_HOME/$worker"
    HOME="$CASE_HOME/$worker" /bin/bash <<'WORKER'
source "$PROJECT_ROOT/bin/uninstall.sh"
trap 'test_rc=$?; cleanup_temp_files; exit "$test_rc"' EXIT
uninstall_print_app_search_dirs() { :; }
pkg_receipt_nonstandard_app_paths() { :; }
is_homebrew_available() { return 1; }
start_uninstall_metadata_refresh() { :; }
uninstall_quick_app_size_kb() { printf '8\n'; }
uninstall_resolve_display_name() { printf 'First\n'; }
eval "$(declare -f scan_applications | sed '1s/scan_applications/shared_test_scan/')"
scan_applications() { printf 'scan\n' >> "$CASE_HOME/scans"; shared_test_scan; }
uninstall_list_apps > "$HOME/list.json"
WORKER
done
cmp "$CASE_HOME/one/list.json" "$CASE_HOME/two/list.json" || exit 1
[[ $(wc -l < "$CASE_HOME/scans") -eq 1 ]] || exit 1
[[ ! -e "$CASE_HOME/two/.cache/mole/uninstall_app_metadata_v7" ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "a bundle change during scanning prevents publication until a stable scan" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
scan_applications() {
    printf 'scan\n' >> "$HOME/scans"
    cache_test_scan_applications
    /usr/bin/touch "$HOME/Applications/First.app/Contents/Info.plist"
}
uninstall_list_apps > "$HOME/first.json"
[[ ! -e "$HOME/.cache/mole/uninstall_list_v1.json" ]] || exit 1
scan_applications() { printf 'scan\n' >> "$HOME/scans"; cache_test_scan_applications; }
uninstall_list_apps > "$HOME/second.json"
uninstall_list_apps > "$HOME/third.json"
[[ $(wc -l < "$HOME/scans") -eq 2 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "unknown Homebrew ownership is displayed but is never cached as complete" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
is_homebrew_available() { return 0; }
_mole_brew_prepare_batch_inventory() { return 0; }
_mole_brew_prefetch_cask_info() { return 0; }
get_brew_cask_name() { return 124; }
uninstall_list_apps > "$HOME/first.json"
uninstall_list_apps > "$HOME/second.json"
[[ $(wc -l < "$HOME/scans") -eq 2 ]] || exit 1
[[ ! -e "$HOME/.cache/mole/uninstall_list_v1.json" ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "completed Homebrew absence remains cacheable for ordinary applications" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
is_homebrew_available() { return 0; }
_mole_brew_prepare_batch_inventory() { return 0; }
_mole_brew_prefetch_cask_info() { return 0; }
get_brew_cask_name() { return 1; }
uninstall_list_apps > "$HOME/first.json"
uninstall_list_apps > "$HOME/second.json"
[[ $(wc -l < "$HOME/scans") -eq 1 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "a signalled list fingerprint cancels instead of starting a fallback scan" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
uninstall_list_apps > "$HOME/first.json"
uninstall_list_cache_fingerprint() { return 143; }
rc=0
uninstall_list_apps > "$HOME/cancelled.json" || rc=$?
[[ $rc -eq 143 && ! -s "$HOME/cancelled.json" ]] || exit 1
[[ $(wc -l < "$HOME/scans") -eq 1 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}

@test "incremental updates cannot extend unchanged size estimates past the refresh TTL" {
    run /bin/bash <<'BASH'
source "$PROJECT_ROOT/tests/helpers/uninstall_list_cache.bash"
cache_test_app "$HOME/Applications/First.app" First
cache_test_app "$HOME/Applications/Other.app" Other
clock=$(get_epoch_seconds)
initial_clock=$clock
get_epoch_seconds() { printf '%s\n' "$clock"; }
uninstall_list_apps > "$HOME/first.json"
clock=$((initial_clock + 240))
cache_test_app "$HOME/Applications/Other.app" Revised
uninstall_list_apps > "$HOME/second.json"
/usr/bin/touch -t "$(/bin/date -r "$clock" +%Y%m%d%H%M.%S)" "$HOME/.cache/mole/uninstall_list_v1.json"
clock=$((initial_clock + 301))
uninstall_list_apps > "$HOME/third.json"
[[ $(wc -l < "$HOME/scans") -eq 3 ]] || exit 1
[[ $(wc -l < "$HOME/resolved") -eq 5 ]] || exit 1
printf 'cache-check-complete\n'
BASH
    [ "$status" -eq 0 ] && [[ "$output" == *cache-check-complete* ]] || { echo "$output"; return 1; }
}
