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

run_file_tests
