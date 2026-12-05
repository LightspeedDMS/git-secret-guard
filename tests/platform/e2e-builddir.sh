# shellcheck shell=bash
# ^ coupled sourced by apt-upgrade-e2e.sh and rpm-upgrade-e2e.sh; the build directory is gsg-git-build.* (lib/gitup/gitup_source.sh:gitup_source_prepare)

# ^ invariant no_build_dir_in DIR = rc 0 only when DIR is a folder this user can list and holds no gsg-git-build.* entry; a missing or unlistable DIR is rc 1
no_build_dir_in() {
    local e
    if [ ! -d "$1" ] || [ ! -r "$1" ] || [ ! -x "$1" ]; then return 1; fi
    for e in "$1"/gsg-git-build.*; do
        if [ -e "$e" ] || [ -L "$e" ]; then return 1; fi
    done
    return 0
}
