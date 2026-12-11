#!/usr/bin/env bash
# ^ external the dead proxy is extra isolation only; trufflehog runs --no-verification and a fake credential is a "match" with or without it
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

DEAD_PROXY=(HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9)

# ^ why an oracle, not a fixed answer; Windows seeds copies of the pinned binaries and install adopts those, Linux seeds links, never adopted
# ^ invariant prints the seeded scanners, regular files only, whose SHA-256 is the lock's binary hash, space separated
seeded_pinned_scanners() {
    local scn plat want got seeded=""
    for scn in trufflehog betterleaks; do
        plat="$(lc_platform "$scn")" || return 1
        want="$(lc_lock_binary_sha "$scn" "$plat")" || return 1
        if [ -f "$LC_BIN/$scn$LC_EXE" ] && [ ! -L "$LC_BIN/$scn$LC_EXE" ]; then
            got="$(sha256sum -- "$LC_BIN/$scn$LC_EXE" | cut -d' ' -f1)" || return 1
            if [ -n "$want" ] && [ "$got" = "$want" ]; then seeded+="${seeded:+ }$scn"; fi
        fi
    done
    printf '%s\n' "$seeded"
}

commit_secret() {
    new_repo "$1" || return 1
    stage_file src/leak.txt one "token = \"$(fake_github_token)\"" || return 1
    commit_cap "leak $1"
}

# ^ why two commits, not one; betterleaks blocks src/leak.txt at pre-commit, only commit-msg trufflehog sees the node_modules copy (#161)
assert_blocked_by_both_scanners() {
    local token
    token="$(fake_github_token)"
    assert_rc 1 "$1: the commit is blocked"
    assert_contains "$ERR" "  betterleaks github-pat (match)  src/leak.txt:2" "$1: betterleaks reported the real file and line at pre-commit"
    assert_not_contains "$ERR" "no findings" "$1: pre-commit blocked, no pass line"
    no_leak "$token"
    no_leak "${token:4}"
    gitx rm -q --cached src/leak.txt && stage_file node_modules/x/t.txt "token = \"$token\"" || return 1
    commit_cap "leak $1 in node_modules"
    assert_rc 1 "$1: the commit-msg run blocks"
    assert_contains "$ERR" "(betterleaks 1.9.0; trufflehog 3.99.2 at commit-msg): no findings" "$1: pre-commit left trufflehog to commit-msg"
    assert_contains "$ERR" "  trufflehog  Github (match)  node_modules/x/t.txt:1" "$1: trufflehog reported the real file and line"
    no_leak "$token"
    no_leak "${token:4}"
    assert_eq "$(gitx rev-parse -q --verify HEAD 2>/dev/null | wc -l)" 0 "$1: no commit was created"
}

# ^ invariant prints the directory of a copy of the checkout whose VERSION is the current one with its patch number raised by one
# ^ why a copy of the checkout, not the checkout itself; an upgrade is an install from a tree of another version, the test must not edit the project
newer_checkout() {
    local co="$SANDBOX/newer" item current major minor patch
    current="$(<"$GSG_PROJECT/VERSION")" || return 1
    IFS=. read -r major minor patch <<<"$current"
    if [[ ! $patch =~ ^[0-9]+$ ]]; then
        fail "VERSION [$current] is not x.y.z"
        return 1
    fi
    mkdir -p -- "$co" || return 1
    for item in bin hooks lib tools.lock; do cp -r -- "$GSG_PROJECT/$item" "$co/" || return 1; done
    printf '%s.%s.%s\n' "$major" "$minor" "$((patch + 1))" >"$co/VERSION" || return 1
    printf '%s' "$co"
}

test_install_block_upgrade_uninstall_and_uninstall_again_with_the_real_scanners() {
    [ -x "$REAL_TRUFFLEHOG" ] || skip_test "trufflehog not found at $REAL_TRUFFLEHOG"
    [ -x "$REAL_BETTERLEAKS" ] || skip_test "betterleaks not found at $REAL_BETTERLEAKS"
    lc_begin && lc_seed_real_tools || return 1
    local adopted
    adopted="$(seeded_pinned_scanners)" || return 1
    set_env "${DEAD_PROXY[@]}"

    commit_secret before
    assert_rc 0 "control: before install nothing scans the commit"

    gsg install
    assert_rc 0 "install with the real scanners"
    assert_eq "$(state_value tools_installed_by_us)" "$adopted" "both tools were already at the pin, nothing was downloaded; only a copy of the pinned binary is adopted as ours"
    commit_secret installed
    assert_blocked_by_both_scanners "after install"

    new_repo clean || return 1
    stage_file src/ok.txt "hello" "nothing secret" || return 1
    commit_cap "clean"
    assert_rc 0 "a clean commit passes through the installed hook"
    assert_empty "$OUT" "stdout stays empty"
    assert_pass_line_only "$ERR" "one pass line"
    assert_contains "$ERR" "(betterleaks 1.9.0; trufflehog 3.99.2 at commit-msg): no findings" "the versions install recorded, trufflehog left to commit-msg (#161)"

    assert_eq "$(state_value version)" "$(<"$GSG_PROJECT/VERSION")" "the state records the installed version"
    local co
    co="$(newer_checkout)" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$co/bin/git-secret-guard" install
    assert_rc 0 "upgrade: install from a checkout of a newer version"
    assert_eq "$(<"$LC_DATA/VERSION")" "$(<"$co/VERSION")" "the share holds the newer version"
    assert_eq "$(state_value version)" "$(<"$co/VERSION")" "and the state records it"
    assert_eq "$(find "${LC_DATA%/*}" -maxdepth 1 -name "${LC_DATA##*/}.*" | wc -l | tr -d ' ')" 0 "no new or old tree is left beside the share"
    commit_secret upgraded
    assert_blocked_by_both_scanners "after the upgrade"

    gsg uninstall
    assert_rc 0 "uninstall"
    assert_eq "$(gitx config --global --get-regexp '^hook\.git-secret-guard\.' | wc -l)" 0 "the hook config is gone"
    commit_secret removed
    assert_rc 0 "after uninstall the commit is no longer scanned"

    gsg uninstall
    assert_rc 0 "uninstall again"
    assert_contains "$OUT" "nothing to do" "reports nothing to do"
}

run_file_tests
