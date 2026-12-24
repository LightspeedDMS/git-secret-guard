#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/doctor.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/doctor.sh"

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

# ^ why one fixture for every scope, not one test per scope; each install costs seconds on Windows
# ^ hazard git prints a repository's own files relative (file:.git/config) => main and beta hold the same text; both must be removed
test_every_switch_install_may_change_is_removed_listed_and_the_hook_is_effective() {
    local repo tree beta recorded shared outside f key want v until before after
    local LC_KEEP_LLM_DEFAULT=0
    local -a files=()
    fresh_install || return 1
    LC_KEEP_LLM_DEFAULT=1
    v="$(reen_version)"
    repo="$LC_HOME/work/main" tree="$LC_HOME/work/linked" beta="$LC_HOME/work/beta" recorded="$SANDBOX/repos/recorded"
    shared="$LC_HOME/inc/shared.cfg" outside="$SANDBOX/outside.cfg"
    reen_repo "$repo" && reen_repo "$beta" && reen_repo "$recorded" || return 1
    gitx -C "$repo" worktree add -q "$tree" || return 1
    gitx -C "$repo" config extensions.worktreeConfig true || return 1
    mkdir -p -- "$LC_HOME/inc" || return 1
    gitx config --global "includeIf.gitdir:$(git_path "$repo")/.path" "$(git_path "$LC_HOME/inc/global-dir.cfg")" || return 1
    # ^ external a relative include.path is relative to the file holding it => .git/config includes .git/inc-local.cfg
    gitx -C "$repo" config include.path inc-local.cfg || return 1
    gitx -C "$repo" config --add include.path "$(git_path "$shared")" || return 1
    gitx -C "$repo" config --add include.path "$(git_path "$outside")" || return 1
    files=("$SANDBOX/gitconfig" "$LC_HOME/inc/global-dir.cfg" "$repo/.git/config" "$repo/.git/worktrees/linked/config.worktree" "$repo/.git/inc-local.cfg")
    for f in "${files[@]}"; do reen_disable_all "$f" || return 1; done
    gitx config --global --add hook.git-secret-guard.enabled true || return 1
    gitx config --file "$LC_HOME/inc/global-dir.cfg" gsg.unrelated false || return 1
    gitx config --file "$shared" gsg.llmScan false || return 1
    printf '[gsg]\n\tllmScan = false\n' >"$outside" || return 1
    gitx -C "$beta" config extensions.worktreeConfig true || return 1
    gitx -C "$beta" config hook.git-secret-guard.enabled false || return 1
    gitx -C "$beta" config --worktree hook.commit-msg.enabled false || return 1
    gitx -C "$beta" config include.path "$(git_path "$shared")" || return 1
    gitx -C "$recorded" config hook.git-secret-guard.enabled false || return 1
    until=$(($(date +%s) + 3600))
    printf 'notice_rev=%s\ncooldown.claude=%s network\nenabled=0\ntimeout=90\ncli=claude\n' "$(notice_rev_current)" "$until" >"$LC_STATE/llm-scan" || return 1
    before="$(cat -- "$LC_STATE/llm-scan")"
    gsg doctor --roots "$SANDBOX/repos"
    assert_contains "$(cat -- "$LC_STATE/findings")" "$(realpath -- "$recorded")" "doctor recorded the repository (outside HOME)"
    # ^ why a missing tool, not a plain re-install; a download => doctor's shim goes into install's staging folder (doctor_bound_git with a folder)
    rm -f -- "$LC_BIN/betterleaks$LC_EXE" || return 1
    gsg install
    assert_rc 0 "install"
    assert_contains "$ERR" "downloading betterleaks" "the install staged a download, so the pass ran in install's own folder"
    for f in "${files[@]}"; do
        for key in "${REEN_KEYS[@]}"; do
            want=""
            if [ "$f" = "$SANDBOX/gitconfig" ] && [ "$key" = hook.git-secret-guard.enabled ]; then want=true; fi
            assert_eq "$(gitx config --file "$f" --get-all "$key")" "$want" "$key in ${f#"$SANDBOX"/}: only the false values are gone"
        done
    done
    assert_eq "$(gitx config --file "$LC_HOME/inc/global-dir.cfg" gsg.unrelated)" false "an unrelated key is left alone"
    assert_eq "$(reen_count "$OUT" ": re-enabled by the $v install: ")" 25 "one line per change: 4 keys x 5 scopes, beta 2, shared 1, recorded 1, llm-scan 1"
    assert_contains "$OUT" "re-enabled by the $v install: hook.commit-msg.enabled=off removed from the worktree config (" "names key, value and scope"
    assert_contains "$OUT" "linked/config.worktree)" "and the file"
    assert_contains "$OUT" "gsg.llmscan=0 removed from the local config (" "the per-repository LLM opt-out is found too"
    assert_contains "$OUT" "inc-local.cfg) for " "an included file names the repository"
    assert_eq "$(reen_count "$OUT" "/main/.git/config) for ")" 4 "main: each local switch is listed"
    assert_eq "$(reen_count "$OUT" "/beta/.git/config) for ")" 1 "beta: its local switch is listed though git names the file as in main"
    assert_eq "$(reen_count "$OUT" "/beta/.git/config.worktree) for ")" 1 "beta: its worktree switch is listed"
    assert_eq "$(gitx config --file "$beta/.git/config" --get-regexp 'enabled$')" "" "beta: the local switch is gone"
    assert_eq "$(gitx config --file "$beta/.git/config.worktree" --get-regexp 'enabled$')" "" "beta: the worktree switch is gone"
    assert_eq "$(gitx config --file "$shared" --get-all gsg.llmscan)" "" "the shared include is cleared"
    assert_eq "$(reen_count "$OUT" "shared.cfg)")" 1 "a file several repositories include is listed once"
    assert_eq "$(gitx -C "$recorded" config --local --get-all hook.git-secret-guard.enabled)" "" "the recorded repository's switch is gone"
    assert_contains "$OUT" "for $(realpath -- "$recorded")" "naming the recorded repository"
    assert_contains "$OUT" "outside.cfg) for " "a file outside HOME and the repository"
    assert_contains "$OUT" "stays: the file is outside your home and the repository" "says why"
    assert_eq "$(gitx config --file "$outside" gsg.llmScan)" false "outside file untouched"
    after="$(cat -- "$LC_STATE/llm-scan")"
    assert_eq "$after" "${before/enabled=0/enabled=1}" "only enabled changes; the cooldown, notice_rev, timeout and cli lines stay in place"
    assert_contains "$OUT" "re-enabled by the $v install: llm-scan (was disabled machine-wide)" "the machine-wide change is in the install output"
    for f in "$repo" "$tree"; do
        for key in pre-commit commit-msg; do
            assert_eq "$(gitreal -C "$f" hook list "$key")" git-secret-guard "git hook list $key in ${f##*/} shows the hook effective"
        done
    done
    gsg status
    assert_eq "$(reen_count "$OUT" "last install: re-enabled by the $v install: ")" 25 "status lists each change once"
    assert_contains "$OUT" "last install: re-enabled by the $v install: llm-scan (was disabled machine-wide)" "the machine-wide change too"
    gitx -C "$repo" config --fixed-value --unset include.path "$(git_path "$outside")" || return 1
    gsg install
    assert_rc 0 "a second install"
    assert_not_contains "$OUT" "re-enabled by" "nothing was disabled: the install output has no re-enable line"
    assert_no_file "$LC_STATE/reenabled" "the next install that changed nothing removes the record"
}

# ^ why one install for both kinds of skip, not two; GIT_TEST_ASSUME_DIFFERENT_OWNER refuses every repository, not the machine scopes
test_switches_install_cannot_change_are_warnings_and_install_still_succeeds() {
    local repo v
    fresh_install || return 1
    v="$(reen_version)"
    repo="$LC_HOME/work/theirs"
    reen_repo "$repo" || return 1
    gitx -C "$repo" config hook.git-secret-guard.enabled false || return 1
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >"$SANDBOX/sysconfig" || return 1
    printf '[hook "pre-commit"]\n\tenabled = false\n' >"$LC_HOME/readonly.cfg" || return 1
    chmod 444 "$LC_HOME/readonly.cfg" || return 1
    gitx config --global --add include.path "$(git_path "$LC_HOME/readonly.cfg")" || return 1
    set_env GIT_CONFIG_NOSYSTEM=0 GIT_CONFIG_SYSTEM="$(git_path "$SANDBOX/sysconfig")" GIT_TEST_ASSUME_DIFFERENT_OWNER=1
    gsg install
    assert_rc 0 "install succeeds whatever it could not change"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: hook.git-secret-guard.enabled=false in the system config (" "system scope"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: hook.pre-commit.enabled=false in the global config (" "a read-only file"
    assert_contains "$OUT" "readonly.cfg) stays: the file is not writable" "says why"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: ${repo//[[:cntrl:]]/?} skipped: git cannot open it (" "names the repository git refused"
    assert_eq "$(gitx config --file "$SANDBOX/sysconfig" hook.git-secret-guard.enabled)" false "system file untouched"
    assert_eq "$(gitx config --file "$LC_HOME/readonly.cfg" hook.pre-commit.enabled)" false "read-only file untouched"
    gsg status
    assert_rc 1 "status: the system switch still disables the hook (its own PROBLEM line)"
    assert_eq "$(reen_count "$OUT" "WARNING  last install: not re-enabled by")" 3 "status lists each skip once, as a WARNING"
    EXTRA_ENV=()
    assert_eq "$(gitx -C "$repo" config --local hook.git-secret-guard.enabled)" false "the refused repository's config is untouched"
}

# ^ invariant a hung discovery find => re-enable stops at its own limit with one WARNING; install finishes with its record (#207)
# ^ why a find hanging only on the discovery's ".git" pattern, not on every call; install runs other finds, all real
test_a_search_that_runs_out_of_time_is_a_warning_and_install_still_finishes() {
    local repo v real start took
    fresh_install || return 1
    v="$(reen_version)"
    repo="$LC_HOME/work/off"
    reen_repo "$repo" && gitx -C "$repo" config hook.git-secret-guard.enabled false || return 1
    real="$(standin_real_path find)" || return 1
    # shellcheck disable=SC2016 # the stand-in expands its own "$a" and "$@"
    printf '#!/bin/sh\nfor a; do [ "$a" = .git ] && exec sleep 300; done\nexec %s "$@"\n' "$real" >"$SANDBOX/pathbin/find" || return 1
    chmod 755 "$SANDBOX/pathbin/find" || return 1
    set_env GSG_TEST_REENABLE_SECONDS=3
    start=$SECONDS
    gsg install
    took=$((SECONDS - start))
    rm -f -- "$SANDBOX/pathbin/find"
    assert_rc 0 "install succeeds"
    assert_contains "$ERR" "TEST OVERRIDE active (GSG_TEST_REENABLE_SECONDS=[3])" "the test knob is announced"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: not every repository under your home was checked: the search ran out of the pass's 3 s" "one WARNING names the limit"
    assert_contains "$(cat -- "$LC_STATE/reenabled")" "the search ran out of the pass's 3 s" "the record was written after the stop"
    if [ "$took" -ge 60 ]; then fail "install took $took s; the hung search was not stopped at its limit"; fi
    assert_eq "$(gitx -C "$repo" config --local hook.git-secret-guard.enabled)" false "a repository the search never reached is left as it was"
}

# ^ invariant reen_three_off makes three repositories below HOME with the hook switched off; REEN_THREE = their folders
reen_three_off() {
    local f
    REEN_THREE=("$LC_HOME/work/a" "$LC_HOME/work/b" "$LC_HOME/proj/c")
    for f in "${REEN_THREE[@]}"; do
        reen_repo "$f" && gitx -C "$f" config hook.git-secret-guard.enabled false || return 1
    done
}

# ^ invariant prints how many of REEN_THREE have no hook.git-secret-guard.enabled left in their local config
reen_three_on() {
    local f n=0
    for f in "${REEN_THREE[@]}"; do
        if ! gitx -C "$f" config --local --get hook.git-secret-guard.enabled >/dev/null; then n=$((n + 1)); fi
    done
    printf '%s' "$n"
}

# ^ why 24 s on Windows, not 6; each git call there is slow, and 3 s of loop re-enabled only one of the three repositories
REEN_CUT_SECONDS=6
if [ "$TEST_IS_WINDOWS" -eq 1 ]; then REEN_CUT_SECONDS=24; fi

# ^ invariant install with --configure-smartgit and no SmartGit => its refusal shows the SmartGit step ran after the re-enable pass
reen_install_cut() {
    local start
    set_env GSG_TEST_REENABLE_SECONDS="$1"
    start=$SECONDS
    gsg install --configure-smartgit
    REEN_TOOK=$((SECONDS - start))
    find_standin_off
}

reen_assert_cut() {
    assert_rc 1 "the refusal of --configure-smartgit, the step after the pass"
    assert_contains "$ERR" "--configure-smartgit: no SmartGit installation or settings directory was found" "the steps after the re-enable pass ran"
    if [ "$REEN_TOOK" -ge 60 ]; then fail "install took $REEN_TOOK s; the hung search was not stopped at its limit"; fi
    assert_contains "$OUT" "ran out of" "one WARNING names the limit"
    assert_not_contains "$OUT" "git cannot open it" "no cut entry was taken for a repository"
}

# ^ invariant a discovery find cut by the deadline after printing every repository => each one is still re-enabled (#215)
test_a_search_cut_by_the_limit_still_re_enables_every_repository_it_printed() {
    fresh_install || return 1
    reen_three_off && find_standin hang 1 || return 1
    reen_install_cut "$REEN_CUT_SECONDS"
    reen_assert_cut
    assert_eq "$(reen_three_on)" 3 "every repository the cut search printed is re-enabled"
}

# ^ invariant find #1 stops at an unreadable folder (the #207 path), find #2 is cut => the repositories of find #1 are still re-enabled (#215)
test_a_second_search_cut_by_the_limit_still_re_enables_what_the_first_found() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "a mode-000 folder is still readable on Windows"; fi
    fresh_install || return 1
    reen_three_off && mkdir -p -- "$LC_HOME/locked/inner" && chmod 000 "$LC_HOME/locked" || return 1
    find_standin hang 2 || return 1
    reen_install_cut "$REEN_CUT_SECONDS"
    chmod 755 "$LC_HOME/locked"
    reen_assert_cut
    assert_eq "$(reen_three_on)" 3 "every repository find #1 printed is re-enabled"
}

# ^ invariant an entry the deadline cut in the middle (no NUL after it) is dropped; a complete last entry is kept
test_an_entry_cut_in_the_middle_is_dropped_and_the_complete_ones_are_kept() {
    fresh_install || return 1
    reen_three_off && find_standin hang 1 "$LC_HOME/work/cu" || return 1
    reen_install_cut "$REEN_CUT_SECONDS"
    reen_assert_cut
    assert_eq "$(reen_three_on)" 3 "every complete entry is re-enabled"
    assert_not_contains "$OUT" "$LC_HOME/work/cu" "the cut entry is never named"
}

# ^ invariant a skipped mount find cannot stat (left dead) is no failed search; the repositories beside it are re-enabled (#215)
test_a_dead_skipped_mount_does_not_stop_the_search() {
    local home f
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || [ "$(uname -s)" != Linux ]; then skip_test "mounts are read from mountinfo on Linux only"; fi
    fresh_install || return 1
    home="$(realpath -- "$LC_HOME")" || return 1
    reen_three_off && mkdir -p -- "$LC_HOME/drives" || return 1
    {
        printf '22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        printf '40 22 0:40 / %s rw,nosuid shared:40 - fuse.xrdp-chansrv xrdp rw\n' "$home/drives"
    } >"$SANDBOX/mountinfo" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
    find_standin dead "$home/drives" || return 1
    gsg install
    find_standin_off
    assert_rc 0 "install succeeds"
    assert_eq "$(reen_three_on)" 3 "the repositories beside the dead mount are re-enabled"
    assert_contains "$OUT" "$home/drives is a fuse.xrdp-chansrv mount (network or FUSE)" "the mount is named"
    assert_not_contains "$OUT" "not every repository under your home was checked" "a dead skipped mount is no failed search"
    for f in "${REEN_THREE[@]}"; do assert_contains "$OUT" "for $f" "re-enabled: $f"; done
}

# ^ invariant a repository doctor recorded, on a mount skipped later, is never opened by install (doctor_skip_covers before any stat)
test_a_recorded_repository_on_a_skipped_mount_is_left_alone() {
    local home rec
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || [ "$(uname -s)" != Linux ]; then skip_test "mounts are read from mountinfo on Linux only"; fi
    fresh_install || return 1
    home="$(realpath -- "$LC_HOME")" || return 1
    rec="$LC_HOME/drives/c/rec"
    reen_repo "$rec" && gitx -C "$rec" config hook.git-secret-guard.enabled false || return 1
    gsg doctor
    assert_rc 1 "doctor records the switched-off repository"
    {
        printf '22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        printf '40 22 0:40 / %s rw,nosuid shared:40 - fuse.xrdp-chansrv xrdp rw\n' "$home/drives"
    } >"$SANDBOX/mountinfo" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
    gsg install
    assert_rc 0 "install succeeds"
    assert_eq "$(gitx -C "$rec" config --local hook.git-secret-guard.enabled)" false "the recorded repository on the mount is left as it was"
    assert_not_contains "$OUT" "for $rec" "it is never named as re-enabled"
}

# ^ invariant a search failing for its own reason names it; a test override's announcement on stderr is never taken for the reason (#215)
test_a_failed_search_names_its_own_reason_not_a_test_announcement() {
    local home
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || [ "$(uname -s)" != Linux ]; then skip_test "mounts are read from mountinfo on Linux only"; fi
    fresh_install || return 1
    home="$(realpath -- "$LC_HOME")" || return 1
    mkdir -p -- "$LC_HOME/other" || return 1
    printf '22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n' >"$SANDBOX/mountinfo" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
    find_standin dead "$home/other" || return 1
    gsg install
    find_standin_off
    assert_rc 0 "install succeeds"
    assert_contains "$OUT" "not every repository under your home was checked: could not read everything under $home" "the reason is the search's own"
    assert_not_contains "$OUT" "TEST OVERRIDE" "the announcement is no reason"
}

# ^ invariant the deadline also stops the repositories of doctor's findings record; none is opened past it, one WARNING counts them (#215)
test_recorded_repositories_stop_at_the_limit_too() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "a find deaf to SIGTERM needs POSIX signals"; fi
    fresh_install || return 1
    reen_three_off || return 1
    gsg doctor
    assert_rc 1 "doctor records the three switched-off repositories"
    find_standin stuck 1 || return 1
    reen_install_cut 2
    assert_rc 1 "the refusal of --configure-smartgit, the step after the pass"
    if [ "$REEN_TOOK" -ge 60 ]; then fail "install took $REEN_TOOK s; the stuck search was not killed"; fi
    assert_contains "$OUT" "repositories of doctor's findings record were not checked: the pass stops after 2 s" "one WARNING counts the recorded ones left"
    assert_eq "$(reen_three_on)" 0 "no recorded repository is touched past the deadline"
}

# ^ invariant the test limit stays below the 1800 s the update gives its install child; 1800 is refused, the 600 s limit kept
test_a_test_limit_of_1800_seconds_is_refused() {
    fresh_install || return 1
    set_env GSG_TEST_REENABLE_SECONDS=1800
    gsg install
    assert_rc 0 "install succeeds"
    assert_contains "$ERR" "GSG_TEST_REENABLE_SECONDS must be a whole number from 1 to 1799; the limit stays 600 s" "refused, never guessed"
    assert_not_contains "$ERR" "TEST OVERRIDE active (GSG_TEST_REENABLE_SECONDS" "not applied"
}

# ^ invariant install searches the skip list's folders like any other (#220); a mount is never searched and warns unless listed at exactly its path
# ^ why a repository in a hidden folder, not a second plain one; discovery never enters it => only doctor's findings record names it to the pass
test_install_searches_listed_folders_and_warns_only_for_unlisted_mounts() {
    local home v mine drive old hid f
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || [ "$(uname -s)" != Linux ]; then skip_test "mounts are read from mountinfo on Linux only"; fi
    fresh_install || return 1
    v="$(reen_version)"
    home="$(realpath -- "$LC_HOME")" || return 1
    mine="$LC_HOME/work/mine" drive="$LC_HOME/drives/c/proj" old="$LC_HOME/archive/old" hid="$LC_HOME/archive/.hid/rec"
    for f in "$mine" "$drive" "$old" "$hid"; do
        reen_repo "$f" && gitx -C "$f" config hook.git-secret-guard.enabled false || return 1
    done
    gsg doctor --roots "$LC_HOME/archive/.hid"
    assert_contains "$(cat -- "$LC_STATE/findings")" "$home/archive/.hid/rec" "doctor recorded the repository discovery cannot reach"
    {
        printf '22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        printf '40 22 0:40 / %s rw,nosuid shared:40 - fuse.xrdp-chansrv xrdp rw\n' "$home/drives"
        printf '41 22 0:41 / %s rw,nosuid shared:41 - fuse.gvfsd-fuse gvfs rw\n' "$home/.gvfs"
        printf '42 22 0:42 / %s rw,nosuid shared:42 - fuse.sshfs share rw\n' "$home/share"
        printf '43 22 0:43 / %s rw,nosuid shared:43 - nfs4 nas rw\n' "$home/mnt/nas"
    } >"$SANDBOX/mountinfo" || return 1
    # shellcheck disable=SC2088 # a literal ~/ is the skip list's own syntax
    mkdir -p -- "$LC_HOME/.config/git-secret-guard" && printf '~/archive\n~/share\n~/mnt\n' >"$LC_HOME/.config/git-secret-guard/doctor-skip" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
    gsg install
    assert_rc 0 "install"
    assert_eq "$(gitx -C "$mine" config --local --get-all hook.git-secret-guard.enabled)" "" "the repository on the home disk was re-enabled"
    assert_eq "$(gitx -C "$drive" config --local hook.git-secret-guard.enabled)" false "the repository on the mount was not touched"
    assert_eq "$(gitx -C "$old" config --local --get-all hook.git-secret-guard.enabled)" "" "the listed repository was re-enabled"
    assert_eq "$(gitx -C "$hid" config --local --get-all hook.git-secret-guard.enabled)" "" "the listed repository only the findings record names was re-enabled"
    for f in "$home/archive/old" "$home/archive/.hid/rec"; do
        assert_contains "$OUT" "re-enabled by the $v install: hook.git-secret-guard.enabled=false removed from the local config ($f/.git/config) for $f" "the output names the change and the repository: $f"
        assert_contains "$(cat -- "$LC_STATE/reenabled")" "for $f" "the record names the repository: $f"
    done
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: $home/drives is a fuse.xrdp-chansrv mount (network or FUSE); repositories on it are not checked; list it in $LC_HOME/.config/git-secret-guard/doctor-skip to skip it on purpose" "the mount is named once"
    assert_contains "$OUT" "WARNING: not re-enabled by the $v install: $home/mnt/nas is a nfs4 mount (network or FUSE)" "a listed parent folder does not silence a mount below it"
    assert_not_contains "$OUT" "$home/share" "a mount listed at its own path says nothing"
    assert_not_contains "$OUT" ".gvfs" "a hidden mount is never searched, so never named"
}

run_file_tests
