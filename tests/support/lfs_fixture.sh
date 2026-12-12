# shellcheck shell=bash
# ^ order sourced after tests/support/lib.sh; the Git LFS pointer fixture of tests/scan and tests/audit
# ^ external macOS has no sha256sum without the GNU keg, shasum comes with perl there; the tests accept either like the hook

# ^ invariant args = path (from the current folder, $REPO's top), content file; object under $REPO/.git/lfs, pointer at path, sets LFS_OID
lfs_store() {
    local path="$1" content="$2" dir line
    if command -v sha256sum >/dev/null 2>&1; then line="$(sha256sum -- "$content")"; else line="$(shasum -a 256 -- "$content")"; fi
    LFS_OID="${line%% *}"
    [[ $LFS_OID =~ ^[0-9a-f]{64}$ ]] || return 1
    dir="$REPO/.git/lfs/objects/${LFS_OID:0:2}/${LFS_OID:2:2}"
    mkdir -p -- "$dir" "$(dirname -- "$path")" || return 1
    cp -- "$content" "$dir/$LFS_OID" || return 1
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize %s\n' "$LFS_OID" "$(wc -c <"$content" | tr -d ' ')" >"$path"
}

# ^ invariant lfs_store plus git add of the pointer
lfs_stage() { lfs_store "$1" "$2" && gitx add -- "$1"; }
