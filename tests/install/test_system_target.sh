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

# ^ invariant stat on a kernel without SELinux (the GitHub Ubuntu runner, AppArmor) prints ? for %C and exits 1; the stand-in does the same
test_a_machine_without_selinux_labels_installs_and_a_changed_mode_still_refuses() {
    local real
    sys_begin || return 1
    real="$(readlink -- "$SYS_BIN/stat")" && rm -f -- "$SYS_BIN/stat" || return 1
    # shellcheck disable=SC2016 # the stand-in expands its own arguments
    printf '#!/usr/bin/bash\ncase "$*" in *%%C*) %q "${@//%%C/?}"; exit 1 ;; esac\nexec %q "$@"\n' "$real" "$real" >"$SYS_BIN/stat" || return 1
    # shellcheck disable=SC2016 # the wrapper expands its own arguments
    printf '#!/usr/bin/bash\n%q "$@" || exit\ncase "$*" in *--get*) ;; *) chmod 600 -- "$3" ;; esac\n' "$SYS_GITBIN/git" >"$SANDBOX/modegit" || return 1
    chmod 755 -- "$SYS_BIN/stat" "$SANDBOX/modegit" && : >"$SANDBOX/meta.cfg" && chmod 644 -- "$SANDBOX/meta.cfg" || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=planned)
    gsgsys install --system
    assert_rc 1 "the run reaches the plan without a label to read"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'PATH="$1:$PATH" SYS_GIT="$2" && sys_cfg_step "$3" command ours ""' "$SYS_BIN" "$SANDBOX/modegit" "$SANDBOX/meta.cfg"
    assert_rc 1 "a git changing the mode still refuses"
    assert_contains "$ERR" "Git did not preserve the mode, owner or label of $SANDBOX/meta.cfg in the step command"
}

# ^ invariant rows BEFORE|AFTER|RC of sys_cfg_meta_verdict; 0 = kept, 2 = relabel (only the type differs), 1 = refuse
test_the_label_rule_ignores_the_selinux_user_and_asks_a_relabel_only_for_a_type_change() {
    local adm=644:0:0:unconfined_u:object_r:etc_t:s0 row want="" got
    local -a rows=(
        "$adm|$adm|0"
        "$adm|644:0:0:system_u:object_r:etc_t:s0|0"
        "$adm|644:0:0:system_u:object_r:etc_runtime_t:s0|2"
        "644:0:0:system_u:object_r:etc_runtime_t:s0|$adm|2"
        "$adm|644:0:0:unconfined_u:system_r:etc_t:s0|1"
        "$adm|644:0:0:unconfined_u:object_r:etc_t:s0:c1|1"
        "$adm|644:0:0:unconfined_u:object_r:etc_runtime_t:s0:c1|1"
        "$adm|600:0:0:unconfined_u:object_r:etc_t:s0|1"
        "$adm|644:1:0:unconfined_u:object_r:etc_t:s0|1"
        "$adm|644:0:1:system_u:object_r:etc_runtime_t:s0|1"
        "644:0:0:?|644:0:0:?|0"
        "644:0:0:?|$adm|1"
        "$adm|644:0:0:?|1"
        "644:0:0:u:r:a_t|644:0:0:v:r:b_t|2"
        "644:0:0:u:object_r:a_t:s0-s0:c0.c1023|644:0:0:v:object_r:b_t:s0-s0:c0.c1023|2"
        "644:0:0:u:object_r:a_t:s0-s0:c0.c1023|644:0:0:u:object_r:b_t:s0|1"
    )
    sys_begin || return 1
    for row in "${rows[@]}"; do want+="${row##*|}"$'\n'; done
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'for r in "$@"; do rc=0 && sys_cfg_meta_verdict "${r%%|*}" "$(b="${r#*|}" && printf %s "${b%|*}")" || rc=$?; printf "%s\n" "$rc"; done' "${rows[@]}"
    assert_rc 0 "the rule runs"
    got="$OUT"$'\n'
    assert_eq "$got" "$want" "each row gives its verdict"
}

# ^ why its own test, not a half of the one above; a skip_test there => the runner reports SKIPPED and hides its failures on Ubuntu
# ^ coupled lib/install/install_system_config.sh:sys_cfg_git; it runs "$SYS_GIT" config --file FILE ... => $3 of the wrapper = FILE
# ^ invariant labelgit = git; FILE given the type named in SANDBOX/labeltype after it; an update service's write gives etc_runtime_t on /etc
test_a_changed_selinux_type_is_relabelled_and_one_restorecon_cannot_keep_refuses() {
    local f="$SANDBOX/label.cfg" pol other=user_tmp_t
    [ -e /sys/fs/selinux/enforce ] || skip_test "SELinux is not active on this kernel; sys_cfg_meta compares no label there"
    [ -x /usr/sbin/restorecon ] || skip_test "no /usr/sbin/restorecon on this SELinux host"
    sys_begin || return 1
    ln -s /usr/sbin/restorecon "$SYS_BIN/restorecon" || return 1
    : >"$f" && chmod 644 -- "$f" && /usr/sbin/restorecon -- "$f" && pol="$(stat -c %C -- "$f")" || return 1
    pol="${pol#*:*:}" && pol="${pol%%:*}"
    if [ "$pol" = user_tmp_t ]; then other=user_home_t; fi
    # shellcheck disable=SC2016 # the wrapper expands its own arguments
    printf '#!/usr/bin/bash\n%q "$@" || exit\ncase "$*" in *--get*) ;; *) chcon -t "$(cat %q)" -- "$3" ;; esac\n' "$SYS_GITBIN/git" "$SANDBOX/labeltype" >"$SANDBOX/labelgit" || return 1
    chmod 755 -- "$SANDBOX/labelgit" && printf '%s\n' "$other" >"$SANDBOX/labeltype" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_GIT="$1" && sys_cfg_step "$2" command ours ""' "$SANDBOX/labelgit" "$f"
    assert_rc 0 "a write leaving $other on a file of the policy's $pol is relabelled and accepted"
    assert_contains "$(stat -c %C -- "$f")" ":$pol:" "restorecon put the policy's type back"
    chcon -t "$other" -- "$f" && printf '%s\n' "$pol" >"$SANDBOX/labeltype" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_GIT="$1" && sys_cfg_step "$2" pre-commit ours ""' "$SANDBOX/labelgit" "$f"
    assert_rc 1 "a hand-set $other that restorecon cannot keep still refuses"
    assert_contains "$ERR" "Git did not preserve the mode, owner or label of $f in the step pre-commit"
}


run_file_tests
