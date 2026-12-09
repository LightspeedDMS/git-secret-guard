#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"

# ^ invariant the T8 stand-in writes <log dir>/<pid>.log at every start, --version too => an empty log dir proves the engine never ran
lt_assert_never_started() {
    assert_eq "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "" "$1: the engine was never started"
}

test_the_real_status_and_doctor_show_the_engine_verdict_and_never_start_it() {
    fresh_install && rm -- "$LC_STATE/llm-scan" || return 1
    claude_standin_install "$SANDBOX/engine" && claude_standin_scenario clean || return 1
    set_env PATH="$SANDBOX/engine:$SANDBOX/pathbin:$TEST_BASE_PATH"
    gsg status
    assert_contains "$OUT" "llm-scan: on, claude" "status finds the engine"
    assert_contains "$OUT" "llm-scan: timeout 60 s" "status shows the default timeout"
    assert_not_contains "$OUT" "claude not found" "status: found, not missing"
    gsg doctor
    assert_contains "$OUT" "llm-scan: on, claude" "doctor finds the engine"
    lt_assert_never_started "status and doctor with the engine on PATH"
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    gsg status
    assert_contains "$OUT" "llm-scan: on, claude not found" "status without the engine"
    gsg doctor
    assert_contains "$OUT" "llm-scan: on, claude not found" "doctor without the engine"
    lt_assert_never_started "status and doctor without the engine"
}

LT_LIBS="core/common core/state core/llm-cli/registry core/llm-cli/claude core/llm-locate core/llm-settings inspect/status inspect/doctor inspect/doctor_repos inspect/llm_status"
LT_SETTINGS=""

# ^ invariant lt_run PATHDIR CODE = the libraries loaded as the CLI does, PATHDIR first on PATH, a scratch HOME and state dir, plain mode, followed by CODE
# ^ invariant LT_SETTINGS, when set, is written to the settings file after the state dir is reset
lt_run() {
    local dir="$1" code="$2"
    rm -rf -- "$SANDBOX/state" || return 1
    mkdir -p -- "$SANDBOX/state/git-secret-guard" "$SANDBOX/home" || return 1
    if [ -n "$LT_SETTINGS" ]; then printf '%s\n' "$LT_SETTINGS" >"$SANDBOX/state/git-secret-guard/llm-scan" || return 1; fi
    # shellcheck disable=SC2016 # $1 and $lib belong to the child shell
    run_cap env -i PATH="$dir:/usr/bin:/bin" HOME="$SANDBOX/home" XDG_STATE_HOME="$SANDBOX/state" TZ=UTC \
        "${TEST_BASH:-$BASH}" -c '
        GSG_ROOT="$1"
        for lib in platform/brew '"$LT_LIBS"'; do source "$GSG_ROOT/lib/$lib.sh" || exit 1; done
        STATUS_PROBLEMS=0 STATUS_WARNINGS=0 STATUS_SECTION="" DR_PROBLEMS=0 DR_WARNINGS=0 DR_RECHECK=0 DR_REC_NEW=()
        LS="$XDG_STATE_HOME/git-secret-guard"
        '"$code"'
        echo "p=$STATUS_PROBLEMS w=$STATUS_WARNINGS dp=$DR_PROBLEMS dw=$DR_WARNINGS"' _ "$GSG_PROJECT" </dev/null
}

test_a_repository_local_engine_is_excluded_when_status_runs_inside_the_repository() {
    local repo="$SANDBOX/rrepo" in
    LT_SETTINGS=""
    rm -rf -- "$repo" && gitx init -q "$repo" || return 1
    claude_standin_install "$repo/bin" && claude_standin_scenario clean || return 1
    printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$repo"
    lt_run "$repo/bin" "cd $SANDBOX && llm_status_lines"
    assert_contains "$OUT" "llm-scan: on, claude" "outside the repository the engine on PATH is found"
    assert_not_contains "$OUT" "not found" "outside the repository"
    lt_run "$repo/bin" "${in}llm_status_lines"
    assert_contains "$OUT" "llm-scan: on, claude not found" "inside, the commit-time lookup excludes the repository folders"
    lt_assert_never_started "status in and out of the repository"
}

test_doctor_keeps_the_machine_verdict_and_adds_a_repository_line_only_when_it_differs() {
    local repo="$SANDBOX/drepo" in setup='declare -A DR_SEEN=(); DR_FIND=() DR_FIND_TREE=() DR_TREE_LABEL="" DR_REPO_BAD=0'
    LT_SETTINGS=""
    rm -rf -- "$repo" && gitx init -q "$repo" || return 1
    claude_standin_install "$repo/bin" && claude_standin_scenario clean || return 1
    printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$repo"
    lt_run "$repo/bin" "${in}llm_doctor_lines"
    assert_contains "$OUT" "llm-scan: on, claude" "the machine verdict finds the engine although doctor runs inside the repository"
    assert_not_contains "$OUT" "not found" "machine verdict"
    lt_run "$repo/bin" "${in}$setup; llm_doctor_repo; printf '%s\n' \"\${DR_FIND[@]}\""
    assert_contains "$OUT" "WARNING"$'\t'"llm-scan: claude is not found when this repository's folders are excluded" "a repository line when the verdicts differ"
    claude_standin_install "$SANDBOX/engine" || return 1
    lt_run "$SANDBOX/engine" "${in}$setup; llm_doctor_repo; printf '%s\n' \"\${DR_FIND[@]}\""
    assert_not_contains "$OUT" "llm-scan" "no repository line when both verdicts agree"
    lt_assert_never_started "doctor's lines"
}

test_a_linked_worktree_excludes_the_common_git_dir() {
    local main="$SANDBOX/lmain" wt="$SANDBOX/lwt" in
    LT_SETTINGS=""
    rm -rf -- "$main" "$wt" || return 1
    gitx init -q "$main" && gitx -C "$main" -c user.name=T -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init || return 1
    gitx -C "$main" worktree add -q "$wt" || return 1
    claude_standin_install "$main/.git/bin" && claude_standin_scenario clean || return 1
    printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$wt"
    lt_run "$main/.git/bin" "${in}llm_status_lines"
    assert_contains "$OUT" "llm-scan: on, claude not found" "in the linked worktree the common git dir is excluded"
    lt_assert_never_started "status in a linked worktree"
}

test_a_switched_off_check_still_shows_the_timeout_and_the_last_outcome() {
    local cmd
    fresh_install
    claude_standin_install "$SANDBOX/engine" && claude_standin_scenario clean || return 1
    printf 'enabled=0\ntimeout=90\n' >"$LC_STATE/llm-scan" || return 1
    printf 'time=1700000000\nadapter=claude\noutcome=unavailable\ncause=quota\nfindings=0\nchunks=1\nclean=0\nunavailable=1\ncooldown_end=none\n' >"$LC_STATE/llm-scan.last" || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    for cmd in status doctor; do
        gsg "$cmd"
        assert_contains "$OUT" "llm-scan: off" "$cmd: switched off"
        assert_contains "$OUT" "llm-scan: timeout 90 s" "$cmd: the saved timeout is shown while off"
        assert_contains "$OUT" "llm-scan: last check" "$cmd: the last outcome is shown while off"
        assert_contains "$OUT" "unavailable (usage limit reached)" "$cmd: with its cause"
        assert_not_contains "$OUT" "claude not found" "$cmd: no engine lookup while off"
    done
    lt_assert_never_started "a switched-off check"
}

test_doctor_draws_the_llm_scan_lines_in_terminal_mode() {
    local line
    fresh_install && rm -- "$LC_STATE/llm-scan" || return 1
    ui_force_terminal
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    gsg doctor
    line="$(printf '%s\n' "$OUT" | grep -a 'llm-scan: on, claude not found')" || fail "doctor printed no llm-scan line"
    assert_contains "$line" "▲" "the WARNING icon"
    assert_not_contains "$line" "WARNING" "no tag word in terminal mode"
}

test_an_unclear_settings_file_is_a_warning_naming_the_fix() {
    local content line
    for content in "timeout=5" "enabled=maybe" "no equals sign here"; do
        LT_SETTINGS="$content"
        lt_run "$SANDBOX/nowhere" 'llm_status_lines'
        assert_rc 0 "[$content]"
        line="$(printf '%s\n' "$OUT" | grep -a 'llm-scan: the settings file')" || fail "[$content] no settings warning line"
        assert_contains "$line" "WARNING  llm-scan: the settings file is not valid (" "[$content] severity and cause on one line"
        assert_contains "$line" "git-secret-guard llm-scan enable or disable" "[$content] the repair on the same line"
        assert_contains "$OUT" "p=0 w=1" "[$content] a WARNING, never a PROBLEM"
        lt_run "$SANDBOX/nowhere" 'llm_doctor_lines'
        assert_contains "$OUT" "dp=0 dw=1" "[$content] doctor: a WARNING"
    done
    LT_SETTINGS=""
    # shellcheck disable=SC2016 # code for the child shell, which expands $LS
    lt_run "$SANDBOX/nowhere" 'mkdir "$LS/llm-scan"; llm_status_lines'
    line="$(printf '%s\n' "$OUT" | grep -a 'llm-scan: the settings file')" || fail "unreadable: no settings warning line"
    assert_contains "$line" "WARNING  llm-scan: the settings file cannot be read" "unreadable: severity and cause on one line"
    assert_contains "$line" "git-secret-guard llm-scan enable or disable" "unreadable: the repair on the same line"
}

test_the_last_outcome_and_a_cooldown_are_shown() {
    local now day today until
    printf -v now '%(%s)T' -1
    LT_SETTINGS=""
    lt_run "$SANDBOX/nowhere" 'llm_record_write 1700000000 claude clean none 0 3 3 0 none; llm_status_lines'
    assert_contains "$OUT" "last check 22:13: clean" "a clean outcome"
    lt_run "$SANDBOX/nowhere" 'llm_record_write 1700000000 claude unavailable quota 0 3 1 2 none; llm_status_lines'
    assert_contains "$OUT" "$(printf '  %-8s llm-scan: last check 22:13: unavailable' WARNING)" "unavailable is a WARNING"
    assert_contains "$OUT" "(usage limit reached)" "its cause text"
    LT_SETTINGS="cooldown.claude=$((now + 3600)) quota"
    lt_run "$SANDBOX/nowhere" 'llm_status_lines'
    assert_contains "$OUT" "WARNING  llm-scan: claude skipped until" "cooldown"
    assert_contains "$OUT" "(usage limit reached)" "cooldown cause"
    LT_SETTINGS="cooldown.claude=$((now - 5)) quota"
    lt_run "$SANDBOX/nowhere" 'llm_status_lines'
    assert_not_contains "$OUT" "skipped until" "a past cooldown counts as none"
    LT_SETTINGS="cooldown.claude=$((now + 86000)) not-installed"
    lt_run "$SANDBOX/nowhere" 'llm_record_write 1700000000 claude unavailable not-installed 0 0 0 0 none; llm_status_lines; llm_doctor_lines'
    assert_eq "$(grep -c 'llm-scan: on, claude not found' <<<"$OUT")" 2 "status and doctor name the missing engine"
    TZ=UTC printf -v day '%(%Y-%m-%d)T' "$((now + 86000))"
    TZ=UTC printf -v today '%(%Y-%m-%d)T' "$now"
    if [ "$day" = "$today" ]; then
        TZ=UTC printf -v until '%(%H:%M)T' "$((now + 86000))"
    else
        TZ=UTC printf -v until '%(%Y-%m-%d %H:%M)T' "$((now + 86000))"
    fi
    assert_eq "$(grep -c -F "llm-scan: claude skipped until $until (not found)" <<<"$OUT")" 2 "status and doctor show the not-installed cooldown, dated on another day"
}

test_the_repository_opt_out_is_shown() {
    local repo="$SANDBOX/orepo" in
    LT_SETTINGS=""
    rm -rf -- "$repo" && gitx init -q "$repo" || return 1
    printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$repo"
    lt_run "$SANDBOX/nowhere" "${in}llm_status_lines"
    assert_not_contains "$OUT" "this repository" "no opt-out, no line"
    gitx -C "$repo" config --local gsg.llmScan false || return 1
    lt_run "$SANDBOX/nowhere" "${in}llm_status_lines"
    assert_contains "$OUT" "off for this repository (gsg.llmScan=false)" "the opt-out"
    gitx -C "$repo" config --local gsg.llmScan maybe || return 1
    lt_run "$SANDBOX/nowhere" "${in}llm_status_lines"
    assert_contains "$OUT" "gsg.llmScan of this repository cannot be read" "an unreadable value"
}

test_the_ok_and_cooldown_lines_print_the_descriptor_display_name() {
    local now wrap
    printf -v now '%(%s)T' -1
    claude_standin_install "$SANDBOX/engine" && claude_standin_scenario clean || return 1
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    wrap='eval "$(declare -f llm_locate_describe | sed "1s/llm_locate_describe/llm_locate_describe_real/")"
        llm_locate_describe() { llm_locate_describe_real "$@" || return; LLM_CLI_DISPLAY="Claude Code"; }'
    LT_SETTINGS="cooldown.claude=$((now + 3600)) quota"
    lt_run "$SANDBOX/engine" "$wrap; llm_status_lines"
    assert_contains "$OUT" "llm-scan: on, Claude Code" "the ok line names the descriptor display"
    assert_contains "$OUT" "llm-scan: Claude Code skipped until" "the cooldown line names it too"
    local repo="$SANDBOX/nrepo" in
    LT_SETTINGS=""
    rm -rf -- "$repo" && gitx init -q "$repo" || return 1
    claude_standin_install "$repo/bin" || return 1
    printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$repo"
    lt_run "$repo/bin" "$wrap; ${in}declare -A DR_SEEN=(); DR_FIND=() DR_FIND_TREE=() DR_TREE_LABEL=\"\" DR_REPO_BAD=0; llm_doctor_repo; printf '%s\n' \"\${DR_FIND[@]}\""
    assert_contains "$OUT" "llm-scan: Claude Code is not found when this repository's folders are excluded" "the doctor repository line names it too"
    lt_assert_never_started "display names"
}

test_a_git_dir_and_a_bare_repository_get_no_locator_warning() {
    local bare="$SANDBOX/bare.git" repo="$SANDBOX/grepo" place in
    LT_SETTINGS=""
    rm -rf -- "$bare" "$repo" || return 1
    gitx init -q --bare "$bare" && gitx init -q "$repo" || return 1
    claude_standin_install "$SANDBOX/engine" && claude_standin_scenario clean || return 1
    for place in "$bare" "$repo/.git"; do
        printf -v in 'GSG_GIT=%q; cd %q && ' "$GIT" "$place"
        lt_run "$SANDBOX/engine" "${in}llm_status_lines"
        assert_contains "$OUT" "llm-scan: on, claude" "[${place##*/}] the engine outside the repository is found"
        assert_not_contains "$OUT" "cannot name" "[${place##*/}] git names these folders, so no locator warning"
        claude_standin_install "$place/bin" || return 1
        lt_run "$place/bin" "${in}llm_status_lines"
        assert_contains "$OUT" "llm-scan: on, claude not found" "[${place##*/}] an engine inside the git dir is excluded"
    done
    lt_assert_never_started "status in a git dir and a bare repository"
}

test_a_refused_engine_is_a_warning_with_its_reason() {
    local cmd
    [ "$TEST_IS_WINDOWS" -eq 0 ] || skip_test "NTFS ignores chmod, so no engine file is world-writable"
    fresh_install && rm -- "$LC_STATE/llm-scan" || return 1
    claude_standin_install "$SANDBOX/engine" && claude_standin_scenario clean || return 1
    chmod o+w -- "$SANDBOX/engine/claude" || return 1
    set_env PATH="$SANDBOX/engine:$SANDBOX/pathbin:$TEST_BASE_PATH"
    for cmd in status doctor; do
        gsg "$cmd"
        assert_contains "$OUT" "llm-scan: on, claude refused: " "$cmd: the engine is refused"
        assert_contains "$OUT" "is world-writable" "$cmd: with the reason"
    done
    lt_assert_never_started "a refused engine"
}

test_a_malformed_or_unreadable_settings_file_is_a_warning_at_the_real_entry_points() {
    local cmd case_name cause line
    fresh_install
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    for case_name in malformed unreadable; do
        rm -rf -- "$LC_STATE/llm-scan"
        if [ "$case_name" = malformed ]; then
            printf 'enabled=1\0x\n' >"$LC_STATE/llm-scan" || return 1
            cause="is not valid ("
        else
            mkdir "$LC_STATE/llm-scan" || return 1
            cause="cannot be read"
        fi
        for cmd in status doctor; do
            gsg "$cmd"
            line="$(printf '%s\n' "$OUT" | grep -a 'llm-scan: the settings file')" || fail "$case_name, $cmd: no settings warning line"
            assert_contains "$line" "WARNING" "$case_name, $cmd: the severity is on the line"
            assert_contains "$line" "$cause" "$case_name, $cmd: the cause is on the line"
            assert_contains "$line" "git-secret-guard llm-scan enable or disable" "$case_name, $cmd: the repair is on the line"
            assert_not_contains "$OUT" "llm-scan: off" "$case_name, $cmd: never reads as switched off"
            assert_not_contains "$OUT" "llm-scan: on" "$case_name, $cmd: never reads as switched on"
        done
    done
    rm -rf -- "$LC_STATE/llm-scan"
}

test_an_unreadable_outcome_record_is_a_warning() {
    local cmd
    fresh_install
    printf 'not a record\n' >"$LC_STATE/llm-scan.last" || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    for cmd in status doctor; do
        gsg "$cmd"
        assert_contains "$OUT" "llm-scan: last check unreadable; the next commit writes a new record" "$cmd: the record is unreadable"
    done
}

run_file_tests
