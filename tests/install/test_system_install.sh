#!/usr/bin/env bash
# ^ invariant install --system of #87 under the seam; one install feeds several assertions, fixture scanners, never the network (tests/support/system.sh)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

# ^ invariant prints the hook command install --system writes for generation ID, from the production function and the seam's bash
sys_expected_command() {
    # shellcheck disable=SC2016 # the child shell expands its own arguments
    bash -c 'source "$1/lib/core/common.sh" && hook_command_text "$2" "$3"' _ "$GSG_PROJECT" "$SYS_OPT/releases/$1/share" "$SYS_BIN/bash"
}

# ^ invariant prints names, sizes and hashes of every file below the sandbox HOME; equal output = the account state is untouched
sys_home_manifest() { (cd -- "$SANDBOX/home" && find . -printf '%y %p %s\n' && find . -type f -exec sha256sum -- {} +) | LC_ALL=C sort; }

sys_releases() { (cd -- "$SYS_OPT/releases" 2>/dev/null && printf '%s\n' * | LC_ALL=C sort); }

# ^ invariant sys_modes_exact GEN LABEL asserts the modes install --system sets whatever the caller's umask
sys_modes_exact() {
    assert_empty "$(find "$SYS_OPT/releases" -type d ! -perm 755)" "$2: every generation folder is 755"
    assert_empty "$(find "$1" -type f ! -perm 644 ! -perm 755)" "$2: every generation file is 644 or 755"
    assert_empty "$(find "$SYS_VAR" -type d ! -perm 700)" "$2: every private folder is 700"
    assert_empty "$(find "$SYS_VAR" -type f ! -perm 600)" "$2: every private file is 600"
    assert_eq "$(stat -c %a -- "$SYS_ROOT/opt" "$SYS_ROOT/var" "$SYS_ROOT/var/lib" "$SYS_OPT" "$SYS_TARGET" | tr '\n' ' ')" "755 755 755 755 644 " \
        "$2: the parents, the generation root and the system config readable by every account"
}

test_a_fresh_install_publishes_a_generation_writes_three_keys_and_a_rerun_changes_nothing() {
    local ver id gen sum home id2 claude
    sys_begin || return 1
    ver="$(<"$SYS_SRC/VERSION")"
    claude="$SANDBOX/claude-calls"
    printf '#!/bin/sh\necho called >>%q\n' "$claude" >"$SYS_BIN/claude" && chmod 755 -- "$SYS_BIN/claude" || return 1
    SYS_ENV+=(PATH="$SYS_BIN:$TEST_BASE_PATH")
    home="$(sys_home_manifest)"
    gsgsys_umask 077 install --system
    assert_rc 0 "a fresh install"
    assert_contains "$OUT" "a later install --system checks the release against the recorded key" "M3: the system wording"
    assert_not_contains "$OUT" "auto-update checks every release" "M3: no auto-update claim in system mode"
    id="$(sys_state_value generation)"
    assert_eq "$id" "$ver.1" "the first generation is the version with serial 1"
    gen="$SYS_OPT/releases/$id"
    assert_eq "$(sys_cfg --list)" "hook.git-secret-guard.command=$(sys_expected_command "$id")
hook.git-secret-guard.event=pre-commit
hook.git-secret-guard.event=commit-msg" "the command, then pre-commit, then commit-msg"
    assert_eq "$(sys_state_value command)" "$(sys_expected_command "$id")" "the state records the command"
    assert_eq "$(sys_state_value target_created)" yes "the state records the created target"
    assert_contains "$OUT" "git-secret-guard: CLI: $gen/share/bin/git-secret-guard" "the CLI path is printed"
    assert_contains "$OUT" "git-secret-guard: to audit the accounts: $gen/share/bin/git-secret-guard doctor --system [--with-repos]" "the summary points to the audit"
    assert_contains "$OUT" "git-secret-guard: trufflehog 3.99.2: downloaded" "the tool source is named"
    assert_no_file "$SYS_VAR/pending" "no pending record after a finished install"
    assert_file "$SYS_VAR/generations/$id/release" "the release record of the generation"
    assert_contains "$(<"$SYS_VAR/generations/$id/release")" "verdict=not-verified" "a copy without .git is no verified release"
    assert_file "$SYS_VAR/allowed_signers" "the machine's release key record"
    sys_modes_exact "$gen" "umask 077"
    assert_eq "$(stat -c %a -- "$gen/libexec/trufflehog" "$gen/share/hooks/secret-scan" "$gen/share/settings" | tr '\n' ' ')" "755 755 644 " \
        "binaries and the hook run, the settings do not"
    assert_contains "$(<"$gen/share/settings")" "TRUFFLEHOG_BIN=$gen/libexec/trufflehog" "the settings name the generation's libexec"

    sum="$(sha256sum <"$SYS_TARGET")"
    gsgsys install --system
    assert_rc 0 "a healthy rerun"
    assert_contains "$OUT" "git-secret-guard: already installed: generation $id unchanged" "says nothing changed"
    assert_eq "$(sha256sum <"$SYS_TARGET")" "$sum" "the system config is byte for byte the same"
    assert_eq "$(sys_releases)" "$id" "no new generation"

    printf '\n' >>"$SYS_SRC/lib/install/README.md" || return 1
    gsgsys_umask 000 install --system
    assert_rc 0 "an install from a changed source"
    id2="$(sys_state_value generation)"
    sys_modes_exact "$SYS_OPT/releases/$id2" "umask 000"
    assert_eq "$id2" "$ver.2" "a fresh id with the same version"
    assert_eq "$(sys_state_value previous)" "$id" "the state names the previous generation"
    assert_eq "$(sys_cfg --list)" "hook.git-secret-guard.command=$(sys_expected_command "$id2")
hook.git-secret-guard.event=pre-commit
hook.git-secret-guard.event=commit-msg" "only the command switched, the events kept their place"
    assert_eq "$(sys_releases)" "$id
$id2" "the previous generation is kept"
    assert_contains "$OUT" "git-secret-guard: trufflehog 3.99.2: kept from $id" "an unchanged pinned tool comes from the active generation"
    assert_eq "$(sys_home_manifest)" "$home" "no machine command touched the account's files"
    assert_no_file "$claude" "no machine command started the claude CLI"
}

# ^ invariant sys_record_row OP PHASE KEYS LABEL asserts the pending record names OP and PHASE last; the config holds KEYS
sys_record_row() {
    assert_eq "$(sys_state_value op pending)" "$1" "$4: the pending record names the operation"
    assert_eq "$(sys_state_value phases pending | awk '{print $NF}')" "$2" "$4: the pending record names $2 last"
    assert_eq "$(sys_cfg --name-only --list 2>/dev/null | tr '\n' ' ')" "$3" "$4: the keys at $2"
}

# ^ invariant sys_stop_row OP PHASE KEYS LABEL asserts one injected stop of the CLI plus sys_record_row
sys_stop_row() {
    assert_rc 1 "$4: the injected stop after $2"
    assert_contains "$ERR" "git-secret-guard: TEST OVERRIDE: stopped after phase $2" "$4: stopped at $2"
    sys_record_row "$@"
}

# ^ invariant sys_snap NAME copies the machine root aside; sys_snap_back NAME puts the copy back (new inodes => a rewind records the new identity)
sys_snap() { rm -rf -- "$SANDBOX/snap.$1" && cp -a -- "$SYS_ROOT" "$SANDBOX/snap.$1"; }
sys_snap_back() {
    chmod -R u+rwX -- "$SYS_ROOT" 2>/dev/null
    rm -rf -- "$SYS_ROOT" && cp -a -- "$SANDBOX/snap.$1" "$SYS_ROOT"
}

# ^ invariant sys_rewind_bash PHASE UNDO-STEPS rollback|keep; one shell makes the pending install name PHASE last, undoes UNDO-STEPS, rolls back if asked
# ^ why rewound from the stop at probed, not one CLI stop per phase; sys_rollback_pending reads the live keys and files, one CLI run proves the order
sys_rewind_bash() {
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$1" GSG_STATE_DIR="$SYS_VAR" && sys_record_read "$SYS_PENDING" "$SYS_PENDING_MAGIC" "${SYS_PENDING_KEYS[@]}" &&
        SYS_PEND_OP="${SR[op]}" SYS_PEND_EXISTED="${SR[target_existed]}" SYS_PEND_PREVIOUS="${SR[previous]}" SYS_PEND_PROPOSED="${SR[proposed]}" &&
        SYS_PEND_COMMAND="${SR[command]}" SYS_PEND_PREVIOUS_COMMAND="${SR[previous_command]}" SYS_PEND_PHASES="${SR[phases]%%"$2"*}$2" SYS_PEND_IDENTITY="" &&
        for s in $3; do sys_cfg_step "$SYS_TARGET" "$s" "$SYS_PEND_COMMAND" "" || exit 7; done &&
        if [ -e "$SYS_TARGET" ]; then sys_target_identity "$SYS_TARGET" && SYS_PEND_IDENTITY="$REPLY"; fi && sys_pending_save &&
        if [ "$4" = rollback ]; then sys_rollback_pending; fi' "$SYS_TARGET" "$1" "$2" "$3"
}

# ^ invariant sys_rollback_row VER PHASE|UNDO-STEPS|DROP; the probed copy rewound to PHASE (DROP target, gen; not made yet at PHASE) rolls back in one shell
sys_rollback_row() {
    local phase undo drop
    IFS='|' read -r phase undo drop <<<"$2"
    sys_snap_back probed || return 1
    case "$drop" in *target*) rm -f -- "$SYS_TARGET" || return 1 ;; esac
    case "$drop" in *gen*) rm -rf -- "$SYS_OPT/releases/$1.1" "$SYS_VAR/generations/$1.1" || return 1 ;; esac
    sys_rewind_bash "$phase" "$undo" rollback
    assert_rc 0 "$phase: rolled back"
    assert_contains "$ERR" "rolling back the unfinished install of generation $1.1" "$phase: says so"
    assert_no_file "$SYS_TARGET" "$phase: the system config this install created goes"
    assert_eq "$(sys_releases)" "*" "$phase: the proposed generation goes"
    assert_no_file "$SYS_VAR/pending" "$phase: the pending record goes"
}

# ^ invariant sys_finish_row VER PHASE|KEYS; from the installed copy one shell stops the uninstall after PHASE through the seam, a second one finishes it
# ^ coupled lib/install/install_system_uninstall.sh:system_uninstall_run; its resume branch is the second shell's body
sys_finish_row() {
    local phase keys
    IFS='|' read -r phase keys <<<"$2"
    sys_snap_back installed || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$1" GSG_STATE_DIR="$SYS_VAR" GSG_SYSTEM_TEST_FAIL_AT="$2" && sys_state_load && sys_uninstall_plan && sys_uninstall_keys &&
        sys_uninstall_created' "$SYS_TARGET" "$phase"
    sys_stop_row uninstall "$phase" "$keys" "uninstall"
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$1" GSG_STATE_DIR="$SYS_VAR" && sys_state_load && sys_record_read "$SYS_PENDING" "$SYS_PENDING_MAGIC" "${SYS_PENDING_KEYS[@]}" &&
        sys_uninstall_resume && sys_uninstall_keys && sys_uninstall_created && sys_uninstall_files && rm -f -- "$SYS_PENDING"' "$SYS_TARGET"
    assert_rc 0 "$phase: the stopped uninstall is finished"
    assert_contains "$OUT" "git-secret-guard: removed generation $1.1" "$phase: the generation goes"
    assert_no_file "$SYS_TARGET" "$phase: the system config this install created goes"
    assert_no_file "$SYS_VAR/state" "$phase: the state goes"
    assert_no_file "$SYS_VAR/pending" "$phase: the pending record goes"
}

# ^ invariant sys_drift_refusals VER CMD; a command replaced (CLI) and an extra event (one shell) are each refused by uninstall, value and generation kept (C2)
sys_drift_refusals() {
    local row mode key value how
    for row in "replace-all|hook.git-secret-guard.command|$2 #|cli" "add|hook.git-secret-guard.event|post-commit|shell"; do
        IFS='|' read -r mode key value how <<<"$row"
        cp -p -- "$SYS_TARGET" "$SANDBOX/target.kept" && sys_cfg "--$mode" "$key" "$value" || return 1
        if [ "$how" = cli ]; then
            gsgsys uninstall --system
        else
            # shellcheck disable=SC2016 # expanded by the child bash
            sys_lib_bash 'SYS_TARGET="$1" GSG_STATE_DIR="$SYS_VAR" && sys_state_load && sys_uninstall_plan' "$SYS_TARGET"
        fi
        assert_rc 1 "$mode $key: foreign drift refuses"
        assert_contains "$ERR" "differ from the machine state (a command or an event changed by hand); nothing changed" "$mode $key: says so"
        assert_eq "$(sys_cfg --get-all "$key" | tail -1)" "$value" "$mode $key: the hand-made value stays"
        assert_eq "$(sys_releases)" "$1.1" "$mode $key: the generation stays"
        cp -p -- "$SANDBOX/target.kept" "$SYS_TARGET" || return 1
    done
}

# ^ invariant sys_chain_install VER; one CLI stop at probed proves the order, every phase is rolled back in one shell, one CLI run rolls back and installs
sys_chain_install() {
    local row k='hook.git-secret-guard.command ' e='hook.git-secret-guard.event '
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=probed)
    gsgsys install --system
    sys_stop_row install probed "$k$e$e" "install"
    assert_eq "$(sys_state_value phases pending)" "planned published checked command pre-commit commit-msg probed" "a real install records its phases in order"
    assert_eq "$(sys_releases)" "$1.1" "probed: the proposed generation stays while pending names it"
    assert_no_file "$SYS_VAR/state" "probed: no state before the install finished"
    sys_snap probed || return 1
    for row in "probed||" "commit-msg||" "pre-commit|undo-commit-msg|" "command|undo-commit-msg undo-pre-commit|" "checked||target" \
        "published||target" "planned||target gen"; do
        sys_rollback_row "$1" "$row"
    done
    printf 'git-secret-guard system brew-owner 1\n' >"$SYS_VAR/brew-owner" || return 1
    gsgsys uninstall --system
    assert_rc 0 "#189 D6: an uninstall after a rolled-back first install"
    assert_contains "$OUT" "nothing to do: no system install found" "#189 D6: no install to remove"
    assert_contains "$OUT" "removed the Homebrew owner record $SYS_VAR/brew-owner" "#189 D6: the record of the rolled-back install is named"
    assert_no_file "$SYS_VAR/brew-owner" "#189 D6: and removed"
    sys_snap_back probed || return 1
    sys_rewind_bash command "undo-commit-msg undo-pre-commit" keep
    assert_rc 0 "the probed copy rewound to the phase command"
    EXTRA_ENV=()
    gsgsys install --system
    assert_rc 0 "an install after the phase command rolls it back and installs"
    assert_contains "$ERR" "rolling back the unfinished install of generation $1.1" "command: rolled back by the CLI"
    assert_contains "$OUT" "$SYS_DONE$1.1 " "the install finished"
}

# ^ invariant sys_chain_uninstall VER CMD; every uninstall phase stopped and finished in one shell; next the CLI upgrade stop and one CLI uninstall stop
sys_chain_uninstall() {
    local row k='hook.git-secret-guard.command ' e='hook.git-secret-guard.event '
    sys_snap installed || return 1
    for row in "planned|$k$e$e" "commit-msg-gone|$k$e" "pre-commit-gone|$k" "command-gone|"; do sys_finish_row "$1" "$row"; done
    sys_snap_back installed && printf '\n' >>"$SYS_SRC/lib/core/common.sh" || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=switched)
    gsgsys install --system
    sys_stop_row install switched "$k$e$e" "upgrade"
    assert_contains "$(sys_cfg --get hook.git-secret-guard.command)" "/releases/$1.2/" "switched: the command names the new generation"
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=config-deleted)
    gsgsys uninstall --system
    sys_stop_row uninstall config-deleted "" "uninstall"
    assert_contains "$ERR" "rolling back the unfinished install of generation $1.2" "uninstall rolls back the pending upgrade first"
    assert_contains "$OUT" "/share/bin/git-secret-guard doctor --system lists the accounts it covered" "uninstall points to the account audit"
    assert_eq "$(sys_state_value command pending)" "$2" "the switch is undone before the uninstall starts"
    assert_eq "$(sys_state_value phases pending)" "planned commit-msg-gone pre-commit-gone command-gone config-deleted" "a real uninstall records its phases in order"
    assert_eq "$(sys_releases)" "$1.1" "the generation the pending uninstall names stays until the files go"
    assert_no_file "$SYS_TARGET" "config-deleted: the empty system config this install created is deleted"
}

# ^ invariant one chain on one sandbox; the CLI runs prove the order and the wiring, every phase's recovery runs in one shell
test_every_phase_of_install_and_uninstall_recovers() {
    local ver home cmd1
    sys_begin || return 1
    ver="$(<"$SYS_SRC/VERSION")"
    mkdir -p -- "$SANDBOX/home/.local/share/git-secret-guard" && printf 'per-user\n' >"$SANDBOX/home/.local/share/git-secret-guard/state" || return 1
    home="$(sys_home_manifest)"
    sys_chain_install "$ver" || return 1
    cmd1="$(sys_state_value command)" || return 1
    sys_drift_refusals "$ver" "$cmd1" || return 1
    sys_chain_uninstall "$ver" "$cmd1" || return 1
    EXTRA_ENV=()
    printf 'git-secret-guard system brew-owner 1\n' >"$SYS_VAR/brew-owner" && printf 'run\n' >"$SYS_VAR/update.log" && printf 'old\n' >"$SYS_VAR/update.log.1" || return 1
    gsgsys uninstall --system
    assert_rc 0 "an uninstall after the stop at config-deleted finishes"
    assert_no_file "$SYS_VAR/brew-owner" "#189: the Homebrew owner record goes with the install"
    assert_no_file "$SYS_VAR/update.log" "#189 D8: the LaunchDaemon's log goes with the install"
    assert_no_file "$SYS_VAR/update.log.1" "#189 D8: its rotated log too"
    assert_contains "$OUT" "git-secret-guard: finishing the pending uninstall" "the CLI finishes the stopped uninstall"
    assert_contains "$OUT" "git-secret-guard: removed generation $ver.1" "the generation goes"
    assert_contains "$OUT" "git-secret-guard: removed the system install from $SYS_TARGET" "says so"
    assert_no_file "$SYS_OPT" "the generation root goes"
    assert_no_file "$SYS_VAR" "the private state goes"
    assert_eq "$(sys_home_manifest)" "$home" "C5: system install and uninstall leave the account's state byte for byte"
    gsgsys uninstall --system --remove-tools
    assert_rc 0 "C4: no system install"
    assert_contains "$OUT" "git-secret-guard: --remove-tools is implied with --system" "C4: the implied line"
    assert_contains "$OUT" "git-secret-guard: nothing to do: no system install found" "C4: nothing to do"
}

test_a_pending_record_left_after_a_finished_install_finishes_forward() {
    local id cmd
    sys_begin || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=recorded)
    gsgsys install --system
    assert_rc 1 "the injected stop between the state write and the removal of pending"
    id="$(sys_state_value generation)" && cmd="$(sys_state_value command)" || return 1
    assert_contains "$(<"$SYS_VAR/pending")" "proposed=$id" "the pending record names the generation the state names"
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$1" GSG_STATE_DIR="$SYS_VAR" SYS_ST_GENERATION="" SYS_ST_COMMAND="" && sys_rollback_pending' "$SYS_TARGET"
    assert_rc 0 "a rollback whose caller read no state reads it under the lock (review R2-F9)"
    assert_contains "$ERR" "git-secret-guard: finishing the install of generation $id (its state was written); nothing to roll back" "it finishes forward"
    assert_eq "$(sys_cfg --list)" "hook.git-secret-guard.command=$cmd
hook.git-secret-guard.event=pre-commit
hook.git-secret-guard.event=commit-msg" "R2-F9: the keys stay"
    assert_eq "$(sys_releases)" "$id" "R2-F9: the generation stays"
    assert_no_file "$SYS_VAR/pending" "the pending record is removed"
    EXTRA_ENV=()
    chmod 777 -- "$SYS_OPT" || return 1
    gsgsys install --system
    assert_rc 1 "an unprotected generation root under an existing install is refused"
    assert_contains "$ERR" "$SYS_OPT is writable by group or other" "the folder is named, judged before the live command (manual test M2)"
    assert_not_contains "$ERR" "that no system install wrote" "not the command's reason"
    chmod 755 -- "$SYS_OPT" || return 1
}

# ^ invariant one row = the machine path made before the run, how, the words the refusal names; the link target stays empty
test_a_machine_folder_reached_through_a_link_or_writable_by_others_is_refused() {
    local row path how want
    local -a rows=(
        "var/lib/git-secret-guard|link|the machine folder ROOT/var/lib/git-secret-guard is reached through a link"
        "opt/git-secret-guard|link|the machine folder ROOT/opt/git-secret-guard is reached through a link"
        "var/lib|link|the machine folder ROOT/var/lib is reached through a link"
        "opt/git-secret-guard|777|ROOT/opt/git-secret-guard is writable by group or other"
    )
    sys_begin || return 1
    mkdir -p -- "$SANDBOX/elsewhere" && chmod 755 "$SANDBOX/elsewhere" || return 1
    for row in "${rows[@]}"; do
        path="${row%%|*}" how="${row#*|}" want="${row##*|}"
        how="${how%%|*}" want="${want//ROOT/$SYS_ROOT}"
        sys_reset_machine && mkdir -p -- "$SYS_ROOT/${path%/*}" || return 1
        if [ "$how" = link ]; then
            ln -s -- "$SANDBOX/elsewhere" "$SYS_ROOT/$path" || return 1
        else
            mkdir -- "$SYS_ROOT/$path" && chmod 777 "$SYS_ROOT/$path" || return 1
        fi
        sys_lib_bash sys_machine_dirs_check
        assert_rc 1 "[$path $how] is refused"
        assert_contains "$ERR" "$want" "[$path $how] names the folder"
    done
    path="${rows[0]%%|*}" want="${rows[0]##*|}"
    sys_reset_machine && mkdir -p -- "$SYS_ROOT/${path%/*}" && ln -s -- "$SANDBOX/elsewhere" "$SYS_ROOT/$path" || return 1
    gsgsys install --system
    assert_rc 1 "the install refuses a linked machine folder"
    assert_contains "$ERR" "${want//ROOT/$SYS_ROOT}" "names the folder"
    assert_eq "$(cd -- "$SANDBOX/elsewhere" && printf '%s' *)" "*" "nothing is written to the link target"
    assert_eq "$(stat -c %a "$SANDBOX/elsewhere")" 755 "no chmod through the link"
    assert_no_file "$SYS_TARGET" "the system config is not written"
}

test_tools_from_installs_without_curl_and_a_missing_or_changed_archive_refuses_first() {
    local dir="$SANDBOX/gsg-tools" log="$SANDBOX/curl.log" tf
    sys_begin || return 1
    mkdir -p -- "$dir" && cp -- "$LC_FIX"/*.tar.gz "$dir/" && chmod -R go-w -- "$dir" || return 1
    rm -f -- "$SYS_BIN/curl" && printf '#!/bin/sh\necho "$@" >>%q\nexit 1\n' "$log" >"$SYS_BIN/curl" && chmod 755 -- "$SYS_BIN/curl" || return 1
    gsgsys install --system --tools-from "$dir"
    assert_rc 0 "an install from local archives"
    assert_no_file "$log" "curl was never called"
    assert_contains "$OUT" "git-secret-guard: trufflehog 3.99.2: from --tools-from $dir" "the source is named"
    tf="$(cd -- "$dir" && printf '%s' trufflehog*)"
    sys_reset_machine && mv -- "$dir/$tf" "$SANDBOX/$tf" || return 1
    gsgsys install --system --tools-from "$dir"
    assert_rc 1 "a missing archive"
    assert_contains "$ERR" "git-secret-guard: --tools-from: $dir/$tf is missing" "names the file"
    sys_machine_untouched "a missing archive"
    printf 'x' >>"$SANDBOX/$tf" && mv -- "$SANDBOX/$tf" "$dir/$tf" || return 1
    gsgsys install --system --tools-from "$dir"
    assert_rc 1 "a changed archive"
    assert_contains "$ERR" "git-secret-guard: --tools-from: $dir/$tf does not match the lock (want" "names the file and the pin"
    sys_machine_untouched "a changed archive"
    assert_no_file "$log" "curl was never called on a refusal either"
}

# ^ invariant sys_release_source KEY makes the sandbox source a repository with key KEY in its key file and one commit, no tag
sys_release_source() {
    rk_require
    rk_put "$SYS_SRC" "$1" && gitx init -q "$SYS_SRC" && gitx -C "$SYS_SRC" add -A && gitx -C "$SYS_SRC" commit -q --no-verify -m release || return 1
}

test_a_wrong_pin_or_a_bad_tag_refuses_first_and_a_modified_tree_installs_unverified() {
    local id
    sys_begin && sys_release_source alpha || return 1
    gitx -C "$SYS_SRC" tag -a v1.0.0 -m v1.0.0 && chmod -R go-w -- "$SYS_SRC" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'GSG_ROOT="$1" SIGNING_KEY_PIN="$2" ST_EXISTS=1 ST_AUTO_UPDATE=no AUTO_UPDATE_FLAG=0 AU_LET_IN=0 GSG_STATE_DIR="$SYS_VAR" &&
        sys_install_tools_check >/dev/null && install_release_key_precheck' "$SYS_SRC" "$(rk_fpr beta)"
    assert_rc 1 "a pin naming another key"
    assert_contains "$ERR" "not the $(rk_fpr beta) given with --signing-key-fingerprint" "names the pin"
    sys_machine_untouched "a wrong pin"
    gsgsys install --system
    assert_rc 1 "an unsigned release tag at a clean tree"
    assert_contains "$ERR" "tag v1.0.0 at HEAD of $SYS_SRC is not signed by the release key $(rk_fpr alpha)" "names the tag and the key"
    sys_machine_untouched "an unsigned tag"
    printf '\n' >>"$SYS_SRC/tools.lock" || return 1
    gsgsys install --system
    assert_rc 0 "a modified tree at the tag installs"
    id="$(sys_state_value generation)"
    assert_contains "$(<"$SYS_VAR/generations/$id/release")" "reason=the work tree has changes" "the reason is in the generation's release record"
    assert_eq "$(<"$SYS_VAR/allowed_signers")" "$(rk_signers alpha)" "the tree's key is recorded for the machine"
}

# ^ coupled tests/gitup/test_gitup_messages.sh:undone_record; an RPM machine whose system git takeover is partly undone
sys_takeover_record() {
    local n d="$SYS_ROOT/var/lib/git-secret-guard/system-git"
    mkdir -p -- "$d" "$SYS_ROOT/usr/bin" "$SYS_ROOT/etc/dnf" && printf 'ID=rocky\n' >"$SYS_ROOT/etc/os-release" || return 1
    printf 'git-secret-guard system git takeover 1\npackage git-core-2.52.0\nexcludes git git-core\n' >"$d/record" || return 1
    for n in git git-receive-pack git-shell git-upload-archive git-upload-pack scalar; do
        printf 'file %s %064d\n' "$n" 0 >>"$d/record" && printf 'x\n' >"$SYS_ROOT/usr/bin/$n" || return 1
    done
    printf '[main]\ngpgcheck=1\n' >"$SYS_ROOT/etc/dnf/dnf.conf"
}

# ^ invariant SYS_CFG_OWNER is set only on macOS (#189 design §6); this Linux run sets it by hand => the restore logic runs on every platform's CI
test_the_planned_config_owner_is_given_back_after_each_write_to_the_live_target_only() {
    local owner copy="$SANDBOX/copy.cfg" log="$SANDBOX/chown.log"
    sys_begin || return 1
    owner="$(id -u):$(id -g)"
    rm -f -- "$SYS_BIN/chown" "$log" "$SANDBOX/chown.fail" || return 1
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\n[ ! -e "%s" ]\n' "$log" "$SANDBOX/chown.fail" >"$SYS_BIN/chown" && chmod 755 -- "$SYS_BIN/chown" || return 1
    printf '[core]\n\tautocrlf = false\n' >"$SYS_TARGET" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    local body='SYS_TARGET="$2" SYS_CFG_OWNER="$1"; sys_cfg_step "$2" command /c "" && sys_cfg_step "$2" undo-command /c "" &&
        cp -- "$2" "$3" && sys_cfg_step "$3" command /c ""'
    sys_lib_bash "$body" "$owner" "$SYS_TARGET" "$copy"
    assert_rc 0 "both steps pass"
    assert_eq "$(cat -- "$log")" "$owner $SYS_TARGET"$'\n'"$owner $SYS_TARGET" "one chown after each write to the target, none on a copy"
    : >"$SANDBOX/chown.fail" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$2" SYS_CFG_OWNER="$1"; sys_cfg_step "$2" command /c ""' "$owner" "$SYS_TARGET"
    assert_rc 1 "a failed chown fails the step"
    assert_contains "$ERR" "cannot give $SYS_TARGET back to $owner" "names the file and the owner"
    rm -f -- "$SANDBOX/chown.fail" "$log" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_lib_bash 'SYS_TARGET="$1" SYS_CFG_OWNER=""; sys_cfg_step "$1" undo-command /c ""' "$SYS_TARGET"
    assert_rc 0 "Linux: no owner planned"
    assert_no_file "$log" "Linux: no chown runs"
}

test_uninstall_keeps_every_byte_of_an_existing_config_and_a_takeover_refuses_first() {
    sys_begin || return 1
    sys_takeover_record && chmod g+w -- "$SYS_ROOT/var/lib/git-secret-guard" || return 1
    gsgsys uninstall --system
    assert_rc 1 "an unprotected machine folder refuses"
    assert_contains "$ERR" "a machine folder is not protected" "it is judged before the takeover guard reads below it"
    assert_not_contains "$ERR" "a system git takeover" "the takeover record is not read first"
    chmod g-w -- "$SYS_ROOT/var/lib/git-secret-guard" || return 1
    gsgsys uninstall --system
    assert_rc 1 "C4: a system git takeover refuses"
    assert_contains "$ERR" "a system git takeover is in place or half done" "C4: the existing refusal"
    assert_no_file "$SYS_OPT" "C4: refused before anything"
    rm -rf -- "${SYS_ROOT:?}/var" "${SYS_ROOT:?}/usr" "${SYS_ROOT:?}/etc/dnf" "${SYS_ROOT:?}/etc/os-release" || return 1
    printf '# kept by the admin\n[core]\n\teditor = vi\n; a trailing comment\n' >"$SYS_TARGET" && cp -p -- "$SYS_TARGET" "$SANDBOX/target.orig" || return 1
    gsgsys install --system
    assert_rc 0 "an install into an existing config"
    gsgsys uninstall --system
    assert_rc 0 "C1: its uninstall"
    assert_eq "$(cmp -- "$SYS_TARGET" "$SANDBOX/target.orig" && echo same)" same "C1: every byte of the existing config is back, the file kept"
    printf '[core]\n\teditor = vi\n' >"$SANDBOX/created" && : >"$SANDBOX/existing" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    local body='SYS_TARGET="$1" SYS_PENDING="$2" SYS_PEND_OP=uninstall SYS_PEND_EXISTED="$3" SYS_PEND_PREVIOUS="" SYS_PEND_PROPOSED="" SYS_PEND_COMMAND=x &&
        SYS_PEND_PREVIOUS_COMMAND="" SYS_PEND_PHASES=planned && sys_target_identity "$1" && SYS_PEND_IDENTITY="$REPLY" && sys_uninstall_created'
    sys_lib_bash "$body" "$SANDBOX/created" "$SANDBOX/pending" no
    assert_rc 0 "C1: a created config that gained a key"
    assert_contains "$OUT" "kept $SANDBOX/created: it holds other settings now" "C1: is kept, said"
    assert_file "$SANDBOX/created" "C1: the created config with another key stays"
    sys_lib_bash "$body" "$SANDBOX/existing" "$SANDBOX/pending" yes
    assert_rc 0 "C1: an empty config the install did not create"
    assert_file "$SANDBOX/existing" "C1: an existing config stays even when empty"
}

test_a_failed_execution_check_leaves_no_generation_and_no_config() {
    local plat tar sha
    sys_begin || return 1
    # shellcheck disable=SC2016 # $1 belongs to the fixture script
    printf '#!/bin/sh\nif [ "$1" = --no-update ]; then exit 126; fi\necho "trufflehog 3.99.2"\n' >"$LC_FIX/src/trufflehog/trufflehog" || return 1
    plat="$(lc_platform trufflehog)" && tar="$LC_FIX/$(lc_asset_name trufflehog 3.99.2 "$plat")" || return 1
    tar -czf "$tar" -C "$LC_FIX/src/trufflehog" trufflehog LICENSE README.md && sha="$(sha256sum <"$tar")" || return 1
    sed -i "s/^trufflehog 3.99.2 $plat .*/trufflehog 3.99.2 $plat ${sha%% *}/" "$LC_FIX/fixture.lock" || return 1
    gsgsys install --system
    assert_rc 1 "the generation cannot run as an ordinary account"
    assert_contains "$ERR" "/libexec/trufflehog (status 126)" "names the path and the status"
    assert_contains "$ERR" "blocked: an application allowlist, a missing SELinux label or the binary is not for this machine" "names the cause"
    assert_eq "$(sys_releases)" "*" "no generation is left"
    assert_no_file "$SYS_TARGET" "the system config was never written"
    assert_no_file "$SYS_VAR/pending" "no pending record is left"
    # ^ why a rule on the releases folder, not fapolicyd-cli --file add of the generation; the rollback removed it before the step (native VM F1)
    mkdir -p -- "$SYS_ROOT/run/fapolicyd" && mkfifo -- "$SYS_ROOT/run/fapolicyd/fapolicyd.fifo" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    run_cap env GSG_SYSTEM_TEST_ROOT="$SYS_ROOT" bash -c 'source "$1/lib/core/common.sh" && source "$1/lib/install/install_system_paths.sh" &&
        source "$1/lib/install/install_system_gen.sh" && sys_paths_init 2>/dev/null || exit 9
        sys_exec_cause "$SYS_RELEASES/x.1" 2>&1' _ "$GSG_PROJECT"
    assert_eq "$OUT" "git-secret-guard: fapolicyd is active and denied the generation; allow the releases folder once, then run install --system again:
  echo 'allow perm=any all : dir=$SYS_OPT/releases/' > /etc/fapolicyd/rules.d/35-git-secret-guard.rules
  fagenrules --load" "F1: the fapolicyd step names the releases folder, which outlives every generation"
}

# ^ invariant sys_lock_bash BODY ARGS... runs BODY in a bash with the lock library loaded with SYS_LOCK=$2; $1 = the project
sys_lock_bash() {
    # shellcheck disable=SC2016 # expanded by the child bash
    local prefix='source "$1/lib/core/common.sh" && source "$1/lib/install/install_system_lock.sh" && SYS_LOCK="$2" && SYS_LOCK_READLINK=/usr/bin/readlink && SYS_LOCK_SLEEP=/usr/bin/sleep && '
    run_cap bash -c "$prefix$1" _ "${@:2}"
}

# ^ invariant the lock functions on their own, a wait bound of 1 => no 30 s wait and no seam
# shellcheck disable=SC2016 # each body is expanded by the child shell
test_the_lock_waits_for_a_live_holder_and_takes_a_dead_or_reused_one() {
    local lock="$SANDBOX/lock" sleeper dead
    sys_require_linux
    sleep 30 &
    sleeper=$!
    sys_lock_bash 'sys_proc_identity "$3" && ln -s -- "$REPLY" "$SYS_LOCK" && sys_lock_take 1' "$GSG_PROJECT" "$lock" "$sleeper"
    kill "$sleeper" 2>/dev/null
    assert_rc 1 "a live holder"
    assert_contains "$ERR" "another lifecycle command (pid $sleeper) holds $lock; nothing changed" "names the holder"
    rm -f -- "$lock" || return 1
    (exit 0) &
    dead=$!
    wait "$dead"
    ln -s -- "$dead:1" "$lock" || return 1
    sys_lock_bash 'sys_lock_take 1 && sys_proc_identity "$$" && [ "$(readlink -- "$SYS_LOCK")" = "$REPLY" ]' "$GSG_PROJECT" "$lock"
    assert_rc 0 "a dead holder's lock is taken"
    rm -f -- "$lock" || return 1
    sys_lock_bash 'ln -s -- "$$:1" "$SYS_LOCK" && sys_lock_take 1 && sys_lock_release && [ ! -L "$SYS_LOCK" ]' "$GSG_PROJECT" "$lock"
    assert_rc 0 "a reused pid with another start time is no holder, and the release removes our own link"
    mkdir -- "$lock" || return 1
    sys_lock_bash 'sys_lock_take 1' "$GSG_PROJECT" "$lock"
    assert_rc 1 "a directory at the lock path is no lock taken (review F5)"
    assert_eq "$(cd -- "$lock" && printf '%s' *)" "*" "no link is made inside the directory"
    rmdir -- "$lock" && ln -s -- "1:1" "$lock" || return 1
    printf '#!/bin/sh\nif [ ! -e %q ]; then : >%q; rm -f -- %q; fi\nexec /usr/bin/readlink "$@"\n' \
        "$SANDBOX/vanished" "$SANDBOX/vanished" "$lock" >"$SANDBOX/readlink-vanish" && chmod 755 "$SANDBOX/readlink-vanish" || return 1
    sys_lock_bash 'SYS_LOCK_READLINK="$3" && sys_lock_take 1 && sys_proc_identity "$$" && [ "$(readlink -- "$SYS_LOCK")" = "$REPLY" ]' \
        "$GSG_PROJECT" "$lock" "$SANDBOX/readlink-vanish"
    assert_rc 0 "a lock released between the failed ln and its read is retried within the bound"
    assert_not_contains "$ERR" "names no process" "a vanished lock is no unreadable lock"
    mkdir -p -- "$SANDBOX/var/gsg-stage.0a1b2c3d4e5f/out" "$SANDBOX/var/gsg-stage.00000000000a" "$SANDBOX/outside" && : >"$SANDBOX/outside/keep" &&
        ln -s -- "$SANDBOX/outside" "$SANDBOX/var/gsg-stage.00000000000b" || return 1
    sys_lock_bash 'SYS_VAR="$2" GSG_STAGE="$2/gsg-stage.00000000000a" && sys_stage_prune' "$GSG_PROJECT" "$SANDBOX/var"
    assert_rc 0 "MC1: the leftovers are pruned under the lock"
    assert_no_file "$SANDBOX/var/gsg-stage.0a1b2c3d4e5f" "MC1: a killed run's stage folder goes"
    assert_contains "$OUT" "removed the leftover stage folder $SANDBOX/var/gsg-stage.0a1b2c3d4e5f" "MC1: says so"
    assert_file "$SANDBOX/var/gsg-stage.00000000000a" "MC1: this run's own stage folder stays"
    assert_eq "$(if [ -L "$SANDBOX/var/gsg-stage.00000000000b" ]; then echo link; fi)" link "MC1: a link is left alone"
    assert_file "$SANDBOX/outside/keep" "MC1: a link is never followed"
}

run_file_tests "$@"
