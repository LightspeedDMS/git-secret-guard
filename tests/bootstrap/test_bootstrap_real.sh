#!/usr/bin/env bash
# shellcheck shell=bash
# ^ invariant the real CLI of this tree behind the one-line installer; lifecycle stand-ins, fixture tool downloads, a local bare origin
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

BR_SCRIPT="$GSG_PROJECT/bootstrap/install.sh"

# ^ why Windows skips the file, not a run there; install.sh is the route of Linux, macOS and WSL, Windows has install.ps1
if [ "$TEST_IS_WINDOWS" -eq 1 ]; then FILE_SKIP_REASON="install.sh is the route of Linux, macOS and WSL; Windows uses bootstrap/install.ps1"; fi

br_update_record() { awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$LC_STATE/update"; }

# ^ invariant origin holds this tree's bin, lib, hooks and tools.lock as release v1.0.0 on main, signed by the sandbox key its key file names
br_origin() {
    local src="$SANDBOX/br-src" item
    rk_require || return 1
    rm -rf -- "$src" "$SANDBOX/br-origin.git" || return 1
    gitx init -q "$src" || return 1
    for item in bin lib hooks tools.lock; do cp -a -- "$GSG_PROJECT/$item" "$src/" || return 1; done
    printf '1.0.0\n' >"$src/VERSION" && rk_put "$src" release || return 1
    gitx -C "$src" add -A && gitx -C "$src" commit -q --no-verify -m "release 1.0.0" && rk_tag "$src" release v1.0.0 || return 1
    gitx clone -q --bare "$src" "$SANDBOX/br-origin.git"
}

# ^ coupled doc:auto-update.md#what-one-run-does; a shallow, off-main, dirty or ahead clone is a skip => current proves none of them held
test_the_real_install_from_the_one_liner_clone_updates_with_no_skip() {
    local co
    lc_begin && lc_make_fixtures && lc_use_fixtures && br_origin || return 1
    co="$LC_HOME/.local/src/git-secret-guard"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" GSG_REPO_URL="$(lc_file_url "$SANDBOX/br-origin.git")" "$TEST_SETSID" -w "$BASH" "$BR_SCRIPT" </dev/null
    assert_rc 0 "the one-line installer with the real CLI"
    assert_eq "$(grep -cxF "git-secret-guard 1.0.0 is installed and scans every commit (clone: $co)" <<<"$OUT")" 1 "the plain success line"
    assert_not_contains "$OUT" "✅" "no icon when stdout is not a terminal"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "the clone at the release tag was checked"
    assert_eq "$(state_value auto_update)" yes "installed with auto-update"
    assert_eq "$(state_value source_checkout)" "$co" "auto-update follows the clone the script made"
    assert_contains "$(cat -- "$SANDBOX/systemctl.log")" "enable --now git-secret-guard-update.timer" "the update timer was enabled (stand-in)"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" update </dev/null
    assert_rc 0 "update as the clone's owner"
    assert_eq "$(br_update_record role)/$(br_update_record result)/$(br_update_record reason)" "owner/current/" "the record is current, no skip"
}

run_file_tests
