# shellcheck shell=bash
# ^ invariant sourced after tests/support/lib.sh and tests/support/claude_standin.sh by test_llm_hook.sh, test_llm_cooldown.sh and test_llm_block_output.sh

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
