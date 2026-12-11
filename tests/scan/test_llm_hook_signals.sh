#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_hook_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_hook_helpers.sh"

LLM_HOOK_BASE=""

# ^ invariant llm_hook_own_base NAME sets LLM_HOOK_BASE and the hook's TMPDIR to $SANDBOX/home/.tmp-NAME; no other test's work dir lands there; #160
# ^ coupled hooks/secret-scan uses a TMPDIR under HOME on Windows too => one base form on every platform
# ^ invariant a foreign work dir in the shared base stands for another test's leftover; llm_hook_foreign_kept checks it survives
llm_hook_own_base() {
    LLM_HOOK_BASE="$SANDBOX/home/.tmp-$1"
    mkdir -p -- "$LLM_HOOK_BASE" "$TEST_WORK_BASE/git-secret-guard.foreign" && set_env "TMPDIR=$LLM_HOOK_BASE"
}

llm_hook_foreign_kept() {
    [ -d "$TEST_WORK_BASE/git-secret-guard.foreign" ] || fail "a signal test removed another test's work dir"
}

# ^ invariant llm_hook_give_up ROOT kills ROOT and every descendant, worker included, and removes only LLM_HOOK_BASE's work dirs; the caller fails the test
# ^ why STOP before KILL, not KILL alone; a frozen tree forks no child the walk missed
# ^ external Windows has no process groups and MSYS ps has no -o => the tree comes from lib/core/proc.sh:proc_windows_tree, one taskkill per Windows pid
llm_hook_give_up() {
    local root="$1" pid tries
    local -a tree=()
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        mapfile -t tree < <(source "$GSG_PROJECT/lib/core/common.sh" && source "$GSG_PROJECT/lib/core/proc.sh" && proc_windows_tree "$root")
        for pid in "${tree[@]}"; do
            "$TEST_TASKKILL" //F //PID "$pid" >/dev/null 2>&1 || :
        done
    else
        mapfile -t tree < <(ps -A -o pid= -o ppid= | awk -v root="$root" '
            { kids[$2] = kids[$2] " " $1 }
            END {
                n = 1; queue[1] = root
                for (i = 1; i <= n && i <= 512; i++) {
                    print queue[i]
                    c = split(kids[queue[i]], k, " ")
                    for (j = 1; j <= c; j++) queue[++n] = k[j]
                }
            }')
        for pid in "${tree[@]}"; do kill -STOP "$pid" 2>/dev/null || :; done
        for pid in "${tree[@]}"; do kill -KILL "$pid" 2>/dev/null || :; done
    fi
    for ((tries = 0; tries < 50; tries++)); do
        rm -rf -- "$LLM_HOOK_BASE"/git-secret-guard.* 2>/dev/null
        if ! compgen -G "$LLM_HOOK_BASE/git-secret-guard.*" >/dev/null; then return 0; fi
        sleep 0.1
    done
    fail "the given-up hook's work directory could not be removed"
}

# ^ invariant signal after four stand-ins save stdin; wait checks Git's status off Windows and the hook's status on Windows
llm_hook_signal() {
    local signal="$1" expected="$2" pid target='-' tries rc=0
    local -a launch=() command=()
    llm_hook_begin && llm_hook_own_base "${FUNCNAME[1]}" && claude_standin_scenario clean delay=90 && llm_hook_large 5 || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        command=("$TEST_RECORDED_BASH" "$SHARE/hooks/secret-scan")
        target=''
    else
        launch=("$TEST_SETSID")
        command=("$GIT" commit -qm signal)
    fi
    "${launch[@]}" env --default-signal=INT,HUP,TERM -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}"         "${command[@]}" >"$SANDBOX/.out" 2>"$SANDBOX/.err" &
    # shellcheck disable=SC2031 # pid of the job started in this shell
    pid=$!
    target+="$pid"
    for ((tries = 0; tries < 200; tries++)); do
        if [ "$(llm_hook_starts)" -ge 4 ]; then break; fi
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    assert_eq "$(llm_hook_starts)" 4 "signal was sent during four active jobs"
    if ! kill "-$signal" -- "$target" 2>/dev/null; then
        fail "the test could not signal its process group"
        kill -TERM -- "$pid" 2>/dev/null || return 1
    fi
    for ((tries = 0; tries < 200; tries++)); do
        if ! kill -0 "$pid" 2>/dev/null && ! compgen -G "$LLM_HOOK_BASE/git-secret-guard.*" >/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        fail "the commit did not end within the signal bound"
        llm_hook_give_up "$pid"
    fi
    wait "$pid" 2>/dev/null || rc=$?
    assert_eq "$rc" "$expected" "$signal exit status"
    llm_hook_no_children "$LLM_HOOK_BASE"
    llm_hook_foreign_kept
}

# ^ why TERM alone, not INT and HUP too; the worker only gets TERM from the supervisor, test_hook_signals.sh pins each supervisor trap
test_term_stops_and_reaps_all_four_llm_jobs() { llm_hook_signal TERM 143; }

# ^ invariant marker holds worker or supervisor target and the active job PID; both are observed before TERM
llm_hook_interrupt_at() {
    local mode="$1" supervisor target child='' tries rc=0
    local ready="$SANDBOX/phase-ready-$mode"
    llm_hook_own_base "${FUNCNAME[1]}" || return 1
    env --default-signal=TERM -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" \
        "$TEST_RECORDED_BASH" "$SHARE/hooks/secret-scan" >"$SANDBOX/.out" 2>"$SANDBOX/.err" &
    # shellcheck disable=SC2031 # pid of the job started in this shell
    supervisor=$!
    for ((tries=0; tries<300; tries++)); do
        if [ -s "$ready" ] || ! kill -0 "$supervisor" 2>/dev/null; then break; fi
        sleep 0.1
    done
    target="$supervisor"
    if [ -s "$ready" ]; then
        if [ "$mode" = launch ]; then
            read -r target child <"$ready" || return 1
        else
            read -r child <"$ready" || return 1
        fi
    else
        fail "the hook never reached the $mode fixture"
    fi
    [[ $target =~ ^[1-9][0-9]*$ ]] || return 1
    if [[ $child =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$child" 2>/dev/null; then
        fail "the $mode job exited before the signal"
    fi
    if ! kill -TERM "$target" 2>/dev/null; then
        fail "could not send TERM during $mode"
        kill -TERM "$supervisor" 2>/dev/null || :
    fi
    for ((tries=0; tries<200; tries++)); do
        if ! kill -0 "$supervisor" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$supervisor" 2>/dev/null; then
        fail "the interrupted hook exceeded the cleanup bound"
        llm_hook_give_up "$supervisor"
    fi
    wait "$supervisor" 2>/dev/null || rc=$?
    assert_eq "$rc" 143 "hook exits for TERM"
    if [[ $child =~ ^[1-9][0-9]*$ ]]; then llm_hook_assert_pid_stopped "$child"; fi
    llm_hook_no_children "$LLM_HOOK_BASE"
    llm_hook_foreign_kept
}

test_term_during_the_version_probe_cleans_before_writing_state() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    {
        printf 'ready=%q\n' "$SANDBOX/phase-ready-version"
        cat <<'SH'
if [ "${1:-}" = --version ]; then
    printf '%s\n' "$$" >"$ready" || exit 1
    for ((i=0; i<300; i++)); do sleep 0.1; done
    exit 1
fi
SH
    } | llm_hook_wrap_standin || return 1
    local settings
    settings="$(cat <<'SH'
mv() {
    if [[ ${!#} == */llm-scan.last ]]; then
        if [ -d "$work" ]; then
            builtin printf 'present\n' >"$LLM_TEST_ORDER"
        else
            builtin printf 'removed\n' >"$LLM_TEST_ORDER"
        fi
    fi
    command mv "$@"
}
SH
)" && use_stubs "$settings" || return 1
    set_env "LLM_TEST_ORDER=$SANDBOX/cleanup-order"
    llm_hook_interrupt_at version
    assert_eq "$(llm_hook_starts)" 0 "the version interruption prevents dispatch"
    if [ -f "$SANDBOX/cleanup-order" ]; then
        assert_eq "$(<"$SANDBOX/cleanup-order")" removed "work directory removed before the stopped outcome write"
    else
        fail "the stopped outcome never reached the state writer"
    fi
}

test_term_during_a_slow_launch_reaps_the_job_after_pid_handoff() {
    llm_hook_begin && claude_standin_scenario clean delay=90 && stage_file app.txt hello || return 1
    local settings
    settings="$(cat <<'SH'
printf() {
    if [[ ${1:-} == -v && ${2:-} == LLM_RUN_PID && ${FUNCNAME[2]:-} == llm_run_spawn && ${FUNCNAME[4]:-} == llm_scan_start_chunk ]]; then
        local tick
        builtin printf '%s %s\n' "$BASHPID" "$4" >"$LLM_TEST_READY" || return 1
        for ((tick=0; tick<100; tick++)); do
            if [ "$LLM_SCAN_LAUNCH_SIGNAL" != 0 ]; then break; fi
            command sleep 0.1
        done
    fi
    builtin printf "$@"
}
SH
)" && use_stubs "$settings" || return 1
    set_env "LLM_TEST_READY=$SANDBOX/phase-ready-launch"
    llm_hook_interrupt_at launch
}

# ^ invariant a given-up tree loses every process and only its own work dir; the foreign dir of the shared base stays; #160
test_a_given_up_hook_loses_its_whole_tree_and_only_its_own_work_dir() {
    local ready="$SANDBOX/hung-child" root child='' tries
    llm_hook_own_base "${FUNCNAME[0]}" && mkdir -- "$LLM_HOOK_BASE/git-secret-guard.hung" || return 1
    # shellcheck disable=SC2016 # the child shell expands its own variables
    bash -c 'trap "" TERM; sleep 300 & printf "%s\n" "$!" >"$1"; wait' _ "$ready" &
    root=$!
    for ((tries = 0; tries < 100; tries++)); do
        if [ -s "$ready" ]; then break; fi
        sleep 0.1
    done
    read -r child <"$ready" || { fail "the hung tree never started its child"; return 1; }
    llm_hook_give_up "$root"
    wait "$root" 2>/dev/null
    llm_hook_assert_pid_stopped "$root"
    llm_hook_assert_pid_stopped "$child"
    assert_no_file "$LLM_HOOK_BASE/git-secret-guard.hung" "the given-up tree's own work dir is removed"
    llm_hook_foreign_kept
}

run_file_tests
