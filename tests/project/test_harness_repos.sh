#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

test_fresh_repo_makes_a_new_empty_repository_on_every_call() {
    local first left
    fresh_repo same || return 1
    first="$REPO"
    stage_file seed.txt one && gitx commit --no-verify -qm seed || return 1
    fresh_repo same || return 1
    [ "$REPO" != "$first" ] || fail "the second call reused [$first]"
    [ "$(pwd -P)" = "$(cd -- "$REPO" && pwd -P)" ] || fail "the shell is not inside the new repository"
    if gitx rev-parse -q --verify HEAD >/dev/null; then fail "the new repository inherited a commit"; fi
    left="$(ls -A -- "$REPO")" || return 1
    assert_eq "$left" ".git" "the new repository holds only .git"
}

# ^ hazard new_repo reuses an existing directory; two tests drawing one $RANDOM share a repo and its HEAD (#143 CI)
test_no_test_names_a_new_repo_with_random() {
    local found
    found="$(grep -rnE --include='*.sh' 'new_repo [^;&|]*[$]RANDOM' -- "$GSG_PROJECT/tests" | grep -v '/test_harness_repos\.sh:')"
    assert_empty "$found" "a repository named with \$RANDOM goes through fresh_repo, not new_repo"
}

run_file_tests
