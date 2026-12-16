#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"

# ^ invariant one install proves both; the target git var reports is a link, its resolved file holds the admin's text and a protected include (review R7)
test_a_linked_target_with_a_protected_include_is_what_git_reports_and_is_written_through_its_resolved_path() {
    local real
    sys_begin || return 1
    real="$SYS_ROOT/etc/real/gitconfig"
    mkdir -p -- "$SYS_ROOT/etc/real" && printf '[core]\n\tautocrlf = false\n' >"$SYS_ROOT/etc/extra.conf" || return 1
    printf '# admin comment\n[include]\n\tpath = %s\n' "$SYS_ROOT/etc/extra.conf" >"$real" && ln -s -- real/gitconfig "$SYS_TARGET" || return 1
    gsgsys install --system
    assert_rc 0 "the install completes"
    assert_contains "$OUT" "git-secret-guard: git: $SYS_GITBIN/git" "the selected git"
    assert_contains "$OUT" "git-secret-guard: system config: $real" "the target git var reports, by its resolved path (review R7)"
    assert_contains "$OUT" "$SYS_DONE"
    assert_eq "$(readlink -- "$SYS_TARGET")" real/gitconfig "the link stays a link to the same file"
    assert_contains "$(<"$real")" "# admin comment
[include]
	path = $SYS_ROOT/etc/extra.conf" "the admin's text and the protected include are kept"
    assert_contains "$(gitx config --file "$real" --get hook.git-secret-guard.command)" "$SYS_OPT/releases/" "the keys are in the resolved file, naming a generation"
    assert_eq "$(sys_state_value target)" "$real" "the state records the resolved path"
}

# ^ invariant one row = the target text (%s = the machine etc folder), the words the refusal names; nothing is created in any row
test_each_unsafe_target_or_include_is_refused_with_file_and_reason() {
    local row text want etc i
    local -a rows=(
        '[includeIf "gitdir:/srv/"]\n\tpath = %s/extra.conf\n|conditional include in TARGET; machine includes must be unconditional'
        '[include]\n\tpath = ~/extra.conf\n|include.path in TARGET must be an absolute literal path'
        '[include]\n\tpath = extra.conf\n|include.path in TARGET must be an absolute literal path'
        '[include]\n\tpath = %s/loose.conf\n|the include ETC/loose.conf in TARGET is not protected: ETC/loose.conf is writable by group or other'
        '[include]\n\tpath = %s/managed.conf\n|a managed key in the include ETC/managed.conf'
        '[hook "git-secret-guard"]\n\tenabled = true\n|foreign managed key hook.git-secret-guard.enabled in TARGET'
        '[hook "git-secret-guard"]\n\tcommand = /bin/true\n\tevent = pre-commit\n|a hook.git-secret-guard.command in TARGET that no system install wrote'
        '[hook "commit-msg"]\n\tenabled = false\n|a machine switch that would prevent the two-event probe: hook.commit-msg.enabled in TARGET'
        '[hook "pre-commit"]\n\tenabled = maybe\n|a machine switch that would prevent the two-event probe: hook.pre-commit.enabled in TARGET'
        '[include]\n\tpath = %s/deep0.conf\n|cannot read the system config and its includes: fatal: exceeded maximum include depth (10)'
    )
    sys_begin || return 1
    etc="$SYS_ROOT/etc"
    printf '[core]\n\tquiet = true\n' >"$etc/loose.conf" && chmod 666 "$etc/loose.conf" || return 1
    printf '[hook "git-secret-guard"]\n\tevent = pre-commit\n' >"$etc/managed.conf" || return 1
    for i in 0 1 2 3 4 5 6 7 8 9 10; do printf '[include]\n\tpath = %s/deep%s.conf\n' "$etc" "$((i + 1))" >"$etc/deep$i.conf" || return 1; done
    : >"$etc/deep11.conf" || return 1
    for row in "${rows[@]}"; do
        text="${row%%|*}" want="${row#*|}"
        want="${want//TARGET/$SYS_TARGET}" want="${want//ETC/$etc}"
        # shellcheck disable=SC2059 # the row is the format
        printf "$text" "$etc" >"$SYS_TARGET" || return 1
        sys_lib_bash 'sys_target_resolve && sys_includes_check'
        assert_rc 1 "[$want] refuses"
        assert_contains "$ERR" "$want" "the refusal names file and reason"
    done
    text="${rows[0]%%|*}" want="${rows[0]#*|}"
    # shellcheck disable=SC2059 # the row is the format
    printf "$text" "$etc" >"$SYS_TARGET" || return 1
    gsgsys install --system
    assert_rc 1 "the install refuses an unsafe target"
    assert_contains "$ERR" "${want//TARGET/$SYS_TARGET}" "the refusal names file and reason"
    assert_not_contains "$OUT" "$SYS_DONE" "it stops at the target check"
    sys_machine_untouched "an unsafe target"
}

test_a_missing_folder_of_the_target_is_refused() {
    sys_begin || return 1
    set_env GIT_CONFIG_SYSTEM="$SYS_ROOT/nowhere/gitconfig"
    gsgsys install --system
    assert_rc 1 "missing parent"
    assert_contains "$ERR" "the folder of the system config $SYS_ROOT/nowhere does not exist; create it as the packaged Git expects"
    sys_machine_untouched "a missing parent"
}

# ^ why a copy, not the suite's git; fs.protected_hardlinks refuses a hard link to a file of another owner
test_a_hard_linked_git_is_accepted() {
    sys_begin || return 1
    mkdir -p -- "$SANDBOX/gitcopy" || return 1
    cp -- "$GIT" "$SANDBOX/gitcopy/git" && chmod 755 "$SANDBOX/gitcopy/git" || return 1
    rm -f -- "$SYS_GITBIN/git" && ln -- "$SANDBOX/gitcopy/git" "$SYS_GITBIN/git" || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=planned)
    gsgsys install --system
    assert_rc 1 "a git with two hard links passes every check (review R1)"
    assert_contains "$OUT" "git-secret-guard: git: $SYS_GITBIN/git" "the hard-linked git is the one selected"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
}


run_file_tests
