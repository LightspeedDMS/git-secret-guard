#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/doctor.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/doctor.sh"

test_an_alternate_global_config_cannot_replace_or_remind_from_shared_findings() {
    local installed scratch events
    dr_begin && dr_repo active && dr_repo off || return 1
    installed="$LC_STATE/findings"
    scratch="$(git_path "$SANDBOX/scratch-config")" || return 1
    gitx -C "$DR_ROOTS/off" config hook.git-secret-guard.enabled false || return 1
    gitx config --global --get-all hook.git-secret-guard.event >"$SANDBOX/events" || return 1
    events="$(<"$SANDBOX/events")"
    assert_contains "$events" pre-commit "installed config has the pre-commit event"
    assert_contains "$events" commit-msg "installed config has the commit-msg event"
    doctor
    assert_rc 1 "full run records the disabled repository"
    cp -- "$installed" "$SANDBOX/before" || return 1

    # ^ invariant the local hook keys reach the installed hook under the scratch global config
    gitx config --global --get hook.git-secret-guard.command >"$SANDBOX/hook-command" || return 1
    gitx -C "$DR_ROOTS/active" config hook.git-secret-guard.command "$(<"$SANDBOX/hook-command")" || return 1
    gitx -C "$DR_ROOTS/active" config hook.git-secret-guard.event pre-commit || return 1
    : >"$scratch" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" GIT_CONFIG_GLOBAL="$scratch" "$GIT" -C "$DR_ROOTS/active" hook run pre-commit
    assert_rc 0 "the hook passes"
    assert_contains "$ERR" "no added lines to scan" "the installed hook actually ran"
    assert_not_contains "$ERR" "coverage problem" "the alternate config cannot print shared findings"
    assert_eq "$(<"$installed")" "$(<"$SANDBOX/before")" "the hook recheck cannot change the shared record"

    gsg_env_doctor_with_global "$scratch"
    assert_rc 1 "an explicit full run still diagnoses the alternate config"
    assert_contains "$OUT" "hook.git-secret-guard.event is [unset]" "interactive diagnosis uses the requested config"
    assert_eq "$(<"$installed")" "$(<"$SANDBOX/before")" "the full run cannot change the shared record either"

    gsg doctor --recheck
    assert_rc 1 "the installed config still rechecks its own record"
    assert_contains "$OUT" "disabled in local config" "the existing repository finding still applies"
    assert_not_contains "$OUT" "is [unset]" "the installed keys are present"

    sed -i '/^GSG_INSTALLED_GLOBAL_CONFIG=/d' "$LC_DATA/settings" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" GIT_CONFIG_GLOBAL="$scratch" "$GSG_PROJECT/bin/git-secret-guard" doctor --recheck
    assert_rc 0 "settings from before config binding also refuse an override"
    assert_empty "$OUT" "the legacy installation produces no reminder under an override"
    assert_eq "$(<"$installed")" "$(<"$SANDBOX/before")" "the legacy record stays intact"
}

gsg_env_doctor_with_global() {
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" GIT_CONFIG_GLOBAL="$1" "$GSG_PROJECT/bin/git-secret-guard" doctor --roots "$DR_ROOTS"
}

test_an_empty_override_is_not_the_default_global_config() {
    dr_begin_bare && lc_real_lookup && lc_make_fixtures && lc_use_fixtures || return 1
    gsg install
    assert_rc 0 "install using the normal global config lookup" || return 1
    gitreal init -q "$DR_ROOTS/off" || return 1
    gitreal -C "$DR_ROOTS/off" config hook.git-secret-guard.enabled false || return 1
    doctor
    assert_rc 1 "the disabled repository is recorded"
    assert_contains "$(<"$LC_STATE/findings")" "disabled in local config" "default config has a shared finding"
    cp -- "$LC_STATE/findings" "$SANDBOX/before" || return 1

    set_env GIT_CONFIG_GLOBAL=
    gsg doctor --recheck
    assert_rc 0 "recheck under an empty override is quiet"
    assert_empty "$OUT" "machine findings from an empty global selection are not printed"
    assert_eq "$(<"$LC_STATE/findings")" "$(<"$SANDBOX/before")" "the normal record is preserved"
}

run_file_tests
