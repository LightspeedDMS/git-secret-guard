#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/noexec.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/noexec.sh"

noexec_leftovers() { find "$NOEXEC_DIR" -mindepth 1 -maxdepth 1 | wc -l; }

test_install_downloads_and_checks_the_scanners_when_tmpdir_is_mounted_noexec() {
    noexec_dir_or_skip || return 1
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    set_env TMPDIR="$NOEXEC_DIR"
    gsg install
    assert_rc 0 "install with a noexec TMPDIR"
    assert_not_contains "$ERR" "does not report version" "the version check of each scanner ran"
    assert_file "$LC_BIN/trufflehog$LC_EXE" "trufflehog is installed"
    assert_file "$LC_BIN/betterleaks$LC_EXE" "betterleaks is installed"
    assert_eq "$(noexec_leftovers)" 0 "nothing is left in TMPDIR"
}

test_a_scanner_that_cannot_run_from_its_staging_folder_is_reported_as_a_noexec_mount() {
    noexec_dir_or_skip || return 1
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    set_env TMPDIR="$NOEXEC_DIR" XDG_CACHE_HOME="$NOEXEC_DIR"
    gsg install
    assert_rc 1 "install refuses a staging folder where nothing can run"
    assert_contains "$ERR" "noexec" "the message names the cause"
    assert_contains "$ERR" "$NOEXEC_DIR" "and the folder"
    assert_not_contains "$ERR" "does not report version" "not a version mismatch"
    assert_no_file "$LC_BIN/trufflehog$LC_EXE" "no scanner is installed"
    assert_no_file "$LC_STATE" "and nothing else changed"
}

run_file_tests
