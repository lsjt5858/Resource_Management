#!/bin/bash
# Isolated real scanner; external owners and deferred work are excluded.
set -euo pipefail
source "$PROJECT_ROOT/bin/uninstall.sh"
test_rc=0
trap 'test_rc=$?; cleanup_temp_files; exit "$test_rc"' EXIT
mkdir -p "$HOME/Applications"
uninstall_print_app_search_dirs() { printf '%s\n' "$HOME/Applications"; }
pkg_receipt_nonstandard_app_paths() { return 0; }
is_homebrew_available() { return 1; }
start_uninstall_metadata_refresh() { :; }
uninstall_quick_app_size_kb() { printf '8\n'; }
get_optimal_parallel_jobs() { printf '2\n'; }
uninstall_resolve_display_name() {
    /usr/bin/plutil -extract CFBundleName raw "$1/Contents/Info.plist"
}
eval "$(declare -f uninstall_resolve_eligible_bundle_id | /usr/bin/sed '1s/uninstall_resolve_eligible_bundle_id/cache_test_resolve_bundle_id/')"
uninstall_resolve_eligible_bundle_id() {
    printf '%s\n' "$1" >> "$HOME/resolved"
    cache_test_resolve_bundle_id "$@"
}
eval "$(declare -f scan_applications | /usr/bin/sed '1s/scan_applications/cache_test_scan_applications/')"
scan_applications() {
    printf 'scan\n' >> "$HOME/scans"
    cache_test_scan_applications
}
cache_test_app() {
    local path="$1" name="$2"
    mkdir -p "$path/Contents"
    cat > "$path/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.$name</string>
<key>CFBundleName</key><string>$name</string>
</dict></plist>
PLIST
}
