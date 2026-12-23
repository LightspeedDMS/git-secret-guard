#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/doctor.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/doctor.sh"

# ^ see lib/inspect/doctor_repos.sh:doctor_skip_mounts_read; #207, repositories on slow mounts and the user's skip list

dr_disable() { gitx -C "$DR_ROOTS/$1" config hook.git-secret-guard.enabled false; }

skip_file() { printf '%s/.config/git-secret-guard/doctor-skip' "$LC_HOME"; }

# ^ invariant dr_begin with the roots below HOME; a recheck applies the skips of a default doctor run, whose root is HOME
dr_begin_home() {
    dr_begin || return 1
    DR_ROOTS="$LC_HOME/w"
    mkdir -p -- "$DR_ROOTS" && DR_REAL="$(realpath -- "$DR_ROOTS")"
}

# ^ external only Linux (WSL too) has /proc/self/mountinfo; macOS and Windows skip no mount
linux_only() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || [ "$(uname -s)" != Linux ]; then skip_test "mounts are read from mountinfo on Linux only"; fi
}

# ^ invariant mounts_begin starts the mountinfo file with the root mount and points doctor at it; the sandbox is shared by the file's tests
mounts_begin() {
    printf '22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n' >"$SANDBOX/mountinfo" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
}

# ^ invariant mount_add FSTYPE PATH appends a mountinfo line for PATH (space as \040, as the kernel writes it)
mount_add() {
    local n
    n=$(($(wc -l <"$SANDBOX/mountinfo") + 30))
    printf '%s 22 0:%s / %s rw,nosuid,nodev shared:%s - %s src rw\n' "$n" "$n" "${2// /\\040}" "$n" "$1" >>"$SANDBOX/mountinfo"
}

test_a_repository_on_a_fuse_mount_below_the_roots_is_skipped_with_a_warning() {
    linux_only
    dr_begin && dr_repo near && dr_repo drives/c/proj && dr_disable drives/c/proj || return 1
    mounts_begin || return 1
    mount_add fuse.xrdp-chansrv "$DR_REAL/drives" || return 1
    doctor
    assert_rc 0 "a skipped mount is a WARNING, never the exit status"
    assert_contains "$ERR" "TEST OVERRIDE active (GSG_TEST_MOUNTINFO=[$SANDBOX/mountinfo])" "the test knob is announced"
    assert_contains "$OUT" "skipped:" "a section of its own"
    assert_contains "$OUT" "WARNING  $DR_REAL/drives is a fuse.xrdp-chansrv mount (network or FUSE); repositories on it are not checked; list it in $(skip_file) to skip it on purpose" "names the mount, its type and the way to silence it"
    assert_not_contains "$OUT" "proj" "the repository on the mount was never opened"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the repository beside it was checked"
}

test_a_local_mount_a_hidden_mount_and_a_mount_that_is_the_root_are_searched() {
    linux_only
    dr_begin && dr_repo data/r && dr_repo top || return 1
    mounts_begin || return 1
    mount_add ext4 "$DR_REAL/data" && mount_add fuse.gvfsd-fuse "$DR_REAL/.gvfs" && mount_add 9p "$DR_REAL" || return 1
    mkdir -p -- "$DR_ROOTS/.gvfs" || return 1
    doctor
    assert_rc 0 "doctor"
    assert_contains "$ERR" "TEST OVERRIDE active (GSG_TEST_MOUNTINFO=" "the mounts were read"
    assert_not_contains "$OUT" "skipped:" "nothing to report: a local disk, a hidden folder the search never enters, and the root named on purpose"
    assert_contains "$OUT" "summary: 2 repos, 2 covered" "both repositories were found"
}

# ^ why a glob in the name, not a plain one; -path reads a pattern, and the escaped name must not match its sibling
test_a_mount_name_with_a_space_and_glob_characters_skips_only_itself() {
    linux_only
    dr_begin && dr_repo "my drive [x]*/in" && dr_repo "my drive x/beside" && dr_disable "my drive [x]*/in" || return 1
    mounts_begin || return 1
    mount_add sshfs "$DR_REAL/my drive [x]*" || return 1
    doctor
    assert_rc 0 "the repository on the mount is not checked"
    assert_contains "$OUT" "WARNING  $DR_REAL/my drive [x]* is a sshfs mount" "the name comes back from its \\040 form"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the sibling the pattern would match is still searched"
}

# ^ why an old git on PATH, not only the host's own; doctor warns about it on every host, a check for any WARNING would fail (#214)
test_the_skip_list_skips_its_folders_with_an_info_line_and_a_listed_mount_gives_no_warning() {
    linux_only
    dr_begin && dr_repo near && dr_repo old/r && dr_repo drives/x && dr_disable old/r && dr_disable drives/x || return 1
    mounts_begin || return 1
    mount_add cifs "$DR_REAL/drives" || return 1
    mkdir -p -- "${LC_HOME}/.config/git-secret-guard" || return 1
    printf '# folders doctor and install leave alone\n\n%s/old/\n  %s/drives\r\n' "$DR_REAL" "$DR_REAL" >"$(skip_file)" || return 1
    mkdir -p -- "$SANDBOX/oldgit" || return 1
    printf '#!/bin/sh\necho "git version 2.47.3"\n' >"$SANDBOX/oldgit/git" && chmod 755 "$SANDBOX/oldgit/git" || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH:$SANDBOX/oldgit"
    doctor
    assert_rc 0 "neither disabled repository was opened"
    assert_contains "$OUT" "info     $DR_REAL/old is skipped: it is listed in $(skip_file)" "a listed folder, with a trailing slash"
    assert_contains "$OUT" "info     $DR_REAL/drives is skipped: it is listed in $(skip_file)" "a listed mount, with CRLF and leading spaces"
    assert_contains "$OUT" "  WARNING  git: $SANDBOX/oldgit/git is git 2.47.3" "the old git is a warning of its own"
    assert_not_contains "$OUT" "WARNING  $DR_REAL/" "a mount the user listed is no warning"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the rest was searched"
}

test_an_invalid_skip_list_is_not_applied_and_says_why() {
    dr_begin && dr_repo old/r && dr_disable old/r || return 1
    mkdir -p -- "${LC_HOME}/.config/git-secret-guard" || return 1
    printf '%s/old\nrelative/dir\n' "$DR_REAL" >"$(skip_file)" || return 1
    doctor
    assert_rc 1 "the listed repository is still checked"
    assert_contains "$OUT" "WARNING  line 2 of the skip list $(skip_file) is not an absolute folder; the list is not applied" "says which line"
    assert_contains "$OUT" "PROBLEM  disabled in local config" "no folder of a broken list is skipped"
}

test_the_skip_list_names_a_folder_below_the_home_with_a_tilde() {
    local home
    fresh_install || return 1
    home="$(realpath -- "$LC_HOME")" || return 1
    mkdir -p -- "$LC_HOME/old/r" "$LC_HOME/.config/git-secret-guard" && gitx init -q "$LC_HOME/old/r" || return 1
    gitx -C "$LC_HOME/old/r" config hook.git-secret-guard.enabled false || return 1
    # shellcheck disable=SC2088 # a literal ~/ is the skip list's own syntax
    printf '~/old\n' >"$(skip_file)" || return 1
    gsg doctor
    assert_contains "$OUT" "info     $home/old is skipped: it is listed in $(skip_file)" "the tilde means the real home folder"
    assert_not_contains "$OUT" "disabled in local config" "and the repository below it is not opened"
}

# ^ invariant a skipped mount find cannot stat (left dead) is a WARNING, never an incomplete search; the repository beside it is checked (#215)
test_a_dead_skipped_mount_is_a_warning_not_an_incomplete_search() {
    linux_only
    dr_begin && dr_repo near && mkdir -p -- "$DR_ROOTS/drives" || return 1
    mounts_begin || return 1
    mount_add fuse.xrdp-chansrv "$DR_REAL/drives" || return 1
    find_standin dead "$DR_REAL/drives" || return 1
    doctor
    find_standin_off
    assert_rc 0 "a dead skipped mount is no incomplete search"
    assert_contains "$OUT" "WARNING  $DR_REAL/drives is a fuse.xrdp-chansrv mount (network or FUSE)" "the mount is named"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the repository beside it was checked"
    assert_not_contains "$ERR" "could not read everything" "no failed search"
}

# ^ invariant the same error on a folder no skip names still stops the search (exit 2); only a skipped folder's own error is set aside
test_an_error_on_a_folder_no_skip_names_still_makes_the_search_incomplete() {
    linux_only
    dr_begin && dr_repo near && mkdir -p -- "$DR_ROOTS/drives" "$DR_ROOTS/other" || return 1
    mounts_begin || return 1
    mount_add fuse.xrdp-chansrv "$DR_REAL/drives" || return 1
    find_standin dead "$DR_REAL/other" || return 1
    doctor
    find_standin_off
    assert_rc 2 "an unskipped folder find cannot read is an incomplete search"
    assert_contains "$ERR" "could not read everything under $DR_REAL (find exit 1: find: '$DR_REAL/other': Transport endpoint is not connected)" "names the folder"
}

# ^ invariant doctor --recheck, the hook's reminder, agrees with doctor about a folder listed after doctor recorded it (#215)
test_recheck_holds_a_recorded_repository_of_a_listed_folder() {
    dr_begin_home && dr_repo listed/r && dr_disable listed/r || return 1
    doctor
    assert_rc 1 "doctor records the switched-off repository"
    mkdir -p -- "${LC_HOME}/.config/git-secret-guard" && printf '%s/listed\n' "$DR_REAL" >"$(skip_file)" || return 1
    doctor
    assert_rc 0 "doctor skips the listed folder"
    gsg doctor --recheck
    assert_rc 0 "the reminder agrees with doctor"
    assert_not_contains "$OUT" "PROBLEM" "no PROBLEM of the listed folder is repeated"
    assert_contains "$ERR" "$DR_REAL/listed/r is skipped; kept in the findings record, not checked" "the hold is said on stderr"
}

# ^ invariant doctor --recheck never runs git on a recorded repository below a skipped mount (#215)
test_recheck_leaves_a_recorded_repository_on_a_skipped_mount_alone() {
    linux_only
    dr_begin_home && dr_repo drives/r && dr_disable drives/r || return 1
    doctor
    assert_rc 1 "doctor records the switched-off repository"
    mounts_begin || return 1
    mount_add fuse.xrdp-chansrv "$DR_REAL/drives" || return 1
    gsg doctor --recheck
    assert_rc 0 "the reminder skips the mount like doctor"
    assert_not_contains "$OUT" "PROBLEM" "no PROBLEM of the skipped mount is repeated"
}

# ^ invariant a mount outside the skips of a default run (WSL /mnt/c searched with --roots) keeps its recorded repositories rechecked
test_recheck_still_checks_a_recorded_repository_on_a_mount_outside_home() {
    linux_only
    dr_begin && dr_repo drives/r && dr_disable drives/r || return 1
    mounts_begin || return 1
    mount_add 9p "$DR_REAL/drives" || return 1
    gsg doctor --roots "$DR_ROOTS/drives"
    assert_rc 1 "a root on the mount itself is searched; the repository is recorded"
    gsg doctor --recheck
    assert_rc 1 "the reminder still names it"
    assert_contains "$OUT" "disabled in local config" "the recorded PROBLEM is checked again"
}

# ^ invariant an unreadable skip list says it is not applied; mounts are still skipped => never "every folder is searched"
test_an_unreadable_skip_list_says_it_is_not_applied() {
    dr_begin && dr_repo near || return 1
    mkdir -p -- "$(skip_file)" || return 1
    doctor
    assert_contains "$OUT" "WARNING  the skip list $(skip_file) cannot be read; it is not applied" "the same words as the other refusals"
    assert_not_contains "$OUT" "every folder is searched" "mounts are still skipped"
}

# ^ invariant an automount (autofs) below a root is skipped like a FUSE mount; a stalled automount hangs a walk the same way (#215)
test_an_autofs_mount_is_skipped_like_a_fuse_mount() {
    linux_only
    dr_begin && dr_repo near && dr_repo auto/proj && dr_disable auto/proj || return 1
    mounts_begin && mount_add autofs "$DR_REAL/auto" || return 1
    doctor
    assert_rc 0 "a skipped mount is a WARNING, never the exit status"
    assert_contains "$OUT" "WARNING  $DR_REAL/auto is a autofs mount (network or FUSE)" "the automount is named"
    assert_not_contains "$OUT" "proj" "the repository on it was never opened"
}

# ^ invariant a FIFO as the mount list is no list; doctor finishes with no mount skipped, never blocks on the read
test_a_fifo_as_the_mount_list_does_not_hang_doctor() {
    linux_only
    dr_begin && dr_repo near || return 1
    rm -f -- "$SANDBOX/mountinfo" && mkfifo "$SANDBOX/mountinfo" || return 1
    set_env GSG_TEST_MOUNTINFO="$SANDBOX/mountinfo"
    run_cap timeout -k 5 60 env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$GSG_PROJECT/bin/git-secret-guard" doctor --roots "$DR_ROOTS"
    rm -f -- "$SANDBOX/mountinfo"
    if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then fail "doctor did not finish within 60 seconds on a FIFO mount list"; fi
    assert_rc 0 "no mount is skipped, the search runs"
    assert_contains "$OUT" "summary: 1 repos, 1 covered" "the repository was checked"
}

# ^ invariant a full run never claims a recorded repository on a skipped mount gone; a dead mount fails every stat, the record stays (#215)
test_a_full_run_keeps_the_record_of_a_repository_on_a_dead_skipped_mount() {
    linux_only
    dr_begin && dr_repo drives/r && dr_disable drives/r || return 1
    doctor
    assert_rc 1 "doctor records the switched-off repository"
    mv -- "$DR_ROOTS/drives" "$SANDBOX/drives.away" || return 1
    mounts_begin && mount_add fuse.xrdp-chansrv "$DR_REAL/drives" || return 1
    doctor
    mv -- "$SANDBOX/drives.away" "$DR_ROOTS/drives" || return 1
    assert_rc 0 "the skipped mount is a WARNING"
    assert_contains "$(<"$LC_STATE/findings")" "$DR_REAL/drives/r" "the record of the repository on the dead mount is kept"
    mounts_begin || return 1
    gsg doctor --recheck
    assert_rc 1 "once the drive is back, the kept PROBLEM is checked again"
    assert_contains "$OUT" "disabled in local config" "and it is still open"
}

run_file_tests
