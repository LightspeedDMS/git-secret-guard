#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

# ^ coupled lib/install/install_reenable.sh:GSG_REEN_KEYS_RE; git prints each key in this canonical form
REEN_KEYS=(hook.git-secret-guard.enabled hook.pre-commit.enabled hook.commit-msg.enabled gsg.llmscan)
REEN_FALSE=(false no off 0)

reen_version() { cat -- "$GSG_PROJECT/VERSION"; }

# ^ invariant makes repository $1 with one commit made without the hook; below the sandbox HOME discovery finds it
reen_repo() {
    local dir="$1"
    mkdir -p -- "$dir" && gitx init -q "$dir" && gitx -C "$dir" commit -q --allow-empty --no-verify -m init
}

reen_count() { printf '%s\n' "$1" | grep -cF -- "$2"; }

# ^ invariant writes every key of REEN_KEYS as false, a different false spelling each, into config file $1
reen_disable_all() {
    local i
    for i in "${!REEN_KEYS[@]}"; do
        gitx config --file "$1" --add "${REEN_KEYS[i]}" "${REEN_FALSE[i]}" || return 1
    done
}

test_every_disabling_key_in_every_writable_scope_is_removed_listed_and_the_hook_is_effective() {
    local repo tree f key want v
    local -a files=()
    fresh_install || return 1
    v="$(reen_version)"
    repo="$LC_HOME/work/main" tree="$LC_HOME/work/linked"
    reen_repo "$repo" || return 1
    gitx -C "$repo" worktree add -q "$tree" || return 1
    gitx -C "$repo" config extensions.worktreeConfig true || return 1
    mkdir -p -- "$LC_HOME/inc" || return 1
    gitx config --global "includeIf.gitdir:$(git_path "$repo")/.path" "$(git_path "$LC_HOME/inc/global-dir.cfg")" || return 1
    # ^ external a relative include.path is relative to the file holding it => .git/config includes .git/inc-local.cfg
    gitx -C "$repo" config include.path inc-local.cfg || return 1
    files=("$SANDBOX/gitconfig" "$LC_HOME/inc/global-dir.cfg" "$repo/.git/config" "$repo/.git/worktrees/linked/config.worktree" "$repo/.git/inc-local.cfg")
    for f in "${files[@]}"; do reen_disable_all "$f" || return 1; done
    gitx config --global --add hook.git-secret-guard.enabled true || return 1
    gitx config --file "$LC_HOME/inc/global-dir.cfg" gsg.unrelated false || return 1
    gsg install
    assert_rc 0 "install"
    for f in "${files[@]}"; do
        for key in "${REEN_KEYS[@]}"; do
            want=""
            if [ "$f" = "$SANDBOX/gitconfig" ] && [ "$key" = hook.git-secret-guard.enabled ]; then want=true; fi
            assert_eq "$(gitx config --file "$f" --get-all "$key")" "$want" "$key in ${f#"$SANDBOX"/}: only the false values are gone"
        done
    done
    assert_eq "$(gitx config --file "$LC_HOME/inc/global-dir.cfg" gsg.unrelated)" false "an unrelated key is left alone"
    assert_eq "$(reen_count "$OUT" "re-enabled by the $v install: ")" 20 "one install line per removed value (4 keys x 5 scopes)"
    assert_contains "$OUT" "re-enabled by the $v install: hook.commit-msg.enabled=off removed from the worktree config (" "names key, value and scope"
    assert_contains "$OUT" "linked/config.worktree)" "and the file"
    assert_contains "$OUT" "gsg.llmscan=0 removed from the local config (" "the per-repository LLM opt-out is found too"
    assert_contains "$OUT" "inc-local.cfg) for " "an included file names the repository"
    for f in "$repo" "$tree"; do
        for key in pre-commit commit-msg; do
            assert_eq "$(gitreal -C "$f" hook list "$key")" git-secret-guard "git hook list $key in ${f##*/} shows the hook effective"
        done
    done
    gsg status
    assert_eq "$(reen_count "$OUT" "last install: re-enabled by the $v install: ")" 20 "status lists each change once"
    gsg doctor --roots "$LC_HOME/inc"
    assert_eq "$(reen_count "$OUT" "last install: re-enabled by the $v install: ")" 20 "doctor lists each change once"
    gsg install
    assert_rc 0 "a second install"
    assert_not_contains "$OUT" "re-enabled by" "nothing was disabled: the install output has no re-enable line"
    assert_no_file "$LC_STATE/reenabled" "the next install that changed nothing removes the record"
    gsg status
    assert_eq "$(reen_count "$OUT" "last install:")" 0 "status lists nothing after the record was replaced"
}

# ^ hazard git prints a repository's own files relative (file:.git/config) => the same text in two repositories read as one file
test_the_same_switch_in_two_repositories_is_removed_from_both_and_a_shared_include_once() {
    local repo name f v shared
    fresh_install || return 1
    v="$(reen_version)"
    shared="$LC_HOME/inc/shared.cfg"
    mkdir -p -- "$LC_HOME/inc" || return 1
    gitx config --file "$shared" gsg.llmScan false || return 1
    for name in alpha beta; do
        repo="$LC_HOME/work/$name"
        reen_repo "$repo" || return 1
        gitx -C "$repo" config extensions.worktreeConfig true || return 1
        gitx -C "$repo" config hook.git-secret-guard.enabled false || return 1
        gitx -C "$repo" config --worktree hook.commit-msg.enabled false || return 1
        gitx -C "$repo" config include.path "$(git_path "$shared")" || return 1
    done
    gsg install
    assert_rc 0 "install"
    for name in alpha beta; do
        repo="$LC_HOME/work/$name"
        for f in config config.worktree; do
            assert_eq "$(gitx config --file "$repo/.git/$f" --get-regexp 'enabled$')" "" "$name/.git/$f: the switch is gone"
        done
        assert_contains "$OUT" "hook.git-secret-guard.enabled=false removed from the local config (" "the local switch is logged"
        assert_eq "$(reen_count "$OUT" "/$name/.git/config) for ")" 1 "$name: its local switch is listed"
        assert_eq "$(reen_count "$OUT" "/$name/.git/config.worktree) for ")" 1 "$name: its worktree switch is listed"
    done
    assert_eq "$(gitx config --file "$shared" --get-all gsg.llmscan)" "" "the shared include is cleared"
    assert_eq "$(reen_count "$OUT" "shared.cfg)")" 1 "a file several repositories include is listed once"
    assert_eq "$(reen_count "$OUT" "re-enabled by the $v install: ")" 5 "2 local + 2 worktree + 1 shared"
}

test_the_machine_wide_llm_switch_is_turned_back_on_and_cooldowns_stay_byte_for_byte() {
    local until before after
    local LC_KEEP_LLM_DEFAULT=1
    fresh_install || return 1
    until=$(($(date +%s) + 3600))
    printf 'notice_rev=%s\ncooldown.claude=%s network\nenabled=0\ntimeout=90\ncli=claude\n' "$(notice_rev_current)" "$until" >"$LC_STATE/llm-scan" || return 1
    before="$(cat -- "$LC_STATE/llm-scan")"
    gsg install
    assert_rc 0 "install"
    after="$(cat -- "$LC_STATE/llm-scan")"
    assert_eq "$after" "${before/enabled=0/enabled=1}" "only enabled changes; the cooldown, notice_rev, timeout and cli lines stay in place"
    assert_contains "$OUT" "re-enabled by the $(reen_version) install: llm-scan (was disabled machine-wide)" "the change is in the install output"
    gsg status
    assert_contains "$OUT" "last install: re-enabled by the $(reen_version) install: llm-scan (was disabled machine-wide)" "and in status"
}

test_switches_install_cannot_change_are_warnings_and_install_still_succeeds() {
    local repo v
    fresh_install || return 1
    v="$(reen_version)"
    repo="$LC_HOME/work/kept"
    reen_repo "$repo" || return 1
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >"$SANDBOX/sysconfig" || return 1
    printf '[hook "pre-commit"]\n\tenabled = false\n' >"$LC_HOME/readonly.cfg" || return 1
    chmod 444 "$LC_HOME/readonly.cfg" || return 1
    printf '[gsg]\n\tllmScan = false\n' >"$SANDBOX/outside.cfg" || return 1
    gitx config --global --add include.path "$(git_path "$LC_HOME/readonly.cfg")" || return 1
    gitx -C "$repo" config include.path "$(git_path "$SANDBOX/outside.cfg")" || return 1
    set_env GIT_CONFIG_NOSYSTEM=0 GIT_CONFIG_SYSTEM="$(git_path "$SANDBOX/sysconfig")"
    gsg install
    assert_rc 0 "install succeeds whatever it could not change"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: hook.git-secret-guard.enabled=false in the system config (" "system scope"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: hook.pre-commit.enabled=false in the global config (" "a read-only file"
    assert_contains "$OUT" "readonly.cfg) stays: the file is not writable" "says why"
    assert_contains "$OUT" "outside.cfg) for " "a file outside HOME and the repository"
    assert_contains "$OUT" "stays: the file is outside your home and the repository" "says why"
    assert_eq "$(gitx config --file "$SANDBOX/sysconfig" hook.git-secret-guard.enabled)" false "system file untouched"
    assert_eq "$(gitx config --file "$LC_HOME/readonly.cfg" hook.pre-commit.enabled)" false "read-only file untouched"
    assert_eq "$(gitx config --file "$SANDBOX/outside.cfg" gsg.llmScan)" false "outside file untouched"
    gsg status
    assert_rc 1 "status: the system switch still disables the hook (its own PROBLEM line)"
    assert_eq "$(reen_count "$OUT" "WARNING  last install: not re-enabled by")" 3 "status lists each skip once, as a WARNING"
    gsg doctor --roots "$LC_HOME/work"
    assert_eq "$(reen_count "$OUT" "last install: not re-enabled by")" 3 "doctor lists each skip once"
}

test_a_repository_git_refuses_as_another_users_is_skipped_with_a_warning() {
    local repo
    fresh_install || return 1
    repo="$LC_HOME/work/theirs"
    reen_repo "$repo" || return 1
    gitx -C "$repo" config hook.git-secret-guard.enabled false || return 1
    set_env GIT_TEST_ASSUME_DIFFERENT_OWNER=1
    gsg install
    assert_rc 0 "install succeeds"
    assert_contains "$OUT" "WARNING: not re-enabled by the $(reen_version) install: " "a WARNING"
    assert_contains "$OUT" "theirs skipped: git cannot open it (" "names the repository git refused"
    unset 'EXTRA_ENV[-1]'
    assert_eq "$(gitx -C "$repo" config --local hook.git-secret-guard.enabled)" false "its config is untouched"
}

test_a_repository_only_the_findings_record_names_is_turned_back_on() {
    local repo="$SANDBOX/repos/recorded"
    fresh_install || return 1
    reen_repo "$repo" || return 1
    gitx -C "$repo" config hook.git-secret-guard.enabled false || return 1
    gsg doctor --roots "$SANDBOX/repos"
    assert_contains "$(cat -- "$LC_STATE/findings")" "$(realpath -- "$repo")" "doctor recorded the repository (outside HOME)"
    gsg install
    assert_rc 0 "install"
    assert_eq "$(gitx -C "$repo" config --get-all hook.git-secret-guard.enabled)" "" "the local switch is gone"
    assert_contains "$OUT" "hook.git-secret-guard.enabled=false removed from the local config (" "logged"
    assert_contains "$OUT" "for $(realpath -- "$repo")" "naming the repository"
}

run_file_tests
