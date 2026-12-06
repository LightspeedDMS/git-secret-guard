#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ external the container scripts and the E2E scripts run in Linux containers; macOS and Windows run neither
if [ "$TEST_OS" = Darwin ] || [ "$TEST_IS_WINDOWS" -eq 1 ]; then FILE_SKIP_REASON="the container and E2E scripts run in Linux containers only"; fi

# ^ external the podman 6.1.3 sample, accepted as it is by the mount check (test_platform_podman6); it has no /tmp mount
NX_MOUNTINFO="$GSG_PROJECT/tests/fixtures/podman/mountinfo-podman-6.1.3.txt"
NX_CONTAINER="$GSG_PROJECT/tests/platform/ubuntu-container.sh"

# ^ invariant noexec_tmp_table OPTS FSTYPE = the podman 6 sample plus a /tmp line with per-mount options OPTS (field 6) and FSTYPE, in $SANDBOX/mi
noexec_tmp_table() {
    cp -- "$NX_MOUNTINFO" "$SANDBOX/mi" || return 1
    printf '2900 1 0:900 / /tmp %s shared:900 - %s tmpfs rw,size=65536k,mode=1777\n' "$1" "$2" >>"$SANDBOX/mi"
}

# ^ invariant mounts_expecting_noexec_tmp FILE runs the mount check after parse_args --expect-noexec-tmp, as a --noexec-tmp launcher starts it
mounts_expecting_noexec_tmp() {
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c "source \"\$1\" && parse_args --expect-noexec-tmp && isolation_stray_mounts \"\$2\"" _ "$NX_CONTAINER" "$1"
}

plain_mounts() {
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c "source \"\$1\" && isolation_stray_mounts \"\$2\"" _ "$NX_CONTAINER" "$1"
}

# ^ external podman --tmpfs /tmp:rw,nosuid,nodev,noexec,mode=1777 gives /tmp the per-mount options rw,nosuid,nodev,noexec,relatime on tmpfs (#101)
test_the_mount_check_accepts_only_the_requested_noexec_tmp() {
    local opts
    noexec_tmp_table rw,nosuid,nodev,noexec,relatime tmpfs || return 1
    mounts_expecting_noexec_tmp "$SANDBOX/mi"
    assert_rc 0 "the requested noexec tmpfs /tmp is accepted"
    assert_empty "$OUT" "nothing is named"
    plain_mounts "$SANDBOX/mi"
    assert_rc 1 "without the expectation /tmp stays outside the allow-list"
    assert_eq "$OUT" /tmp "and is named"
    noexec_tmp_table rw,nosuid,nodev,noexec,relatime xfs || return 1
    mounts_expecting_noexec_tmp "$SANDBOX/mi"
    assert_rc 1 "a /tmp of another fstype fails"
    assert_eq "$OUT" "/tmp (fstype xfs)" "and is named with its fstype"
    for opts in rw,nosuid,nodev,relatime rw,nodev,noexec,relatime rw,nosuid,noexec,relatime ro,nosuid,nodev,noexec,relatime; do
        noexec_tmp_table "$opts" tmpfs || return 1
        mounts_expecting_noexec_tmp "$SANDBOX/mi"
        assert_rc 1 "[$opts] is not the requested /tmp"
        assert_eq "$OUT" "/tmp (not mounted rw,nosuid,nodev,noexec)" "[$opts] is named"
    done
    noexec_tmp_table rw,nosuid,nodev,noexec,relatime tmpfs || return 1
    printf '2901 1 0:901 / /tmp rw,nosuid,nodev,noexec,relatime shared:901 - tmpfs tmpfs rw\n' >>"$SANDBOX/mi" || return 1
    mounts_expecting_noexec_tmp "$SANDBOX/mi"
    assert_rc 1 "a second /tmp fails"
    assert_eq "$OUT" "/tmp (mounted more than once)" "and is named"
}

# ^ invariant a --noexec-tmp run whose container never got the tmpfs fails => it cannot pass with an executable /tmp
test_the_noexec_mode_fails_when_the_container_has_no_tmp_mount() {
    mounts_expecting_noexec_tmp "$NX_MOUNTINFO"
    assert_rc 1 "the expected /tmp is missing"
    assert_eq "$OUT" "/tmp (missing: --expect-noexec-tmp needs one tmpfs /tmp mounted rw,nosuid,nodev,noexec)" "and is named"
    plain_mounts "$NX_MOUNTINFO"
    assert_rc 0 "without the expectation the same table passes"
}

# ^ invariant no_build_dir DIR runs no_build_dir_in of tests/platform/e2e-builddir.sh on DIR in a clean bash
no_build_dir() {
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c "source \"\$1\" && no_build_dir_in \"\$2\"" _ "$GSG_PROJECT/tests/platform/e2e-builddir.sh" "$1"
}

test_the_e2e_build_directory_check_fails_closed() {
    mkdir -p -- "$SANDBOX/bd" || return 1
    : >"$SANDBOX/bd/gsg-stage.x1" || return 1
    no_build_dir "$SANDBOX/bd"
    assert_rc 0 "a folder without a build directory passes"
    mkdir -- "$SANDBOX/bd/gsg-git-build.abc123" || return 1
    no_build_dir "$SANDBOX/bd"
    assert_rc 1 "a leftover build directory fails"
    no_build_dir "$SANDBOX/missing"
    assert_rc 1 "a missing folder fails, it proves nothing"
    if [ "$(id -u)" -ne 0 ]; then
        mkdir -p -- "$SANDBOX/locked" && chmod 000 "$SANDBOX/locked" || return 1
        no_build_dir "$SANDBOX/locked"
        assert_rc 1 "a folder that cannot be listed fails"
        chmod 700 "$SANDBOX/locked" || return 1
    fi
}

run_file_tests
