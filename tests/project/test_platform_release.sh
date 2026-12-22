#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ external the Ubuntu podman launcher and its container scripts read /proc and run apt; they are Linux only and macOS and Windows have neither
if [ "$TEST_OS" = Darwin ] || [ "$TEST_IS_WINDOWS" -eq 1 ]; then FILE_SKIP_REASON="the Ubuntu podman launcher and container scripts read /proc and run apt, Linux only"; fi

UBUNTU_SH="$GSG_PROJECT/tests/platform/ubuntu.sh"

# ^ invariant release_proj = $SANDBOX/relproj with ubuntu.sh, v1.5.1 holding an executable and an eol=crlf .cmd, one commit after the tag
# ^ why an LF .cmd blob, not a CRLF one; git archive writes it CRLF => the round trip must give the LF blob back (the release's .cmd files)
release_proj() {
    local root="$SANDBOX/relproj"
    rm -rf -- "$root" && mkdir -p -- "$root/tests/platform" "$SANDBOX/tmp" && cp -- "$UBUNTU_SH" "$root/tests/platform/ubuntu.sh" \
        && cp -- "$GSG_PROJECT/tests/platform/release-fixture.sh" "$root/tests/platform/release-fixture.sh" || return 1
    printf '* text=auto eol=lf\n*.cmd text eol=crlf\n' >"$root/.gitattributes" && printf 'echo hi\n' >"$root/w.cmd" || return 1
    printf '#!/bin/sh\n' >"$root/run.sh" && chmod 755 "$root/run.sh" || return 1
    gitx -C "$root" init -q . && gitx -C "$root" add -A && gitx -C "$root" commit -q -m release && gitx -C "$root" tag -a v1.5.1 -m v1.5.1 || return 1
    printf 'later\n' >"$root/later.txt" && gitx -C "$root" add later.txt && gitx -C "$root" commit -q -m later
}

test_the_copy_holds_only_the_launchers_archive_of_the_release_tag_never_a_checkout_file_of_that_name() {
    local root="$SANDBOX/relproj"
    release_proj || return 1
    printf 'not the release\n' >"$root/.gsg-release-v1.5.1.tar" && printf 'left over\n' >"$root/.gsg-release-v9.9.9.tar" || return 1
    mkdir -p -- "$root/.gsg-release-notes.tar" && printf 'notes\n' >"$root/.gsg-release-notes.tar/readme.md" || return 1
    run_cap env -i HOME="$SANDBOX/home" PATH="/usr/local/bin:/usr/bin:/bin" TMPDIR="$SANDBOX/tmp" bash "$root/tests/platform/ubuntu.sh" --dry-run
    assert_rc 0 "dry run with the tag, checkout files and a directory of the fixture's name"
    assert_eq "$(grep -c '^copy-file: \.gsg-release-' <<<"$OUT")" 1 "one release file in the copy, nothing of the checkout's of that name"
    assert_contains "$OUT" "copy-release: .gsg-release-v1.5.1.tar commit $(gitx -C "$root" rev-parse 'v1.5.1^{commit}')" "the git archive of the tagged commit"
    assert_contains "$OUT" $'arg: --release-tag\narg: v1.5.1\n' "the launcher names the tag to the container script"
    run_cap env -i HOME="$SANDBOX/home" PATH="/usr/local/bin:/usr/bin:/bin" TMPDIR="$SANDBOX/tmp" GIT_LITERAL_PATHSPECS=1 \
        bash "$root/tests/platform/ubuntu.sh" --dry-run
    assert_rc 0 "dry run with GIT_LITERAL_PATHSPECS=1 inherited"
    assert_contains "$OUT" "copy-file: tests/platform/ubuntu.sh" "the copy is not emptied by a literal-pathspec environment"
    assert_eq "$(grep -c '^copy-file: \.gsg-release-' <<<"$OUT")" 1 "and the fixture's name is still excluded"
    gitx -C "$root" tag -d v1.5.1 >/dev/null || return 1
    run_cap env -i HOME="$SANDBOX/home" PATH="/usr/local/bin:/usr/bin:/bin" TMPDIR="$SANDBOX/tmp" bash "$root/tests/platform/ubuntu.sh" --dry-run
    assert_rc 0 "without the tag the run still starts; the suite test fails loudly in the container"
    assert_contains "$OUT" "copy-release: none" "no release tar"
    assert_not_contains "$OUT" "copy-file: .gsg-release-" "and the checkout's files of that name stay out"
    assert_not_contains "$OUT" "arg: --release-tag" "and no tag is announced"
    assert_contains "$ERR" "no tag v1.5.1" "the launcher says the tag is missing"
}

# ^ security a copied link at the fixture's name => a truncating write lands outside the copy; the helper refuses an occupied name
test_the_release_fixture_refuses_a_name_the_copy_already_holds_and_writes_nothing_through_a_link() {
    local copy="$SANDBOX/occupied"
    release_proj || return 1
    rm -rf -- "$copy" && mkdir -p -- "$copy" && printf 'keep\n' >"$SANDBOX/outside.txt" && ln -s "$SANDBOX/outside.txt" "$copy/.gsg-release-v1.5.1.tar" || return 1
    # shellcheck disable=SC2016 # the single-quoted text is the inner bash -c script; $1 to $3 expand there
    run_cap env -i HOME="$SANDBOX/home" PATH="/usr/local/bin:/usr/bin:/bin" bash -c 'source "$1"; printf "%s" "$RELEASE_FIXTURE_TAG"; release_fixture_add "$2" "$3" launcher' _ \
        "$GSG_PROJECT/tests/platform/release-fixture.sh" "$SANDBOX/relproj" "$copy"
    assert_eq "$OUT" v1.5.1 "the one definition of the release tag test_signed_update.sh installs"
    assert_rc 1 "an occupied name is refused"
    assert_contains "$ERR" "already exists" "and says why"
    assert_eq "$(cat "$SANDBOX/outside.txt")" keep "the link's target is untouched"
    assert_eq "$(find "$copy" -mindepth 1 | wc -l)" 1 "the link stays and no scratch directory is left"
}

# ^ invariant stage_release TAG = stage_release_tag of the container script on $SANDBOX/ck with TAG announced, commands under env -i and the suite's git env
stage_release() {
    # shellcheck disable=SC2016 # the single-quoted text is the inner bash -c script; $1 to $4 expand there
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c 'source "$1"; GIT_BIN="$2"; repo="$3"; shift 3; stage_release_tag "$repo" "$@"' _ \
        "$GSG_PROJECT/tests/platform/ubuntu-container.sh" "$GIT" "$SANDBOX/ck" "$1" env -i "${GSG_ENV[@]}"
}

test_stage_release_tag_makes_one_parentless_commit_of_the_release_tree_and_leaves_head_alone() {
    local ck="$SANDBOX/ck"
    release_proj || return 1
    mkdir -p -- "$ck" && printf 'k\n' >"$ck/keep.txt" && gitx -C "$ck" init -q . || return 1
    stage_release ""
    assert_rc 0 "no tag announced and no tar: nothing to do"
    assert_empty "$(gitx -C "$ck" for-each-ref)" "and no ref"
    gitx -C "$SANDBOX/relproj" archive --format=tar -o "$ck/.gsg-release-v1.5.1.tar" refs/tags/v1.5.1 || return 1
    stage_release v1.5.1
    assert_rc 0 "the tag is made"
    assert_eq "$(gitx -C "$ck" rev-parse 'v1.5.1^{tree}')" "$(gitx -C "$SANDBOX/relproj" rev-parse 'v1.5.1^{tree}')" "the exact release tree, .cmd and x bit included"
    assert_eq "$(gitx -C "$ck" rev-list --count v1.5.1)" 1 "one parentless commit: no history"
    assert_eq "$(gitx -C "$ck" for-each-ref --format='%(refname)')" refs/tags/v1.5.1 "the tag is the only ref"
    if gitx -C "$ck" rev-parse -q --verify HEAD >/dev/null; then fail "HEAD was moved"; fi
    assert_empty "$(gitx -C "$ck" ls-files --cached)" "the index is empty"
    assert_eq "$(gitx -C "$ck" ls-files -o --exclude-standard)" keep.txt "the work tree is as it was and the tar is gone"
    assert_empty "$(find "$ck/.git" -maxdepth 1 -name 'gsg-release*')" "no scratch tree or index is left"
}

test_stage_release_tag_fails_unless_the_launcher_announced_exactly_its_one_regular_tar() {
    local ck="$SANDBOX/ck" good="$SANDBOX/good.tar" name tag want
    release_proj || return 1
    gitx -C "$SANDBOX/relproj" archive --format=tar -o "$good" refs/tags/v1.5.1 || return 1
    for name in two badname broken unannounced missing other link; do
        rm -rf -- "$ck" && mkdir -p -- "$ck" && gitx -C "$ck" init -q . || return 1
        tag=v1.5.1
        case "$name" in
            two) cp -- "$good" "$ck/.gsg-release-v1.5.1.tar" && cp -- "$good" "$ck/.gsg-release-v1.5.2.tar" && want="more than one release tar" ;;
            badname) tag=latest && cp -- "$good" "$ck/.gsg-release-latest.tar" && want="not a release tag name" ;;
            broken) printf 'not a tar\n' >"$ck/.gsg-release-v1.5.1.tar" && want="cannot unpack" ;;
            unannounced) tag="" && cp -- "$good" "$ck/.gsg-release-v1.5.1.tar" && want="the launcher did not announce" ;;
            missing) want="no release tar" ;;
            other) cp -- "$good" "$ck/.gsg-release-v1.5.2.tar" && want="is not the regular file .gsg-release-v1.5.1.tar" ;;
            link) ln -s "$good" "$ck/.gsg-release-v1.5.1.tar" && want="is not the regular file .gsg-release-v1.5.1.tar" ;;
        esac || return 1
        stage_release "$tag"
        assert_rc 1 "[$name] fails"
        assert_contains "$ERR" "$want" "[$name] and says why"
        assert_empty "$(gitx -C "$ck" for-each-ref)" "[$name] and makes no tag"
        assert_empty "$(find "$ck" -maxdepth 1 -name '.gsg-release-*')" "[$name] and leaves no tar"
    done
    assert_file "$good" "a link's target is not removed"
}

# ^ why install's own HEAD check, not a rev-parse of the test; what install refuses in a checkout decides here (#203)
test_the_staged_checkout_is_one_commit_of_the_copys_files_that_install_can_read() {
    local ck="$SANDBOX/staged" files
    local -a runas=(env -i "${GSG_ENV[@]}")
    release_proj || return 1
    mkdir -p -- "$ck/lib" "$SANDBOX/irk" && printf 'k\n' >"$ck/lib/keep.sh" && printf '*.log\n' >"$ck/.gitignore" && printf 'l\n' >"$ck/kept.log" || return 1
    files="$(cd -- "$ck" && find . -type f -printf '%P\n' | LC_ALL=C sort)" || return 1
    gitx -C "$SANDBOX/relproj" archive --format=tar -o "$ck/.gsg-release-v1.5.1.tar" refs/tags/v1.5.1 || return 1
    # shellcheck disable=SC2016 # the single-quoted text is the inner bash -c script; $1 to $5 and the RUNAS words expand there
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c 'source "$1"
        source "$5/install/install_release_key.sh" && source "$5/autoupdate/autoupdate.sh" || exit 9
        GIT_BIN="$2" GSG_GIT="$2" GSG_ROOT="$3" IRK_DIR="$4" INSTALL_TIMEOUT_BIN="$(type -P timeout)"; shift 5
        stage_repository "$GSG_ROOT" v1.5.1 "$@" && install_release_key_tag_judge && printf "%s" "$IRK_WHY"' _ \
        "$GSG_PROJECT/tests/platform/ubuntu-container.sh" "$GIT" "$ck" "$SANDBOX/irk" "$GSG_PROJECT/lib" "${runas[@]}"
    assert_rc 0 "install can read the staged repository (stderr: $ERR)"
    assert_eq "$OUT" "HEAD is not at a release tag" "the release tag is not at HEAD"
    assert_eq "$(gitx -C "$ck" rev-list --count HEAD)" 1 "one parentless commit: no history"
    assert_eq "$(gitx -C "$ck" ls-tree -r --name-only HEAD | LC_ALL=C sort)" "$files" "every file of the copy, an ignored one too, and no release tar"
    assert_empty "$(gitx -C "$ck" status --porcelain)" "nothing is left uncommitted"
}

# ^ invariant parse_release ARG... = parse_args of the container script in a clean bash; prints RELEASE_TAG; RC, OUT and ERR as run_cap leaves them
parse_release() {
    # shellcheck disable=SC2016 # the single-quoted text is the inner bash -c script; $1 and $@ expand there
    run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c 'source "$1"; shift; parse_args "$@"; printf "%s" "$RELEASE_TAG"' _ \
        "$GSG_PROJECT/tests/platform/ubuntu-container.sh" "$@"
}

test_the_container_script_takes_release_tag_only_as_vx_y_z() {
    parse_release --release-tag v1.5.1
    assert_rc 0 "a vX.Y.Z tag is taken"
    assert_eq "$OUT" v1.5.1 "and recorded"
    parse_release --release-tag latest
    assert_rc 2 "a name off vX.Y.Z is refused"
    parse_release --release-tag ""
    assert_rc 2 "an empty value is refused"
    parse_release --release-tag
    assert_rc 2 "a missing value is refused"
}

test_the_container_suite_job_checks_out_all_tags_and_the_workflow_runs_on_dispatch_only() {
    local wf="$GSG_PROJECT/.github/workflows/platforms.yml"
    assert_file "$wf" "the platforms workflow"
    assert_eq "$(awk '/^  containers-suite:$/ { j = 1; next } /^  [a-z]/ { j = 0 } j && /^ +fetch-depth: 0$/' "$wf" | wc -l)" 1 \
        "containers-suite checks out all history and tags (the launcher archives v1.5.1 from them)"
    assert_eq "$(awk '/^on:$/ { o = 1; next } /^[a-z]/ { o = 0 } o && /^  [a-z_]+:/' "$wf")" "  workflow_dispatch:" "the only trigger is workflow_dispatch"
}

# ^ invariant #189 O1; the real --system lifecycle on an arm64 Mac, as root, its logs uploaded even after a failure
# ^ invariant one path; a branch dispatch enrols the LaunchDaemon from a sandbox release served on localhost (round 3), no tag ref needed
test_the_macos_system_job_runs_the_e2e_as_root_on_arm64_and_uploads_its_logs() {
    local wf="$GSG_PROJECT/.github/workflows/platforms.yml" job
    job="$(awk '/^  macos-system:$/ { j = 1; print; next } /^  [a-z]/ { j = 0 } j' "$wf")"
    assert_contains "$job" "    runs-on: macos-15" "an arm64 macOS runner"
    assert_contains "$job" "    if: inputs.only != 'unit'" "skipped by the quick unit run"
    assert_contains "$job" "sudo \"\$(brew --prefix)/bin/bash\" tests/platform/macos-system-e2e.sh --logs \"\$RUNNER_TEMP/logs\" 2>&1" "the e2e runs as root"
    assert_not_contains "$job" "ref_type" "the same steps on a branch and a tag"
    assert_contains "$job" "        if: always()" "the artifact is uploaded after a failure too"
    run_cap env -i PATH="$TEST_BASE_PATH" bash "$GSG_PROJECT/tests/platform/macos-system-e2e.sh" --logs "$SANDBOX/mlogs"
    assert_rc 2 "refused off macOS or without root"
    if [ -e "$SANDBOX/mlogs" ]; then fail "a refused run made its log folder"; fi
}

# ^ invariant #190; the real --system lifecycle on a disposable Windows runner, elevated; the script makes accounts and tasks => refused anywhere else
test_the_windows_system_job_runs_the_e2e_and_uploads_its_logs() {
    local wf="$GSG_PROJECT/.github/workflows/platforms.yml" job
    job="$(awk '/^  windows-system:$/ { j = 1; print; next } /^  [a-z]/ { j = 0 } j' "$wf")"
    assert_contains "$job" "    runs-on: windows-2025" "a Windows Server 2025 runner"
    assert_contains "$job" "    if: inputs.only != 'unit'" "skipped by the quick unit run"
    assert_contains "$job" "tests/platform/windows-system-e2e.sh --logs ci-logs" "the e2e runs"
    assert_contains "$job" "2>&1 | tee ci-logs/launcher.log" "the launcher log goes into the logs folder, not the checkout the e2e copies"
    assert_contains "$job" "        if: always()" "the artifact is uploaded after a failure too"
    run_cap env -i PATH="$TEST_BASE_PATH" bash "$GSG_PROJECT/tests/platform/windows-system-e2e.sh" --logs "$SANDBOX/wlogs"
    assert_rc 2 "refused outside a GitHub runner"
    if [ -e "$SANDBOX/wlogs" ]; then fail "a refused run made its log folder"; fi
}

# ^ hazard no ssh-keygen in the image => every test of test_signed_update.sh skips in the container, the v1.5.1 one too
test_the_prepare_phase_installs_ssh_keygen_for_the_signed_release_tests() {
    local id
    for id in ubuntu debian; do
        printf 'ID=%s\nVERSION_ID="13"\n' "$id" >"$SANDBOX/osr-$id"
        # shellcheck disable=SC2016 # the single-quoted text is the inner bash -c script; $1 and $2 expand there
        run_cap env -i PATH="/usr/local/bin:/usr/bin:/bin" bash -c 'source "$1"; OS_RELEASE="$2"; apt_prerequisites' _ \
            "$GSG_PROJECT/tests/platform/ubuntu-container.sh" "$SANDBOX/osr-$id"
        assert_rc 0 "[$id] the package list"
        assert_contains "$(printf '\n%s\n' "$OUT")" $'\nopenssh-client\n' "[$id] openssh-client (ssh-keygen) is in the list"
    done
}

run_file_tests
