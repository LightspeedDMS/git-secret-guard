# shellcheck shell=bash
# ^ invariant the one reader of the hook lists for tests/project; the lists stay in lib/core/common.sh, no copy here

# ^ invariant hk_list ROOT libs|files prints GSG_HOOK_LIBS or GSG_HOOK_FILES of ROOT, one entry per line; rc 1 = common.sh unreadable or the list empty
# shellcheck disable=SC2016 # the child bash expands its own arguments
hk_list() {
    local out
    out="$(bash -c 'source "$1/lib/core/common.sh" || exit 2
        if [ "$2" = libs ]; then printf "%s\n" "${GSG_HOOK_LIBS[@]}"; else printf "%s\n" "${GSG_HOOK_FILES[@]}"; fi' _ "$1" "$2" </dev/null)" || return 1
    [ -n "$out" ] || return 1
    printf '%s\n' "$out"
}

# ^ invariant hk_entries ROOT prints both lists, libraries first; rc 1 = either list unreadable
hk_entries() {
    hk_list "$1" libs && hk_list "$1" files
}
