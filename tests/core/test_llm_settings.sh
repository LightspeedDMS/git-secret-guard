#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ invariant ls_run CODE = the C6 library loaded as the hook loads it, state dir under the sandbox, CODE run after it; CODE reads $1 = project root
ls_run() {
    # shellcheck disable=SC2016 # the script runs in the child shell, which expands its variables
    local script='set -u
        for lib in core/common core/llm-cli/registry core/llm-cli/claude core/llm-locate core/llm-settings; do source "$1/lib/$lib.sh" || exit 9; done
        '
    script+="$1"
    GSG_LS_STATE="$SANDBOX/state/git-secret-guard"
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" XDG_STATE_HOME="$SANDBOX/state" "${TEST_BASH:-$BASH}" -c "$script" _ "$GSG_PROJECT" </dev/null
}

# ^ invariant ls_put TEXT = the settings file holds exactly TEXT (printf escapes understood)
ls_put() {
    GSG_LS_STATE="$SANDBOX/state/git-secret-guard"
    rm -rf -- "$SANDBOX/state" || return 1
    mkdir -p -- "$GSG_LS_STATE" && printf '%b' "$1" >"$GSG_LS_STATE/llm-scan"
}

# shellcheck disable=SC2016 # code for the child shell, which expands its variables
LS_SHOW='llm_settings_read; rc=$?; printf "rc=%s en=%s to=%s cli=%s rev=%s\n" "$rc" "${LLM_S_ENABLED:-}" "${LLM_S_TIMEOUT:-}" "${LLM_S_CLI:-}" "${LLM_S_NOTICE_REV:-}"'

test_an_absent_settings_file_reads_as_the_defaults() {
    rm -rf -- "$SANDBOX/state"
    ls_run "$LS_SHOW"
    assert_rc 0 "read"
    assert_eq "$OUT" "rc=0 en=1 to=60 cli=claude rev=0" "enabled, 60 s, the first registered adapter, notice never shown"
}

test_valid_settings_are_read_and_a_malformed_file_is_a_distinct_status() {
    local row text want
    mkdir -p -- "$SANDBOX/state/git-secret-guard" || return 1
    GSG_LS_STATE="$SANDBOX/state/git-secret-guard"
    while IFS='|' read -r text want; do
        ls_put "$text"
        ls_run "$LS_SHOW"
        assert_rc 0 "read of [$text]"
        assert_eq "$OUT" "$want" "[$text]"
    done <<'ROWS'
enabled=0\n|rc=0 en=0 to=60 cli=claude rev=0
timeout=10\n|rc=0 en=1 to=10 cli=claude rev=0
timeout=600\ncli=claude\nnotice_rev=1\n|rc=0 en=1 to=600 cli=claude rev=1
mystery=1\nenabled=1\n|rc=0 en=1 to=60 cli=claude rev=0
ROWS
    for row in 'enabled=2' 'enabled=' 'timeout=9' 'timeout=601' 'timeout=abc' 'timeout=010' 'cli=codex' 'cli=' 'notice_rev=x' \
        'no equals sign' 'enabled=1\nenabled=0' 'mystery=1\nmystery=2' '=1' 'timeout=60\n\nenabled=1'; do
        ls_put "$row\n"
        ls_run "$LS_SHOW"
        assert_rc 0 "read of [$row]"
        assert_contains "$OUT" "rc=2 " "[$row] is malformed"
    done
}

test_an_inherited_state_dir_never_replaces_the_canonical_one() {
    ls_put 'enabled=0\n' || return 1
    set_env "GSG_STATE_DIR=$SANDBOX/elsewhere"
    ls_run "$LS_SHOW; echo \$LLM_SETTINGS_FILE"
    assert_rc 0 "read"
    assert_contains "$OUT" "rc=0 en=0 " "the switch of the canonical state dir wins"
    assert_contains "$OUT" "$SANDBOX/state/git-secret-guard/llm-scan" "the path is the canonical one"
    assert_not_contains "$OUT" "elsewhere" "an inherited value is never used"
}

test_a_file_holding_a_nul_byte_is_malformed() {
    local row
    for row in 'enabled=1\0x\n' 'enabled=0\0\n' 'notice_rev=1\0x\n' '\0enabled=0\n' 'enabled=0\n\0' 'timeout=60\ncooldown.claude=5 x\0y\n'; do
        ls_put "$row"
        ls_run "$LS_SHOW"
        assert_rc 0 "read of [$row]"
        assert_contains "$OUT" "rc=2 " "[$row] is malformed, never truncated at the NUL"
    done
    ls_put 'cooldown.claude\ncooldown.=x y z\nenabled=0\n'
    ls_run "$LS_SHOW"
    assert_contains "$OUT" "rc=0 en=0 " "a malformed cooldown line alone is none"
}

test_a_failed_first_write_never_publishes_a_partial_file() {
    ls_put 'timeout=30\ncli=claude\n'
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'n=0; printf() { if [ "$1" = "%s=%s\n" ]; then n=$((n + 1)); if [ "$n" -eq 1 ]; then return 1; fi; fi; builtin printf "$@"; }
        llm_settings_apply disable; rc=$?; unset -f printf; echo "apply=$rc"; cat -- "$LLM_SETTINGS_FILE"'
    assert_rc 0 "run"
    assert_contains "$OUT" "apply=2" "a failed write is not saved"
    assert_contains "$OUT" "timeout=30" "the old file is still there, whole"
    assert_not_contains "$OUT" "enabled=0" "no partial candidate was published"
}

test_a_utf8_file_over_the_byte_cap_is_malformed() {
    local loc="" cand wide="" rows="" i
    for cand in C.UTF-8 C.utf8 en_US.UTF-8; do
        # shellcheck disable=SC2016 # code for the child shell, which expands its variables
        if [ "$(LC_ALL=$cand "${TEST_BASH:-$BASH}" -c 'x=$(printf "\xc3\xa9"); echo "${#x}"' 2>/dev/null)" = 1 ]; then
            loc="$cand"
            break
        fi
    done
    [ -n "$loc" ] || skip_test "no UTF-8 locale on this machine"
    # ^ why the escape text in single quotes, not $'..'; ls_put expands it with printf %b into two bytes per character
    for ((i = 0; i < 190; i++)); do wide+='\xc3\xa9'; done
    for ((i = 0; i < 40; i++)); do rows+="k$i=$wide\n"; done
    ls_put "enabled=1\nnotice_rev=1\n$rows"
    set_env "LC_ALL=$loc"
    ls_run "$LS_SHOW"
    assert_contains "$OUT" "rc=2 " "about 15 KB of two-byte characters is over the byte cap, not under the character count"
}

test_an_unreadable_settings_file_is_not_the_malformed_status() {
    rm -rf -- "$SANDBOX/state" || return 1
    mkdir -p -- "$SANDBOX/state/git-secret-guard/llm-scan" || return 1
    ls_run "$LS_SHOW"
    assert_contains "$OUT" "rc=1 " "a directory where the file belongs cannot be read"
    rm -rf -- "$SANDBOX/state"
}

test_a_settings_file_behind_a_directory_that_cannot_be_searched_is_unreadable() {
    local target got
    [ "$TEST_IS_WINDOWS" -eq 0 ] || skip_test "NTFS ignores chmod, so no directory is unsearchable"
    for target in "$SANDBOX/state/git-secret-guard" "$SANDBOX/state"; do
        ls_put 'enabled=0\n' || return 1
        chmod 000 -- "$target" || return 1
        if [ -x "$target" ]; then
            chmod 755 -- "$target"
            skip_test "chmod does not restrict this user"
        fi
        ls_run "$LS_SHOW"
        got="$OUT"
        chmod 755 -- "$target" || return 1
        assert_contains "$got" "rc=1 " "[${target##*/}] absence cannot be established, so the switch is unreadable"
    done
}

# ^ invariant ls_apply ARGS = llm_settings_apply ARGS with a 2-try lock bound, prints its status; ls_file shows the file
ls_apply() {
    ls_run 'GSG_LLM_LOCK_TRIES=2; llm_settings_apply '"$*"'; printf "rc=%s\n" "$?"'
}

ls_file() { if [ -f "$GSG_LS_STATE/llm-scan" ]; then cat -- "$GSG_LS_STATE/llm-scan"; else printf '(absent)\n'; fi; }

ls_dir_extras() {
    local f
    for f in "$GSG_LS_STATE"/*; do
        [ -e "$f" ] || continue
        case "${f##*/}" in llm-scan) ;; *) printf '%s\n' "${f##*/}" ;; esac
    done
}

test_each_operation_rewrites_the_file_and_keeps_what_it_does_not_own() {
    ls_put 'mystery=7\ntimeout=30\ncooldown.claude=9999999999 quota\ncooldown.other=junk\n' || return 1
    ls_apply disable
    assert_eq "$OUT" "rc=0" "disable"
    assert_eq "$(ls_file)" $'mystery=7\ntimeout=30\ncooldown.claude=9999999999 quota\ncooldown.other=junk\nenabled=0' "appended, the rest kept in order"
    ls_apply timeout 90
    assert_eq "$(ls_file)" $'mystery=7\ntimeout=90\ncooldown.claude=9999999999 quota\ncooldown.other=junk\nenabled=0' "replaced in place"
    ls_apply cli claude
    assert_contains "$(ls_file)" "cli=claude" "cli set"
    ls_apply enable
    assert_eq "$(ls_file)" $'mystery=7\ntimeout=90\nenabled=1\ncli=claude' "enable sets 1 and removes every cooldown.*, valid or not"
    ls_apply notice-claim
    assert_eq "$OUT" "rc=0" "first claim"
    ls_apply notice-claim
    assert_eq "$OUT" "rc=4" "second claim finds the revision recorded"
    assert_contains "$(ls_file)" "notice_rev=$(notice_rev_current)" "revision stored"
    ls_apply cooldown-set claude 9999999999 quota
    assert_contains "$(ls_file)" "cooldown.claude=9999999999 quota" "cooldown stored"
    ls_apply cooldown-set claude 9999999998 timeout
    assert_eq "$(ls_file | grep -c '^cooldown.claude=')" "1" "one cooldown per adapter"
    ls_apply nonsense
    assert_eq "$OUT" "rc=2" "an unknown operation saves nothing"
    assert_eq "$(ls_dir_extras)" "" "no lock and no temp file are left behind"
}

test_a_held_lock_or_an_unwritable_state_dir_saves_nothing() {
    ls_put 'timeout=30\n' || return 1
    mkdir -- "$GSG_LS_STATE/llm-scan.lock" || return 1
    ls_apply disable
    assert_eq "$OUT" "rc=1" "lock held past the bound"
    assert_eq "$(ls_file)" "timeout=30" "file unchanged"
    assert_file "$GSG_LS_STATE/llm-scan.lock" "a lock that is not ours stays"
    rmdir -- "$GSG_LS_STATE/llm-scan.lock" || return 1
    : >"$SANDBOX/plainfile" || return 1
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    run_cap env -i "${GSG_ENV[@]}" XDG_STATE_HOME="$SANDBOX/plainfile/x" "${TEST_BASH:-$BASH}" -c '
        source "$1/lib/core/common.sh"; source "$1/lib/core/llm-cli/registry.sh"; source "$1/lib/core/llm-settings.sh"
        llm_settings_apply disable; echo "rc=$?"' _ "$GSG_PROJECT" </dev/null
    assert_eq "$OUT" "rc=2" "a state dir that cannot be made"
}

test_an_unclear_file_is_repaired_by_enable_and_disable_only() {
    local bad
    for bad in 'timeout=5\n' 'junk\n'; do
        ls_put "$bad" || return 1
        ls_apply timeout 90
        assert_eq "$OUT" "rc=3" "timeout refuses [$bad]"
        ls_apply cli claude
        assert_eq "$OUT" "rc=3" "cli refuses [$bad]"
        ls_apply notice-claim
        assert_eq "$OUT" "rc=3" "notice-claim refuses [$bad]"
        assert_eq "$(ls_file)" "$(printf '%b' "$bad")" "unchanged"
        ls_apply disable
        assert_eq "$OUT" "rc=0" "disable repairs [$bad]"
        assert_eq "$(ls_file)" "enabled=0" "starts from the defaults"
        ls_put "$bad" || return 1
        ls_apply enable
        assert_eq "$OUT" "rc=0" "enable repairs [$bad]"
        assert_eq "$(ls_file)" "enabled=1" "starts from the defaults"
    done
}

test_a_candidate_file_the_reader_would_reject_is_never_published() {
    local text="timeout=30\n" i
    for i in $(seq 1 63); do text+="k$i=1\n"; done
    ls_put "$text" || return 1
    ls_run "$LS_SHOW"
    assert_contains "$OUT" "rc=0 " "64 lines are a valid file"
    cp -- "$GSG_LS_STATE/llm-scan" "$SANDBOX/before" || return 1
    ls_apply disable
    assert_eq "$OUT" "rc=2" "the 65-line candidate fails the reader, so it is not saved"
    cmp -s -- "$SANDBOX/before" "$GSG_LS_STATE/llm-scan" || fail "the old file changed, byte for byte"
    assert_eq "$(ls_dir_extras)" "" "no lock and no temp file are left behind"
    ls_apply timeout 90
    assert_eq "$OUT" "rc=0" "an operation that replaces a line in place still saves"
}

test_a_malformed_cooldown_line_of_any_shape_is_none_and_never_malforms_the_file() {
    local long bad
    long="$(printf '%250s' '' | tr ' ' a)"
    for bad in "cooldown.claude=9999999999 $long" $'cooldown.claude=9999999999 qu\tota' 'cooldown.claude' 'cooldown.a b=1' 'cooldown.a/b=1'; do
        ls_put "timeout=30\n$bad\n" || return 1
        ls_run "$LS_SHOW"
        assert_contains "$OUT" "rc=0 en=1 to=30" "a malformed cooldown line is none, not a malformed file"
        ls_apply disable
        assert_eq "$OUT" "rc=0" "disable saves"
        assert_eq "$(ls_file)" $'timeout=30\nenabled=0' "the malformed cooldown is not carried into the rewrite"
    done
}

test_a_cooldown_runs_only_when_valid_and_never_makes_the_file_malformed() {
    local want
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'now="$(printf "%(%s)T" -1)"; llm_paths_fill && mkdir -p -- "$LLM_DIR" || exit 9
        try() {
            printf "cooldown.claude=%s\n" "$1" >"$LLM_SETTINGS_FILE"
            llm_settings_read; r=$?
            llm_cooldown_get claude; c=$?
            printf "%s read=%s cool=%s cause=%s\n" "$2" "$r" "$c" "${LLM_COOL_CAUSE:-}"
        }
        try "$((now + 600)) quota" running
        try "$((now - 5)) quota" past
        try "$((now + 90000)) quota" far
        try "junk" malformed
        try "$((now + 600)) mystery" unknown-cause
        try "$((now + 600))" no-cause
        printf "cooldown.claude=%s quota\ncooldown.claude=%s quota\n" "$((now + 600))" "$((now + 700))" >"$LLM_SETTINGS_FILE"
        llm_settings_read; r=$?; llm_cooldown_get claude; echo "duplicate read=$r cool=$?"
        printf "cooldown.other=%s quota\n" "$((now + 600))" >"$LLM_SETTINGS_FILE"
        llm_settings_read; llm_cooldown_get other; echo "unregistered cool=$?"'
    assert_rc 0 "run"
    want=$'running read=0 cool=0 cause=quota\npast read=0 cool=1 cause=\nfar read=0 cool=1 cause=\nmalformed read=0 cool=1 cause=\n'
    want+=$'unknown-cause read=0 cool=1 cause=\nno-cause read=0 cool=1 cause=\nduplicate read=0 cool=1\nunregistered cool=1'
    assert_eq "$OUT" "$want" "cooldown verdicts"
}

test_the_outcome_record_keeps_a_fixed_vocabulary_and_never_echoes_what_it_rejects() {
    rm -rf -- "$SANDBOX/state" || return 1
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'llm_record_read; echo "absent rc=$?"
        llm_record_write 1700000000 claude unavailable quota 0 3 1 2 1700001800; echo "write rc=$?"
        llm_record_read; echo "read rc=$? $LLM_R_TIME $LLM_R_ADAPTER $LLM_R_OUTCOME $LLM_R_CAUSE $LLM_R_FINDINGS $LLM_R_CHUNKS $LLM_R_CLEAN $LLM_R_UNAVAILABLE $LLM_R_COOLDOWN_END"
        llm_record_write 1700000000 claude clean none 0 1 1 0 none; echo "clean rc=$?"
        for bad in "x claude clean none 0 1 1 0 none" "1 codex clean none 0 1 1 0 none" "1 claude weird none 0 1 1 0 none" \
            "1 claude clean /etc/passwd 0 1 1 0 none" "1 claude clean none -1 1 1 0 none" "1 claude clean none 0 1 1 0 soon"; do
            llm_record_write $bad; echo "bad rc=$?"
        done
        llm_record_read; echo "still the clean one: rc=$? $LLM_R_OUTCOME"
        printf "time=1\nadapter=claude\noutcome=SECRETVALUE\ncause=none\nfindings=0\nchunks=1\nclean=1\nunavailable=0\ncooldown_end=none\n" >"$LLM_RECORD_FILE"
        llm_record_read; echo "hand-made rc=$?"'
    assert_rc 0 "run"
    assert_not_contains "$OUT" "SECRETVALUE" "a rejected value is never printed"
    assert_eq "$OUT" $'absent rc=1\nwrite rc=0\nread rc=0 1700000000 claude unavailable quota 0 3 1 2 1700001800\nclean rc=0\nbad rc=1\nbad rc=1\nbad rc=1\nbad rc=1\nbad rc=1\nbad rc=1\nstill the clean one: rc=0 clean\nhand-made rc=2' "record"
}

# ^ why 8 rounds, not more; a lost update shows within a few rounds of two processes started together, 8 x 0.2 s stays cheap
LS_RACE_ROUNDS=8

test_a_notice_claim_and_a_disable_racing_keep_both() {
    local i
    for ((i = 1; i <= LS_RACE_ROUNDS; i++)); do
        ls_put 'timeout=30\n' || return 1
        # shellcheck disable=SC2016 # code for the child shell, which expands its variables
        ls_run 'llm_settings_apply disable & p1=$!; llm_settings_apply notice-claim & p2=$!; wait "$p1"; r1=$?; wait "$p2"; echo "r1=$r1 r2=$?"'
        assert_eq "$OUT" "r1=0 r2=0" "round $i: both saved"
        assert_contains "$(ls_file)" "enabled=0" "round $i: the disable survives the claim"
        assert_contains "$(ls_file)" "notice_rev=$(notice_rev_current)" "round $i: the claim survives the disable"
        assert_contains "$(ls_file)" "timeout=30" "round $i: the rest is kept"
        assert_eq "$(ls_dir_extras)" "" "round $i: no lock and no temp file are left"
    done
}

test_cleanup_releases_the_lock_when_the_temp_file_cannot_be_removed() {
    ls_put 'timeout=30\n' || return 1
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'llm_paths_fill; mkdir -p -- "$LLM_DIR/d/sub" || exit 9; llm_lock_take || exit 9
        LLM_TMP="$LLM_DIR/d"; llm_settings_cleanup; echo "rc=$?"
        if [ -d "$LLM_LOCK_DIR" ]; then echo lock-stays; else echo lock-gone; fi'
    assert_eq "$OUT" $'rc=1\nlock-gone' "the failure is reported and the lock is released all the same"
}

test_a_failed_write_leaves_no_lock_or_temp() {
    ls_put 'timeout=30\n' || return 1
    rm -f -- "$GSG_LS_STATE/llm-scan" && mkdir -- "$GSG_LS_STATE/llm-scan" || return 1
    ls_apply disable
    assert_eq "$OUT" "rc=2" "a directory where the file belongs is not saved over"
    assert_eq "$(ls_dir_extras)" "" "no lock and no temp file are left"
}

test_the_record_file_boundaries() {
    rm -rf -- "$SANDBOX/state" || return 1
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'llm_paths_fill && mkdir -p -- "$LLM_RECORD_FILE" || exit 9
        llm_record_write 1700000000 claude clean none 0 1 1 0 none; echo "dir rc=$?"
        for f in "$LLM_RECORD_FILE"/* "$LLM_RECORD_FILE"/.[!.]*; do if [ -e "$f" ]; then echo "inside: $f"; fi; done
        rmdir -- "$LLM_RECORD_FILE" || exit 9
        llm_record_write 1700000000 claude clean none 0 1 1 0 none; echo "write rc=$?"
        printf "\0junk" >>"$LLM_RECORD_FILE" || exit 9
        llm_record_read; echo "nul rc=$?"'
    assert_eq "$OUT" $'dir rc=2\nwrite rc=0\nnul rc=2' "a directory at the path fails the write; a NUL byte makes the record unreadable"
}

test_each_cause_has_one_fixed_text() {
    local row cause detail want
    while IFS='|' read -r cause detail want; do
        ls_run "llm_cause_text $(printf '%q %q' "$cause" "$detail"); printf '%s\\n' \"\$REPLY\""
        assert_eq "$OUT" "$want" "$cause"
    done <<'ROWS'
not-installed||not found
refused|world-writable|refused: world-writable
version|2.1.9|version 2.1.9 not supported
version|1.x;rm|version unknown not supported
login||not logged in
quota||usage limit reached
rate-limit||rate limited
provider-down||service unavailable
network||network unreachable
timeout|60|no answer within 60 s
broken|7|did not run correctly (exit 7)
local|jq|local problem: jq
ROWS
}

test_a_clock_shows_the_date_only_when_it_falls_on_another_local_day() {
    local now t want="" got="" two_days=$((2 * 86400))
    printf -v now '%(%s)T' -1
    set_env TZ=UTC0
    for t in "$now" "$((now + two_days))" "$((now - two_days))"; do
        got+="llm_clock_text $t; printf '%s\\n' \"\$REPLY\"; "
    done
    ls_run "$got"
    assert_rc 0 "clock text"
    TZ=UTC0 printf -v t '%(%H:%M)T' "$now"
    want="$t"$'\n'
    TZ=UTC0 printf -v t '%(%Y-%m-%d %H:%M)T' "$((now + two_days))"
    want+="$t"$'\n'
    TZ=UTC0 printf -v t '%(%Y-%m-%d %H:%M)T' "$((now - two_days))"
    want+="$t"
    assert_eq "$OUT" "$want" "today = HH:MM, another day = its date too"
}

test_the_repository_opt_out_is_read_from_the_local_scope_only() {
    local repo="$SANDBOX/optrepo" value want code
    rm -rf -- "$repo" || return 1
    gitx init -q "$repo" || return 1
    code="cd $(printf '%q' "$repo") && GSG_GIT=$(printf '%q' "$GIT") && llm_optout_read; echo \"\$LLM_OPTOUT\""
    gitx config --global gsg.llmScan false || return 1
    ls_run "$code"
    assert_eq "$OUT" "unset" "the same key in the global scope is ignored"
    for value in "false false" "no false" "true true" "yes true" "perhaps unreadable"; do
        read -r value want <<<"$value"
        gitx -C "$repo" config --local gsg.llmScan "$value" || return 1
        ls_run "$code"
        assert_eq "$OUT" "$want" "gsg.llmScan=$value"
    done
    gitx config --global --unset gsg.llmScan || return 1
}

test_the_notice_names_the_engine_what_is_sent_and_how_to_switch_it_off() {
    ls_run 'llm_notice_text claude'
    assert_rc 0 "notice"
    assert_contains "$OUT" "claude" "the engine's display name"
    assert_contains "$OUT" "git-secret-guard llm-scan disable" "global switch"
    assert_contains "$OUT" "git config --local gsg.llmScan false" "per repository"
    assert_contains "$OUT" "the rows the commit adds" "what is sent"
    assert_not_contains "$OUT" "{adapter}" "the placeholder is filled"
    assert_contains "$OUT" "the names of the files it adds" "new file names"
    assert_contains "$OUT" "up to 3 unchanged context rows on each side of every change" "context rows on both sides"
    assert_contains "$OUT" "repeats up to 3 rows of it" "a continuation part repeats rows"
    assert_contains "$OUT" "[withheld]" "a flagged context row is sent as withheld"
    assert_contains "$OUT" "paths of the changed files that already exist" "existing paths of changed files"
    assert_contains "$OUT" ".sensitive-info-allow" "the allow file"
    assert_contains "$OUT" "descriptions and globs" "its descriptions and globs"
    assert_contains "$OUT" "own allow marker" "a scanner's inline allow marker lets a row through"
    assert_contains "$OUT" ".secret-scan-ignore" "paths HEAD excludes are not sent"
    assert_contains "$OUT" "author or committer metadata" "identity is not sent as metadata"
    assert_contains "$OUT" "inside a row the commit adds" "identity inside a row is sent with the row"
    assert_contains "$OUT" "removed rows" "removed rows are not sent"
    assert_contains "$OUT" "the commit message" "the message is not sent"
}

test_the_adapter_display_name_comes_from_its_descriptor() {
    # shellcheck disable=SC2016 # code for the child shell, which expands its variables
    ls_run 'GSG_UNAME_S=Linux; llm_adapter_display claude; echo "$REPLY"; llm_adapter_display codex; echo "rc=$?"'
    assert_eq "$OUT" $'claude\nrc=1' "registered and unregistered"
}

run_file_tests
