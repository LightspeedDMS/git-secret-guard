# shellcheck shell=bash
# ^ invariant sourced after tests/support/{lib,claude_standin}.sh by test_llm_hook.sh, test_llm_hook_signals.sh, test_llm_cooldown.sh, test_llm_block_output.sh

llm_hook_begin() {
    fresh_repo llm-hook && claude_standin_install || return 1
    local state="$SANDBOX/home/.local/state/git-secret-guard"
    mkdir -p -- "$state" || return 1
    printf '%s\n' enabled=1 "notice_rev=$(notice_rev_current)" >"$state/llm-scan" || return 1
    set_env "PATH=$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH"
}

llm_hook_base() {
    stage_file "$@" && gitx commit --no-verify -qm base
}

llm_hook_starts() {
    local -a logs=()
    local file
    for file in "$CLAUDE_STANDIN_LOG"/*.stdin; do
        if [ -f "$file" ]; then logs+=("$file"); fi
    done
    printf '%s' "${#logs[@]}"
}

# ^ invariant llm_hook_first_start prints the earliest mtime of the stand-in's .stdin copies (written once, at a chunk's start); rc 1 without one
llm_hook_first_start() {
    local f t first=""
    for f in "$CLAUDE_STANDIN_LOG"/*.stdin; do
        [ -f "$f" ] || continue
        t="$(stat -c %Y -- "$f")" || return 1
        if [ -z "$first" ] || [ "$t" -lt "$first" ]; then first="$t"; fi
    done
    [ -n "$first" ] && printf '%s\n' "$first"
}

llm_hook_assert_cooldown() {
    local state="$1" cause="$2" seconds="$3" before="$4" after="$5" rows key until why extra
    rows="$(grep '^cooldown\.' "$state/llm-scan")" || { fail "$cause cooldown was not saved"; return 1; }
    if [[ $rows == *$'\n'* ]]; then fail "expected one cooldown entry"; return 1; fi
    IFS='= ' read -r key until why extra <<<"$rows"
    assert_eq "$key $why $extra" "cooldown.claude $cause " "only Claude receives the cooldown"
    if ! [[ $until =~ ^[0-9]+$ ]] || [ "$until" -lt "$((before + seconds))" ] || [ "$until" -gt "$((after + seconds))" ]; then
        fail "$cause cooldown should be $seconds seconds"
    fi
}

# ^ coupled llm_hook_until EPOCH with lib/core/llm-settings.sh:llm_clock_text; HH:MM on today's local date, else YYYY-MM-DD HH:MM
llm_hook_until() {
    local day today
    printf -v day '%(%Y-%m-%d)T' "$1"
    printf -v today '%(%Y-%m-%d)T' -1
    if [ "$day" = "$today" ]; then printf '%(%H:%M)T' "$1"; else printf '%(%Y-%m-%d %H:%M)T' "$1"; fi
}

# ^ invariant more than 100 KiB per file makes each added row close a chunk; names use their own final chunk
llm_hook_large() {
    local count="$1" i
    for ((i = 1; i <= count; i++)); do
        awk 'BEGIN { for (i = 0; i < 11000; i++) printf "0123456789"; print " ordinary" }' >"file-$i.txt" || return 1
    done
    gitx add -- .
}

# ^ invariant insert a fixture before the T8 stand-in parses arguments; keep the normal CLI for all other invocations
llm_hook_wrap_standin() {
    local standin="$CLAUDE_STANDIN_BIN" wrapper="$SANDBOX/standin-wrapper"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then standin="$CLAUDE_STANDIN_DIR/claude-standin.sh"; fi
    {
        head -n 1 "$standin" && cat && tail -n +2 "$standin"
    } >"$wrapper" && chmod 755 "$wrapper" && mv -f -- "$wrapper" "$standin"
}

llm_hook_assert_pid_stopped() {
    local pid="$1" state
    if ! kill -0 "$pid" 2>/dev/null; then return 0; fi
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then
        state="$(ps -o stat= -p "$pid" 2>/dev/null)" || return 0
        if [[ $state == *Z* ]]; then return 0; fi
    fi
    fail "the signaled scan left a process running"
}

# ^ invariant llm_hook_no_children [BASE] looks for work dirs only in BASE (default TEST_WORK_BASE); a signal test passes its own base; #160
llm_hook_no_children() {
    local file pid base="${1:-$TEST_WORK_BASE}"
    for file in "$CLAUDE_STANDIN_LOG"/*.stdin; do
        [ -f "$file" ] || continue
        pid="${file##*/}" pid="${pid%.stdin}"
        llm_hook_assert_pid_stopped "$pid"
    done
    assert_empty "$(find "$base" -maxdepth 1 -name 'git-secret-guard.*' 2>/dev/null)" "the hook work directory is gone"
}
