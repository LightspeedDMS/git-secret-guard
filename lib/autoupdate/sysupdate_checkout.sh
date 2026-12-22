# shellcheck shell=bash

# ^ invariant D9 of #188 (design §3.4) = the root-owned checkout of update --system, judged by bash and ls alone, plus the git it runs there
# ^ security no git reads the checkout before sys_checkout_trusted passed; every later git is the isolated one of sys_checkout_git

SYS_CHECKOUT_CONFIG_MAX_LINES=40
SYS_CHECKOUT_CONFIG_MAX_BYTES=4096
# ^ invariant above this many packs one foreground repack merges them (review F1); fetches write one pack each under the unpack pins
SYS_CHECKOUT_MAX_PACKS=20
# ^ security each one redirects where git reads objects, refs or the work tree => none may exist below .git
SYS_CHECKOUT_FORBIDDEN=(commondir objects/info/alternates objects/info/http-alternates info/grafts shallow worktrees modules)
SYS_CHECKOUT_FETCH='+refs/heads/main:refs/remotes/origin/main'

# ^ invariant sys_checkout_config_ok CO URL; rc 0 = .git/config holds exactly the allowlisted keys, each once with its value; rc 1 sets REPLY, never a value
# ^ coupled the enrolment writes these keys through git config (#188 step A2); git init adds the four core keys (probe P8, byte-identical)
# ^ external Homebrew git init on macOS adds ignorecase (a case-insensitive volume) and precomposeunicode = true (#189 D2); optional, never required
sys_checkout_config_ok() {
    local f="$1/.git/config" url="$2" size text="" rest line sect="" key n=0
    local LC_ALL=C
    local -A want=([core.repositoryformatversion]=0 [core.filemode]=true [core.bare]=false [core.logallrefupdates]=true
        [remote.origin.url]="$url" [remote.origin.fetch]="$SYS_CHECKOUT_FETCH" [branch.main.remote]=origin [branch.main.merge]=refs/heads/main)
    local -A may=() seen=()
    # ^ security neither key names a program, path, URL, ref or hook => what git runs or fetches is unchanged; only git's own value passes
    if sys_is_darwin; then may=([core.ignorecase]=true [core.precomposeunicode]=true); fi
    # ^ external git init of Git for Windows writes filemode = false, symlinks = false and ignorecase = true (measured, 2.56; #190)
    if sys_is_windows; then want[core.filemode]=false may=([core.symlinks]=false [core.ignorecase]=true); fi
    if ! size="$(stat -c %s -- "$f")" || [ "$size" -gt "$SYS_CHECKOUT_CONFIG_MAX_BYTES" ]; then
        REPLY="$f is larger than $SYS_CHECKOUT_CONFIG_MAX_BYTES bytes or cannot be read"
        return 1
    fi
    # ^ external read returns 1 at the end of the file; a NUL byte is dropped by bash => a length differing from the size refuses
    { IFS= read -r -d '' -N "$SYS_CHECKOUT_CONFIG_MAX_BYTES" text <"$f"; } 2>/dev/null || :
    if [ "${#text}" -ne "$size" ]; then REPLY="$f cannot be read whole (a NUL byte?)"; return 1; fi
    rest="$text"
    while [ -n "$rest" ]; do
        n=$((n + 1))
        if [ "$n" -gt "$SYS_CHECKOUT_CONFIG_MAX_LINES" ]; then REPLY="$f has more than $SYS_CHECKOUT_CONFIG_MAX_LINES lines"; return 1; fi
        line="${rest%%$'\n'*}"
        if [ "$line" = "$rest" ]; then rest=""; else rest="${rest#*$'\n'}"; fi
        if [[ $line =~ ^\[([a-z]+)( \"([a-z]+)\")?\]$ ]]; then
            sect="${BASH_REMATCH[1]}${BASH_REMATCH[3]:+.${BASH_REMATCH[3]}}"
            case "$sect" in
                core | remote.origin | branch.main) continue ;;
            esac
        elif [[ $line =~ ^[[:blank:]]*([A-Za-z][A-Za-z0-9-]*)\ =\ (.*)$ ]]; then
            key="$sect.${BASH_REMATCH[1],,}"
            if [ -n "$sect" ] && [ -z "${seen[$key]+set}" ] && { { [ -n "${want[$key]+set}" ] && [ "${want[$key]}" = "${BASH_REMATCH[2]}" ]; } ||
                { [ -n "${may[$key]+set}" ] && [ "${may[$key]}" = "${BASH_REMATCH[2]}" ]; }; }; then
                seen[$key]=1
                continue
            fi
        fi
        REPLY="$f line $n is outside the allowlist"
        return 1
    done
    for key in "${!want[@]}"; do
        if [ -z "${seen[$key]+set}" ]; then REPLY="$f has no $key"; return 1; fi
    done
}

# ^ invariant sys_checkout_objects_ok CO; rc 0 = every entry below .git/objects is a regular file or folder of a trusted uid with no group or other write
# ^ why find with -quit, not the ls walk; packs and loose objects may grow past any entry bound, the output stays one line (review F1)
# ^ hazard find cannot see an ACL; only the owner (root) sets one, .git/objects itself is judged by ls with its ACL
sys_checkout_objects_ok() {
    local d="$1/.git/objects" u out
    local -a own=()
    for u in "${SYS_TRUSTED_UIDS[@]}"; do
        if [ "${#own[@]}" -gt 0 ]; then own+=(-o); fi
        own+=(-uid "$u")
    done
    if [ -z "${INSTALL_TIMEOUT_BIN:-}" ]; then REPLY="no timeout program to bound the walk of $d"; return 1; fi
    if ! out="$("$INSTALL_TIMEOUT_BIN" -k "$GSG_UPDATE_STEP_KILL_SECONDS" "$GSG_UPDATE_QUERY_SECONDS" find "$d" -xdev \
        \( ! \( "${own[@]}" \) -o -perm /022 -o -type l -o ! \( -type f -o -type d \) \) -print -quit 2>/dev/null)"; then
        REPLY="$d cannot be judged (find failed or timed out)"
        return 1
    fi
    if [ -n "$out" ]; then
        REPLY="an entry below $d is not owned by root, is writable by group or other, or is not a regular file or folder"
        return 1
    fi
}

# ^ invariant sys_checkout_trusted CO URL IDENTITY; rc 0 = D9 holds (design §3.4); rc 1 sets REPLY = the first reason in fixed words, no config value
# ^ order shape and the ls walk before the config read => the config is a judged regular file when bash opens it
sys_checkout_trusted() {
    local co="$1" url="$2" e name n=0 x
    local -a items=()
    if ! sys_path_protected "$co" dir; then return 1; fi
    if [ "$REPLY" != "$co" ]; then REPLY="$co is reached through a link ($REPLY)"; return 1; fi
    if ! sys_target_identity "$co" || [ "$REPLY" != "$3" ]; then REPLY="$co was replaced since the enrolment (another device and inode)"; return 1; fi
    if [ -L "$co/.git" ] || [ ! -d "$co/.git" ]; then REPLY="$co/.git is not a directory"; return 1; fi
    for x in "${SYS_CHECKOUT_FORBIDDEN[@]}"; do
        if [ -e "$co/.git/$x" ] || [ -L "$co/.git/$x" ]; then REPLY="$co/.git/$x exists; the checkout of the updater has none"; return 1; fi
    done
    if [ -s "$co/.git/info/attributes" ]; then REPLY="$co/.git/info/attributes is not empty"; return 1; fi
    for e in "$co"/* "$co"/.[!.]* "$co"/..?* "$co/.git"/* "$co/.git"/.[!.]* "$co/.git"/..?*; do
        if [ ! -e "$e" ] && [ ! -L "$e" ]; then continue; fi
        name="${e#"$co"/}"
        if [ "$name" = .git ] || [ "$name" = .git/objects ]; then continue; fi
        n=$((n + 1))
        if [ "$n" -gt "$SYS_MAX_TREE_ENTRIES" ]; then REPLY="$co holds more than $SYS_MAX_TREE_ENTRIES entries"; return 1; fi
        items+=("$name")
    done
    if sys_is_windows; then
        # ^ perf one walk of the whole checkout; the packs stay few (SYS_CHECKOUT_MAX_PACKS), far below the entry bound of the helper
        local -a top=(.git)
        for name in "${items[@]}"; do if [ "${name#.git/}" = "$name" ]; then top+=("$name"); fi; done
        win_protected tree "$co" "${top[@]}" || return 1
    else
        sys_entry_ok "$co/.git" d && sys_entry_ok "$co/.git/objects" d || return 1
        sys_items_protected "$co" "${items[@]}" || return 1
        sys_checkout_objects_ok "$co" || return 1
    fi
    sys_checkout_config_ok "$co" "$url" || return 1
    REPLY=""
}

# ^ invariant sys_checkout_git CO sets AU_GIT = the isolated git on checkout CO (design §3.4); rc 1 = SYS_EXEC_ENV or SYS_GIT not set, said
# ^ hazard no env -u after a NAME=VALUE (GNU env runs -u as the command, review F2); the clean start already ran env -i
# ^ security only https reaches origin; file:// only under the seam (root refuses the seam); no system or global config, hook, helper or attribute file
sys_checkout_git() {
    local -a seam=()
    if [ -z "${SYS_EXEC_ENV:-}" ] || [ -z "${SYS_GIT:-}" ]; then sys_say "the isolated git needs the judged env and git"; return 1; fi
    if sys_test_mode; then seam=(-c protocol.file.allow=always); fi
    # ^ why the unpack and gc pins, not git's defaults; a small fetch explodes into loose objects, gc --auto detaches into the cgroup kill (review F1)
    # shellcheck disable=SC2034 # AU_GIT is the global of lib/autoupdate/autoupdate.sh every git call of the cycle runs
    AU_GIT=("$SYS_EXEC_ENV" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0 GIT_ATTR_NOSYSTEM=1
        "$SYS_GIT" -c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always "${seam[@]}"
        -c credential.helper= -c submodule.recurse=false -c core.attributesFile=/dev/null -c tar.umask=0022
        -c fetch.unpackLimit=1 -c transfer.unpackLimit=1 -c gc.auto=0 -c gc.autoDetach=false -c maintenance.auto=false
        --no-optional-locks -C "$1")
}

# ^ invariant sys_checkout_repack CO; above SYS_CHECKOUT_MAX_PACKS packs one git repack -a -d -q in the foreground under the step limit
# ^ order under the lock, after a fetch, with AU_GIT from sys_checkout_git and the work dir of autoupdate_prepare; rc = the repack's, 0 below the bound
sys_checkout_repack() {
    local p n=0
    for p in "$1/.git/objects/pack"/*.pack; do
        if [ -e "$p" ]; then n=$((n + 1)); fi
    done
    if [ "$n" -le "$SYS_CHECKOUT_MAX_PACKS" ]; then return 0; fi
    autoupdate_git_bounded repack -a -d -q
}
