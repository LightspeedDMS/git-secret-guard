#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/scan/catalog_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/catalog_helpers.sh"

begin_identity() {
    need_real_tools || return 1
    enable_message_hook
    new_repo "$1"
}

assert_identity_blocked() {
    no_leak "$1"
    assert_rc 1 "the credential in the identity blocks" || return 1
    assert_contains "$ERR" "commit identity:$2" "the finding names the identity line"
    if gitx rev-parse -q --verify HEAD >/dev/null 2>&1; then fail "a commit was created"; fi
}

test_real_a_token_in_user_name_blocks_an_empty_commit() {
    begin_identity configured || return 1
    local token
    token="$(fake_github_token)" || return 1
    run_cap gitx -c "user.name=github_token $token" commit -q --allow-empty --allow-empty-message -m ''
    assert_identity_blocked "$token" 1
}

test_real_a_key_in_the_author_environment_blocks() {
    begin_identity env-author || return 1
    local key
    key="$(fake_aws_key)" && stage_file notes.txt harmless || return 1
    set_env GIT_AUTHOR_NAME="aws $key"
    commit_cap ident
    assert_identity_blocked "$key" 1
}

test_real_a_key_in_the_author_option_blocks() {
    begin_identity author-option || return 1
    local key
    key="$(fake_aws_key)" && stage_file notes.txt harmless || return 1
    commit_cap ident "--author=aws $key <test@example.invalid>"
    assert_identity_blocked "$key" 1
}

test_real_a_token_in_the_committer_email_blocks_with_only_commit_msg() {
    begin_identity env-committer || return 1
    local token
    token="$(fake_github_token)" || return 1
    set_env GIT_COMMITTER_EMAIL="$token@example.invalid"
    run_cap gitx -c hook.pre-commit.enabled=false commit -q --allow-empty -m ident
    assert_identity_blocked "$token" 2
}

test_real_a_key_in_the_merge_committer_identity_blocks() {
    begin_identity merge || return 1
    stage_file base.txt one && gitx commit -q --no-verify -m base || return 1
    gitx checkout -qb side && stage_file side.txt two && gitx commit -q --no-verify -m side || return 1
    gitx checkout -q main || return 1
    local before key
    before="$(gitx rev-parse HEAD)" && key="$(fake_aws_key)" || return 1
    set_env GIT_COMMITTER_NAME="aws $key"
    run_cap gitx merge -q --no-ff -m merge side
    no_leak "$key"
    assert_rc 1 "the identity blocks an automatic merge at commit-msg" || return 1
    assert_contains "$ERR" "commit identity:2" "the merge committer is line two"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "HEAD is unchanged"
}

test_real_identity_ignores_pii_and_keeps_the_normal_commit_output() {
    begin_identity pii || return 1
    local number='123-45-'"6789"
    stage_file notes.txt harmless || return 1
    run_cap gitx -c "user.name=Example $number" commit -q -m benign
    assert_rc 0 "only credential rules apply to the identities"
    assert_pass_line_only "$ERR" "normal email and a PII-shaped name produce no other output"
    no_leak "$number"
}

test_real_a_separate_identity_scan_ignores_pii() {
    begin_identity separate-pii || return 1
    local number='123-45-'"6789"
    # ^ coupled a staged root file with the identity input name forces separate Betterleaks scans
    stage_file identity harmless || return 1
    run_cap gitx -c "user.name=Example $number" commit -q -m benign
    no_leak "$number"
    assert_rc 0 "a separate Betterleaks identity scan disables the PII rules"
    assert_pass_line_only "$ERR" "the clean staged collision and identity produce one pass line"
}

test_real_identity_policy_preserves_staged_pii_detection() {
    begin_identity staged-pii || return 1
    local path number='123-45-'"6789"
    for path in contact.txt identity; do
        stage_file "$path" "$number" || return 1
        run_cap gitx -c hook.pre-commit.enabled=false commit -q -m benign
        no_leak "$number"
        assert_rc 1 "a staged PII match still blocks for $path" || return 1
        assert_contains "$ERR" "pii-us-ssn (match)  $path:1" "the finding names the staged file"
        assert_not_contains "$ERR" "commit identity:1" "the staged file and commit identity have independent policy"
        gitx rm --cached -- "$path" >/dev/null || return 1
    done
}

test_real_an_unreadable_identity_blocks_without_printing_git_output() {
    begin_identity unreadable || return 1
    local token
    token="$(fake_github_token)" && mkdir -p -- "$SANDBOX/git-ident" || return 1
    # shellcheck disable=SC2016 # The generated Git shim reads its own arguments.
    printf '#!/bin/sh\nif [ "$1" = var ] && [ "$2" = GIT_COMMITTER_IDENT ]; then printf "%%s\\n" %q >&2; exit 1; fi\nexec %q "$@"\n' \
        "$token" "$GIT" >"$SANDBOX/git-ident/git" && chmod 755 "$SANDBOX/git-ident/git" || return 1
    printf 'benign\n' >.git/COMMIT_EDITMSG || return 1
    set_env PATH="$SANDBOX/git-ident:$PATH" GIT_INDEX_FILE=.git/index
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" "$SHARE/hooks/secret-scan" .git/COMMIT_EDITMSG
    no_leak "$token"
    assert_rc 1 "git var failed"
    assert_contains "$ERR" "cannot read the commit identity; nothing was scanned" "only the hook diagnostic is shown"
}

run_file_tests
