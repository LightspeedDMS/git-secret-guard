#!/usr/bin/env bash
# ^ invariant noexec_dir_or_skip sets NOEXEC_DIR to a writable folder where a copied program cannot run, or skips the test with the reason
# ^ see doc:docs/platform-testing.md#a-temp-folder-mounted-noexec
# ^ security a GSG_TEST_NOEXEC_DIR still running programs fails the test => a CI mount gone wrong never passes as covered

NOEXEC_DIR="" NOEXEC_ACL=""

# ^ invariant rc 0 when a copy of a harmless system program fails to exec from the folder ($1) with 126; the copy is always removed
# ^ why 126 only, not any failure; a multi-call true (busybox, coreutils-single) renamed exits 1 and would pass an exec-capable folder
noexec_refuses_exec() {
    local src probe rc=0
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        src="$TEST_SYSTEM32/whoami.exe" probe="$1/gsg-noexec-probe.exe"
    else
        src="$(type -P true)" probe="$1/gsg-noexec-probe"
    fi
    [ -n "$src" ] && cp -- "$src" "$probe" && chmod 755 "$probe" || return 2
    "$probe" >/dev/null 2>&1 || rc=$?
    rm -f -- "$probe" || return 2
    [ "$rc" -eq 126 ]
}

# ^ invariant prints the first writable mount point marked noexec, from /proc/self/mountinfo (field 5 the mount point, field 6 its options)
noexec_find_mount() {
    local mp opts
    [ -r /proc/self/mountinfo ] || return 1
    while read -r _ _ _ _ mp opts _; do
        case ",$opts," in *,noexec,*) ;; *) continue ;; esac
        case ",$opts," in *,rw,*) ;; *) continue ;; esac
        # ^ why skip /tmp, not use it; the tests put the state dir in this folder, and install never runs from a state dir inside /tmp
        case "$mp" in /proc* | /sys* | /dev* | /run/credentials* | /run/user | /tmp | /tmp/*) continue ;; esac
        if [ -d "$mp" ] && [ -w "$mp" ] && [ -k "$mp" ]; then
            printf '%s' "$mp"
            return 0
        fi
    done </proc/self/mountinfo
    return 1
}

# ^ invariant noexec_left DIR [GLOB] prints the count of entries of DIR matching GLOB (default all, dot ones too); empty GLOB or unreadable DIR = fail
# ^ why globs with a checked folder, not find 2>/dev/null | wc -l; an unreadable folder holding a leftover counted as an empty one
noexec_left() {
    local dir="$1" n=0 pat e
    local -a pats=('*' '.[!.]*' '..?*')
    if [ $# -ge 2 ]; then pats=("$2"); fi
    if [ -z "${pats[0]}" ] || [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
        fail "cannot list [${pats[0]}] in $dir: an empty pattern or not a readable folder"
        return 1
    fi
    for pat in "${pats[@]}"; do
        for e in "$dir"/$pat; do
            if [ -e "$e" ] || [ -L "$e" ]; then n=$((n + 1)); fi
        done
    done
    printf '%s' "$n"
}

# ^ external MSYS turns a /switch into a path ("C:/Program Files/Git/deny") => icacls runs with MSYS2_ARG_CONV_EXCL='*', NOEXEC_ACL is already cygpath -w
noexec_cleanup() {
    if [ -n "$NOEXEC_ACL" ]; then MSYS2_ARG_CONV_EXCL='*' icacls "$NOEXEC_ACL" /remove:d '*S-1-1-0' >/dev/null 2>&1; fi
    if [ -n "$NOEXEC_DIR" ] && [ "${NOEXEC_DIR#/}" != "$NOEXEC_DIR" ] && [ -d "$NOEXEC_DIR" ]; then rm -rf -- "$NOEXEC_DIR"; fi
}

# ^ order the cleanup trap is set before the folder exists => a skip or a failure still removes it
# ^ external Windows has no noexec mount; an inherited deny of execute for Everyone blocks an .exe the way AppLocker does, a #! script still runs
noexec_dir_or_skip() {
    local base rc=0
    trap noexec_cleanup EXIT
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        NOEXEC_DIR="$SANDBOX/noexec"
        mkdir -p -- "$NOEXEC_DIR" || return 1
        NOEXEC_ACL="$(cygpath -w "$NOEXEC_DIR")" || return 1
        MSYS2_ARG_CONV_EXCL='*' icacls "$NOEXEC_ACL" /deny '*S-1-1-0:(OI)(X)' >/dev/null || { fail "icacls cannot deny execute on $NOEXEC_DIR"; return 1; }
    else
        base="${GSG_TEST_NOEXEC_DIR:-}"
        if [ -z "$base" ]; then
            base="$(noexec_find_mount)" || skip_test "no writable noexec mount on this machine; set GSG_TEST_NOEXEC_DIR to one"
        fi
        NOEXEC_DIR="$(mktemp -d "$base/gsg-noexec.XXXXXX")" || { fail "cannot create a folder in $base"; return 1; }
    fi
    noexec_refuses_exec "$NOEXEC_DIR" || rc=$?
    if [ "$rc" -eq 0 ]; then return 0; fi
    if [ "$rc" -eq 1 ] && [ "$TEST_IS_WINDOWS" -ne 1 ] && [ -z "${GSG_TEST_NOEXEC_DIR:-}" ]; then
        skip_test "the noexec mount $base still runs programs here"
    fi
    fail "a program still runs from $NOEXEC_DIR (probe status $rc)"
    return 1
}
