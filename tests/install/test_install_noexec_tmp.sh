#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/noexec.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/noexec.sh"

nx_begin() { lc_begin && lc_make_fixtures && lc_use_fixtures; }

test_install_downloads_and_checks_the_scanners_when_tmpdir_is_mounted_noexec() {
    noexec_dir_or_skip || return 1
    nx_begin || return 1
    set_env TMPDIR="$NOEXEC_DIR"
    gsg install
    assert_rc 0 "install with a noexec TMPDIR"
    assert_not_contains "$ERR" "does not report version" "the version check of each scanner ran"
    assert_not_contains "$ERR" "the files git-secret-guard runs go to" "the state dir was used, no fallback"
    assert_file "$LC_BIN/trufflehog$LC_EXE" "trufflehog is installed"
    assert_file "$LC_BIN/betterleaks$LC_EXE" "betterleaks is installed"
    assert_eq "$(noexec_left "$NOEXEC_DIR")" 0 "nothing is left in TMPDIR"
    assert_eq "$(noexec_left "$LC_STATE" 'gsg-*')" 0 "and no staging folder in the state dir"
}

# ^ invariant the folder is checked by running a program from it before anything is downloaded => the refusal names it, no scanner is fetched (#101)
test_a_state_dir_and_tmpdir_where_nothing_can_run_refuse_before_any_download() {
    noexec_dir_or_skip || return 1
    nx_begin || return 1
    # ^ why two folders of the noexec mount, not one; a state dir inside TMPDIR is never tried (gsg_exec_state_usable)
    mkdir -p -- "$NOEXEC_DIR/state" "$NOEXEC_DIR/tmp" || return 1
    set_env TMPDIR="$NOEXEC_DIR/tmp" XDG_STATE_HOME="$NOEXEC_DIR/state"
    gsg install
    assert_rc 1 "install refuses when no folder can run programs"
    assert_contains "$ERR" "noexec" "the message names the cause"
    assert_contains "$ERR" "$NOEXEC_DIR/state/git-secret-guard/gsg-stage." "the state dir folder"
    assert_contains "$ERR" "go to $NOEXEC_DIR/tmp instead" "the fallback is said"
    assert_not_contains "$ERR" "downloading" "nothing was downloaded"
    assert_not_contains "$ERR" "does not report version" "not a version mismatch"
    assert_no_file "$LC_BIN/trufflehog$LC_EXE" "no scanner is installed"
    assert_no_file "$NOEXEC_DIR/state/git-secret-guard" "the state dir this run made is gone"
    assert_eq "$(noexec_left "$NOEXEC_DIR/tmp")" 0 "and nothing is left in TMPDIR"
}

test_a_state_dir_where_nothing_can_run_falls_back_to_tmpdir_with_a_note() {
    noexec_dir_or_skip || return 1
    nx_begin || return 1
    set_env XDG_STATE_HOME="$NOEXEC_DIR"
    gsg install
    assert_rc 0 "install still works"
    assert_contains "$ERR" "note: programs cannot run from $NOEXEC_DIR/git-secret-guard/gsg-stage." "a note says why the state dir was not used"
    assert_contains "$ERR" "go to $SANDBOX/tmp instead" "and where the files went"
    assert_file "$LC_BIN/betterleaks$LC_EXE" "betterleaks is installed"
    assert_eq "$(noexec_left "$SANDBOX/tmp" 'gsg-stage.*')" 0 "the stage folder in TMPDIR is gone"
    assert_eq "$(noexec_left "$NOEXEC_DIR/git-secret-guard" 'gsg-*')" 0 "and none is left in the state dir"
}

# ^ invariant a linked state dir counts as its resolved folder, as update-work and update-copy use it => no fallback to a noexec TMPDIR
test_a_state_dir_that_is_a_link_to_a_folder_outside_tmpdir_is_used() {
    noexec_dir_or_skip || return 1
    nx_begin || return 1
    mkdir -p -- "$SANDBOX/elsewhere" || return 1
    ln -s -- "$SANDBOX/elsewhere" "$LC_STATE" || return 1
    set_env TMPDIR="$NOEXEC_DIR"
    gsg install
    assert_rc 0 "install with a noexec TMPDIR"
    assert_not_contains "$ERR" "the files git-secret-guard runs go to" "the linked state dir was used, no fallback"
    assert_file "$LC_BIN/trufflehog$LC_EXE" "trufflehog is installed"
    assert_file "$SANDBOX/elsewhere/state" "the state is written through the link"
    assert_eq "$(noexec_left "$SANDBOX/elsewhere" 'gsg-*')" 0 "no staging folder is left in the state dir"
    assert_eq "$(noexec_left "$NOEXEC_DIR")" 0 "and nothing is left in TMPDIR"
}

# ^ invariant a refused first install removes the empty state dir and every missing parent it made for the staging folder, innermost first
test_a_refused_first_install_removes_the_state_dir_and_the_parents_it_made() {
    printf '#!/bin/sh\necho "betterleaks version 8.0.0"\n' >"$SANDBOX/bl.src" || return 1
    nx_begin && lc_betterleaks_file "$SANDBOX/bl.src" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/new/nested/state"
    gsg install
    assert_rc 1 "a scanner of another version is refused"
    assert_contains "$ERR" "does not report version 1.9.0" "says why"
    assert_no_file "$SANDBOX/new" "the state dir and the folders above it that install made are gone"
    assert_eq "$(noexec_left "$SANDBOX/tmp")" 0 "nothing is left in TMPDIR"
}

# ^ invariant a folder of another run in the state dir is never removed; each run removes only the folders it made
test_a_staging_folder_of_another_run_is_left_alone() {
    nx_begin || return 1
    mkdir -p -- "$LC_STATE/gsg-stage.OTHER1" && : >"$LC_STATE/gsg-stage.OTHER1/in-use" || return 1
    gsg install
    assert_rc 0 "install"
    assert_file "$LC_STATE/gsg-stage.OTHER1/in-use" "the other run's folder and its file stay"
    assert_eq "$(noexec_left "$LC_STATE" 'gsg-*')" 1 "and only that folder is in the state dir"
}

# ^ invariant a scanner reporting another version is run once by the staging step; its status and output come from the one run
test_a_scanner_of_another_version_is_run_once_by_the_staging_step() {
    printf '#!/bin/sh\necho call >>%q\necho "betterleaks version 8.0.0"\n' "$SANDBOX/bl.calls" >"$SANDBOX/bl.src" || return 1
    nx_begin && lc_betterleaks_file "$SANDBOX/bl.src" || return 1
    gsg install
    assert_rc 1 "refused"
    assert_contains "$ERR" "does not report version 1.9.0 (it said: betterleaks version 8.0.0)" "the output of that run is quoted"
    assert_eq "$(grep -c '' "$SANDBOX/bl.calls")" 1 "one run of the staged binary"
}

# ^ why a script exiting 126, not a binary of another machine; GNU timeout hands it to /bin/sh => bash gives 126, dash 127 (Ubuntu)
# ^ see test:test_a_state_dir_and_tmpdir_where_nothing_can_run_refuse_before_any_download; the folder check stops a real noexec mount first
test_a_scanner_that_cannot_be_executed_is_named_with_its_folder() {
    printf '#!/bin/sh\nexit 126\n' >"$SANDBOX/bl.src" && chmod 755 -- "$SANDBOX/bl.src" || return 1
    nx_begin && lc_betterleaks_file "$SANDBOX/bl.src" || return 1
    gsg install
    assert_rc 1 "refused"
    assert_contains "$ERR" "the extracted betterleaks cannot be executed from $LC_STATE/gsg-stage." "names the folder"
    assert_contains "$ERR" "or the binary is not for this machine" "and the causes"
    assert_not_contains "$ERR" "does not report version" "not a version mismatch"
    assert_no_file "$LC_STATE" "the state dir this run made is gone"
}

# ^ invariant a TERM the moment the staging folder exists still removes it; the folder is recorded before it is made (gsg_exec_mktemp)
# ^ why both mkdir and mktemp, not one; each stand-in runs the real tool and signals the calling shell after a gsg-stage folder exists
test_a_term_right_after_the_staging_folder_is_made_leaves_no_folder() {
    local t real
    nx_begin || return 1
    for t in mkdir mktemp; do
        real="$(env -i PATH="$TEST_BASE_PATH" bash -c "type -P $t" </dev/null)" && [ -n "$real" ] || return 1
        # shellcheck disable=SC2016 # the stand-in expands its own "$@" and $PPID
        printf '#!/bin/sh\n%s "$@" || exit\ncase " $* " in *" -u "*) ;; *gsg-stage.*) kill -TERM "$PPID" ;; esac\n' "$real" >"$SANDBOX/pathbin/$t" || return 1
        chmod 755 "$SANDBOX/pathbin/$t" || return 1
    done
    gsg install
    assert_rc 143 "the TERM ends install"
    assert_no_file "$LC_STATE" "the state dir this run made is gone, with its staging folder"
    assert_eq "$(noexec_left "$SANDBOX/tmp" 'gsg-stage.*')" 0 "and no staging folder is in TMPDIR"
}

# ^ invariant a folder the EXIT cleanup cannot remove turns exit status 0 into 1 => a left staging folder is never a clean install
test_a_staging_folder_install_cannot_remove_fails_an_otherwise_good_install() {
    nx_begin || return 1
    standin_fail_on_name rm 'gsg-stage.*' || return 1
    gsg install
    assert_rc 1 "install fails"
    assert_contains "$ERR" "could not remove the folder $LC_STATE/gsg-stage." "the folder left is named"
    assert_file "$LC_BIN/betterleaks$LC_EXE" "the install itself was done"
}

# ^ invariant an update lock install cannot release turns exit status 0 into 1 => the next run is not silently locked out
test_an_update_lock_install_cannot_release_fails_an_otherwise_good_install() {
    nx_begin || return 1
    gsg install
    assert_rc 0 "the first install" || return 1
    standin_fail_on_name rm 'update.lock' || return 1
    gsg install
    assert_rc 1 "the second install fails"
    assert_contains "$ERR" "cannot remove the lock $LC_STATE/update.lock" "the lock left is named"
}

# ^ invariant a TERM between the lock link and its bookkeeping still releases the lock => the EXIT handler knows its own lock by the pid it names
test_a_term_right_after_the_update_lock_is_taken_releases_it() {
    local real
    nx_begin || return 1
    gsg install
    assert_rc 0 "the first install" || return 1
    # shellcheck disable=SC2016 # the child shell expands its own "$1"
    real="$(env -i PATH="$TEST_BASE_PATH" bash -c 'type -P -- "$1"' _ ln </dev/null)" && [ -n "$real" ] || return 1
    # shellcheck disable=SC2016 # the stand-in expands its own "$@", $last and $PPID
    printf '#!/bin/sh\n%q "$@" || exit\nfor a; do last=$a; done\ncase "${last##*/}" in update.lock) kill -TERM "$PPID" ;; esac\n' "$real" >"$SANDBOX/pathbin/ln" &&
        chmod 755 "$SANDBOX/pathbin/ln" || return 1
    gsg install
    assert_rc 143 "the TERM ends the second install"
    if [ -L "$LC_STATE/update.lock" ]; then fail "the lock this run took is still there"; fi
}

# ^ invariant a version token cut by the output limit never matches => 1.9.07 straddling byte 4096 is not taken for 1.9.0
test_a_wrong_version_cut_at_the_output_limit_is_refused() {
    local pad
    printf -v pad '%4090s' '' || return 1
    printf '#!/bin/sh\nprintf "%%s 1.9.07\\n" "%s"\n' "${pad// /x}" >"$SANDBOX/bl.src" || return 1
    nx_begin && lc_betterleaks_file "$SANDBOX/bl.src" || return 1
    gsg install
    assert_rc 1 "refused"
    assert_contains "$ERR" "does not report version 1.9.0" "the cut token is no match"
}

# ^ invariant an update lock the EXIT handler cannot read is named, kept and turns 0 into 1 => an unread lock is never taken for released
test_an_update_lock_install_cannot_read_at_exit_fails_an_otherwise_good_install() {
    local real
    nx_begin || return 1
    gsg install
    assert_rc 0 "the first install" || return 1
    # shellcheck disable=SC2016 # the child shell expands its own "$1"
    real="$(env -i PATH="$TEST_BASE_PATH" bash -c 'type -P -- "$1"' _ readlink </dev/null)" && [ -n "$real" ] || return 1
    # ^ invariant the first read of update.lock (the read-back of the lock take) passes and leaves a marker; every later one fails
    # shellcheck disable=SC2016 # the stand-in expands its own "$@" and $last
    printf '#!/bin/sh\nfor a; do last=$a; done\ncase "${last##*/}" in update.lock) [ -e %q ] && exit 1; : >%q || exit 1 ;; esac\nexec %q "$@"\n' \
        "$SANDBOX/readlink.seen" "$SANDBOX/readlink.seen" "$real" >"$SANDBOX/pathbin/readlink" && chmod 755 "$SANDBOX/pathbin/readlink" || return 1
    gsg install
    assert_rc 1 "the second install fails"
    assert_contains "$ERR" "cannot read the update lock $LC_STATE/update.lock" "the lock is named"
    if [ ! -L "$LC_STATE/update.lock" ]; then fail "the lock it could not read is gone"; fi
}

# ^ invariant uninstall deletes nothing by name and checks first => with a staging-named folder there it changes nothing; the rerun after removal is whole
test_uninstall_names_a_staging_folder_changes_nothing_and_a_rerun_after_removal_finishes() {
    local st="$SANDBOX/fresh/state/git-secret-guard"
    nx_begin || return 1
    set_env XDG_STATE_HOME="$SANDBOX/fresh/state"
    gsg install
    assert_rc 0 "install into a state dir it makes with its parents" || return 1
    mkdir -p -- "$st/gsg-stage.0123456789ab" || return 1
    gsg uninstall --remove-tools
    assert_rc 1 "uninstall fails while the folder is there"
    assert_contains "$ERR" "$st/gsg-stage.0123456789ab" "the folder is named"
    assert_contains "$ERR" "uninstall changed nothing" "says that nothing was changed"
    assert_contains "$ERR" "run the same uninstall command again, with the same options" "the retry keeps --remove-tools"
    assert_file "$st/gsg-stage.0123456789ab" "the folder stays"
    assert_file "$LC_BIN/git-secret-guard" "the CLI stays for the rerun"
    assert_file "$st/state" "and the state with its record of created folders"
    rm -rf -- "$st/gsg-stage.0123456789ab" || return 1
    gsg uninstall --remove-tools
    assert_rc 0 "the rerun after the removal"
    assert_no_file "$LC_BIN/git-secret-guard" "the CLI is removed"
    assert_no_file "$SANDBOX/fresh" "the state dir and the parents install made are gone"
}

# ^ invariant the residue check runs without a state file => a folder a refused first install left is named, uninstall exits 1, a rerun after removal passes
test_uninstall_without_a_state_file_names_a_leftover_folder_and_fails() {
    nx_begin && mkdir -p -- "$LC_STATE/gsg-verify.0123456789ab" || return 1
    gsg uninstall
    assert_rc 1 "uninstall fails while the folder is there"
    assert_contains "$ERR" "$LC_STATE/gsg-verify.0123456789ab" "the folder is named"
    assert_contains "$ERR" "uninstall changed nothing" "says that nothing was changed"
    assert_file "$LC_STATE/gsg-verify.0123456789ab" "and kept"
    rm -rf -- "$LC_STATE/gsg-verify.0123456789ab" || return 1
    gsg uninstall
    assert_rc 0 "the rerun after the removal"
    assert_contains "$OUT" "nothing to do" "finds nothing installed"
}

run_file_tests
