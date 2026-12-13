# shellcheck shell=bash disable=SC2034 # the unit globals are read by lib/audit/*, the GSG_* inputs by lib/scan/extract.sh

# ^ invariant unit k = one source of added rows; commits 0..AUDIT_COMMITS-1 oldest first (topo order), staged next, work tree last
# ^ invariant AUDIT_UNIT_LABEL[k] = first, boundary (a shallow boundary commit), staged or work tree; docs/audit.md names the four
AUDIT_UNIT_ID=()
AUDIT_UNIT_LABEL=()
# ^ invariant AUDIT_UNIT_BASE[k], AUDIT_UNIT_TARGET[k], AUDIT_UNIT_MERGES[k] = the trees unit k was extracted from; AUDIT_UNIT_GAP[k] = 1 after its gap
AUDIT_UNIT_BASE=()
AUDIT_UNIT_TARGET=()
AUDIT_UNIT_MERGES=()
AUDIT_UNIT_GAP=()
AUDIT_COMMITS=0
AUDIT_ROOTS=0
AUDIT_WORKTREE=none
declare -gA AUDIT_NAME=()
declare -gA AUDIT_TREE=()
declare -gA AUDIT_BOUNDARY=()
AUDIT_FILE_UNIT=()
AUDIT_FILE_PATH=()
AUDIT_GAP_KIND=()
AUDIT_GAP_TEXT=()

# ^ invariant args = kind, text; kinds are the gap kinds of docs/audit.md; every gap makes the scan exit 3
audit_gap() {
    AUDIT_GAP_KIND+=("$1")
    AUDIT_GAP_TEXT+=("${2//[[:cntrl:]]/?}")
}

# ^ invariant rc 0 = cwd is the top (the git dir of a bare repository); rc 2 = no repository at the target, said on stderr; rc 1 = git failed
# ^ security repository-selection variables of the caller are unset => the target named, or the current directory, is the one scanned
audit_open_repo() {
    local target="$1" vars v bare
    vars="$(git rev-parse --local-env-vars)" || return 1
    split_lines "$vars"
    for v in "${SPLIT_LINES[@]}"; do
        if [ -n "$v" ]; then unset "$v"; fi
    done
    # ^ security after the unset loop (it lists GIT_NO_REPLACE_OBJECTS); a replace ref would hide a commit => exit 0; a lazy fetch = network
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
    if [ ! -d "$target" ] || ! cd -- "$target"; then
        printf '%s: scan: %s is not a directory\n' "$GSG_NAME" "${target//[[:cntrl:]]/?}" >&2
        return 2
    fi
    if ! bare="$(git rev-parse --is-bare-repository 2>/dev/null)"; then
        printf '%s: scan: %s is not in a git repository\n' "$GSG_NAME" "${target//[[:cntrl:]]/?}" >&2
        return 2
    fi
    AUDIT_GIT_DIR="$(git rev-parse --path-format=absolute --git-dir)" || return 1
    AUDIT_BARE=0 AUDIT_TOP=""
    if [ "$bare" = true ]; then
        AUDIT_BARE=1
        AUDIT_REPO_SHOWN="$AUDIT_GIT_DIR"
    else
        if ! AUDIT_TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || [ -z "$AUDIT_TOP" ]; then
            printf '%s: scan: run it in the work tree of the repository, not inside its git directory\n' "$GSG_NAME" >&2
            return 2
        fi
        AUDIT_TOP="$(gsg_posix_path "$AUDIT_TOP")" && cd -- "$AUDIT_TOP" || return 1
        AUDIT_REPO_SHOWN="$AUDIT_TOP"
    fi
    # ^ why hash-object, not a literal; the empty tree id differs between SHA-1 and SHA-256 repositories
    AUDIT_EMPTY_TREE="$(git hash-object -t tree --stdin </dev/null)" || return 1
    AUDIT_HAS_HEAD=0
    if git rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then AUDIT_HAS_HEAD=1; fi
}

# ^ security trees and blobs the scan makes (write-tree, add) go to a private object dir; the repository's own objects are read through an alternate
# ^ invariant exports GIT_OBJECT_DIRECTORY and GIT_ALTERNATE_OBJECT_DIRECTORIES for every later git call of this process; a quoted entry keeps ':' and ';' whole
audit_objects_init() {
    local objects quoted
    objects="$(git rev-parse --path-format=absolute --git-path objects)" || return 1
    mkdir -p -- "$1/objects" || return 1
    quoted="${objects//\\/\\\\}"
    quoted="${quoted//\"/\\\"}"
    export GIT_OBJECT_DIRECTORY="$1/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="\"$quoted\""
}

# ^ invariant args = work dir; fills the unit arrays; writes base/scan/u<k>/<path>, m<k> (message), p<k> (new names), base/identity/scan/i<k>
# ^ invariant rc 1 = git or a write failed and nothing can be trusted; a unit whose rows cannot be read is a gap and the walk goes on
audit_walk() {
    local w="$1" d
    AUDIT_WORK="$w"
    for d in base/scan base/identity/scan ext; do
        mkdir -p -- "$w/$d" || return 1
    done
    GSG_NO_INDEX="$w/no-index"
    _audit_history_gaps || return 1
    _audit_walk_commits || return 1
    _audit_walk_uncommitted
}

# ^ external a shallow clone lists its boundary commits in <git dir>/shallow and rev-list shows them without parents
_audit_history_gaps() {
    local shallow grafts id ids=""
    shallow="$(git rev-parse --git-path shallow)" && grafts="$(git rev-parse --git-path info/grafts)" || return 1
    if [ -f "$shallow" ]; then
        while IFS= read -r id || [ -n "$id" ]; do
            if [ -n "$id" ]; then
                AUDIT_BOUNDARY["$id"]=1
                ids+="${ids:+, }$id"
            fi
        done <"$shallow" || return 1
        audit_gap shallow "history before the boundary of this shallow clone (boundary commits: ${ids:-none listed})"
    fi
    if [ -e "$grafts" ]; then audit_gap grafts "grafted history ($grafts replaces the parents of some commits)"; fi
    return 0
}

_audit_walk_commits() {
    local w="$AUDIT_WORK" line c rest k=0
    local -a parents=() status=()
    git rev-list --all --topo-order --reverse --parents >"$w/rev-list" || return 1
    : >"$w/commits" || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        c="${line%% *}" rest="${line#"$c"}"
        AUDIT_UNIT_ID+=("$c")
        AUDIT_UNIT_LABEL+=(first)
        parents+=("${rest# }")
        if [ -n "${AUDIT_BOUNDARY[$c]:-}" ]; then
            AUDIT_UNIT_LABEL[k]=boundary
        elif [ -z "$rest" ]; then
            AUDIT_ROOTS=$((AUDIT_ROOTS + 1))
        fi
        printf '%s\n' "$c" >>"$w/commits" || return 1
        k=$((k + 1))
    done <"$w/rev-list" || return 1
    AUDIT_COMMITS="$k"
    if [ "$k" -eq 0 ]; then return 0; fi
    # ^ hazard bash read drops NUL => NUL becomes 0x01 before the batch is read and the sizes stay right
    git cat-file --batch <"$w/commits" | LC_ALL=C tr '\000' '\001' >"$w/commits.batch"
    status=("${PIPESTATUS[@]}")
    if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ]; then return 1; fi
    _audit_read_commits "$w/commits.batch" "${parents[@]}"
}

# ^ invariant args = batch file, the parent ids of each commit in walk order (space separated); reads exactly AUDIT_COMMITS objects
_audit_read_commits() {
    local -x LC_ALL=C
    local batch="$1" header size body k=0
    shift
    while [ "$k" -lt "$AUDIT_COMMITS" ] && IFS= read -r header; do
        [[ $header =~ ^[0-9a-f]+\ commit\ ([0-9]+)$ ]] || return 1
        size="${BASH_REMATCH[1]}" body=""
        if [ "$size" -gt 0 ]; then IFS= read -r -N "$size" body || return 1; fi
        IFS= read -r -N 1 _ || return 1
        _audit_commit_unit "$k" "$body" "${1:-}" || return 1
        shift
        k=$((k + 1))
    done <"$batch"
    [ "$k" -eq "$AUDIT_COMMITS" ]
}

# ^ invariant args = unit, commit object body, parent ids; first parent tree = base, the others = merge trees (an all-plus combined diff)
_audit_commit_unit() {
    local k="$1" body="$2" rest="$3" hdr msg="" line tree="" author="" committer="" p ptree base="" w="$AUDIT_WORK/base"
    local -a merge=()
    hdr="${body%%$'\n\n'*}"
    if [[ $body == *$'\n\n'* ]]; then msg="${body#*$'\n\n'}"; fi
    split_lines "$hdr"
    for line in "${SPLIT_LINES[@]}"; do
        case "$line" in
            "tree "*) tree="${line#tree }" ;;
            "author "*) author="${line#author }" ;;
            "committer "*) committer="${line#committer }" ;;
        esac
    done
    [ -n "$tree" ] || return 1
    AUDIT_TREE["${AUDIT_UNIT_ID[k]}"]="$tree"
    if [ -n "$msg" ]; then printf '%s' "$msg" >"$AUDIT_WORK/base/scan/m$k" || return 1; fi
    # ^ why the ident without its last two fields, not a regex; the hook scans "Name <email>" without the time and zone (git_identity_read)
    printf '%s\n%s\n' "${author% * *}" "${committer% * *}" >"$w/identity/scan/i$k" || return 1
    # ^ invariant each pass drops one parent id => at most as many passes as parents
    while [ -n "$rest" ]; do
        p="${rest%% *}"
        if [ "$p" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
        ptree="${AUDIT_TREE[$p]:-}"
        if [ -z "$ptree" ]; then ptree="$(git rev-parse --verify "$p^{tree}")" || return 1; fi
        if [ -z "$base" ]; then base="$ptree"; else merge+=("$ptree"); fi
    done
    _audit_extract_unit "$k" "${base:-$AUDIT_EMPTY_TREE}" "$tree" "${merge[@]}"
}

# ^ invariant prints what unit $1 is, for a gap text
_audit_unit_text() {
    case "${AUDIT_UNIT_LABEL[$1]}" in
        staged) printf 'the staged changes' ;;
        "work tree") printf 'the work tree' ;;
        *) printf 'commit %s' "${AUDIT_UNIT_ID[$1]}" ;;
    esac
}

# ^ why the hook's own diff, extraction and LFS swap, not a copy; what a commit adds is scanned exactly as the hook would scan it
# ^ invariant args = unit, base tree, target tree, merge parent trees; GSG_* are the globals of lib/scan/extract.sh, set per unit
_audit_extract_unit() {
    local k="$1" dir="$AUDIT_WORK/ext/u$1" files lines rc
    GSG_BASE_TREE="$2" GSG_STAGED_TREE="$3"
    GSG_MERGE_TREES=("${@:4}")
    AUDIT_UNIT_BASE[k]="$2" AUDIT_UNIT_TARGET[k]="$3" AUDIT_UNIT_MERGES[k]="${*:4}"
    if ! staged_diff | extract_added_lines "$dir" "$dir.counts"; then
        AUDIT_UNIT_GAP[k]=1
        audit_gap extraction "the added lines of $(_audit_unit_text "$k") could not be extracted"
        return 0
    fi
    { read -r files lines <"$dir.counts"; } 2>/dev/null && [[ $files =~ ^[0-9]+$ && $lines =~ ^[0-9]+$ ]] || return 1
    GSG_EXTRACT_FILES="$files" GSG_EXTRACT_LINES="$lines"
    if ! extract_lfs_objects "$dir" 2>"$dir.lfs"; then _audit_lfs_gaps "$k" "$dir.lfs" || return 1; fi
    REPLY="$(scan_tree_verdict "$dir")"
    rc=$?
    case "$rc" in
        0) mv -- "$dir" "$AUDIT_WORK/base/scan/u$k" && _audit_unit_files "$k" "$AUDIT_WORK/base/scan/u$k" "$dir.files" || return 1 ;;
        1) rm -rf -- "$dir" || return 1 ;;
        2)
            AUDIT_UNIT_GAP[k]=1
            audit_gap extraction "$(_audit_unit_text "$k"): $REPLY"
            ;;
        *) return 1 ;;
    esac
    _audit_unit_names "$k" "$dir.names"
}

# ^ security bash globs, no find (#25, a no-op one first on PATH listed nothing => every file unmapped); zero files after a verdict of one = rc 1
# ^ invariant appends unit $1 and the path below $2 of every regular file there to AUDIT_FILE_UNIT and AUDIT_FILE_PATH; $3 = a scratch list
_audit_unit_files() {
    local k="$1" root="$2" f n=0
    (
        shopt -s globstar dotglob nullglob || exit 1
        for f in "$root"/**; do
            if [ -f "$f" ] && [ ! -L "$f" ]; then printf '%s\0' "${f#"$root/"}" || exit 1; fi
        done
    ) >"$3" || return 1
    while IFS= read -r -d '' f; do
        AUDIT_FILE_UNIT+=("$k")
        AUDIT_FILE_PATH+=("$f")
        n=$((n + 1))
    done <"$3"
    [ "$n" -gt 0 ]
}

# ^ coupled lib/scan/extract.sh:_lfs_problem line = name, "Git LFS file", path, why => one gap per such line; git's own hints on stderr are skipped
_audit_lfs_gaps() {
    local k="$1" line n=0
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line != "$GSG_NAME: Git LFS file "* ]]; then continue; fi
        audit_gap lfs "${line#"$GSG_NAME: "} (in $(_audit_unit_text "$k"))"
        n=$((n + 1))
    done <"$2" || return 1
    if [ "$n" -eq 0 ]; then audit_gap lfs "the Git LFS objects of $(_audit_unit_text "$k") could not be checked"; fi
    return 0
}

# ^ invariant $2 = scratch for git's NUL list; line N of base/scan/p<k> holds the Nth new name with control characters as ?, AUDIT_NAME[k/N] holds it whole
_audit_unit_names() {
    local LC_ALL=C k="$1" names="$2" path="" n=0
    if ! staged_new_paths >"$names" 2>/dev/null; then
        AUDIT_UNIT_GAP[k]=1
        audit_gap extraction "the new path names of $(_audit_unit_text "$k") could not be read"
        return 0
    fi
    if [ ! -s "$names" ]; then return 0; fi
    while IFS= read -r -d '' path; do
        n=$((n + 1))
        AUDIT_NAME["$k/$n"]="$path"
        printf '%s\n' "${path//[[:cntrl:]]/?}" || return 1
    done <"$names" >"$AUDIT_WORK/base/scan/p$k" || return 1
    [ -z "$path" ]
}

# ^ invariant staged = HEAD (or the empty tree) -> index; work tree = index -> every unstaged and untracked file git add -A takes; a bare repository has neither
# ^ security both trees are written from private copies of the index into the private object dir => the index and the repository stay as they were
# ^ security attributes off for add (empty attribute source, no attributes file) => no committed filter or LFS clean runs, the work tree bytes are scanned
_audit_walk_uncommitted() {
    local w="$AUDIT_WORK" index head_tree="$AUDIT_EMPTY_TREE" staged_tree="$AUDIT_EMPTY_TREE" work_tree k="$AUDIT_COMMITS"
    if [ "$AUDIT_BARE" -eq 1 ]; then return 0; fi
    AUDIT_WORKTREE=scanned
    if [ "$AUDIT_HAS_HEAD" -eq 1 ]; then head_tree="$(git rev-parse --verify 'HEAD^{tree}')" || return 1; fi
    index="$(git rev-parse --path-format=absolute --git-path index)" || return 1
    index="$(gsg_posix_path "$index")" || return 1
    if [ -f "$index" ]; then
        cp -- "$index" "$w/index.staged" && cp -- "$index" "$w/index.work" || return 1
        if ! staged_tree="$(GIT_INDEX_FILE="$w/index.staged" git write-tree 2>/dev/null)"; then
            audit_gap uncommitted "the staged changes and the work tree (the index has unmerged entries; git write-tree failed)"
            return 0
        fi
    fi
    AUDIT_UNIT_ID+=(staged)
    AUDIT_UNIT_LABEL+=(staged)
    _audit_extract_unit "$k" "$head_tree" "$staged_tree" || return 1
    if ! GIT_INDEX_FILE="$w/index.work" git --attr-source="$AUDIT_EMPTY_TREE" -c core.attributesFile=/dev/null -c core.fsmonitor=false \
        add -A -- ':/' >/dev/null 2>"$w/add.err" || ! work_tree="$(GIT_INDEX_FILE="$w/index.work" git write-tree 2>>"$w/add.err")"; then
        first_message "$w/add.err"
        audit_gap uncommitted "the work tree (git add into a private index failed: ${REPLY:-no message})"
        return 0
    fi
    AUDIT_UNIT_ID+=(worktree)
    AUDIT_UNIT_LABEL+=("work tree")
    _audit_extract_unit "$((k + 1))" "$staged_tree" "$work_tree"
}
