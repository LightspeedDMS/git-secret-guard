# shellcheck shell=bash disable=SC2153,SC2034

# ^ invariant a repository is at most 31 directories below a root => its .git entry is at find depth 32; the search stays bounded
GSG_DOCTOR_FIND_DEPTH=32
GSG_DOCTOR_MAX_ENTRIES=20000
GSG_DOCTOR_MAX_NOTES=20

DR_FIND=()
# ^ invariant DR_FIND_TREE[i] = the worktree label of DR_FIND[i], empty for the main checkout
DR_FIND_TREE=()
DR_REPO_BAD=0
DR_REPO_HEADER=0
DR_TREE_LABEL=""
declare -gA DR_SEEN=()

# ^ invariant every repo finding goes through here => severity is counted once, text is cleaned, a PROBLEM marks the repo as not covered
# ^ invariant DR_TREE_LABEL names the worktree of a finding => a repeat of the first checkout's finding is dropped, a different one gets the path
doctor_repo_finding() {
    local text="${2//[[:cntrl:]]/?}"
    local base_key current_key
    base_key=$'\t'"$1"$'\t'"$text"
    current_key="$DR_TREE_LABEL$base_key"
    if [[ -n ${DR_SEEN[$current_key]:-} ]]; then return 0; fi
    if [ -n "$DR_TREE_LABEL" ] && [[ -n ${DR_SEEN[$base_key]:-} ]]; then return 0; fi
    DR_SEEN[$current_key]=1
    if [ -n "$DR_TREE_LABEL" ]; then text="worktree ${DR_TREE_LABEL//[[:cntrl:]]/?}: $text"; fi
    case "$1" in
        PROBLEM)
            DR_PROBLEMS=$((DR_PROBLEMS + 1))
            DR_REPO_BAD=1
            ;;
        WARNING) DR_WARNINGS=$((DR_WARNINGS + 1)) ;;
    esac
    DR_FIND+=("$1"$'\t'"$text")
    DR_FIND_TREE+=("$DR_TREE_LABEL")
}

# ^ invariant sets REPLY = the file of a config origin; a relative file origin is relative to the repository the check runs in
# ^ external native Windows git prints absolute origins as file:C:/dir, relative ones resolve to /c/dir => one spelling, else a finding repeats per worktree
doctor_origin_text() {
    if [[ $1 == file:[A-Za-z]:/* ]] && gsg_is_windows; then
        REPLY="$(cygpath -u "${1#file:}")" && return 0
    fi
    case "$1" in
        file:/*) REPLY="${1#file:}" ;;
        file:*) REPLY="$PWD/${1#file:}" ;;
        *) REPLY="$1" ;;
    esac
}

# ^ why a check after rev-parse succeeds, not trust in rev-parse alone; git walks UP from an empty .git and answers for the parent repository
# ^ invariant rc 0 = $1 is the work tree git reports or its git dir is $1/.git; rc 1 writes the reason into rev.err for first_message
doctor_resolves_here() {
    local dir="$1" gitdir="$2" top here="$1"
    # ^ external native Windows git answers C:/dir with long names, find keeps the POSIX form (probed) => compared in the form of git
    if gsg_is_windows; then here="$(cygpath -m -l "$dir")" || here="$dir"; fi
    top="$("$GSG_GIT" -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top=""
    if [ "$top" = "$here" ] || [ "$gitdir" = "$here/.git" ]; then return 0; fi
    printf 'the .git entry here is not a git directory (git resolves it to %s)\n' "${top:-$gitdir}" >"$DR_WORK/rev.err"
    return 1
}

# ^ invariant rc 0 = every find stderr line (C locale) said Permission denied or Operation not permitted; a second find names the directories for DR_UNREADABLE
# ^ invariant rc 0 only when FILE holds a line and every line ends in a colon, a space and one of those two phrases
# ^ external macOS find says Operation not permitted for a folder its privacy protection blocks, Linux says Permission denied
doctor_only_permission_denied() {
    local line
    local -a lines=()
    mapfile -t lines <"$1" || return 1
    if [ "${#lines[@]}" -eq 0 ]; then return 1; fi
    for line in "${lines[@]}"; do
        if [[ $line != *": Permission denied" && $line != *": Operation not permitted" ]]; then return 1; fi
    done
}

# ^ external ~/Library holds system data and raises privacy prompts; ~/.Trash is hidden => GSG_DOCTOR_SKIP_DIRS skips it
GSG_DOCTOR_MAC_SKIP=(Library)
# ^ see lib/inspect/system_account.sh:acct_tcc_scope; only the system audit's account worker fills it (#189 Q6)
DR_TCC_SKIP=()

# ^ invariant both discovery finds skip node_modules and every hidden directory below a root except .git; a root is never pruned (-mindepth 1)
GSG_DOCTOR_SKIP_DIRS=(-name node_modules -type d -prune -o -name '.*' ! -name .git -type d -prune -o)

# ^ invariant 1 in doctor and its recheck, 2 in install's re-enable pass (the list only quiets a mount, #220); the system audit keeps 0 (#207)
DR_SKIP_ON=0
# ^ invariant DR_SKIPS[i] = "auto|listed TAB folder TAB fstype"; read once per process by doctor_skip_read
DR_SKIPS=()
DR_SKIP_READ=0
# ^ invariant one line saying why the skip list is not applied, empty when it is (or there is none)
DR_SKIP_WHY=""
# ^ invariant DR_SKIP_HIT[folder] = "auto|listed TAB fstype" for each skip below a root of this run; doctor_discover_reset empties it
declare -gA DR_SKIP_HIT=()
# ^ invariant empty = no time limit (doctor); else the SECONDS value discovery stops at (install's re-enable pass, #207)
DR_DEADLINE=""
# ^ invariant empty = DR_DEADLINE; else the earlier SECONDS value both discovery finds stop at, the rest is left to classify what they printed (#215)
DR_FIND_DEADLINE=""
DR_TIMED_OUT=0
DR_FIND_BOUND=()
GSG_DOCTOR_MOUNTS_MAX=5000
GSG_DOCTOR_SKIP_LINES_MAX=200

# ^ invariant REPLY = the user's skip list, one absolute folder per line; doctor skips each below a root, install's pass only quiets a mount (#220)
doctor_skip_file() { REPLY="${XDG_CONFIG_HOME:-$HOME/.config}/git-secret-guard/doctor-skip"; }

# ^ external FUSE (fuse.<name>, fuseblk), network, automount and host-share types; WSL 2 mounts the Windows drives as 9p, WSL 1 as drvfs
doctor_slow_fstype() {
    case "$1" in
        fuse | fuseblk | fuse.* | autofs | 9p | drvfs | cifs | smb3 | smbfs | nfs | nfs4 | sshfs | davfs | afs | ceph | glusterfs | lustre | vboxsf | virtiofs) return 0 ;;
    esac
    return 1
}

# ^ external mountinfo escapes space, tab, newline and backslash as \040 \011 \012 \134 => backslash last, a literal \040 in a name stays itself
doctor_mount_unescape() {
    REPLY="${1//\\040/ }"
    REPLY="${REPLY//\\011/$'\t'}"
    REPLY="${REPLY//\\012/$'\n'}"
    REPLY="${REPLY//\\134/\\}"
}

# ^ invariant adds an auto skip per FUSE or network mount (Linux and WSL); macOS and Windows have no mountinfo and skip none
# ^ external mountinfo fields 1-4 = mount id, parent id, major:minor, root => 4 skips reach field 5; the fstype follows the lone "-"
doctor_skip_mounts_read() {
    local src="${GSG_TEST_MOUNTINFO:-/proc/self/mountinfo}" line rest mp fstype i
    local -a lines=()
    if gsg_is_windows || brew_is_macos; then return 0; fi
    if [ -n "${GSG_TEST_MOUNTINFO:-}" ]; then
        printf '%s: TEST OVERRIDE active (GSG_TEST_MOUNTINFO=[%s]); the mounts are read from that file\n' "$GSG_NAME" "${src//[[:cntrl:]]/?}" >&2
    fi
    # ^ why -f, not -r alone; a FIFO given as the override would block the read (/proc/self/mountinfo is a regular file)
    if [ ! -f "$src" ] || [ ! -r "$src" ]; then return 0; fi
    { mapfile -t -n "$GSG_DOCTOR_MOUNTS_MAX" lines <"$src"; } 2>/dev/null || return 0
    for line in "${lines[@]}"; do
        if [[ $line != *' - '* ]]; then continue; fi
        rest="$line"
        for ((i = 0; i < 4; i++)); do rest="${rest#* }"; done
        mp="${rest%% *}"
        fstype="${line#* - }"
        fstype="${fstype%% *}"
        if ! doctor_slow_fstype "$fstype"; then continue; fi
        doctor_mount_unescape "$mp"
        DR_SKIPS+=("auto"$'\t'"$REPLY"$'\t'"$fstype")
    done
}

# ^ invariant an unreadable list, or one with a line other than an absolute folder, is not applied at all; DR_SKIP_WHY says why
# ^ why fail open to searching, not to skipping; a list half applied would hide repositories the user never named
doctor_skip_list_read() {
    local f line text home n=0
    local -a lines=() dirs=()
    doctor_skip_file
    f="$REPLY"
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then return 0; fi
    if [ ! -f "$f" ] || ! { mapfile -t -n "$((GSG_DOCTOR_SKIP_LINES_MAX + 1))" lines <"$f"; } 2>/dev/null; then
        DR_SKIP_WHY="the skip list $f cannot be read; it is not applied"
        return 0
    fi
    if [ "${#lines[@]}" -gt "$GSG_DOCTOR_SKIP_LINES_MAX" ]; then
        DR_SKIP_WHY="the skip list $f has more than $GSG_DOCTOR_SKIP_LINES_MAX lines; it is not applied"
        return 0
    fi
    for line in "${lines[@]}"; do
        n=$((n + 1))
        line="${line%$'\r'}"
        text="${line#"${line%%[![:space:]]*}"}"
        if [ -z "$text" ] || [[ $text == '#'* ]]; then continue; fi
        line="$text"
        # ^ why the real home, not $HOME; discovery compares against the real path of each root
        if [[ ${line:0:2} == \~/ ]]; then
            if [ -z "${home:-}" ]; then home="$(realpath -- "$HOME" 2>/dev/null)" || home="$HOME"; fi
            line="${home%/}/${line:2}"
        fi
        line="${line%"${line##*[!/]}"}"
        if [[ $line != /* ]] || [[ $line == *[[:cntrl:]]* ]]; then
            DR_SKIP_WHY="line $n of the skip list $f is not an absolute folder; the list is not applied"
            return 0
        fi
        dirs+=("$line")
    done
    for line in "${dirs[@]}"; do DR_SKIPS+=("listed"$'\t'"$line"$'\t'); done
}

# ^ invariant mode 2 keeps a listed entry only at exactly the folder of an auto mount => a listed parent of a mount does not silence it (#220)
doctor_skip_keep_mounts() {
    local entry rest
    local -a kept=()
    local -A mounts=()
    for entry in "${DR_SKIPS[@]}"; do
        rest="${entry#*$'\t'}"
        if [ "${entry%%$'\t'*}" = auto ]; then mounts[${rest%$'\t'*}]=1; fi
    done
    for entry in "${DR_SKIPS[@]}"; do
        rest="${entry#*$'\t'}"
        if [ "${entry%%$'\t'*}" = auto ] || [[ -n ${mounts[${rest%$'\t'*}]:-} ]]; then kept+=("$entry"); fi
    done
    DR_SKIPS=("${kept[@]}")
}

doctor_skip_read() {
    if [ "$DR_SKIP_READ" -eq 1 ]; then return 0; fi
    DR_SKIP_READ=1 DR_SKIPS=() DR_SKIP_WHY=""
    if [ "$DR_SKIP_ON" -eq 0 ]; then return 0; fi
    doctor_skip_list_read
    doctor_skip_mounts_read
    if [ "$DR_SKIP_ON" -eq 2 ]; then doctor_skip_keep_mounts; fi
}

# ^ invariant rc 0 = folder $2 lies below root $1 where find would reach it (not the root, no hidden or node_modules part, within the depth)
doctor_skip_below() {
    local root="${1%/}" rel part n=0
    if [[ $2 != "$root"/?* ]]; then return 1; fi
    rel="${2#"$root"/}"
    while [ -n "$rel" ]; do
        n=$((n + 1))
        part="${rel%%/*}"
        if [ -z "$part" ] || [ "$part" = node_modules ] || [[ $part == .* ]] || [ "$n" -gt "$GSG_DOCTOR_FIND_DEPTH" ]; then return 1; fi
        if [[ $rel == */* ]]; then rel="${rel#*/}"; else rel=""; fi
    done
}

# ^ external find -path matches with fnmatch => a backslash before each of \ * ? [ makes a folder name match only itself
doctor_find_literal() {
    REPLY="${1//\\/\\\\}"
    REPLY="${REPLY//\*/\\*}"
    REPLY="${REPLY//\?/\\?}"
    REPLY="${REPLY//\[/\\[}"
}

# ^ invariant appends to DR_PRUNE a -path prune per skip below root $1, none inside another skip; a listed skip wins over a mount
# ^ why -path, not -samefile; -samefile stats every entry against the mount, and a slow or hung mount is what is being avoided
doctor_skip_args() {
    local root="$1" entry rest kind path fstype other opath
    local -a below=()
    doctor_skip_read
    for entry in "${DR_SKIPS[@]}"; do
        rest="${entry#*$'\t'}"
        if doctor_skip_below "$root" "${rest%$'\t'*}"; then below+=("$entry"); fi
    done
    for entry in "${below[@]}"; do
        kind="${entry%%$'\t'*}" rest="${entry#*$'\t'}"
        path="${rest%$'\t'*}" fstype="${rest##*$'\t'}"
        for other in "${below[@]}"; do
            opath="${other#*$'\t'}" opath="${opath%$'\t'*}"
            if [[ $path == "$opath"/* ]]; then continue 2; fi
            if [ "$path" = "$opath" ] && [ "$kind" = auto ] && [ "${other%%$'\t'*}" = listed ]; then continue 2; fi
        done
        if [[ -z ${DR_SKIP_HIT[$path]:-} ]]; then DR_SKIP_HIT[$path]="$kind"$'\t'"$fstype"; fi
        doctor_find_literal "$path"
        DR_PRUNE+=(-path "$REPLY" -prune -o)
    done
}

# ^ invariant rc 0 = $1 lies in a folder this run skips (string compare only, no stat of a slow mount)
# ^ invariant the one skip test of discovery's callers; install's re-enable pass, the findings record and the recheck all ask it (#215)
doctor_skip_covers() {
    local path
    for path in "${!DR_SKIP_HIT[@]}"; do
        if [ "$1" = "$path" ] || [[ $1 == "$path"/* ]]; then return 0; fi
    done
    return 1
}

# ^ invariant fills DR_SKIP_HIT for each root of DR_ROOT_LIST with no search; a recheck judges recorded paths by the skips doctor applies
doctor_skip_hits() {
    local root
    for root in "${DR_ROOT_LIST[@]}"; do
        DR_PRUNE=()
        doctor_skip_args "$root"
    done
}

# ^ invariant drops each line of find's error file $1 naming exactly a skipped folder; rc 0 = one was dropped and none is left
# ^ why dropped, not an incomplete search; find -prune still stats the pruned folder, a dead FUSE mount fails it, the folder is skipped on purpose (#215)
# ^ external LC_ALL=C find quotes a plain path as find, colon, 'PATH', colon, MESSAGE; a path quoted any other way stays => the search stays incomplete
doctor_skip_errors() {
    local line path dropped=0
    local -a lines=() kept=()
    if [ "${#DR_SKIP_HIT[@]}" -eq 0 ]; then return 1; fi
    { mapfile -t lines <"$1"; } 2>/dev/null || return 1
    for line in "${lines[@]}"; do
        for path in "${!DR_SKIP_HIT[@]}"; do
            if [[ $line == "find: '$path': "* ]]; then
                dropped=$((dropped + 1))
                continue 2
            fi
        done
        kept+=("$line")
    done
    if [ "$dropped" -eq 0 ]; then return 1; fi
    if [ "${#kept[@]}" -eq 0 ]; then
        : >"$1" || return 1
        return 0
    fi
    printf '%s\n' "${kept[@]}" >"$1"
    return 1
}

# ^ invariant sets DR_FIND_BOUND = the timeout words for one discovery find, none without DR_DEADLINE; at least 1 s is left to a find
# ^ invariant a find stops at DR_FIND_DEADLINE when set; the second find of doctor_unreadable shares the first one's share (#215)
# ^ why --foreground, not a group of its own; find starts no child, and Ctrl-C must still reach it
doctor_find_bound() {
    local left
    DR_FIND_BOUND=()
    if [ -z "$DR_DEADLINE" ]; then return 0; fi
    left=$((${DR_FIND_DEADLINE:-$DR_DEADLINE} - SECONDS))
    if [ "$left" -lt 1 ]; then left=1; fi
    DR_FIND_BOUND=("$TIMEOUT_BIN" --foreground -k 5 "$left")
}

# ^ external timeout exits 124 when it stopped the command, 137 when the kill after the grace period did
doctor_find_timed_out() {
    [ "${#DR_FIND_BOUND[@]}" -gt 0 ] && { [ "$1" -eq 124 ] || [ "$1" -eq 137 ]; }
}

# ^ invariant rc 0 = file $1 is empty or ends in a NUL; a find stopped in the middle of a name leaves its last entry without one
doctor_ends_in_nul() {
    local last
    if [ ! -s "$1" ]; then return 0; fi
    last="$(tail -c 1 -- "$1" | od -An -tx1)" || return 1
    [ "${last//[[:space:]]/}" = 00 ]
}

# ^ invariant sets DR_PRUNE = find words skipping each existing $1/<name> of GSG_DOCTOR_MAC_SKIP and DR_TCC_SKIP; only a default macOS run gets any
# ^ invariant the skips of doctor_skip_args come first, for every root on every platform
# ^ why -samefile, not -path; a root holding a glob character would be read as a pattern, and a Library folder deeper down (Unity) must stay searched
doctor_prune_args() {
    local name
    DR_PRUNE=()
    doctor_skip_args "$1"
    if [ "$DR_DEFAULT_ROOTS" -ne 1 ] || ! brew_is_macos; then return 0; fi
    for name in "${GSG_DOCTOR_MAC_SKIP[@]}" "${DR_TCC_SKIP[@]}"; do
        if [ -d "$1/$name" ]; then DR_PRUNE+=(-samefile "$1/$name" -prune -o); fi
    done
}

# ^ why a second find, not parsing the messages; a path may hold quotes or a newline, NUL-separated names and the shell's own -r and -x tests name it exactly
# ^ external BSD find has no -readable or -executable; the same access(2) answers come from [ -r ] and [ -x ] on each directory find lists
# ^ invariant the second find stops one level above the first (a directory at the depth limit is never opened); any other failure keeps exit 2
doctor_unreadable() {
    local dir rc
    local -a dirs=() bad=()
    doctor_only_permission_denied "$DR_WORK/find.err" || return 1
    doctor_prune_args "$1"
    doctor_find_bound
    # ^ why a foreground command and a file, not mapfile < <(find ...); async children start with SIGINT ignored => find outlived Ctrl-C
    LC_ALL=C "${DR_FIND_BOUND[@]}" find "$1" -maxdepth "$((GSG_DOCTOR_FIND_DEPTH - 1))" -mindepth 1 "${DR_PRUNE[@]}" "${GSG_DOCTOR_SKIP_DIRS[@]}" -type d -print0 >"$DR_WORK/find2.out" 2>"$DR_WORK/find2.err"
    rc=$?
    if doctor_find_timed_out "$rc"; then
        DR_TIMED_OUT=1
        return 1
    fi
    if [ "$rc" -ne 0 ] && ! doctor_skip_errors "$DR_WORK/find2.err"; then doctor_only_permission_denied "$DR_WORK/find2.err" || return 1; fi
    if ! mapfile -d '' -t dirs <"$DR_WORK/find2.out"; then
        printf '%s: cannot read the directory list of %s\n' "$GSG_NAME" "$1" >&2
        return 1
    fi
    dirs+=("$1")
    for dir in "${dirs[@]}"; do
        if [ ! -r "$dir" ] || [ ! -x "$dir" ]; then bad+=("$dir"); fi
    done
    if [ "${#bad[@]}" -eq 0 ] || [ "${#bad[@]}" -gt "$GSG_DOCTOR_MAX_ENTRIES" ]; then return 1; fi
    for dir in "${bad[@]}"; do
        if [[ -z ${DR_BAD_SEEN[$dir]:-} ]]; then
            DR_BAD_SEEN[$dir]=1
            DR_UNREADABLE+=("$dir")
        fi
    done
}

# ^ invariant puts checkout $1 into DR_KEYS, DR_FIRST, DR_MAIN, DR_LINKED and DR_BROKEN by its git common dir; any other refusal is kept as broken
# ^ security git's own no-repository verdict => DR_NO_REPO, no finding; no commit can run there; LC_ALL=C => git's words are never translated
# ^ why two rev-parse calls, not one two-line answer; a directory name may hold a newline
doctor_classify_dir() {
    local dir="$1" gitdir common key
    if gitdir="$(LC_ALL=C "$GSG_GIT" -C "$dir" rev-parse --path-format=absolute --git-dir 2>"$DR_WORK/rev.err")" \
        && common="$(LC_ALL=C "$GSG_GIT" -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>"$DR_WORK/rev.err")" \
        && doctor_resolves_here "$dir" "$gitdir"; then
        key="$common"
    else
        first_message "$DR_WORK/rev.err"
        case "$REPLY" in
            "fatal: not a git repository"* | "fatal: invalid gitfile format:"* | "fatal: no path in gitfile:"* | \
                "fatal: gitfile does not point to a valid repository:"*)
                DR_NO_REPO+=("$dir")
                return 0
                ;;
        esac
        key="broken:$dir"
        DR_BROKEN[$key]="${REPLY:-git could not open it}"
        gitdir="" common=""
    fi
    if [[ -z ${DR_FIRST[$key]:-} ]]; then
        DR_KEYS+=("$key")
        DR_FIRST[$key]="$dir"
    fi
    if [ -z "$gitdir" ] || [ "$gitdir" = "$common" ]; then
        DR_MAIN[$key]="$dir"
    else
        DR_LINKED[$key]+="${DR_LINKED[$key]:+$'\n'}$dir"
    fi
}

doctor_discover_reset() {
    DR_KEYS=() DR_SORTED=() DR_UNREADABLE=() DR_NO_REPO=() DR_TIMED_OUT=0
    declare -gA DR_BAD_SEEN=() DR_SKIP_HIT=()
    declare -gA DR_FIRST=() DR_MAIN=() DR_LINKED=() DR_BROKEN=() DR_SHOW=() DR_KEY_OF=()
}

# ^ invariant fills DR_SHOW, DR_KEY_OF and DR_SORTED (shown paths, C-locale order) from the classified checkouts in DR_KEYS
doctor_finish_discovery() {
    local key show
    local -A key_of=()
    for key in "${DR_KEYS[@]}"; do
        if [[ -n ${DR_MAIN[$key]:-} ]]; then
            show="${DR_MAIN[$key]}"
        elif [ "${key##*/}" = .git ]; then
            show="${key%/.git}"
        else
            show="$key"
        fi
        DR_SHOW[$key]="$show"
        key_of[$show]="$key"
    done
    for show in "${!key_of[@]}"; do DR_KEY_OF[$show]="${key_of[$show]}"; done
    if [ "${#key_of[@]}" -gt 0 ]; then
        mapfile -d '' -t DR_SORTED < <(printf '%s\0' "${!key_of[@]}" | LC_ALL=C sort -z)
    fi
}

# ^ invariant fills DR_KEYS (one per git common dir) and DR_SORTED (shown paths in order); rc 1 = bound hit or read failed
# ^ invariant a linked worktree is grouped under its main repository by common dir; a repository git cannot open is kept unless git says it is none
# ^ invariant a find stopped by its deadline keeps every entry ending in a NUL; classification runs on to DR_DEADLINE, past the finds' share (#215)
doctor_discover() {
    local root entry dir found=0 rc
    local -a entries=()
    local -A seen=()
    doctor_discover_reset
    for root in "${DR_ROOT_LIST[@]}"; do
        doctor_prune_args "$root"
        doctor_find_bound
        # ^ why a foreground command and a file, not done < <(find ...); async children start with SIGINT ignored => find outlived Ctrl-C
        LC_ALL=C "${DR_FIND_BOUND[@]}" find "$root" -maxdepth "$GSG_DOCTOR_FIND_DEPTH" -mindepth 1 "${DR_PRUNE[@]}" "${GSG_DOCTOR_SKIP_DIRS[@]}" -name .git -prune -print0 >"$DR_WORK/find.out" 2>"$DR_WORK/find.err"
        rc=$?
        if doctor_find_timed_out "$rc"; then
            DR_TIMED_OUT=1
        elif [ "$rc" -ne 0 ] && { doctor_skip_errors "$DR_WORK/find.err" || doctor_unreadable "$root"; }; then
            rc=0
        fi
        if [ "$rc" -ne 0 ] && [ "$DR_TIMED_OUT" -ne 1 ]; then
            first_message "$DR_WORK/find.err"
            printf '%s: could not read everything under %s (find exit %s%s); narrow --roots or fix the permissions\n' \
                "$GSG_NAME" "$root" "$rc" "${REPLY:+: ${REPLY//[[:cntrl:]]/?}}" >&2
            return 1
        fi
        if ! mapfile -d '' -t entries <"$DR_WORK/find.out"; then
            printf '%s: cannot read the repository list of %s\n' "$GSG_NAME" "$root" >&2
            return 1
        fi
        if [ "$DR_TIMED_OUT" -eq 1 ] && [ "${#entries[@]}" -gt 0 ] && ! doctor_ends_in_nul "$DR_WORK/find.out"; then
            entries=("${entries[@]:0:${#entries[@]}-1}")
        fi
        for entry in "${entries[@]}"; do
            if [ -n "$DR_DEADLINE" ] && [ "$SECONDS" -ge "$DR_DEADLINE" ]; then
                DR_TIMED_OUT=1
                break
            fi
            found=$((found + 1))
            if [ "$found" -gt "$GSG_DOCTOR_MAX_ENTRIES" ]; then
                printf '%s: more than %s repositories or worktrees under the roots; narrow --roots\n' "$GSG_NAME" "$GSG_DOCTOR_MAX_ENTRIES" >&2
                return 1
            fi
            dir="${entry%/.git}"
            if [[ -n ${seen[$dir]:-} ]]; then continue; fi
            seen[$dir]=1
            doctor_classify_dir "$dir"
        done
        if [ "$DR_TIMED_OUT" -eq 1 ]; then
            printf '%s: the search for repositories under %s ran out of time; those it had not reached were not checked\n' "$GSG_NAME" "$root" >&2
            doctor_finish_discovery
            return 1
        fi
    done
    doctor_finish_discovery
}

# ^ external a config origin inside the repository is shown relative to it (file:.git/config), see doctor_origin_text
# ^ invariant fills DR_LISTED[event] = git's status (effective, disabled, event-disabled, absent) for each hook event; rc 1 = a PROBLEM was printed, stop
doctor_repo_hook_listing() {
    local event rc
    declare -gA DR_LISTED=()
    for event in "${GSG_HOOK_EVENTS[@]}"; do
        hooklist_read "$DR_WORK/hook.err" "$event"
        rc=$?
        if [ "$rc" -eq 2 ]; then
            doctor_repo_finding PROBLEM "hook not reached: the global hook config is incomplete (see machine section)"
            return 1
        fi
        if [ "$rc" -ne 0 ]; then
            doctor_repo_finding PROBLEM "cannot read the hooks git runs (git hook list $event exit $HL_RC${REPLY:+: $REPLY})"
            return 1
        fi
        DR_LISTED[$event]="$HL_STATUS"
    done
}

# ^ coupled reads the last_value, last_scope and last_origin maps of doctor_repo_hook (bash dynamic scope); arg = event, judged by DR_LISTED[event]
doctor_repo_hook_status() {
    local event="$1" status="${DR_LISTED[$1]}" key
    case "$status" in
        disabled | event-disabled)
            key=hook.git-secret-guard.enabled
            if [ "$status" = event-disabled ]; then key="hook.$event.enabled"; fi
            if [[ -n ${last_origin[$key]:-} ]]; then
                doctor_origin_text "${last_origin[$key]}"
                doctor_repo_finding PROBLEM "disabled in ${last_scope[$key]} config: $key=${last_value[$key]} ($REPLY); remove that key to cover this repository"
            else
                doctor_repo_finding PROBLEM "git hook list $event shows git-secret-guard as $status, and no config key says why"
            fi
            ;;
        effective) ;;
        *) doctor_repo_finding PROBLEM "git-secret-guard is not in 'git hook list $event'; no hook.git-secret-guard.event=$event reaches this repository" ;;
    esac
}

# ^ external a config origin inside the repository is shown relative to it (file:.git/config), see doctor_origin_text
doctor_repo_hook() {
    local rc i scope origin key want="$DR_HOOK_CMD" event
    local -A last_value=() last_scope=() last_origin=()
    doctor_repo_hook_listing || return 0
    hp_records config --show-scope --show-origin -z --get-regexp '^hook\.(git-secret-guard\.(enabled|command)|(pre-commit|commit-msg)\.enabled)$'
    rc=$?
    if [ "$rc" -gt 1 ]; then
        doctor_repo_finding PROBLEM "cannot read the hook config (git config exit $rc${GSG_HP_ERR:+: $GSG_HP_ERR})"
        return 0
    fi
    for ((i = 0; i + 2 < ${#GSG_HP_OUT[@]}; i += 3)); do
        scope="${GSG_HP_OUT[i]}"
        origin="${GSG_HP_OUT[i + 1]}"
        doctor_split_record "${GSG_HP_OUT[i + 2]}"
        last_value[$REC_KEY]="$REC_VALUE" last_scope[$REC_KEY]="$scope" last_origin[$REC_KEY]="$origin"
    done
    for event in "${GSG_HOOK_EVENTS[@]}"; do
        # ^ why skip a repeated disable, not print it twice; hook.git-secret-guard.enabled=false switches both events off and one finding says so
        if [ "$event" = commit-msg ] && [ "${DR_LISTED[commit-msg]}" = disabled ] && [ "${DR_LISTED[pre-commit]}" = disabled ]; then continue; fi
        doctor_repo_hook_status "$event"
    done
    key=hook.git-secret-guard.command
    if [[ -n ${last_scope[$key]:-} ]] && [ "${last_scope[$key]}" != global ] && [ "${last_value[$key]}" != "$want" ]; then
        doctor_origin_text "${last_origin[$key]}"
        doctor_repo_finding PROBLEM "command overridden in ${last_scope[$key]} config: $key ($REPLY); remove that key to run the installed hook"
    fi
}

# ^ invariant stderr of the shared hook code => findings; WARNING lines are warnings, the rest take severity $1; at most GSG_DOCTOR_MAX_NOTES shown
doctor_findings_from() {
    local severity="$1" line text n=0
    local -a lines=()
    mapfile -t -n "$((GSG_DOCTOR_MAX_NOTES + 1))" lines <"$2" || return 1
    for line in "${lines[@]}"; do
        n=$((n + 1))
        if [ "$n" -gt "$GSG_DOCTOR_MAX_NOTES" ]; then
            doctor_repo_finding "$severity" "more problems follow; fix these first and run doctor again"
            break
        fi
        text="${line#"$GSG_NAME: "}"
        if [[ $text == "WARNING: "* ]]; then
            doctor_repo_finding WARNING "${text#WARNING: }"
        else
            doctor_repo_finding "$severity" "$text"
        fi
    done
}

# ^ invariant a file the hook blocks on = PROBLEM here too; exempt_head_blob rc 1 = absent, 2 = git read error, 3 = not a regular file
doctor_repo_ignore() {
    local blob="$DR_WORK/ignore-head" rows rc
    exempt_head_blob "$GSG_IGNORE_FILE" "$blob"
    rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        3)
            doctor_repo_finding PROBLEM "$GSG_IGNORE_FILE at HEAD must be a regular file (a symlink or directory is refused); every commit in this repository is blocked"
            return 0
            ;;
        *)
            doctor_repo_finding PROBLEM "cannot read $GSG_IGNORE_FILE at HEAD (doctor never fetches a missing object${EXEMPT_GIT_ERR:+; git said: $EXEMPT_GIT_ERR}); every commit in this repository is blocked unless the file can be read"
            return 0
            ;;
    esac
    if ! rows="$(scan_ignore_parse "$blob" 2>"$DR_WORK/ignore.err")"; then
        doctor_findings_from PROBLEM "$DR_WORK/ignore.err"
        doctor_repo_finding PROBLEM "$GSG_IGNORE_FILE at HEAD is invalid; every commit in this repository is blocked until it is fixed (repair it with git commit --no-verify)"
        return 0
    fi
    if [ -z "$rows" ]; then return 0; fi
    GSG_EXCLUDES=()
    if ! exempt_warn_rows "$DR_WORK/probe" "$rows" 2>"$DR_WORK/warn.err"; then
        doctor_findings_from PROBLEM "$DR_WORK/warn.err"
        return 0
    fi
    doctor_findings_from WARNING "$DR_WORK/warn.err"
}

# ^ invariant preflight rc 0 = probe reported, 2 = built-in rules off, 3 = refused (hook skips it), 1 = other load failure; one work dir per repo
# ^ coupled with lib/scan/exempt.sh:_load_gitleaks_files; the same pre-flight and the same sentence
doctor_repo_betterleaks() {
    local conf="$DR_WORK/repo-gitleaks.toml" work="$DR_WORK/pf-$DR_REPO_TOTAL" rc limit
    exempt_head_blob .gitleaks.toml "$conf"
    rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        3)
            doctor_repo_finding PROBLEM ".gitleaks.toml at HEAD must be a regular file (a symlink or directory is refused); every commit in this repository is blocked"
            return 0
            ;;
        *)
            doctor_repo_finding PROBLEM "cannot read .gitleaks.toml at HEAD${EXEMPT_GIT_ERR:+ (git said: $EXEMPT_GIT_ERR)}; every commit in this repository is blocked"
            return 0
            ;;
    esac
    if [ "$DR_BETTERLEAKS_OK" -ne 1 ]; then
        doctor_repo_finding WARNING ".gitleaks.toml at HEAD was not checked: betterleaks or timeout is unusable (see the machine section)"
        return 0
    fi
    if ! mkdir -p -- "$work"; then
        doctor_repo_finding PROBLEM "cannot create a work directory to check .gitleaks.toml at HEAD"
        return 0
    fi
    # ^ why the smaller of the two limits, not SCAN_TIMEOUT_SECONDS alone; doctor visits every repository, the hook serves one commit
    limit="$SCAN_TIMEOUT_SECONDS"
    if [ "$DR_LIMIT" -lt "$limit" ]; then limit="$DR_LIMIT"; fi
    betterleaks_config_preflight "$conf" "$work" "$limit" 2>"$DR_WORK/pf.err"
    rc=$?
    case "$rc" in
        0) ;;
        2) doctor_repo_finding WARNING "$GSG_MSG_BUILTIN_RULES_OFF" ;;
        3)
            betterleaks_config_skipped_text "$REPLY"
            doctor_repo_finding WARNING "$REPLY"
            ;;
        *)
            first_message "$DR_WORK/pf.err"
            # ^ coupled with lib/scan/exempt.sh:betterleaks_config_preflight; its timeout sentence starts with "betterleaks did not finish loading"
            if [ "$limit" -lt "$SCAN_TIMEOUT_SECONDS" ] && [[ $REPLY == "betterleaks did not finish loading"* ]]; then
                doctor_repo_finding PROBLEM "betterleaks timed out after ${limit}s loading .gitleaks.toml at HEAD (doctor's limit; the hook allows ${SCAN_TIMEOUT_SECONDS}s), so doctor could not judge it"
            else
                doctor_findings_from PROBLEM "$DR_WORK/pf.err"
            fi
            ;;
    esac
}

# ^ external pre-commit install writes "File generated by pre-commit" as line 2 of its hook (pre-commit 4.3.0)
# ^ invariant info never changes the exit status; global and system core.hooksPath belong to the machine section
# ^ invariant $1 = the absolute git common dir, the discovery key of an openable repo
doctor_repo_info() {
    local common="$1" line i rc installed=0 scope origin
    local shim="$common/hooks/pre-commit"
    local -a head=()
    if [ -f .pre-commit-config.yaml ]; then
        if [ -f "$shim" ]; then
            mapfile -t -n 5 head <"$shim" || head=()
            for line in "${head[@]}"; do
                if [ "$line" = "# File generated by pre-commit: https://pre-commit.com" ]; then installed=1; fi
            done
        fi
        if [ "$installed" -eq 0 ]; then
            doctor_repo_finding info ".pre-commit-config.yaml is present but $shim is not the pre-commit framework's hook (pre-commit install not run)"
        fi
    fi
    hp_records config --show-scope --show-origin -z --get-regexp '^core\.hookspath$'
    rc=$?
    if [ "$rc" -gt 1 ]; then
        doctor_repo_finding PROBLEM "cannot read core.hooksPath (git config exit $rc${GSG_HP_ERR:+: $GSG_HP_ERR})"
        return 0
    fi
    for ((i = 0; i + 2 < ${#GSG_HP_OUT[@]}; i += 3)); do
        scope="${GSG_HP_OUT[i]}"
        origin="${GSG_HP_OUT[i + 1]}"
        if [ "$scope" = global ] || [ "$scope" = system ]; then continue; fi
        doctor_split_record "${GSG_HP_OUT[i + 2]}"
        doctor_origin_text "$origin"
        origin="$REPLY"
        trunc_text "$REC_VALUE" 120
        doctor_repo_finding info "core.hooksPath=$REPLY in $scope config ($origin); harmless, config hooks run whatever it says"
    done
}

# ^ why the hook check runs in every worktree, not only the main one; extensions.worktreeConfig gives each checkout a config.worktree layer
# ^ invariant the first checkout checked is reported plain, another one only when its answer differs; every iteration ends back in $1
doctor_check_worktrees() {
    local run="$1" key="$2" tree
    local -a trees=()
    doctor_repo_hook
    # ^ hazard any number of linked worktrees; a here-string of 64 KiB + 1 to 128 bytes hangs Git for Windows bash => split_lines
    if [[ -n ${DR_LINKED[$key]:-} ]]; then
        split_lines "${DR_LINKED[$key]}"
        trees=("${SPLIT_LINES[@]}")
    fi
    for tree in "${trees[@]}"; do
        if [ "$tree" = "$run" ]; then continue; fi
        DR_TREE_LABEL="$tree"
        if cd -- "$tree"; then
            doctor_repo_hook
        else
            doctor_repo_finding PROBLEM "cannot be entered, so its hook config was not checked"
        fi
        DR_TREE_LABEL=""
        cd -- "$run" || return 1
    done
}

doctor_check_repo() {
    local key="$1" run
    DR_FIND=() DR_FIND_TREE=() DR_SEEN=() DR_TREE_LABEL=""
    if [[ -n ${DR_BROKEN[$key]:-} ]]; then
        doctor_repo_finding PROBLEM "cannot be inspected: ${DR_BROKEN[$key]}"
        return 0
    fi
    run="${DR_MAIN[$key]:-${DR_FIRST[$key]}}"
    if ! cd -- "$run"; then
        doctor_repo_finding PROBLEM "cannot enter $run"
        return 0
    fi
    doctor_check_worktrees "$run" "$key" || {
        doctor_repo_finding PROBLEM "cannot return to $run"
        return 0
    }
    doctor_repo_ignore
    doctor_repo_betterleaks
    llm_doctor_repo
    doctor_repo_info "$key"
}

doctor_print_repo() {
    local show="$1" key="$2" f joined
    local -a trees=()
    printf '  %s\n' "${show//[[:cntrl:]]/?}"
    if [[ -n ${DR_LINKED[$key]:-} ]]; then
        split_lines "${DR_LINKED[$key]}"
        trees=("${SPLIT_LINES[@]}")
        printf -v joined '%s, ' "${trees[@]//[[:cntrl:]]/?}"
        printf '    worktrees: %s\n' "${joined%, }"
    fi
    for f in "${DR_FIND[@]}"; do
        ui_mark 1 "${f%%$'\t'*}"
        printf '    %s %s\n' "$REPLY" "${f#*$'\t'}"
    done
}

# ^ security each git call of the repository phase runs under timeout via a shim first on PATH and named by GSG_GIT => a hung repository becomes a finding
# ^ why a shim script, not a git() function; hp_records and the shared exempt.sh code call git by path and by name, and the hook must not learn about doctor
# ^ invariant the shim prints "timed out after Ns" on exit 124 or 137 and, when timeout or DOCTOR_TIMEOUT_SECONDS is unusable, runs no git at all (exit 125)
doctor_bound_git() {
    local real="$GSG_GIT" bindir shim why sb
    # ^ why the running bash in the shebang, not env bash; env takes the first bash on PATH => a stand-in answers for git in doctor (#31)
    # ^ external on Windows the hook's exec of a mixed path makes $BASH C:/Program Files/...; its POSIX form has no space
    sb="$(shebang_path "${BASH:-}")" || sb=""
    if [ -z "$sb" ]; then
        printf '%s: doctor cannot write its git shim: the form of the bash running it for a shebang line is unknown\n' "$GSG_NAME" >&2
        return 1
    fi
    if why="$(shebang_unusable "$sb")"; then
        printf '%s: doctor cannot write its git shim: the bash running it (%s) is not usable in a shebang line: a shebang cannot hold it (%s)\n' \
            "$GSG_NAME" "${sb//[^[:print:]]/?}" "$why" >&2
        return 1
    fi
    # ^ perf $1 (optional) = a probed folder still in GSG_EXEC_DIRS => no state dir checks, no probe, no second folder (install's re-enable pass)
    if [ -n "${1:-}" ]; then
        bindir="$1/gsg-doctor"
        # ^ security a new folder of mode 700 in a folder a program already ran from; an existing name or a failed mkdir runs no git
        gsg_exec_mkdir "$bindir" || {
            printf '%s: doctor cannot create its git shim folder %s\n' "$GSG_NAME" "${bindir//[[:cntrl:]]/?}" >&2
            return 1
        }
    else
        gsg_exec_dir gsg-doctor existing || return 1
        bindir="$REPLY"
    fi
    shim="$bindir/git"
    if [ "$DR_TIMEOUT_OK" -eq 1 ] && [ -n "$DR_LIMIT" ]; then
        # shellcheck disable=SC2016
        {
            printf '#!%s\n' "$sb"
            # ^ hazard --foreground here => a timed-out git leaves its own children running; test:test_a_timed_out_doctor_run_leaves_no_process_behind
            # ^ why no --foreground, not the hook adapters' choice; doctor never needs the tty and timeout's own group is signalled whole
            printf '%q -k 5 %q %q "$@"\n' "$TIMEOUT_BIN" "$DR_LIMIT" "$real"
            printf 'rc=$?\nif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then echo "timed out after %ss" >&2; fi\nexit "$rc"\n' "$DR_LIMIT"
        } >"$shim" || return 1
    else
        printf '#!%s\necho "git was not run: timeout or DOCTOR_TIMEOUT_SECONDS is unusable (see machine section)" >&2\nexit 125\n' "$sb" >"$shim" || return 1
    fi
    chmod 755 -- "$shim" || return 1
    GSG_GIT="$shim"
    export PATH="$bindir:$PATH"
}

# ^ invariant checks every repository in DR_SORTED, records its PROBLEMs for the findings file and prints those with findings (PROBLEMs only in recheck mode)
doctor_repo_loop() {
    local show key
    for show in "${DR_SORTED[@]}"; do
        key="${DR_KEY_OF[$show]}"
        DR_REPO_TOTAL=$((DR_REPO_TOTAL + 1))
        DR_REPO_BAD=0
        doctor_check_repo "$key"
        if [ "$DR_REPO_BAD" -eq 0 ]; then DR_REPO_COVERED=$((DR_REPO_COVERED + 1)); fi
        doctor_rec_collect "$show"
        if [ "$DR_RECHECK" -eq 1 ]; then doctor_keep_problems_only; fi
        if [ "${#DR_FIND[@]}" -eq 0 ]; then continue; fi
        if [ "$DR_REPO_HEADER" -eq 0 ]; then
            printf 'repos with findings:\n'
            DR_REPO_HEADER=1
        fi
        doctor_print_repo "$show" "$key"
    done
}

# ^ invariant CALLBACK level text per skip of this run, in C-locale order; a mount the user did not list is a WARNING, a listed folder is info
doctor_skip_lines() {
    local path hit file
    local -a paths=()
    doctor_skip_file
    file="$REPLY"
    if [ -n "$DR_SKIP_WHY" ]; then "$1" WARNING "$DR_SKIP_WHY"; fi
    if [ "${#DR_SKIP_HIT[@]}" -gt 0 ]; then
        mapfile -d '' -t paths < <(printf '%s\0' "${!DR_SKIP_HIT[@]}" | LC_ALL=C sort -z)
    fi
    for path in "${paths[@]}"; do
        hit="${DR_SKIP_HIT[$path]}"
        if [ "${hit%%$'\t'*}" = listed ]; then
            "$1" info "$path is skipped: it is listed in $file"
        else
            "$1" WARNING "$path is a ${hit#*$'\t'} mount (network or FUSE); repositories on it are not checked; list it in $file to skip it on purpose"
        fi
    done
}

doctor_repos() {
    local dir queued
    doctor_bound_git "" || return 1
    doctor_discover || return 1
    if [ "${#DR_SKIP_HIT[@]}" -gt 0 ] || [ -n "$DR_SKIP_WHY" ]; then
        printf 'skipped:\n'
        doctor_skip_lines doctor_machine_line
    fi
    if [ "${#DR_UNREADABLE[@]}" -gt 0 ]; then
        printf 'not searched:\n'
        queued="${#DR_REC_NEW[@]}"
        for dir in "${DR_UNREADABLE[@]}"; do
            doctor_machine_line PROBLEM "cannot read $dir; repositories below it are not checked"
        done
        # ^ why unreadable directories stay out of the record, not in it; only discovery finds one and a recheck never discovers
        DR_REC_NEW=("${DR_REC_NEW[@]:0:queued}")
    fi
    doctor_repo_loop
}
