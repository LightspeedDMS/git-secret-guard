#!/usr/bin/env bash
# ^ see doc:docs/scan.md#the-commit-message; the real scanners read the message through the commit-msg event, as git runs it
# ^ external the dead proxy is extra isolation only; trufflehog runs --no-verification and a fake credential is a "match" with or without it
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

DEAD_PROXY=(HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9)

begin_real() {
    [ -x "$REAL_TRUFFLEHOG" ] || skip_test "trufflehog not found at $REAL_TRUFFLEHOG"
    [ -x "$REAL_BETTERLEAKS" ] || skip_test "betterleaks not found at $REAL_BETTERLEAKS"
    use_real_tools
    enable_message_hook
    set_env "${DEAD_PROXY[@]}"
    new_repo "$1"
}
has_head() { gitx rev-parse -q --verify HEAD >/dev/null 2>&1; }
token_line() { printf 'token = "%s"' "$(fake_github_token)"; }
assert_message_blocked() {
    assert_rc 1 "$1 blocked"
    assert_contains "$ERR" "potential secret(s) in the commit message" "$1 by a finding in the message"
    assert_contains "$ERR" "commit message:$2" "$1 at its line"
    assert_not_contains "$ERR" "nothing was scanned" "$1 the scan ran"
    no_leak "$(fake_github_token)"
}

test_real_a_token_in_dash_m_blocks_the_commit_and_the_value_is_never_printed() {
    begin_real dashm || return 1
    stage_file src/app.txt "clean content"
    commit_cap "fix: rotate $(fake_github_token)"
    assert_message_blocked "-m" 1
    if has_head; then fail "a commit was created"; fi
}

test_real_the_message_guidance_is_printed_and_both_markers_on_the_token_line_make_the_commit_pass() {
    begin_real guide || return 1
    local marks="trufflehog:ignore betterleaks:allow"
    printf 'fix: rotate\n\nthe old credential was\n%s\n' "$(token_line)" >"$SANDBOX/msg-guide"
    stage_file src/app.txt "clean content" || return 1
    run_cap gitx commit -q -F "$SANDBOX/msg-guide"
    assert_message_blocked "-F" 4
    if has_head; then fail "a commit was created"; fi
    assert_contains "$ERR" "(trufflehog: trufflehog:ignore, betterleaks: betterleaks:allow). The marker stays in the commit message." "the message guidance"
    assert_not_contains "$ERR" ".secret-scan-ignore" "no path exemption for a message"
    assert_not_contains "$ERR" ".gitleaksignore" "no fingerprint file"
    assert_not_contains "$ERR" "COMMIT_EDITMSG" "no internal file name"
    printf 'fix: rotate\n\nthe old credential was\n%s %s\n' "$(token_line)" "$marks" >"$SANDBOX/msg-guide2"
    run_cap gitx commit -q -F "$SANDBOX/msg-guide2"
    assert_rc 0 "both markers on the token line of the message pass"
    no_leak "$(fake_github_token)"
}

# ^ invariant prints the path of a GIT_EDITOR script putting its arguments (one per line) above what git wrote into the message file
editor_that_writes() {
    local file="$SANDBOX/editor-$$.sh"
    # shellcheck disable=SC2016
    { printf '#!/bin/sh\n{\n'; printf 'printf "%%s\\n" %q\n' "$@"; printf 'cat "$1"\n} >"$1.new" && cat "$1.new" >"$1"\n'; } >"$file" || return 1
    chmod 755 -- "$file" || return 1
    printf '%s' "$file"
}

test_real_a_token_typed_in_the_editor_blocks_and_git_own_comment_lines_do_not() {
    begin_real editor || return 1
    stage_file src/app.txt "clean content"
    set_env GIT_EDITOR="$(editor_that_writes "fix: rotate" "" "$(token_line)")"
    run_cap gitx commit -q
    assert_message_blocked "editor" 3
    if has_head; then fail "a commit was created"; fi
    set_env GIT_EDITOR="$(editor_that_writes "fix: nothing to hide")"
    run_cap gitx commit -q
    assert_rc 0 "an editor message that holds only git's own comment lines besides the subject"
    assert_not_contains "$ERR" "potential secret" "git's template comments are no finding"
}

test_real_a_token_in_an_amended_message_blocks_and_the_old_commit_stays() {
    begin_real amend || return 1
    stage_file src/app.txt "clean content"
    gitx commit -q --no-verify -m "base"
    local before
    before="$(gitx rev-parse HEAD)"
    run_cap gitx commit -q --amend -m "fix: rotate $(fake_github_token)"
    assert_message_blocked "amend" 1
    assert_eq "$(gitx rev-parse HEAD)" "$before" "HEAD is the commit it was"
}

test_real_a_token_in_a_merge_message_blocks_the_merge_commit() {
    begin_real merge || return 1
    stage_file base.txt one
    gitx commit -q --no-verify -m "base" || return 1
    gitx checkout -q -b side && stage_file side.txt two && gitx commit -q --no-verify -m "side" || return 1
    gitx checkout -q main && stage_file main.txt three && gitx commit -q --no-verify -m "main" || return 1
    local before
    before="$(gitx rev-parse HEAD)"
    run_cap gitx merge --no-ff -m "merge: $(fake_github_token)" side
    assert_message_blocked "merge" 1
    assert_eq "$(gitx rev-parse HEAD)" "$before" "no merge commit was made"
}

test_real_a_token_only_in_the_removed_lines_of_a_commit_v_diff_does_not_block() {
    begin_real verbose || return 1
    stage_file secret.env "$(token_line)"
    gitx commit -q --no-verify -m "an old leak" || return 1
    stage_file secret.env "token removed"
    set_env GIT_EDITOR="$(editor_that_writes "fix: remove the old token")"
    run_cap gitx commit -q -v
    assert_rc 0 "the removed line sits below the scissors line"
    assert_empty "$OUT" "stdout stays empty"
    assert_not_contains "$ERR" "potential secret" "no finding"
    assert_pass_line_only "$ERR" "only the lines run's pass line"
}

test_real_a_token_in_a_comment_line_above_the_scissors_blocks() {
    begin_real comment || return 1
    stage_file src/app.txt "clean content"
    set_env GIT_EDITOR="$(editor_that_writes "fix: a subject" "# note for me: $(fake_github_token)")"
    run_cap gitx commit -q -v
    assert_message_blocked "comment line" 2
    if has_head; then fail "a commit was created"; fi
}

test_real_a_cut_block_copied_into_a_dash_f_file_hides_nothing() {
    begin_real copied || return 1
    local sc=' ------------------------ >8 ------------------------'
    printf 'subject\n#%s\n# Do not modify or remove the line above.\ndiff --git a/x b/x\n-%s\n' "$sc" "$(token_line)" >"$SANDBOX/msg-copied"
    stage_file src/app.txt "clean content"
    run_cap gitx commit -q -F "$SANDBOX/msg-copied"
    assert_message_blocked "copied cut block" 5
    if has_head; then fail "a commit was created"; fi
}

test_real_commit_v_v_passes_a_token_only_in_the_removed_lines_of_the_staged_diff() {
    begin_real vv || return 1
    stage_file secret.env "$(token_line)" && stage_file other.env "clean"
    gitx commit -q --no-verify -m "old leak" || return 1
    stage_file secret.env "token removed"
    printf 'changed\n' >other.env
    set_env GIT_EDITOR="$(editor_that_writes "fix: remove the old token")"
    run_cap gitx commit -q -v -v
    assert_rc 0 "the removed line sits in the staged diff below the cut, which equals git diff --cached"
    assert_not_contains "$ERR" "potential secret" "no finding"
    assert_pass_line_only "$ERR" "only the lines run's pass line"
}

# ^ invariant the work tree part of -v -v is never hidden (its text is in no tree, git diff would run clean filters); a removed secret there blocks
test_real_commit_v_v_blocks_a_token_in_a_removed_line_of_the_worktree_diff_a_documented_false_block() {
    begin_real vvfalse || return 1
    stage_file other.env "$(token_line)" && stage_file s.txt "clean"
    gitx commit -q --no-verify -m "old leak" || return 1
    printf 'removed from the work tree only\n' >other.env
    stage_file s.txt "clean" "changed"
    set_env GIT_EDITOR="$(editor_that_writes "fix: subject")"
    run_cap gitx commit -q -v -v
    assert_rc 1 "the removed line of the work tree diff is scanned, so the commit is blocked"
    assert_contains "$ERR" "potential secret(s) in the commit message" "found below the cut line"
    no_leak "$(fake_github_token)"
}

test_real_a_vv_file_reused_with_dash_f_blocks_the_unstaged_token() {
    begin_real vvreuse || return 1
    local tok saved="$SANDBOX/vv-saved" ed="$SANDBOX/editor-save.sh"
    tok="$(fake_github_token)"
    stage_file w.txt "clean" && gitx commit -q --no-verify -m base || return 1
    stage_file w.txt "clean" "unstaged token = \"$tok\"" && gitx add w.txt && gitx reset -q w.txt || return 1
    stage_file s.txt "staged and clean" || return 1
    # shellcheck disable=SC2016
    printf '#!/bin/sh\ncp "$1" %q\nprintf "subject %s\\n" >"$1"\n' "$saved" "$tok" >"$ed" && chmod 755 "$ed" || return 1
    set_env GIT_EDITOR="$ed"
    run_cap gitx commit -q -v -v
    assert_rc 1 "the subject token blocks the first attempt"
    assert_eq "$(grep -c -F -- "$tok" "$saved")" 1 "git wrote the unstaged token into the -v -v message file (worktree part)"
    { printf 'fixed subject\n'; cat -- "$saved"; } >"$SANDBOX/msg-reuse"
    run_cap gitx commit -q -F "$SANDBOX/msg-reuse"
    assert_rc 1 "the reused file is scanned, the work tree part is in no tree"
    assert_contains "$ERR" "potential secret(s) in the commit message" "found in the message"
    no_leak "$tok"
    if has_head && [ "$(gitx log -1 --format=%s)" = "fixed subject" ]; then fail "a commit with the unstaged token was made"; fi
}

test_real_a_head_parent_diff_with_an_added_token_not_in_the_staged_tree_blocks() {
    begin_real parentadd || return 1
    local sc=' ------------------------ >8 ------------------------'
    stage_file secret.env "old" && gitx commit -q --no-verify -m leak || return 1
    stage_file secret.env "clean" && gitx commit -q --no-verify -m remove || return 1
    stage_file other.txt "more content"
    { printf 'subject\n#%s\n# Do not modify or remove the line above.\n' "$sc"; gitx diff --cached HEAD^ | sed "s|^+more content|+$(token_line)|"; } >"$SANDBOX/msg-padd"
    run_cap gitx commit -q -F "$SANDBOX/msg-padd"
    assert_rc 1 "an added line the staged tree does not hold makes the text no diff of git"
    assert_contains "$ERR" "potential secret(s) in the commit message" "scanned whole"
    no_leak "$(fake_github_token)"
}

test_real_amend_v_passes_a_token_removed_since_the_parent() {
    begin_real amendv || return 1
    stage_file secret.env "$(token_line)" && gitx commit -q --no-verify -m "leak" || return 1
    stage_file secret.env "token removed" && gitx commit -q --no-verify -m "remove" || return 1
    stage_file other.txt "more content"
    set_env GIT_EDITOR="$(editor_that_writes "fix: amended")"
    run_cap gitx commit -q --amend -v
    assert_rc 0 "an amend -v diff starts at HEAD^, where the token is a removed line"
    assert_not_contains "$ERR" "potential secret" "no finding"
}

test_real_no_verify_skips_the_message_scan_as_it_skips_the_lines_scan() {
    begin_real noverify || return 1
    stage_file src/app.txt "hello world"
    commit_cap "fix: $(fake_github_token)" --no-verify
    assert_rc 0 "--no-verify"
    assert_empty "$ERR" "no hook ran"
}

test_real_a_catch_all_exemption_at_head_does_not_exempt_the_message() {
    begin_real exempt || return 1
    stage_file .secret-scan-ignore "** # test only: every file"
    gitx commit -q --no-verify -m "exempt everything" || return 1
    stage_file src/app.txt "hello world"
    commit_cap "fix: $(fake_github_token)"
    assert_message_blocked "path exemption" 1
}

test_real_a_reword_in_an_interactive_rebase_runs_the_event() {
    begin_real reword || return 1
    local seq="$SANDBOX/seq.sh"
    stage_file a.txt one && gitx commit -q --no-verify -m "one" || return 1
    stage_file b.txt two && gitx commit -q --no-verify -m "two" || return 1
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nsed "1s/^pick/reword/" "$1" >"$1.new" && cat "$1.new" >"$1"\n' >"$seq" && chmod 755 "$seq" || return 1
    set_env GIT_SEQUENCE_EDITOR="$seq" GIT_EDITOR="$(editor_that_writes "reworded $(fake_github_token)")"
    run_cap gitx rebase -i HEAD~1
    assert_rc 1 "the reword stops the rebase"
    assert_contains "$ERR" "potential secret(s) in the commit message" "the rebase reword ran commit-msg"
    no_leak "$(fake_github_token)"
}

# ^ external betterleaks' default allowlist skips node_modules/ => only trufflehog reports this line; see test_real.sh trufflehog-only case
tf_only_line() { stage_file node_modules/x/t.txt "$(token_line)"; }
assert_tf_only_blocked_at_commit_msg() {
    assert_rc 1 "$1 blocked"
    assert_contains "$ERR" "(betterleaks $TEST_GL_VERSION; trufflehog $TEST_TF_VERSION at commit-msg): no findings" "$1: pre-commit left trufflehog to commit-msg"
    assert_contains "$ERR" "  trufflehog  Github (match)  node_modules/x/t.txt:1" "$1: the commit-msg run found the line"
    no_leak "$(fake_github_token)"
}

test_real_a_trufflehog_only_line_blocks_at_commit_msg_in_a_plain_commit_and_an_amend() {
    begin_real tfdefer || return 1
    local before
    tf_only_line || return 1
    commit_cap "plain"
    assert_tf_only_blocked_at_commit_msg "a plain commit"
    if has_head; then fail "a commit was created"; fi
    stage_file a.txt one && gitx rm -rq --cached node_modules && gitx commit -q --no-verify -m base || return 1
    before="$(gitx rev-parse HEAD)" && tf_only_line || return 1
    run_cap gitx commit -q --amend -m "amended"
    assert_tf_only_blocked_at_commit_msg "an amend"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "the amend was not made"
}

test_real_a_trufflehog_only_line_blocks_at_commit_msg_in_a_merge_resolution() {
    begin_real tfdefermerge || return 1
    stage_file node_modules/x/t.txt base && gitx commit -q --no-verify -m base && gitx branch side || return 1
    stage_file node_modules/x/t.txt main && gitx commit -q --no-verify -m main || return 1
    gitx checkout -q side && stage_file node_modules/x/t.txt side && gitx commit -q --no-verify -m side && gitx checkout -q main || return 1
    if gitx merge -q side >/dev/null 2>&1; then fail "the merge did not conflict"; return 1; fi
    tf_only_line || return 1
    run_cap gitx commit -q --no-edit
    assert_tf_only_blocked_at_commit_msg "a conflicted merge's commit"
}

test_real_with_the_commit_msg_event_disabled_pre_commit_keeps_trufflehog_and_blocks() {
    begin_real tfnodefer || return 1
    tf_only_line || return 1
    run_cap gitx -c hook.commit-msg.enabled=false commit -q -m "event off"
    assert_rc 1 "pre-commit blocks"
    assert_contains "$ERR" "  trufflehog  Github (match)  node_modules/x/t.txt:1" "the pre-commit row"
    assert_not_contains "$ERR" "at commit-msg" "nothing was deferred"
    no_leak "$(fake_github_token)"
}

test_real_a_commit_after_a_squash_merge_is_scanned() {
    begin_real squash || return 1
    stage_file a.txt one && gitx commit -q --no-verify -m "one" || return 1
    gitx checkout -q -b side && stage_file s.txt two && gitx commit -q --no-verify -m "two" || return 1
    gitx checkout -q main || return 1
    gitx merge -q --squash side >/dev/null || return 1
    run_cap gitx commit -q -m "squash $(fake_github_token)"
    assert_message_blocked "squash" 1
}

# ^ external measured on git 2.56 (see docs/scan.md#the-commit-message), revert, cherry-pick and am never run commit-msg; am runs applypatch-msg instead
test_real_revert_cherry_pick_and_am_do_not_run_the_event_a_documented_limit() {
    begin_real skipped || return 1
    local tok subj
    tok="$(fake_github_token)"
    stage_file a.txt one && gitx commit -q --no-verify -m "one" || return 1
    gitx checkout -q -b side && stage_file s.txt side && gitx commit -q --no-verify -m "side" || return 1
    gitx format-patch -1 --stdout side >"$SANDBOX/p.patch" || return 1
    subj="Subject: [PATCH] am $tok"
    sed -i "s|^Subject: .*|$subj|" "$SANDBOX/p.patch" || return 1
    gitx checkout -q main && stage_file b.txt two && gitx commit -q --no-verify -m "two" || return 1
    # ^ why --edit, not a bare revert; without a terminal git revert implies --no-edit and the editor never runs
    set_env GIT_EDITOR="$(editor_that_writes "revert $tok")"
    run_cap gitx revert --edit HEAD
    assert_rc 0 "revert commits the edited message unscanned" || return 1
    assert_eq "$(gitx log -1 --format=%B | grep -c -F -- "$tok")" 1 "the token is in the message of the revert" || return 1
    set_env GIT_EDITOR="$(editor_that_writes "pick $tok")"
    run_cap gitx cherry-pick -e side
    assert_rc 0 "cherry-pick -e commits the edited message unscanned" || return 1
    assert_eq "$(gitx log -1 --format=%B | grep -c -F -- "$tok")" 1 "the token is in the message of the pick" || return 1
    gitx checkout -q -b amb HEAD~3 || return 1
    run_cap gitx am "$SANDBOX/p.patch"
    assert_rc 0 "am commits the patch message unscanned"
    assert_eq "$(gitx log -1 --format=%B | grep -c -F -- "$tok")" 1 "the token is in the message from the patch"
    assert_not_contains "$ERR" "commit message" "no message scan ran"
}

test_real_a_fixup_in_an_interactive_rebase_runs_no_event_a_documented_limit() {
    begin_real fixup || return 1
    local seq="$SANDBOX/seq-fixup.sh" tok
    tok="$(fake_github_token)"
    stage_file z.txt zero && gitx commit -q --no-verify -m "zero" || return 1
    stage_file a.txt one && gitx commit -q --no-verify -m "one" || return 1
    stage_file b.txt two && gitx commit -q --no-verify -m "two $tok" || return 1
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nsed "2s/^pick/fixup -C/" "$1" >"$1.new" && cat "$1.new" >"$1"\n' >"$seq" && chmod 755 "$seq" || return 1
    set_env GIT_SEQUENCE_EDITOR="$seq" GIT_EDITOR=true
    run_cap gitx rebase -i HEAD~2
    assert_rc 0 "the fixup keeps the message of the second commit unscanned"
    assert_eq "$(gitx log -1 --format=%B | grep -c -F -- "$tok")" 1 "the token is in the message after the rebase"
    assert_not_contains "$ERR" "potential secret" "no message scan ran"
}

test_real_a_head_gitleaksignore_applied_to_a_merge_message_is_announced() {
    begin_real mergeignore || return 1
    stage_file base.txt one && gitx commit -q --no-verify -m "base" || return 1
    gitx checkout -q -b side && stage_file side.txt two && gitx commit -q --no-verify -m "side" || return 1
    gitx checkout -q main && stage_file .gitleaksignore "COMMIT_EDITMSG:aws-access-key-id:1" && gitx commit -q --no-verify -m "ignore" || return 1
    run_cap gitx merge --no-ff -m "merge: $(fake_aws_key)" side
    assert_contains "$ERR" "using .gitleaksignore from HEAD" "a merge never runs pre-commit, so the message run says what mutes it"
    no_leak "$(fake_aws_key)"
}

stage_from_hookdir() {
    printf '#!/bin/sh\ncp %q generated.txt && git add generated.txt\n' "$SANDBOX/payload" >.git/hooks/pre-commit &&
        chmod 755 .git/hooks/pre-commit
}

test_real_a_file_added_by_the_hookdir_pre_commit_is_scanned_at_its_added_line() {
    begin_real late-stage || return 1
    local key before
    gitx commit -q --no-verify --allow-empty -m base || return 1
    before="$(gitx rev-parse HEAD)" && key="$(fake_aws_key)" || return 1
    printf 'header\naws_access_key_id = %s\n' "$key" >"$SANDBOX/payload" &&
        stage_from_hookdir && stage_file notes.txt harmless || return 1
    commit_cap benign
    no_leak "$key"
    assert_rc 1 "the final staged tree blocks" || return 1
    assert_contains "$ERR" "generated.txt:2" "the added line keeps its file and line number"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "HEAD is unchanged"
}

test_real_a_clean_and_an_exempt_file_staged_by_the_hookdir_pre_commit_pass() {
    begin_real late-clean || return 1
    stage_file base.txt one && gitx commit -q --no-verify -m base || return 1
    printf 'clean content\n' >"$SANDBOX/payload" && stage_from_hookdir && stage_file notes.txt harmless || return 1
    commit_cap benign
    assert_rc 0 "a late clean file passes" || return 1
    assert_pass_line_only "$ERR" "only the first event prints a pass line"
    assert_eq "$(gitx show HEAD:generated.txt)" "clean content" "the clean file was committed"

    local key
    key="$(fake_aws_key)" || return 1
    stage_file .secret-scan-ignore 'generated.txt # fixture' && gitx commit -q --no-verify -m exemptions || return 1
    printf 'aws_access_key_id = %s\n' "$key" >"$SANDBOX/payload" && stage_file notes.txt updated || return 1
    commit_cap benign
    no_leak "$key"
    assert_rc 0 "the final index scan honors the HEAD path exemption" || return 1
    if ! gitx show HEAD:generated.txt | grep -Fq -- "$key"; then fail "the hookdir file did not reach HEAD"; fi
}

test_real_commit_msg_scans_staged_changes_when_pre_commit_is_disabled() {
    begin_real missing-pre-commit || return 1
    local token
    token="$(fake_github_token)" && stage_file secret.txt "github_token = $token" || return 1
    run_cap gitx -c hook.pre-commit.enabled=false commit -q -m benign
    no_leak "$token"
    assert_rc 1 "a final staged finding blocks with only commit-msg enabled" || return 1
    assert_contains "$ERR" "secret.txt:1" "the finding names the staged file"
    assert_contains "$ERR" "Github (match)  secret.txt:1" "trufflehog scanned the second input"
    if has_head; then fail "a commit was created"; fi
}

test_real_a_merge_can_bring_in_a_secret_already_in_a_parent() {
    begin_real merge-inherited || return 1
    local key before
    key="$(fake_aws_key)" && stage_file shared.txt top a b c d e f g bottom && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb upstream && stage_file inherited.txt "aws_access_key_id = $key" &&
        stage_file shared.txt "aws_access_key_id = $key" a b c d e f g bottom &&
        gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file shared.txt top a b c d e f g local && gitx commit -q --no-verify -m local || return 1
    before="$(gitx rev-parse HEAD)" || return 1
    run_cap gitx merge -q --no-ff -m merge upstream
    no_leak "$key"
    assert_rc 0 "an automatic merge permits lines inherited from upstream" || return 1
    if ! gitx show HEAD:inherited.txt | grep -Fq -- "$key"; then fail "the upstream file did not reach HEAD"; fi
    if ! gitx show HEAD:shared.txt | grep -Fq -- "$key"; then fail "the upstream line in the shared file did not reach HEAD"; fi
    gitx checkout -qb pending "$before" && gitx merge -q --no-ff --no-commit upstream >/dev/null 2>&1 || return 1
    commit_cap merge
    no_leak "$key"
    assert_rc 0 "git commit can finish the pending merge with the same inherited lines"
}

test_real_an_octopus_merge_considers_every_parent() {
    begin_real merge-octopus || return 1
    local key
    key="$(fake_aws_key)" && stage_file base.txt base && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb left && stage_file left.txt clean && gitx commit -q --no-verify -m left || return 1
    gitx checkout -q main && gitx checkout -qb right && stage_file right.txt "aws_access_key_id = $key" &&
        gitx commit -q --no-verify -m right || return 1
    gitx checkout -q main && stage_file local.txt clean && gitx commit -q --no-verify -m local || return 1
    run_cap gitx merge -q --no-ff -m octopus left right
    no_leak "$key"
    assert_rc 0 "a line inherited from the third parent passes" || return 1
    if ! gitx show HEAD:right.txt | grep -Fq -- "$key"; then fail "the third parent's file did not reach HEAD"; fi
    gitx rev-parse --verify 'HEAD^3' >/dev/null || return 1
}

test_real_commit_msg_blocks_a_secret_added_in_a_merge_conflict_resolution() {
    begin_real merge-resolution || return 1
    stage_file conflict.txt base && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb upstream && stage_file conflict.txt upstream && gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file conflict.txt local && gitx commit -q --no-verify -m local || return 1
    local before key
    before="$(gitx rev-parse HEAD)" && key="$(fake_aws_key)" || return 1
    run_cap gitx merge -q --no-commit upstream
    assert_rc 1 "fixture has a merge conflict" || return 1
    stage_file conflict.txt resolved "aws_access_key_id = $key" || return 1
    run_cap gitx -c hook.pre-commit.enabled=false commit -q -m resolved
    no_leak "$key"
    assert_rc 1 "commit-msg blocks the new resolution line" || return 1
    assert_contains "$ERR" "conflict.txt:2" "the resolution finding keeps its staged line"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "the merge was not committed"
}

test_real_commit_msg_blocks_a_secret_edited_into_a_pending_clean_merge() {
    begin_real merge-edit || return 1
    stage_file base.txt base && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb upstream && stage_file upstream.txt original && gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file local.txt harmless && gitx commit -q --no-verify -m local || return 1
    gitx merge -q --no-commit upstream >/dev/null 2>&1 || return 1
    local before key
    before="$(gitx rev-parse HEAD)" && key="$(fake_aws_key)" || return 1
    stage_file upstream.txt original "aws_access_key_id = $key" || return 1
    run_cap gitx -c hook.pre-commit.enabled=false commit -q -m merge
    no_leak "$key"
    assert_rc 1 "commit-msg blocks a line added after the clean merge" || return 1
    assert_contains "$ERR" "upstream.txt:2" "the edit finding keeps its staged line"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "the merge was not committed"
}

# ^ invariant args = detector, location, label; a non-digit or the end must follow the location, :1 never matches :10
assert_finding_at() {
    local end='([^0-9]|$)'
    [[ $ERR =~ \ $1\ \(match\)\ +"$2"$end ]] || fail "$3: no $1 finding at $2; output starts [${ERR:0:300}]"
}

test_real_a_merge_that_adds_a_key_body_inside_an_inherited_frame_blocks_but_an_inherited_key_passes() {
    begin_real merge-frame || return 1
    command -v ssh-keygen >/dev/null 2>&1 || skip_test "ssh-keygen not found"
    ssh_key_parts merge-key || return 1
    stage_file id_key preface "$KEY_BEGIN" "$KEY_END" tail && stage_file shared.txt top && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb upstream && stage_file shared.txt top "$KEY_BEGIN" "$KEY_BODY" "$KEY_END" &&
        gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file local.txt harmless && gitx commit -q --no-verify -m local || return 1
    gitx merge -q --no-commit upstream >/dev/null 2>&1 || return 1
    stage_file shared.txt top "$KEY_BEGIN" "$KEY_BODY" "$KEY_END" after || return 1
    commit_cap merge-inherited
    no_leak "${KEY_BODY%%$'\n'*}"
    assert_rc 0 "a key inherited from a parent and an edit outside its frame pass" || return 1
    gitx checkout -qb pending HEAD^1 && gitx merge -q --no-commit upstream >/dev/null 2>&1 || return 1
    stage_file id_key preface "$KEY_BEGIN" "$KEY_BODY" "$KEY_END" tail || return 1
    commit_cap merge-body
    no_leak "${KEY_BODY%%$'\n'*}"
    assert_rc 1 "a body the merge adds inside the parents' frame blocks" || return 1
    assert_finding_at private-key id_key:2 "the frame comes from the staged blob at its own line"
}

test_real_a_merge_scans_only_the_file_names_it_adds() {
    begin_real merge-names || return 1
    local token key
    token="$(fake_github_token)" && key="$(fake_aws_key)" || return 1
    stage_file base.txt base && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb upstream && stage_file "token_$token.txt" harmless && gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file local.txt harmless && gitx commit -q --no-verify -m local || return 1
    run_cap gitx merge -q --no-ff -m merge upstream
    no_leak "$token"
    assert_rc 0 "a name that only comes from a parent passes" || return 1
    gitx checkout -qb pending HEAD^1 && gitx merge -q --no-commit upstream >/dev/null 2>&1 || return 1
    stage_file "keys/aws_access_key_id=$key" harmless || return 1
    commit_cap merge-name
    no_leak "$key"
    no_leak "$token"
    assert_rc 1 "a name the merge adds is scanned" || return 1
    assert_finding_at aws-access-key-id "paths of this commit:1" "only the merge-added name is in the path input"
}

test_real_a_merge_that_changes_a_gitlink_still_scans_its_text() {
    begin_real merge-gitlink || return 1
    local first
    stage_file text.txt one && gitx commit -q --no-verify -m base || return 1
    first="$(gitx rev-parse HEAD)" && gitx update-index --add --cacheinfo "160000,$first,sub" && gitx commit -q --no-verify -m sub || return 1
    gitx checkout -qb upstream && stage_file up.txt clean && gitx commit -q --no-verify -m upstream || return 1
    gitx checkout -q main && stage_file local.txt clean && gitx commit -q --no-verify -m local || return 1
    gitx merge -q --no-commit upstream >/dev/null 2>&1 || return 1
    gitx update-index --cacheinfo "160000,$(printf '%040d' 1),sub" && stage_file text.txt one two || return 1
    commit_cap merge-gitlink
    assert_rc 0 "a merge moving a gitlink to a commit not in this repository passes" || return 1
    assert_pass_line_only "$ERR" "the frame lookup never reads the gitlink's commit"
}

test_real_the_commit_msg_rescan_covers_frames_and_names_staged_by_the_hookdir() {
    begin_real late-frame-name || return 1
    command -v ssh-keygen >/dev/null 2>&1 || skip_test "ssh-keygen not found"
    local key before
    ssh_key_parts late-key && key="$(fake_aws_key)" || return 1
    stage_file id_key preface "$KEY_BEGIN" "$KEY_END" && gitx commit -q --no-verify -m frame || return 1
    before="$(gitx rev-parse HEAD)" || return 1
    printf '%s\n' preface "$KEY_BEGIN" "$KEY_BODY" "$KEY_END" >"$SANDBOX/payload" || return 1
    printf '#!/bin/sh\ncp %q id_key && git add id_key\n' "$SANDBOX/payload" >.git/hooks/pre-commit && chmod 755 .git/hooks/pre-commit || return 1
    stage_file notes.txt harmless || return 1
    commit_cap late-body
    no_leak "${KEY_BODY%%$'\n'*}"
    assert_rc 1 "a body the hookdir stages inside the frame blocks at commit-msg" || return 1
    assert_finding_at private-key id_key:2 "the commit-msg rescan restores the frame" || return 1
    printf '#!/bin/sh\nmkdir -p keys && : >%q && git add keys\n' "keys/aws_access_key_id=$key" >.git/hooks/pre-commit || return 1
    gitx reset -q && stage_file notes.txt harmless || return 1
    commit_cap late-name
    no_leak "$key"
    assert_rc 1 "a credential-shaped name the hookdir stages blocks at commit-msg" || return 1
    assert_finding_at aws-access-key-id "paths of this commit:1" "the commit-msg rescan scans the late name" || return 1
    assert_eq "$(gitx rev-parse HEAD)" "$before" "HEAD is unchanged"
}

test_real_identity_and_added_names_are_distinct_inputs() {
    begin_real identity-names || return 1
    local token key
    token="$(fake_github_token)" && key="$(fake_aws_key)" || return 1
    stage_file identity harmless && stage_file "keys/aws_access_key_id=$key" harmless || return 1
    run_cap gitx -c hook.pre-commit.enabled=false -c "user.name=github_token $token" commit -q -m ident
    no_leak "$token"
    no_leak "$key"
    assert_rc 1 "the identity and the name both block" || return 1
    assert_contains "$ERR" "potential secret(s) in the commit identity" "the identity has its own report" || return 1
    assert_finding_at github-pat "commit identity:1" "the author line is labelled as the identity" || return 1
    assert_finding_at aws-access-key-id "paths of this commit:2" "the name after the path identity is labelled as a path" || return 1
    if [[ $ERR =~ \(match\)\ +identity:1 ]]; then fail "the staged file named identity was reported"; return 1; fi
    assert_not_contains "$ERR" "gsg-commit-paths" "the path input keeps its public label" || return 1
    if has_head; then fail "a commit was created"; fi
}

run_file_tests
