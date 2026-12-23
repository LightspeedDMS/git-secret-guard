#!/usr/bin/env bash
# shellcheck disable=SC2016 # every wsu body and PowerShell text is single-quoted on purpose; the child expands it
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/windows_system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/windows_system.sh"

test_the_absolute_path_predicate_and_the_canonical_form_keep_spaces() {
    mkdir -p -- "$SANDBOX/a b/c" || return 1
    wsu 'for p in /x C:/x "C:/a b" "C:\\x" C:x x ./x ""; do if sys_abs_path "$p"; then printf "[%s]" "$p"; fi; done; echo
        for p in "$@"; do win_canon "$p" && echo "$REPLY"; done
        win_canon "relative/x" || echo "refused: $REPLY"
        [ "$SYS_OPT" = "$GSG_SYSTEM_TEST_ROOT/Program Files/git-secret-guard" ] && [ "$SYS_VAR" = "$GSG_SYSTEM_TEST_ROOT/ProgramData/git-secret-guard" ] && echo folders' \
        "$SANDBOX/a b/c" "$(cygpath -w "$SANDBOX/a b/c")" "$TEST_SANDBOX_MIXED/a b/c/"
    assert_rc 0 "the path forms"
    assert_eq "$OUT" "[/x][C:/x][C:/a b]
$SANDBOX/a b/c
$SANDBOX/a b/c
$SANDBOX/a b/c
refused: [relative/x] is not an absolute path
folders" "one canonical form"
}

# ^ invariant one row per rule of protect; the fixture folder holds a good item beside each bad one => a verdict comes from the entry alone
test_protect_refuses_each_unsafe_descriptor_and_names_it() {
    local d="$SANDBOX/m/p"
    mkdir -p -- "$d/good" "$d/writable" "$d/anc/in" "$d/anc2/in" "$d/real" || return 1
    printf 'x\n' | tee "$d/good/f" "$d/writable/f" "$d/anc/in/f" "$d/anc2/in/f" "$d/real/f" "$d/filew" "$d/foreign" "$d/nulldacl" "$d/prog.exe" >/dev/null || return 1
    wsu_icacls "$d/writable" /grant "$WSU_USERS:(W)" && wsu_icacls "$d/filew" /grant "$WSU_USERS:(WD)" && wsu_icacls "$d/foreign" /setowner "$WSU_USERS" || return 1
    wsu_icacls "$d/anc" /grant "$WSU_USERS:(AD,WD,WEA,WA)" && wsu_icacls "$d/anc2" /grant "$WSU_USERS:(DC)" || return 1
    MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/cmd.exe" /c mklink /J "$(cygpath -w "$d/junction")" "$(cygpath -w "$d/real")" >/dev/null || return 1
    wsu_ps '$s = New-Object Security.AccessControl.FileSecurity
        $s.SetSecurityDescriptorSddlForm("D:NO_ACCESS_CONTROL", [Security.AccessControl.AccessControlSections]::Access)
        [IO.File]::SetAccessControl($args[0], $s)' "$(cygpath -w "$d/nulldacl")" || return 1
    wsu 'd="$1"; while read -r kind p; do if sys_path_protected "$d/$p" "$kind"; then echo "$kind $p ok"; else echo "$kind $p: ${REPLY//"$d"/D}"; fi; done <<<"dir good
file good/f
exec prog.exe
exec prog
dir writable
file filew
file foreign
file anc/in/f
dir anc
file anc2/in/f
file junction/f
file nulldacl
file good
dir good/f
file none"' "$TEST_SANDBOX_MIXED/m/p"
    assert_rc 0 "the rows ran"
    assert_eq "$OUT" "dir good ok
file good/f ok
exec prog.exe ok
exec prog ok
dir writable: D/writable is writable by S-1-5-32-545
file filew: D/filew is writable by S-1-5-32-545
file foreign: D/foreign is owned by S-1-5-32-545
file anc/in/f ok
dir anc: D/anc is writable by S-1-5-32-545
file anc2/in/f: D/anc2 is writable by S-1-5-32-545
file junction/f: D/junction is a link
file nulldacl: D/nulldacl has no access list
file good: D/good is not a regular file
dir good/f: D/good/f is not a directory
file none: D/none does not exist or cannot be read" "each verdict"
}

test_a_tree_is_judged_whole_and_a_primed_path_is_not_asked_again() {
    local d="$SANDBOX/m/t"
    mkdir -p -- "$d/lib/deep" "$d/other" && printf 'x\n' | tee "$d/lib/deep/f" "$d/other/f" "$d/VERSION" >/dev/null || return 1
    wsu 'd="$1"; sys_items_protected "$d" lib VERSION && echo whole
        win_prime exec /usr/bin/timeout /usr/bin/env && calls=0 && eval "real_$(declare -f win_helper)" && win_helper() { calls=$((calls + 1)); real_win_helper "$@"; }
        sys_path_protected /usr/bin/timeout exec && echo "primed, asked $calls"
        sys_path_protected "$d/VERSION" file && echo "not primed, asked $calls"
        sys_items_protected "$d" lib none || echo "${REPLY//"$d"/D}"' "$TEST_SANDBOX_MIXED/m/t"
    assert_eq "$OUT" "whole
primed, asked 0
not primed, asked 1
D/none does not exist or cannot be read" "the good tree and the cache"
    wsu_icacls "$d/lib/deep/f" /grant "$WSU_USERS:(M)" || return 1
    wsu 'sys_items_protected "$1" lib VERSION || echo "${REPLY//"$1"/D}"; sys_items_protected "$1" other && echo "an item not named is not judged"' "$TEST_SANDBOX_MIXED/m/t"
    assert_eq "$OUT" "D/lib/deep/f is writable by S-1-5-32-545
an item not named is not judged"
}

# ^ external Windows maps an inherited CREATOR OWNER entry to the owner the file has when its access list is written (#190 r9, measured)
test_the_access_list_is_kept_on_a_config_git_rewrote_as_another_owner() {
    local d="$SANDBOX/m/co"
    mkdir -p -- "$d" || return 1
    wsu_ps '$s = New-Object Security.AccessControl.DirectorySecurity
        $s.SetSecurityDescriptorSddlForm("D:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;OICIIO;FA;;;CO)", "Access")
        [IO.Directory]::SetAccessControl($args[0], $s)' "$(cygpath -w "$d")" || return 1
    printf 'x\n' | tee "$d/orig" "$d/new" >/dev/null || return 1
    wsu_icacls "$d/orig" /setowner '*S-1-5-32-544' && wsu_icacls "$d/orig" /reset && wsu_icacls "$d/new" /setowner "$WSU_USERS" && wsu_icacls "$d/new" /reset || return 1
    wsu 'win_acl_read "$1" && want="$REPLY" || exit 1
        win_acl_read "$2" && [[ $REPLY == *"(A;ID;FA;;;BU)"* ]] && echo "control: the inherited entry names the owner"
        if win_acl_keep "$2" "$want"; then echo kept; else echo "$REPLY"; fi
        win_acl_read "$2" && [ "${REPLY%%G:*}" = O:BA ] && [ "${REPLY#*D:}" = "${want#*D:}" ] && echo "owner Administrators, the access list of the original"' \
        "$TEST_SANDBOX_MIXED/m/co/orig" "$TEST_SANDBOX_MIXED/m/co/new"
    assert_eq "$OUT" "control: the inherited entry names the owner
kept
owner Administrators, the access list of the original" "the owner goes first, the access list follows it"
}

test_the_machine_folders_are_made_with_their_final_descriptor_and_a_foreign_one_is_refused() {
    local v="$SANDBOX/m/ProgramData/git-secret-guard"
    wsu 'sys_machine_dirs_check && sys_machine_dirs || exit 1
        printf "x\n" >"$SYS_VAR/record" && sys_path_protected "$SYS_VAR/record" file && echo "a record is protected"
        win_protected private "$SYS_VAR" && win_protected private "$SYS_GENRECS" && echo private
        win_protected private "$SYS_OPT" || echo "the generation root is not private"
        sys_path_protected "$SYS_RELEASES" dir && sys_machine_dirs_check && sys_machine_dirs && echo again
        win_acl_read "$SYS_VAR" && echo "$REPLY"; win_acl_read "$SYS_RELEASES" && echo "$REPLY"'
    assert_rc 0 "the folders are made"
    assert_eq "$OUT" "a record is protected
private
the generation root is not private
again
O:BAG:BAD:P(A;OICI;RC;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)
O:BAG:BAD:P(A;OICI;RC;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)" "descriptors"
    wsu_icacls "$v" /setowner "$WSU_USERS" || return 1
    wsu 'sys_machine_dirs_check || echo refused'
    assert_eq "$OUT" refused "a private folder another account owns"
    assert_contains "$ERR" "ProgramData/git-secret-guard is owned by S-1-5-32-545"
    assert_contains "$ERR" "nothing changed"
    wsu 'sys_machine_dirs || echo "refused with none missing"; rmdir "$SYS_RELEASES"; sys_machine_dirs || echo "refused with one missing"
        [ -e "$SYS_RELEASES" ] || echo "nothing made"'
    assert_eq "$OUT" "refused with none missing
refused with one missing
nothing made" "a folder replaced after the check is judged again before anything is made"
}

# ^ invariant the real system_start_verify under the seam, with exactly the environment the clean start passes; TMPDIR and HOME stay out of /tmp
# ^ security /tmp of an elevated Git Bash is the Temp folder of the person (measured) => one mktemp there is a file their other programs can swap
test_the_start_keeps_temporary_files_and_the_home_in_a_private_folder() {
    local body='unset TMPDIR MSYS; cd / && export HOME="$SYS_HOME" PATH="$SYS_START_PATH"; top="$GSG_SYSTEM_TEST_ROOT/ProgramData"
        start() { system_start_verify "$GSG_ROOT" || return 1; f="$(mktemp)" && f="$(cygpath -m "$f")" && d="${f%/*}" && rm -f "$f"; }'
    rm -rf -- "${SANDBOX:?}/m" || return 1
    wsu "$body"'
        (start || exit 1; [[ $d == "$top"/git-secret-guard-tmp.* ]] && win_protected private "$d" && echo "a private folder of this run"
            [ "$(cygpath -m "$HOME")" = "$d" ] && echo "home too"; [ -e "$SYS_VAR" ] || echo "no state folder yet")
        set -- "$top"/*; [ -e "$1" ] || echo "removed at the end"
        sys_machine_dirs || exit 1
        (start && [ "$d" = "$SYS_VAR" ] && [ "$HOME" = "$SYS_HOME" ] && echo "the state folder")
        set -- "$top"/*; echo "${*##*/}"'
    assert_eq "$ERR" "" "no message"
    assert_eq "$OUT" "a private folder of this run
home too
no state folder yet
removed at the end
the state folder
git-secret-guard" "a first install, then every later command"
    wsu_icacls "$SANDBOX/m/ProgramData/git-secret-guard" /grant "$WSU_USERS:(RX)" || return 1
    wsu "$body"'
        start; echo "rc $? [${TMPDIR:-}] mode ${GSG_SYSTEM_MODE:-0}"
        WIN_HELPER="$GSG_SYSTEM_TEST_ROOT/none.ps1"; win_private_tmp || echo "helper: $REPLY"'
    assert_eq "$OUT" "rc 1 [] mode 0
helper: the Windows check helper $TEST_SANDBOX_MIXED/m/none.ps1 is missing" "an open state folder ends the command; a failed helper gets no delete hint"
    assert_contains "$ERR" "ProgramData/git-secret-guard is open to S-1-5-32-545"
    assert_contains "$ERR" 'ProgramData\git-secret-guard"; if no install --system made it, delete it with: rmdir /S /Q "' "the hint names the folder"
}

test_a_helper_that_fails_or_answers_oddly_is_never_a_pass() {
    wsu 'win_helper no-such-verb || echo "1: $REPLY"
        sys_path_protected "relative" dir || echo "2: $REPLY"
        WIN_HELPER="$GSG_SYSTEM_TEST_ROOT/none.ps1"; sys_path_protected /usr/bin/env exec || echo "3 refused"
        WIN_HELPER="$GSG_SYSTEM_TEST_ROOT/silent.ps1" && : >"$WIN_HELPER"; sys_path_protected /usr/bin/env exec || echo "4: $REPLY"
        WIN_PRIVILEGED=""; sys_privileged; echo "5: rc $?"; if sys_test_mode; then echo "seam on"; else echo "seam off"; fi'
    assert_eq "$OUT" "1: the Windows check helper failed: unknown verb
2: [relative] is not an absolute path
3 refused
4: the Windows check helper gave no answer
5: rc 2
seam off" "every failure refuses, an unknown privilege never opens the seam"
}

# ^ invariant one machine through its whole life with the real functions; the execution check runs as the current user under the seam, no task
test_an_install_an_upgrade_and_an_uninstall_leave_the_foreign_config_bytes_and_access_list() {
    local cfg="$SANDBOX/m/etc/gitconfig" before sddl opt="$SANDBOX/m/Program Files/git-secret-guard" var="$SANDBOX/m/ProgramData/git-secret-guard" v
    wsu_fixtures && before="$(<"$cfg")" && v="$(<"$SANDBOX/src/VERSION")" || return 1
    wsu_icacls "$cfg" /inheritance:d && wsu_icacls "$cfg" /grant "$WSU_USERS:(RX)" || return 1
    wsu "$WSU_LIFE"'win_acl_read "$GIT_CONFIG_SYSTEM" && echo "$REPLY"'
    sddl="$OUT"
    wsu "$WSU_LIFE"'GSG_SYSTEM_TEST_FAIL_AT=pre-commit; system_install_run'
    assert_rc 1 "stopped after the first event"
    assert_not_contains "$(<"$cfg")" "event = commit-msg"
    # ^ hazard a failed step leaves another access list (#190 r9, the account's entry); a read entry stands in, a write entry fails the protection check
    wsu_icacls "$cfg" /grant '*S-1-5-11:(RX)' || return 1
    wsu "$WSU_LIFE"'system_install_run'
    assert_rc 0 "the next install"
    assert_contains "$ERR" "rolling back the unfinished install of generation $v.1"
    assert_contains "$OUT" "installed generation $v.1"
    assert_contains "$OUT" 'share\bin\git-secret-guard.cmd'
    wsu "$WSU_LIFE"'win_acl_read "$GIT_CONFIG_SYSTEM" && echo "$REPLY"'
    assert_eq "$OUT" "$sddl" "the rollback gives back the access list recorded before the install"
    [ -f "$opt/releases/$v.1/libexec/jq.exe" ] && [ -f "$opt/releases/$v.1/share/jq" ] || fail "the generation holds its own jq and wrapper"
    assert_contains "$(<"$opt/releases/$v.1/share/settings")" "TASKKILL_BIN="
    assert_eq "$(git config --file "$cfg" --get-all hook.git-secret-guard.event | tr -d '\r' | paste -sd' ')" "pre-commit commit-msg" "both events"
    wsu 'sys_gen_protected "$SYS_RELEASES/$1.1" && echo protected; [ -e "$SYS_PENDING" ] || echo "no pending"; [ -L "$SYS_LOCK" ] || echo "no lock"' "$v"
    assert_eq "$OUT" "protected
no pending
no lock"
    wsu "$WSU_LIFE"'system_install_run'
    assert_rc 0 "the same install again"
    assert_contains "$OUT" "already installed: generation $v.1 unchanged"
    printf '# changed\n' >>"$SANDBOX/src/lib/scan/README.md" || return 1
    wsu "$WSU_LIFE"'trap - EXIT; system_install_run && win_acl_read "$GIT_CONFIG_SYSTEM" && echo "acl $REPLY"'
    assert_rc 0 "an upgrade"
    assert_contains "$OUT" "installed generation $v.2"
    assert_contains "$OUT" "kept from $v.1"
    assert_contains "$OUT" "acl $sddl" "the access list of the system config after every git write"
    sed -i 's/^git_binding=[^ ]*/git_binding=1.0/' "$var/state" || return 1
    wsu "$WSU_LIFE"'system_install_run'
    assert_rc 1 "another Git version than the recorded one"
    assert_contains "$ERR" "--git"
    wsu "$WSU_LIFE"'win_canon / && SYS_GIT_ASKED="$REPLY" && system_install_run'
    assert_rc 0 "the rebind"
    assert_not_contains "$(<"$var/state")" "git_binding=1.0 "
    wsu "$WSU_LIFE"'system_uninstall_run 0'
    assert_rc 0 "uninstall"
    assert_eq "$(<"$cfg")" "$before" "every foreign byte"
    wsu "$WSU_LIFE"'win_acl_read "$GIT_CONFIG_SYSTEM" && echo "$REPLY"; [ -e "$SYS_OPT" ] || [ -e "$SYS_VAR" ] || echo gone'
    assert_eq "$OUT" "$sddl
gone" "the access list, the machine folders"
}

# ^ invariant a config found writable or not given back names the command restoring its access list (#190 r9; R3 refusal, R2 rollback)
# ^ hazard a shared sandbox => only its own copy is weakened (#190 r9b B1); a ] in its folder name => a re-expanded path kept the verdict (r9c N28)
# ^ why sys_target_resolve, not system_install_run; the refusal comes from it, no fixtures and no install (#190 r9c)
test_a_weakened_system_config_names_the_command_that_gives_its_access_list_back() {
    local cfg="$SANDBOX/m/we]ak/gitconfig" mixed="$TEST_SANDBOX_MIXED/m/we]ak/gitconfig" w
    mkdir -p -- "$SANDBOX/m/we]ak" && printf '[core]\n\tautocrlf = true\n' >"$cfg" && w="$(cygpath -w "$cfg")" || return 1
    wsu_icacls "$cfg" /grant "$WSU_USERS:(M)" || return 1
    wsu 'export GIT_CONFIG_SYSTEM="$1"; SYS_GIT="$(command -v git)" && sys_target_resolve' "$mixed"
    wsu_icacls "$cfg" /remove:g "$WSU_USERS" || return 1
    assert_rc 1 "a writable config"
    assert_contains "$ERR" "writable by S-1-5-32-545"
    assert_contains "$ERR" "icacls \"$w\" /setowner *S-1-5-32-544 && icacls \"$w\" /reset"
    wsu 'SYS_TARGET="$1" SYS_CFG_ACL="O:SYG:SYD:PAI(A;;FA;;;SY)"; win_acl_keep() { REPLY=no; return 1; }; sys_cfg_acl_restore' "$mixed"
    assert_rc 1 "an access list the helper cannot give back"
    assert_contains "$ERR" "cannot be given back: no"
    assert_contains "$ERR" "powershell -NoProfile -Command \"\$a = Get-Acl -LiteralPath '$w'; \$a.SetSecurityDescriptorSddlForm('O:BAD:PAI(A;;FA;;;SY)'); Set-Acl -LiteralPath '$w' -AclObject \$a\""
    # ^ invariant the start judged the config protected first (cached verdict); a recorded list granting Everyone write is judged again (#190 r9b N21)
    wsu 'sys_path_protected "$1" file || exit 9; SYS_TARGET="$1" SYS_CFG_ACL="O:BAG:BAD:PAI(A;;FA;;;WD)(A;;FA;;;SY)(A;;FA;;;BA)"; sys_cfg_acl_restore' "$mixed"
    wsu_icacls "$cfg" /reset || return 1
    assert_rc 1 "a recorded list the protection check refuses"
    assert_contains "$ERR" "leaves it unprotected"
    assert_contains "$ERR" "writable by S-1-1-0"
    assert_contains "$ERR" "icacls \"$w\" /setowner *S-1-5-32-544 && icacls \"$w\" /reset"
    assert_not_contains "$ERR" "SetSecurityDescriptorSddlForm"
}

# ^ invariant the lock names a Windows pid and its creation time; a pid without a process or with another time is stale, a failed helper is a live holder
test_the_lock_names_a_windows_process_and_only_a_dead_holder_is_broken() {
    wsu 'sys_machine_dirs && SYS_LOCK_READLINK=/usr/bin/readlink SYS_LOCK_SLEEP=/usr/bin/sleep
        sys_lock_take 0 && [[ $(readlink "$SYS_LOCK") =~ ^[0-9]+:[0-9]{18}$ ]] && echo taken
        held="$SYS_LOCK_ID"; (sys_lock_take 0 2>/dev/null) || echo "held"
        (win_helper() { REPLY=broken; return 1; }; sys_proc_identity "${held%%:*}"; echo "helper rc $?")
        sys_lock_release && [ ! -L "$SYS_LOCK" ] && echo released
        MSYS=winsymlinks:sys ln -sT "${held%%:*}:1" "$SYS_LOCK"; sys_lock_take 1 && echo "a reused pid is stale"; sys_lock_release
        MSYS=winsymlinks:sys ln -sT 2147483644:1 "$SYS_LOCK"; sys_lock_take 1 && echo "no such pid is stale"; sys_lock_release'
    assert_eq "$OUT" "taken
held
helper rc 2
released
a reused pid is stale
no such pid is stale" "each holder"
}

# ^ external a rename of a folder with an open file below it fails on NTFS => the generation stays whole, the next run removes it
test_a_generation_with_an_open_file_is_kept_whole_and_removed_later() {
    wsu 'sys_machine_dirs && g="$SYS_RELEASES/1.0.0.1" && mkdir -p "$g/share" "$g/libexec" && printf x >"$g/share/a" && printf x >"$g/libexec/b" || exit 1
        exec 7<"$g/libexec/b"; sys_gen_drop "$SYS_RELEASES" 1.0.0.1 || echo kept; [ -f "$g/share/a" ] && [ -f "$g/libexec/b" ] && echo whole
        exec 7<&-; sys_gen_drop "$SYS_RELEASES" 1.0.0.1 && [ ! -e "$g" ] && [ ! -e "$SYS_RELEASES/.1.0.0.1.build" ] && echo removed'
    assert_eq "$OUT" "kept
whole
removed" "an open file"
}

test_the_git_option_takes_the_folder_or_its_git_exe() {
    wsu 'for p in "C:\\P F\\Git" "C:/P F/Git/" "C:\\P F\\Git\\cmd\\git.exe" "C:/P F/Git/bin/git.exe" "C:/P F/Git/ucrt64/bin/git.exe" "c:/P F/Git/cmd/git"; do
            win_git_root "$p" && echo "$REPLY"; done | sort -u; win_git_root Git || echo refused'
    assert_eq "$OUT" "C:/P F/Git
refused" "one folder for every form"
}

test_the_task_worker_frames_the_output_and_the_status() {
    local out="$SANDBOX/frame" worker="$GSG_PROJECT/lib/platform/win_task_worker.sh"
    printf 'printf "%%s|" "$@"; exit 3\n' >"$SANDBOX/job.sh" || return 1
    bash "$worker" "$out" abc "$SANDBOX/job.sh" one "two words" || fail "the worker reports the status in the frame, its own is 0"
    assert_eq "$(<"$out")" "begin abc
one|two words|
end abc 3" "the frame"
    if bash "$worker" "$out" abc "$SANDBOX/job.sh" 2>/dev/null; then fail "a file already there was written to"; fi
    assert_contains "$(<"$out")" "two words"
}

# ^ external #190 r8; env.exe started by cmd or Task Scheduler without MSYSTEM => uname MSYS_NT-*, gsg_is_windows false, the check probed setsid
# ^ hazard a worker below the private state dir (the update child's export) => the account cannot read it, bash ends 126 = 0x7E (#211 F1)
test_a_start_without_a_git_bash_parent_gets_the_git_for_windows_flavour() {
    local env out
    wsu 'sys_privileged() { return 0; }; win_self_pid() { REPLY=1:2; }
        win_helper() { printf "%s\n" "$2"; WIN_OUT=("exit"$'"'\t'"'0); }
        win_run_as S-1-5-19 service 5 /c/gen/share /x.sh a'
    assert_contains "$OUT" $'\tMSYSTEM=MINGW64\t' "the task's environment names the Git for Windows flavour"
    assert_contains "$OUT" $'\t/c/gen/share/lib/platform/win_task_worker.sh\t@OUT@' "the task runs the worker of the generation it was given"
    env="$(cygpath -w /usr/bin/env.exe)" || return 1
    out="$(wsu_ps 'Remove-Item Env:MSYSTEM -ErrorAction SilentlyContinue; & $args[0] -i /usr/bin/uname -s; & $args[0] -i MSYSTEM=MINGW64 /usr/bin/uname -s' \
        "$env" | tr -d '\r')"
    assert_contains "${out%%$'\n'*}" "MSYS_NT-" "control: env.exe started without a Git Bash parent and without MSYSTEM is MSYS_NT"
    assert_contains "${out#*$'\n'}" "MINGW64_NT-" "the flavour word makes it Git for Windows"
}

test_the_target_and_its_includes_take_drive_paths_only() {
    mkdir -p -- "$SANDBOX/m/etc" && printf '[a]\n\tb = c\n' >"$SANDBOX/m/etc/inc" || return 1
    wsu 'export GIT_CONFIG_SYSTEM="$GSG_SYSTEM_TEST_ROOT/etc/gitconfig"; sys_git_select >/dev/null && sys_target_resolve >/dev/null || exit 1
        [[ $SYS_GIT == [A-Z]:/*/bin/git.exe ]] && [ "$SYS_TARGET" = "$GIT_CONFIG_SYSTEM" ] && echo "drive paths"
        sys_include_path_ok "$GSG_SYSTEM_TEST_ROOT/etc/inc" F && echo "drive include"; sys_include_path_ok /etc/inc F || echo "posix include refused"
        WIN_PROGRAM_FILES=C:/elsewhere WIN_GIT_RECORD=C:/other; sys_git_select || echo "not machine-wide"'
    assert_eq "$OUT" "drive paths
drive include
posix include refused
not machine-wide" "path forms"
    assert_contains "$ERR" "is not a machine-wide Git for Windows"
}

# ^ invariant the real entry; the session of the test may be elevated or not => it asks only for refusals, nothing is changed
test_the_entry_refuses_the_seam_a_relative_start_and_an_unprotected_source() {
    run_cap env -i PATH="$TEST_BASE_PATH" SYSTEMROOT="$SYSTEMROOT" HOME="$SANDBOX/home" GSG_SYSTEM_TEST_ROOT="$SANDBOX/m" \
        bash "$TEST_SANDBOX_MIXED/share/../../x/bin/git-secret-guard" status --system
    [ "$RC" -ne 0 ] || fail "a missing script cannot pass"
    mkdir -p -- "$SANDBOX/src" && cp -R -- "$GSG_PROJECT/bin" "$GSG_PROJECT/lib" "$GSG_PROJECT/hooks" "$GSG_PROJECT/tools.lock" "$GSG_PROJECT/VERSION" "$SANDBOX/src/" || return 1
    run_cap env -i PATH="$TEST_BASE_PATH" SYSTEMROOT="$SYSTEMROOT" HOME="$SANDBOX/home" GSG_SYSTEM_TEST_ROOT="$SANDBOX/m" \
        bash "$TEST_SANDBOX_MIXED/src/bin/git-secret-guard" install --system
    assert_rc 2 "the seam"
    assert_contains "$ERR" "a test override (GSG_SYSTEM_TEST_*) is set; refused"
    (cd -- "$SANDBOX/src" && run_cap env -i PATH="$TEST_BASE_PATH" SYSTEMROOT="$SYSTEMROOT" HOME="$SANDBOX/home" bash bin/git-secret-guard install --system
        assert_rc 2 "a relative start"
        assert_contains "$ERR" "start it by the absolute path of bin/git-secret-guard (--system)")
    run_cap env -i PATH="$TEST_BASE_PATH" SYSTEMROOT="$SYSTEMROOT" HOME="$SANDBOX/home" bash "$TEST_SANDBOX_MIXED/src/bin/git-secret-guard" install --system
    assert_rc 1 "a source in a user's folder, or an account without administrator rights"
    if [[ $ERR == *"Run as administrator"* ]]; then return 0; fi
    assert_contains "$ERR" "the source tree is not protected"
    assert_contains "$ERR" "is writable by S-1-5-"
}

# ^ invariant the real .cmd beside a stand-in script printing its arguments and environment; the launcher empties the environment for --system only
# ^ external cmd /c strips the outer quotes of a command starting with a quote => "call" in front
test_the_launcher_starts_system_commands_in_a_clean_environment() {
    local d="$SANDBOX/launch er/bin" out p git root
    mkdir -p -- "$d" && cp -- "$GSG_PROJECT/bin/git-secret-guard.cmd" "$GSG_PROJECT/bin/gsg-bash.cmd" "$d/" || return 1
    printf '%s\n' '#!/usr/bin/env bash' '/usr/bin/uname -s >"${0%/*}/flavour"; printf "[%s]" "$BASH" "$@" "${GSG_MARK-unset}" "$(declare -F hostile)" "${0##*/}" "$(/usr/bin/cygpath -m /)"; echo; exit 7' >"$d/git-secret-guard" || return 1
    printf 'hostile() { :; }\n' >"$SANDBOX/hostile.sh" && mkdir -p -- "$SANDBOX/portable/cmd" "$SANDBOX/fakepf/Git/usr/bin" || return 1
    for p in portable/cmd/env portable/cmd/bash portable/cmd/reg fakepf/Git/usr/bin/env; do cp -- /usr/bin/false.exe "$SANDBOX/$p.exe" || return 1; done
    git="$(MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/reg.exe" query 'HKLM\SOFTWARE\GitForWindows' /v InstallPath /reg:64 | sed -n 's/^ *InstallPath *REG_SZ *//p')" &&
        root="$(cygpath -m "${git%$'\r'}")" && [ -n "$root" ] || return 1
    # ^ external Windows sets ProgramFiles anew for every new cmd.exe (measured) => the poisoned value is set inside the cmd, as a person would
    printf '@set "ProgramFiles=%s"\r\n@call "%s" %%*\r\n' "$(cygpath -w "$SANDBOX/fakepf")" "$(cygpath -w "$d/git-secret-guard.cmd")" >"$SANDBOX/poison.cmd" || return 1
    run_cap env GSG_MARK=1 BASH_ENV="$SANDBOX/hostile.sh" PATH="$SANDBOX/portable/cmd:$PATH" \
        MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/cmd.exe" /c call "$(cygpath -w "$SANDBOX/poison.cmd")" install --system "a b"
    assert_eq "${OUT%$'\r'}" "[/usr/bin/bash][install][--system][a b][unset][][git-secret-guard][$root/]" "--system: no environment, no BASH_ENV, the Git Setup recorded"
    assert_eq "$ERR" "" "no message of reg.exe"
    assert_rc 7 "the exit code comes back"
    # ^ external MSYS hands its flavour to a cmd.exe it starts, MSYSTEM unset or not (measured) => a console without it is a PowerShell start
    wsu_ps 'Remove-Item Env:MSYSTEM -ErrorAction SilentlyContinue; & "$env:SystemRoot\System32\cmd.exe" /c call $args[0] status --system; exit 0' \
        "$(cygpath -w "$d/git-secret-guard.cmd")" >/dev/null || return 1
    assert_contains "$(<"$d/flavour")" "MINGW64_NT-" "--system: bash sees Git for Windows without a Git Bash parent"
    run_cap env GSG_MARK=1 MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/cmd.exe" /c call "$(cygpath -w "$d/git-secret-guard.cmd")" install --systemx
    out="${OUT%$'\r'}"
    assert_contains "$out" "[install][--systemx][1]" "every other command keeps its environment"
}

# ^ invariant every row is refused before the scheduler is opened; the machine folder below the sandbox does not exist => no row can get as far as a task
test_a_task_request_with_an_expandable_character_is_refused_before_any_task() {
    wsu 'ask() { local IFS=$'"'\t'"'; win_helper run-as "run"$'"'\t'"'"$*" && echo ran || echo "$REPLY"; }
        for w in "a%PATH%" "a\"b" "\$(Arg0)" "C:\\x\\" plain; do ask S-1-5-19 service 5 100 "$GSG_SYSTEM_TEST_ROOT/none" 1 C:/none.exe "$w"; done
        ask S-1-5-19 password 5 100 "$GSG_SYSTEM_TEST_ROOT/none" 1 C:/none.exe x
        ask S-1-5-19 service 5 100 "$GSG_SYSTEM_TEST_ROOT/none"'
    assert_eq "${OUT//"$SANDBOX"/S}" "the Windows check helper failed: a word of the task holds a character it cannot carry
the Windows check helper failed: a word of the task holds a character it cannot carry
the Windows check helper failed: a word of the task holds a character it cannot carry
the Windows check helper failed: a word of the task holds a character it cannot carry
the Windows check helper failed: S/m/none does not exist or cannot be read
the Windows check helper failed: the run request is not valid
the Windows check helper failed: the run request is not complete" "each request"
}

# ^ invariant the real Wait-Run with its constants, on an object giving state and result as Task Scheduler does; no task is made
# ^ external state 3 = ready, 4 = running; result 0x41303 = has not run yet, 0x41301 = running; a launch failure is an HRESULT
test_the_wait_for_a_check_task_lasts_until_its_own_result() {
    local out
    out="$(wsu_ps 'param($helper)
$ast = [Management.Automation.Language.Parser]::ParseFile($helper, [ref]$null, [ref]$null)
foreach ($n in $ast.EndBlock.Statements) { if ($n.Extent.Text -cmatch "^(\`$(Run|Active|NoResult)[A-Za-z]* = |function Wait-Run)") { . ([scriptblock]::Create($n.Extent.Text)) } }
$RunPollMs = 10
function Row([string]$Name, [int]$Limit, [scriptblock]$State, [scriptblock]$Result) {
    $script:n = 0
    $script:p = 0
    $t = New-Object psobject
    $t | Add-Member ScriptProperty State $State
    $t | Add-Member ScriptProperty LastTaskResult $Result
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Wait-Run $t $Limit
    # ^ external UtcNow moves in steps of about 15 ms => a wait of the whole limit can read 0.99 of it on the stopwatch
    "$Name $script:n $($clock.Elapsed.TotalSeconds -ge ($Limit - 0.1))"
    }
Row slow 30 { $script:n++; if ($script:n -in 31..33) { 4 } else { 3 } } { if ($script:n -le 30) { 0x41303 } elseif ($script:n -le 33) { 0x41301 } else { 0 } }
Row refused 30 { $script:n++; 3 } { 0x80070569 }
# ^ invariant 1 s holds < 101 polls of >= 10 ms on any machine => past 1000 the wait ignored its limit; a result ends it with a row that fails
Row never 1 { if ($script:p -le 1000) { $script:n = -1 }; 3 } { $script:p++; if ($script:p -gt 1000) { $script:n = "ignored-its-limit"; 0 } else { 0x41303 } }' "$(cygpath -w "$GSG_PROJECT/bin/gsg-system.ps1")")"
    assert_eq "${out//$'\r'/}" "slow 34 False
refused 1 False
never -1 True" "polls until the wait ended, and whether it took its own whole limit"
}

# ^ invariant a check task with no result says why and gets no exec-block hint; the hint is for a check run blocked (#211 F1)
test_an_execution_check_that_did_not_run_names_its_reason_and_no_block() {
    wsu 'GSG_STAGE="$1"; win_run_as() { REPLY="the Windows check helper failed: the task ended with status 126 before it wrote a result"; return "$WIN_RUN_FAILED"; }
        sys_gen_exec_check 1.0.0.1' "$SANDBOX"
    assert_rc 1 "a check task with no result"
    assert_contains "$ERR" "the execution check did not run: the Windows check helper failed: the task ended with status 126"
    assert_not_contains "$ERR" "AppLocker" "a check that did not run gets no exec-block hint"
    assert_not_contains "$ERR" "printed nothing"
}

# ^ invariant the real Get-TaskFault of bin/gsg-system.ps1; no task is made
# ^ external #211 r2 run 8; an S4U task of another account => RegisterTaskDefinition 0x80070005 for an administrator without its password
test_a_check_task_failure_names_its_stage_and_cause() {
    local out
    out="$(wsu_ps 'param($helper)
$ast = [Management.Automation.Language.Parser]::ParseFile($helper, [ref]$null, [ref]$null)
foreach ($n in $ast.EndBlock.Statements) { if ($n.Extent.Text -cmatch "^(\`$(NoBatchRight|S4uRefusedHResult) =|function Get-TaskFault\()") { . ([scriptblock]::Create($n.Extent.Text)) } }
Get-TaskFault register 0x80070005 s4u
Get-TaskFault register 0x80070005 service
Get-TaskFault start 0x80070005 s4u
Get-TaskFault result 0x80070005 s4u
Get-TaskFault result 126 service
Get-TaskFault start 0x80070569 s4u' "$(cygpath -w "$GSG_PROJECT/bin/gsg-system.ps1")")"
    assert_eq "${out//$'\r'/}" "Windows lets an administrator register a task of another account only with that account's password, and none is asked for (0x80070005)
Windows refused the task (0x80070005)
the task could not be started (0x80070005)
the task did not run (0x80070005)
the task ended with status 126 before it wrote a result
the account has no right to log on as a batch job" "each failure names its stage; the S4U refusal names its cause"
}

run_file_tests
