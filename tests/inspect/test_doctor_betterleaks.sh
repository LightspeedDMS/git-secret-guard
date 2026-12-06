#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/doctor.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/doctor.sh"

# ^ external only the real betterleaks decides what a config means; the settings are pointed at it after the fixture install
dr_real_betterleaks() {
    [ -x "$REAL_BETTERLEAKS" ] || skip_test "betterleaks not found at $REAL_BETTERLEAKS"
    dr_begin && dr_repo "$1" || return 1
    sed -i "s#^BETTERLEAKS_BIN=.*#BETTERLEAKS_BIN=$REAL_BETTERLEAKS#" "$LC_DATA/settings" || return 1
    cd -- "$DR_ROOTS/$1" || return 1
}

commit_gitleaks_config() {
    stage_file .gitleaks.toml "$@" || return 1
    gitx commit -q --no-verify -m "add the betterleaks config"
}

test_a_gitleaks_config_that_does_not_load_on_its_own_is_a_warning() {
    dr_real_betterleaks extends || return 1
    commit_gitleaks_config '[extend]' 'path = "base.toml"' || return 1
    doctor
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "the hook skips the config and still scans every commit (#115)"
    assert_contains "$OUT" "  $DR_REAL/extends
    WARNING  .gitleaks.toml at HEAD does not load on its own and was skipped (betterleaks said: " "listed with the hook's sentence and betterleaks' own words"
    assert_contains "$OUT" "upgrading git-secret-guard does not help" "and where the fix goes"
    assert_not_contains "$OUT" "commit blocked" "no block is claimed"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "covered"
}

test_a_config_without_use_default_warns_that_built_in_rules_are_off() {
    dr_real_betterleaks bare || return 1
    commit_gitleaks_config '[[rules]]' 'id = "mine"' "regex = '''zzz-never-matches-zzz'''" || return 1
    doctor
    assert_rc 0 "a warning does not change the exit status"
    assert_contains "$OUT" "    WARNING  with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules (e.g. GitHub tokens): either [extend] useDefault = true is missing, or an allowlist or disabledRules turns them off; trufflehog and the AWS access key ID rule of git-secret-guard still run" "the hook's own sentence"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the hook still runs"
    assert_not_contains "$OUT" "$(probe_secret)" "the probe value is never printed"
}

test_a_config_that_keeps_the_default_rules_is_silent() {
    dr_real_betterleaks quiet || return 1
    commit_gitleaks_config '[extend]' 'useDefault = true' || return 1
    doctor
    assert_rc 0 "a sound config"
    assert_not_contains "$OUT" "repos with findings" "nothing to list"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "covered"
}

test_a_betterleaks_that_cannot_run_makes_the_config_check_an_explicit_warning() {
    dr_real_betterleaks blind || return 1
    commit_gitleaks_config '[extend]' 'useDefault = true' || return 1
    sed -i 's#^BETTERLEAKS_BIN=.*#BETTERLEAKS_BIN=/nonexistent/betterleaks#' "$LC_DATA/settings" || return 1
    doctor
    assert_rc 1 "the machine section already has the problem"
    assert_contains "$OUT" "    WARNING  .gitleaks.toml at HEAD was not checked: betterleaks or timeout is unusable (see the machine section)" "never skipped silently"
}

test_a_gitleaks_config_that_is_a_symlink_at_head_is_a_problem() {
    dr_real_betterleaks linked || return 1
    stage_symlink /etc/hostname .gitleaks.toml && gitx commit -q --no-verify -m link || return 1
    doctor
    assert_rc 1 "a symlink at HEAD"
    assert_contains "$OUT" "PROBLEM  .gitleaks.toml at HEAD must be a regular file (a symlink or directory is refused); every commit in this repository is blocked" "refused like the hook does"
}

test_a_config_that_takes_too_long_to_load_times_out_under_the_settings_limit() {
    dr_begin && dr_repo slow || return 1
    cd -- "$DR_ROOTS/slow" || return 1
    commit_gitleaks_config '[extend]' 'useDefault = true' || return 1
    sed -i "s#^BETTERLEAKS_BIN=.*#BETTERLEAKS_BIN=$STUBS_DIR/betterleaks#; s#^SCAN_TIMEOUT_SECONDS=.*#SCAN_TIMEOUT_SECONDS=1#" "$LC_DATA/settings" || return 1
    # ^ external 1.9.0 is the betterleaks version the fixture lock pins (lc_make_fixtures); the stand-in answers the machine version probe with it
    set_env STUB_GL_PREFLIGHT_SLEEP=5 STUB_VERSION=1.9.0
    doctor
    assert_rc 1 "a pre-flight that exceeds the limit"
    assert_contains "$OUT" "  ok       betterleaks: $STUBS_DIR/betterleaks 1.9.0 (pinned 1.9.0)" "the machine section accepts the stand-in, so the status comes from the pre-flight"
    assert_contains "$OUT" "PROBLEM  betterleaks did not finish loading .gitleaks.toml at HEAD within 1s; commit blocked, nothing was scanned." "the limit from the settings"
}

test_the_preflight_runs_under_doctors_own_smaller_limit() {
    dr_begin && dr_repo slow || return 1
    cd -- "$DR_ROOTS/slow" || return 1
    commit_gitleaks_config '[extend]' 'useDefault = true' || return 1
    sed -i "s#^BETTERLEAKS_BIN=.*#BETTERLEAKS_BIN=$STUBS_DIR/betterleaks#" "$LC_DATA/settings" || return 1
    printf 'DOCTOR_TIMEOUT_SECONDS=1\n' >>"$LC_DATA/settings" || return 1
    # ^ external 1.9.0 is the betterleaks version the fixture lock pins (lc_make_fixtures); the stand-in answers the machine version probe with it
    set_env STUB_GL_PREFLIGHT_SLEEP=8 STUB_VERSION=1.9.0
    doctor
    assert_rc 1 "a pre-flight that exceeds doctor's limit but not the hook's 300 s"
    assert_contains "$OUT" "  ok       betterleaks: $STUBS_DIR/betterleaks 1.9.0 (pinned 1.9.0)" "the machine section accepts the stand-in, so the status comes from the pre-flight"
    assert_contains "$OUT" "PROBLEM  betterleaks timed out after 1s loading .gitleaks.toml at HEAD (doctor's limit; the hook allows 300s), so doctor could not judge it" "says whose limit it was"
}

run_file_tests
