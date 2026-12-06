#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/doctor.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/doctor.sh"
# shellcheck source=tests/support/noexec.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/noexec.sh"

test_doctor_keeps_its_verdict_with_a_noexec_tmpdir() {
    local normal state
    dr_begin && dr_repo covered && dr_repo off && noexec_dir_or_skip || return 1
    gitx -C "$DR_ROOTS/off" config hook.git-secret-guard.enabled false || return 1
    doctor
    assert_rc 1 "one disabled repository with an executable TMPDIR"
    normal="$OUT"
    state="$(ls -A -- "$LC_STATE")" || return 1

    set_env TMPDIR="$NOEXEC_DIR"
    doctor
    assert_rc 1 "one disabled repository with a noexec TMPDIR"
    assert_eq "$OUT" "$normal" "identical verdict, including coverage and reason"
    assert_eq "$(noexec_left "$NOEXEC_DIR")" 0 "the temp folder is empty"
    assert_eq "$(ls -A -- "$LC_STATE")" "$state" "no extra state entries"

    gsg doctor --recheck
    assert_rc 1 "the repository is still disabled"
    assert_contains "$OUT" "disabled in local config" "the recheck used the shim too"
    assert_eq "$(noexec_left "$NOEXEC_DIR")" 0 "the recheck cleaned its temp folder"
    assert_eq "$(ls -A -- "$LC_STATE")" "$state" "the recheck cleaned its executable folder"
}

test_unusable_tmpdir_does_not_make_a_state_directory_for_the_shim() {
    dr_begin_bare && noexec_dir_or_skip || return 1
    set_env TMPDIR="$NOEXEC_DIR"
    doctor
    assert_rc 2 "no folder where an executable can run"
    assert_contains "$ERR" "programs cannot run from" "doctor explains the refusal"
    assert_no_file "$LC_STATE" "doctor did not create state for executables"
    assert_eq "$(noexec_left "$NOEXEC_DIR")" 0 "doctor removed the probe and work directory"
}

test_term_after_making_the_shim_directory_removes_it() {
    local real
    dr_begin || return 1
    real="$(PATH="$TEST_BASE_PATH" command -v mkdir)" && [ -n "$real" ] || return 1
    # ^ external /bin/sh is bash on some hosts and dash on others; the stand-in uses only the final mkdir argument
    # shellcheck disable=SC2016 # "$@", $PPID and $path belong to the /bin/sh stand-in, not this shell
    printf '#!/bin/sh\n%q "$@" || exit\nfor path do :; done\ncase "$path" in */gsg-doctor.*) kill -TERM "$PPID" ;; esac\n' "$real" >"$SANDBOX/pathbin/mkdir" || return 1
    chmod 755 -- "$SANDBOX/pathbin/mkdir" || return 1
    doctor
    assert_rc 143 "the signal interrupted doctor after mkdir"
    assert_eq "$(noexec_left "$LC_STATE" 'gsg-doctor.*')" 0 "the executable directory is gone"
    assert_empty "$(ls -A -- "$SANDBOX/tmp")" "the data work directory is gone"
}

run_file_tests
