#!/usr/bin/env bats

load helpers/common

# F183 · `--list`-only read-only discovery-root injection. The desktop wrapper
# runs the read-only list under a synthetic HOME and injects the real per-user
# app roots through MOLE_UNINSTALL_USER_APPS_DIR /
# MOLE_UNINSTALL_USER_INPUT_METHODS_DIR / MOLE_UNINSTALL_PLAYCOVER_APPS_DIR.
#
# Scope locks:
# - The override is collected only on the list path
#   (uninstall_list_collect_extra_roots / _MOLE_UNINSTALL_LIST_SCAN).
# - The shared search-dir enumeration stays $HOME-derived when the flag is 0:
#   non-list scans and the direct-app dedupe ranking must not read the
#   override. Under the flag the PlayCover container/alias helpers resolve
#   through the injected roots; off the flag they stay $HOME-derived.
# Fixtures are fresh mktemp dirs under tests/tmp-*; nothing in a real or
# pre-existing directory is wiped.

setup_file() {
	mole_test_setup_home f183-discovery
}

teardown_file() {
	mole_test_teardown_home
}

setup() {
	export TERM="dumb"
}

@test "F183 list collector accepts existing override roots; shared search dirs stay HOME-derived" {
	local fixture_apps fixture_im fixture_pc base_apps base_im base_pc
	base_apps="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-f183-apps.XXXXXX")"
	base_im="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-f183-im.XXXXXX")"
	base_pc="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-f183-pc.XXXXXX")"
	fixture_apps="$base_apps/Applications"
	fixture_im="$base_im/Library/Input Methods"
	fixture_pc="$base_pc/Library/Containers/io.playcover.PlayCover/Applications"
	mkdir -p "$fixture_apps" "$fixture_im" "$fixture_pc"

	run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_TEST_NO_AUTH=1 \
		MOLE_UNINSTALL_USER_APPS_DIR="$fixture_apps" \
		MOLE_UNINSTALL_USER_INPUT_METHODS_DIR="$fixture_im" \
		MOLE_UNINSTALL_PLAYCOVER_APPS_DIR="$fixture_pc" \
		/bin/bash --noprofile --norc <<EOF
set -euo pipefail
source "\$PROJECT_ROOT/bin/uninstall.sh"
uninstall_list_collect_extra_roots
printf 'FLAG=%s\n' "\$_MOLE_UNINSTALL_LIST_SCAN"
printf 'EXTRA=%s\n' "\${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[*]:-}"
# Shared enumeration must not echo the override roots (flag still 0 here).
dirs=\$(uninstall_print_app_search_dirs)
printf '%s\n' "\$dirs"
printf '%s\n' "\$dirs" | grep -Fx "$fixture_apps" > /dev/null && exit 1
printf '%s\n' "\$dirs" | grep -Fx "$fixture_im" > /dev/null && exit 1
printf '%s\n' "\$dirs" | grep -Fx "$fixture_pc" > /dev/null && exit 1
printf '%s\n' "\$dirs" | grep -Fx "\$HOME/Applications" > /dev/null || exit 1
printf '%s\n' "\$dirs" | grep -Fx "\$HOME/Library/Input Methods" > /dev/null || exit 1
EOF
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	echo "$output" | grep -Fx "EXTRA=$fixture_apps $fixture_im $fixture_pc" > /dev/null || { echo "$output"; return 1; }
	echo "$output" | grep -Fx "FLAG=0" > /dev/null || { echo "$output"; return 1; }
}

@test "F183 unset overrides leave the list extra-root array empty" {
	run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_TEST_NO_AUTH=1 \
		/bin/bash --noprofile --norc <<'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/uninstall.sh"
uninstall_list_collect_extra_roots
printf 'EXTRA=%s\n' "${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[*]:-}"
[[ -z "${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[*]:-}" ]] || exit 1
dirs=$(uninstall_print_app_search_dirs)
printf '%s\n' "$dirs"
printf '%s\n' "$dirs" | grep -Fx "$HOME/Applications" > /dev/null || exit 1
printf '%s\n' "$dirs" | grep -Fx "$HOME/Library/Input Methods" > /dev/null || exit 1
EOF
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	echo "$output" | grep -Fx "EXTRA=" > /dev/null || { echo "$output"; return 1; }
}

@test "F183 missing override directories are not collected" {
	local ghost_apps ghost_im ghost_pc
	ghost_apps="${BATS_TEST_DIRNAME}/tmp-f183-ghost-apps.$$/Applications"
	ghost_im="${BATS_TEST_DIRNAME}/tmp-f183-ghost-im.$$/Library/Input Methods"
	ghost_pc="${BATS_TEST_DIRNAME}/tmp-f183-ghost-pc.$$/Library/Containers/io.playcover.PlayCover/Applications"

	run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_TEST_NO_AUTH=1 \
		MOLE_UNINSTALL_USER_APPS_DIR="$ghost_apps" \
		MOLE_UNINSTALL_USER_INPUT_METHODS_DIR="$ghost_im" \
		MOLE_UNINSTALL_PLAYCOVER_APPS_DIR="$ghost_pc" \
		/bin/bash --noprofile --norc <<EOF
set -euo pipefail
source "\$PROJECT_ROOT/bin/uninstall.sh"
uninstall_list_collect_extra_roots
printf 'EXTRA=%s\n' "\${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[*]:-}"
[[ -z "\${_MOLE_UNINSTALL_LIST_EXTRA_ROOTS[*]:-}" ]] || exit 1
EOF
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	echo "$output" | grep -Fx "EXTRA=" > /dev/null || { echo "$output"; return 1; }
}

@test "F183 PlayCover container/alias resolve through injected roots only under the list flag" {
	local base_apps base_pc bundle alias_dir
	base_apps="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-f183-pc-apps.XXXXXX")"
	base_pc="$(mktemp -d "${BATS_TEST_DIRNAME}/tmp-f183-pc-container.XXXXXX")"
	bundle="$base_pc/Game.app"
	alias_dir="$base_apps/Applications/PlayCover/Game.app"
	mkdir -p "$bundle" "$alias_dir"
	printf '%s\n' '<plist><dict><key>CFBundleIdentifier</key><string>com.f183.pcgame</string></dict></plist>' > "$bundle/Info.plist"
	: > "$bundle/Game"
	cp "$bundle/Info.plist" "$alias_dir/Info.plist"
	ln -s "$bundle/Game" "$alias_dir/Game"

	run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_TEST_NO_AUTH=1 \
		MOLE_UNINSTALL_USER_APPS_DIR="$base_apps/Applications" \
		MOLE_UNINSTALL_PLAYCOVER_APPS_DIR="$base_pc" \
		/bin/bash --noprofile --norc <<EOF
set -euo pipefail
source "\$PROJECT_ROOT/bin/uninstall.sh"
# Off the flag: helpers resolve \$HOME-derived, override is not consulted.
[[ "\$(mole_playcover_apps_dir)" == "\$HOME/Library/Containers/io.playcover.PlayCover/Applications" ]] || exit 1
[[ "\$(mole_playcover_alias_parent_dir)" == "\$HOME/Applications/PlayCover" ]] || exit 1
# On the flag: container and alias follow the injected roots, alias resolves.
_MOLE_UNINSTALL_LIST_SCAN=1
[[ "\$(mole_playcover_apps_dir)" == "$base_pc" ]] || exit 1
[[ "\$(mole_playcover_alias_parent_dir)" == "$base_apps/Applications/PlayCover" ]] || exit 1
mole_is_playcover_app "$bundle" || exit 1
target=\$(mole_playcover_alias_target "$alias_dir") || exit 1
[[ "\$target" == "$bundle" ]] || exit 1
uninstall_should_skip_app_path "$alias_dir" || exit 1
EOF
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
