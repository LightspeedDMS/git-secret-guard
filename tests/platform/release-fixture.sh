# shellcheck shell=bash
# ^ coupled sourced by tests/platform/ubuntu.sh and tests/platform/mac-linux.sh; the container side is stage_release_tag of ubuntu-container.sh
# ^ coupled tests/autoupdate/test_signed_update.sh installs this release; its one definition
RELEASE_FIXTURE_TAG=v1.5.1
RELEASE_FIXTURE=""
# ^ invariant RELEASE_FIXTURE_ARGS = the container script's --release-tag argument, set only when release_fixture_add placed the tar
RELEASE_FIXTURE_ARGS=()

# ^ security a checkout file or directory of the fixture's name never enters the copy => the only .gsg-release-* entry in /src is the launcher's
# ^ invariant release_fixture_ls PROJECT = the copy's file list, NUL separated (git ls-files -co --exclude-standard) minus top-level .gsg-release-*
# ^ hazard GIT_LITERAL_PATHSPECS inherited => the magic pathspecs match nothing, the copy is empty; same unset as hooks/secret-scan
release_fixture_ls() {
    (
        unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
        git -C "$1" ls-files -z -co --exclude-standard -- ':(top,exclude,glob).gsg-release-*' ':(top,exclude,glob).gsg-release-*/**'
    )
}

# ^ security git archive of one tag, not a bundle or fetch => the release tree enters the copy and no commit or history does
# ^ invariant rc 0 = RELEASE_FIXTURE names the tar in COPY, or is empty after a warning (no tag); rc 1 = a message, RELEASE_FIXTURE empty
release_fixture_add() {
    local project="$1" copy="$2" who="$3" tag="$RELEASE_FIXTURE_TAG" name stage
    RELEASE_FIXTURE=""
    RELEASE_FIXTURE_ARGS=()
    # ^ coupled the vX.Y.Z rule of stage_release_tag and parse_args in ubuntu-container.sh; no / can reach the file name
    if [[ ! $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        printf '%s: %s is not a release tag name\n' "$who" "$tag" >&2
        return 1
    fi
    if ! git -C "$project" rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null; then
        printf '%s: no tag %s in this clone (fetch all tags); tests/autoupdate/test_signed_update.sh will fail in the container\n' "$who" "$tag" >&2
        return 0
    fi
    name=".gsg-release-$tag.tar"
    # ^ security a link at the name => a write there lands outside the copy; written in a fresh directory, moved only onto a free name
    if [ -e "$copy/$name" ] || [ -L "$copy/$name" ]; then
        printf '%s: %s already exists in the copy\n' "$who" "$name" >&2
        return 1
    fi
    stage="$(mktemp -d "$copy/.gsg-release-stage.XXXXXX")" || {
        printf '%s: cannot make a scratch directory in the copy\n' "$who" >&2
        return 1
    }
    if ! git -C "$project" archive --format=tar -o "$stage/$name" "refs/tags/$tag" || ! mv -- "$stage/$name" "$copy/$name" || ! rmdir -- "$stage"; then
        printf '%s: cannot archive the tag %s\n' "$who" "$tag" >&2
        rm -rf -- "$stage"
        return 1
    fi
    RELEASE_FIXTURE="$name"
    # shellcheck disable=SC2034 # read by the launchers that source this file (cmd of ubuntu.sh and mac-linux.sh)
    RELEASE_FIXTURE_ARGS=(--release-tag "$tag")
}

# ^ invariant prints the dry run's copy-release line (NAME commit ID, or none); rc 1 = the tar names no commit
release_fixture_report() {
    local copy="$1" who="$2" commit
    if [ -z "$RELEASE_FIXTURE" ]; then
        printf 'copy-release: none\n'
        return 0
    fi
    commit="$(git get-tar-commit-id <"$copy/$RELEASE_FIXTURE")" || {
        printf '%s: cannot read the commit id of %s\n' "$who" "$RELEASE_FIXTURE" >&2
        return 1
    }
    printf 'copy-release: %s commit %s\n' "$RELEASE_FIXTURE" "$commit"
}
