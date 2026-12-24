# shellcheck shell=bash

# ^ invariant record = line 1 GSG_REEN_MAGIC; each later line = "re-enabled TAB text" or "WARNING TAB text"; every install replaces it (#148)
GSG_REEN_MAGIC="git-secret-guard re-enable record 1"
GSG_REEN_MAX_LINES=2000
GSG_REEN_TEXT_MAX=600
# ^ coupled tests/install/test_install_reenable.sh:REEN_KEYS; git matches the canonical lower-case key, the subsection keeps its case
GSG_REEN_KEYS_RE='^(hook\.(git-secret-guard|pre-commit|commit-msg)\.enabled|gsg\.llmscan)$'
# ^ invariant the pass's own time limit, well below the update child's GSG_UPDATE_INSTALL_SECONDS => a slow search never kills the install (#207)
GSG_REEN_SECONDS=600
REEN_BUDGET="$GSG_REEN_SECONDS"

REEN_LINES=()
REEN_TMP=""
REEN_WRITE_ERR=""
REEN_DID="" REEN_NOT=""
REEN_HOME=""
REEN_REPO=""
REEN_ROOTS=()
REEN_GLOBALS=()
REEN_GLOBAL_RAW=()
REEN_START_DIR="" REEN_BOUNDS_SET=0
REEN_ROOTS_RAW=()
REEN_ROOTS_SET=1
REEN_CHANGED=0 REEN_SKIPPED=0
# ^ invariant -1 = this pass made no gsg_exec_dir folder; else the index in GSG_EXEC_DIRS of the first one it made
REEN_EXEC_BASE=-1
REEN_REC=()
declare -gA REEN_SEEN=() REEN_DONE=() REEN_KNOWN=()

reen_record_path() { REPLY="$GSG_STATE_DIR/reenabled"; }

# ^ invariant $1 = install_run's status up to here; a failed install runs nothing here; this call never changes the status
# ^ why a subshell, not install's own shell; doctor's shim, cd and doctor_start's exports must not reach the steps after it
install_reenable() {
    if [ "${1:-1}" -ne 0 ]; then return 0; fi
    (reen_pass)
    return 0
}

# ^ invariant sets REEN_BUDGET = GSG_REEN_SECONDS, or <n> from GSG_TEST_REENABLE_SECONDS (tests only, announced); a bad value is refused, never guessed
# ^ why below 1800, not up to 999999; the update stops its install child after 1800 s, the pass must end before it (#207)
reen_budget() {
    local n="${GSG_TEST_REENABLE_SECONDS:-}"
    REEN_BUDGET="$GSG_REEN_SECONDS"
    if [ -z "$n" ]; then return 0; fi
    if [[ ! $n =~ ^[1-9][0-9]{0,3}$ ]] || [ "$n" -ge 1800 ]; then
        printf '%s: GSG_TEST_REENABLE_SECONDS must be a whole number from 1 to 1799; the limit stays %s s\n' "$GSG_NAME" "$GSG_REEN_SECONDS" >&2
        return 0
    fi
    printf '%s: TEST OVERRIDE active (GSG_TEST_REENABLE_SECONDS=[%s]); the re-enable pass stops after that many seconds\n' "$GSG_NAME" "$n" >&2
    REEN_BUDGET="$n"
}

reen_pass() {
    REEN_LINES=()
    trap reen_exit EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    reen_budget
    # ^ invariant one deadline for the whole pass; each git call keeps its own DOCTOR_TIMEOUT_SECONDS on top
    # ^ why the finds get half, not all of it; a find cut at the deadline left no time to check what it printed (#215)
    # ^ invariant DR_SKIP_ON=2 => listed folders are searched and re-enabled; the list only quiets a mount skipped anyway (#220, #148)
    # shellcheck disable=SC2034 # read by lib/inspect/doctor_repos.sh
    DR_DEADLINE=$((SECONDS + REEN_BUDGET)) DR_FIND_DEADLINE=$((SECONDS + (REEN_BUDGET + 1) / 2)) DR_SKIP_ON=2
    REEN_DID="re-enabled by the $(<"$GSG_ROOT/VERSION") install:" || REEN_DID="re-enabled by this install:"
    REEN_NOT="not $REEN_DID"
    reen_llm
    if reen_start; then
        reen_global
        reen_repos
    fi
    reen_record_write
    reen_print
}

reen_exit() {
    local rc=$? i
    trap '' HUP INT TERM
    llm_settings_cleanup || :
    if [ "$REEN_EXEC_BASE" -ge 0 ]; then
        for i in "${!GSG_EXEC_DIRS[@]}"; do
            if [ "$i" -ge "$REEN_EXEC_BASE" ]; then gsg_exec_drop "${GSG_EXEC_DIRS[i]}" || :; fi
        done
    fi
    # ^ invariant rm -rf only on the absolute mktemp directory doctor_start made in this subshell
    if [[ ${DR_WORK:-} = /* ]]; then rm -rf -- "$DR_WORK" || :; fi
    if [ -n "$REEN_TMP" ]; then rm -f -- "$REEN_TMP" || :; fi
    exit "$rc"
}

# ^ invariant one line per distinct text => a setting seen from several worktrees or repositories is listed once
reen_add() {
    local text="${2//[[:cntrl:]]/?}"
    trunc_text "$text" "$GSG_REEN_TEXT_MAX"
    text="$REPLY"
    if [[ -n ${REEN_SEEN[$text]:-} ]]; then return 0; fi
    REEN_SEEN[$text]=1
    REEN_LINES+=("$1"$'\t'"$text")
}

reen_warn() { reen_add WARNING "$REEN_NOT $1"; }

# ^ why reenable, not enable; enable drops the cooldowns; automatic cooldowns stay (#148)
reen_llm() {
    local rc=0
    llm_settings_read || rc=$?
    case "$rc" in
        0) ;;
        1)
            reen_warn "the machine-wide llm-scan setting was not checked: the settings file cannot be read"
            return 0
            ;;
        *)
            reen_warn "the machine-wide llm-scan setting was not checked: the settings file is not valid ($LLM_S_WHY)"
            return 0
            ;;
    esac
    if [ "$LLM_S_ENABLED" -ne 0 ]; then return 0; fi
    rc=0
    llm_settings_apply reenable || rc=$?
    case "$rc" in
        0) reen_add re-enabled "$REEN_DID llm-scan (was disabled machine-wide)" ;;
        4) ;;
        1) reen_warn "llm-scan stays off machine-wide: another run holds the settings lock" ;;
        3) reen_warn "llm-scan stays off machine-wide: the settings file changed and is not valid" ;;
        *) reen_warn "llm-scan stays off machine-wide: the settings file cannot be written" ;;
    esac
}

# ^ invariant rc 0 = doctor's protections are set and every git call runs through its bounded shim; rc 1 = one WARNING says why nothing else is checked
reen_start() {
    local why="" f reuse=""
    if ! doctor_start; then why="the checks could not start (see the message above)"; fi
    trap reen_exit EXIT
    if [ -z "$why" ] && ! load_settings "$GSG_SHARE/settings" 2>/dev/null; then why="the settings file cannot be read"; fi
    if [ -z "$why" ] && { ! doctor_git_limits || [ "$DR_TIMEOUT_OK" -ne 1 ]; }; then
        why="git calls cannot be bounded (timeout or DOCTOR_TIMEOUT_SECONDS in the settings file is unusable)"
    fi
    if [ -z "$why" ]; then
        REEN_EXEC_BASE="${#GSG_EXEC_DIRS[@]}"
        # ^ perf install's own probed folder (staging) holds the shim when there is one; install_cleanup removes it with the shim inside
        for f in "${GSG_EXEC_DIRS[@]}"; do
            reuse="$f"
            break
        done
        if ! doctor_bound_git ${reuse:+"$reuse"} 2>"$DR_WORK/shim.err"; then
            first_message "$DR_WORK/shim.err"
            why="${REPLY#"$GSG_NAME: "}"
        fi
    fi
    if [ -n "$why" ]; then
        reen_warn "the global git config and the repositories were not checked: $why"
        return 1
    fi
    REEN_START_DIR="$PWD" REEN_BOUNDS_SET=0 REEN_GLOBAL_RAW=()
    while IFS= read -r f; do REEN_GLOBAL_RAW+=("$f"); done < <(install_global_config_files)
}

# ^ invariant REPLY = $1 made absolute from the folder install started in; reen_global and reen_checkout cd away before reen_bounds runs
reen_from_start() {
    REPLY="$1"
    if [[ $REPLY == /* ]] || { gsg_is_windows && [[ $REPLY == [A-Za-z]:* ]]; }; then return 0; fi
    REPLY="$REEN_START_DIR/$REPLY"
}

# ^ perf resolved on the first false value only => an install finding none runs no realpath; see tests/install/test_install_reenable.sh
reen_bounds() {
    local f
    if [ "$REEN_BOUNDS_SET" -eq 1 ]; then return 0; fi
    REEN_BOUNDS_SET=1
    reen_from_start "$HOME"
    REEN_HOME="$(reen_real "$REPLY")" || REEN_HOME=""
    REEN_GLOBALS=()
    for f in "${REEN_GLOBAL_RAW[@]}"; do
        reen_from_start "$f"
        if [ -e "$REPLY" ] && f="$(reen_real "$REPLY")"; then REEN_GLOBALS+=("$f"); fi
    done
}

# ^ invariant REEN_ROOTS = the resolved REEN_ROOTS_RAW of the current checkout, once per checkout; a folder realpath refuses is left out
reen_roots() {
    local f
    if [ "$REEN_ROOTS_SET" -eq 1 ]; then return 0; fi
    REEN_ROOTS_SET=1
    for f in "${REEN_ROOTS_RAW[@]}"; do
        if f="$(reen_real "$f")"; then REEN_ROOTS+=("$f"); fi
    done
}

# ^ external Windows paths come in three forms => one form for every comparison, cygpath -m -l, lower case (doc:platforms.md#maintainer-notes)
reen_real() {
    local p
    p="$(realpath -- "$1")" || return 1
    if gsg_is_windows; then
        p="$(cygpath -m -l -- "$p")" || return 1
        p="${p,,}"
    fi
    printf '%s' "$p"
}

reen_under() { [ -n "$2" ] && { [ "$1" = "$2" ] || [[ $1 == "${2%/}"/* ]]; }; }

# ^ invariant rc 0 = the file of origin $2 (resolved by reen_real as $3, empty when it cannot be) may be written; rc 1 sets REPLY = why it stays
# ^ external [ -O ] is true for any owner under MSYS => on Windows git's safe.directory check decides, as autoupdate_role does
reen_file_ok() {
    local scope="$1" origin="$2" real="$3" root inside=0
    case "$scope" in
        system) REPLY="install never writes the system config; remove it there, as root"; return 1 ;;
        command) REPLY="it comes from the environment or the command line of this install"; return 1 ;;
    esac
    if [[ $origin != file:* ]]; then REPLY="it does not come from a file"; return 1; fi
    if [ -z "$real" ]; then REPLY="the file cannot be resolved"; return 1; fi
    if [ ! -f "$real" ]; then REPLY="the file is not a regular file"; return 1; fi
    if ! gsg_is_windows && [ ! -O "$real" ]; then REPLY="the file is not yours"; return 1; fi
    if [ ! -w "$real" ] || [ ! -w "${real%/*}" ]; then REPLY="the file is not writable"; return 1; fi
    reen_bounds
    reen_roots
    for root in "$REEN_HOME" "${REEN_ROOTS[@]}"; do
        if reen_under "$real" "$root"; then inside=1; fi
    done
    for root in "${REEN_GLOBALS[@]}"; do
        if [ "$real" = "$root" ]; then inside=1; fi
    done
    if [ "$inside" -eq 1 ]; then return 0; fi
    REPLY="the file is outside your home and the repository"
    return 1
}

reen_skip() {
    REEN_DONE[$1]=skip
    REEN_SKIPPED=$((REEN_SKIPPED + 1))
    reen_warn "$2"
}

# ^ invariant args = scope, origin, record of git config -z; acts only on a value git's own boolean parser calls false (hp_bool_value)
# ^ security only the exact key with the exact value in the exact file git named is unset => no section removal, no rewrite of the file
reen_entry() {
    local scope="$1" origin="$2" id shown real="" value where rc
    doctor_split_record "$3"
    doctor_origin_text "$origin"
    shown="$REPLY"
    if [[ $origin == file:* ]]; then real="$(reen_real "$shown")" || real=""; fi
    # ^ invariant id = resolved file, key, value; git names a repository's own files relative (file:.git/config) => never the origin text alone
    id="${real:-$PWD$'\t'$origin}"$'\t'"$REC_KEY"$'\t'"$REC_VALUE"
    case "${REEN_DONE[$id]:-}" in
        handled) return 0 ;;
        skip)
            REEN_SKIPPED=$((REEN_SKIPPED + 1))
            return 0
            ;;
    esac
    value="${REC_VALUE//[^[:print:]]/?}"
    trunc_text "$value" 40
    value="$REPLY"
    where="the $scope config (${shown//[^[:print:]]/?})${REEN_REPO:+ for $REEN_REPO}"
    if [[ $3 != *$'\n'* ]]; then
        reen_skip "$id" "$REC_KEY in $where stays: it has no value, git reads it as neither true nor false; remove it"
        return 0
    fi
    rc=0
    hp_bool_value "$REC_VALUE" || rc=$?
    case "$rc" in
        0) ;;
        1)
            reen_skip "$id" "$REC_KEY=$value in $where stays: git cannot read the value as true or false"
            return 0
            ;;
        *)
            reen_skip "$id" "$REC_KEY=$value in $where stays: the boolean check failed (${REPLY//[^[:print:]]/?})"
            return 0
            ;;
    esac
    if [ "$REPLY" != false ]; then
        REEN_DONE[$id]=handled
        return 0
    fi
    if ! reen_file_ok "$scope" "$origin" "$real"; then
        reen_skip "$id" "$REC_KEY=$value in $where stays: $REPLY"
        return 0
    fi
    # ^ external a relative origin is relative to the current directory, the checkout; git resolves --file the same way
    hp_records config --file "${origin#file:}" --fixed-value --unset-all "$REC_KEY" "$REC_VALUE"
    rc=$?
    case "$rc" in
        0)
            REEN_DONE[$id]=handled
            REEN_CHANGED=$((REEN_CHANGED + 1))
            reen_add re-enabled "$REEN_DID $REC_KEY=$value removed from $where"
            ;;
        # ^ external git config exits 5 when nothing matched => removed meanwhile, nothing to say
        5) REEN_DONE[$id]=handled ;;
        *) reen_skip "$id" "$REC_KEY=$value in $where stays: git config could not remove it (exit $rc${GSG_HP_ERR:+: $GSG_HP_ERR})" ;;
    esac
}

# ^ invariant runs in the current directory; REEN_REPO names the checkout (empty for the machine pass), REEN_ROOTS_RAW its folders
reen_scan() {
    local rc i
    local -a recs=()
    REEN_CHANGED=0 REEN_SKIPPED=0
    hp_records config --show-scope --show-origin -z --get-regexp "$GSG_REEN_KEYS_RE"
    rc=$?
    if [ "$rc" -gt 1 ]; then
        reen_warn "the git config${REEN_REPO:+ of $REEN_REPO} cannot be read (git config exit $rc${GSG_HP_ERR:+: $GSG_HP_ERR})"
        return 1
    fi
    # ^ hazard iterating GSG_HP_OUT itself => the unset in reen_entry runs hp_records, refills it and ends the loop early
    recs=("${GSG_HP_OUT[@]}")
    for ((i = 0; i + 2 < ${#recs[@]}; i += 3)); do
        reen_entry "${recs[i]}" "${recs[i + 1]}" "${recs[i + 2]}"
    done
}

# ^ invariant args = git hook list event, its status, where; a status other than effective after a removal is a WARNING
reen_listed() {
    if [ "$2" != effective ]; then reen_warn "git hook list $1 $3 still shows git-secret-guard as $2"; fi
}

# ^ why -C / through cd, not the current directory; the machine pass must not read a repository's local config (doctor_check_hook_config)
reen_global() {
    local res kind pre msg rest
    if ! cd /; then
        reen_warn "the global git config was not checked: / cannot be entered"
        return 0
    fi
    REEN_REPO="" REEN_ROOTS=() REEN_ROOTS_RAW=() REEN_ROOTS_SET=1
    reen_scan || return 0
    if [ "$REEN_CHANGED" -eq 0 ] || [ "$REEN_SKIPPED" -gt 0 ]; then return 0; fi
    res="$(hooklist_probe_line "$DR_WORK")"
    IFS=$'\t' read -r kind pre msg rest <<<"$res"
    if [ "$kind" != ok ]; then
        reen_warn "git hook list could not confirm the hook after the global change (git $pre failed with exit $msg${rest:+: $rest})"
        return 0
    fi
    reen_listed pre-commit "$pre" "outside any repository"
    reen_listed commit-msg "$msg" "outside any repository"
}

reen_known_add() { REEN_KNOWN[$1]=1; }

# ^ invariant a recorded repository or worktree discovery did not find is classified once; a gone one is skipped (doctor drops it from the record)
# ^ hazard a recorded repository on a skipped mount => doctor_rec_present would stat the mount; doctor_skip_covers compares strings first
reen_classify_recorded() {
    if [[ -n ${REEN_KNOWN[$1]:-} ]] || doctor_skip_covers "$1" || ! doctor_rec_present "$1"; then return 0; fi
    REEN_KNOWN[$1]=1
    doctor_classify_dir "$1"
}

reen_recorded() {
    local key path tree i
    for key in "${DR_KEYS[@]}"; do
        reen_known_add "${DR_FIRST[$key]}"
        if [[ -n ${DR_MAIN[$key]:-} ]]; then reen_known_add "${DR_MAIN[$key]}"; fi
        if [[ -z ${DR_LINKED[$key]:-} ]]; then continue; fi
        # ^ hazard any number of linked worktrees; a here-string of 64 KiB + 1 to 128 bytes hangs Git for Windows bash => split_lines
        split_lines "${DR_LINKED[$key]}"
        for tree in "${SPLIT_LINES[@]}"; do reen_known_add "$tree"; done
    done
    if ! doctor_rec_read 2>"$DR_WORK/rec.err"; then
        reen_warn "the repositories only doctor's findings record names were not checked: the record is not valid"
        return 0
    fi
    doctor_rec_recorded
    for i in "${!DR_REC_REPOS[@]}"; do
        if [ "$SECONDS" -ge "$DR_DEADLINE" ]; then
            reen_warn "$((${#DR_REC_REPOS[@]} - i)) of the ${#DR_REC_REPOS[@]} repositories of doctor's findings record were not checked: the pass stops after $REEN_BUDGET s"
            return 0
        fi
        path="${DR_REC_REPOS[i]}"
        reen_classify_recorded "$path"
        if [[ -z ${DR_REC_TREES[$path]:-} ]]; then continue; fi
        split_lines "${DR_REC_TREES[$path]}"
        for tree in "${SPLIT_LINES[@]}"; do reen_classify_recorded "$tree"; done
    done
}

# ^ invariant args = checkout, git common dir; after a removal both events must be effective in the checkout
reen_checkout() {
    local dir="$1" event rc
    if ! cd -- "$dir"; then
        reen_warn "$dir was not checked: it cannot be entered"
        return 0
    fi
    REEN_REPO="$dir" REEN_ROOTS=() REEN_ROOTS_RAW=("$2" "$dir") REEN_ROOTS_SET=0
    reen_scan || return 0
    if [ "$REEN_CHANGED" -eq 0 ] || [ "$REEN_SKIPPED" -gt 0 ]; then return 0; fi
    for event in "${GSG_HOOK_EVENTS[@]}"; do
        rc=0
        hooklist_read "$DR_WORK/hook.err" "$event" || rc=$?
        if [ "$rc" -ne 0 ]; then
            reen_warn "git hook list $event in $dir could not confirm the hook (exit $HL_RC${REPLY:+: ${REPLY//[^[:print:]]/?}})"
        else
            reen_listed "$event" "$HL_STATUS" "in $dir"
        fi
    done
}

# ^ invariant every checkout of the repository is scanned; extensions.worktreeConfig and includeIf gitdir differ per checkout
reen_repo() {
    local key="$1" show="$2" run tree
    local -a trees=()
    if [[ -n ${DR_BROKEN[$key]:-} ]]; then
        reen_warn "${show//[[:cntrl:]]/?} skipped: git cannot open it (${DR_BROKEN[$key]//[[:cntrl:]]/?})"
        return 0
    fi
    run="${DR_MAIN[$key]:-${DR_FIRST[$key]}}"
    trees=("$run")
    if [[ -n ${DR_LINKED[$key]:-} ]]; then
        split_lines "${DR_LINKED[$key]}"
        for tree in "${SPLIT_LINES[@]}"; do
            if [ "$tree" != "$run" ]; then trees+=("$tree"); fi
        done
    fi
    for tree in "${trees[@]}"; do reen_checkout "$tree" "$key"; done
}

# ^ invariant a mount not listed at exactly its path is a WARNING; a listed mount is info and says nothing here (#220)
reen_skip_line() {
    if [ "$1" = WARNING ]; then reen_warn "$2"; fi
}

# ^ invariant known repositories = doctor's discovery under HOME (its bounds and skips) plus those of doctor's findings record
# ^ invariant a failed or bounded discovery = one WARNING; the repositories found and the recorded ones are still scanned
# ^ invariant a deadline reached = one WARNING with the count left; the record and the later install steps still run (#207)
reen_repos() {
    local dir i
    # ^ order the skips are read before stderr goes to a file; a test override's announcement is never taken for a reason
    doctor_skip_read
    if ! doctor_resolve_roots 2>"$DR_WORK/roots.err"; then
        first_message "$DR_WORK/roots.err"
        reen_warn "the repositories under your home were not searched: ${REPLY#"$GSG_NAME: "}"
        doctor_discover_reset
    elif ! doctor_discover 2>"$DR_WORK/discover.err"; then
        if [ "$DR_TIMED_OUT" -eq 1 ]; then
            reen_warn "not every repository under your home was checked: the search ran out of the pass's $REEN_BUDGET s; the repositories it found are still checked"
        else
            first_message "$DR_WORK/discover.err"
            reen_warn "not every repository under your home was checked: ${REPLY#"$GSG_NAME: "}"
        fi
    fi
    doctor_skip_lines reen_skip_line
    for dir in "${DR_UNREADABLE[@]}"; do
        reen_warn "${dir//[[:cntrl:]]/?} cannot be read; repositories below it were not checked"
    done
    reen_recorded
    doctor_finish_discovery
    for i in "${!DR_SORTED[@]}"; do
        if [ "$SECONDS" -ge "$DR_DEADLINE" ]; then
            reen_warn "$((${#DR_SORTED[@]} - i)) of ${#DR_SORTED[@]} repositories were not checked: the pass stops after $REEN_BUDGET s"
            break
        fi
        reen_repo "${DR_KEY_OF[${DR_SORTED[i]}]}" "${DR_SORTED[i]}"
    done
}

# ^ invariant the record is replaced by a rename in the state dir; an install with no change and no skip removes it
# ^ invariant a failure here is one WARNING in the install output (REEN_WRITE_ERR), never an install failure
reen_record_write() {
    local f
    local -a lines=("${REEN_LINES[@]}")
    reen_record_path
    f="$REPLY"
    if [ "${#lines[@]}" -eq 0 ]; then
        if { [ -f "$f" ] || [ -L "$f" ]; } && ! rm -f -- "$f"; then REEN_WRITE_ERR="cannot remove the record $f of the last install"; fi
        return 0
    fi
    if [ "${#lines[@]}" -gt "$GSG_REEN_MAX_LINES" ]; then
        lines=("${lines[@]:0:GSG_REEN_MAX_LINES-1}")
        lines+=("WARNING"$'\t'"$REEN_NOT $((${#REEN_LINES[@]} - GSG_REEN_MAX_LINES + 1)) more lines are in the install output only")
    fi
    if [ -d "$f" ]; then
        REEN_WRITE_ERR="cannot write the record of the last install, $f is a directory"
        return 0
    fi
    if ! REEN_TMP="$(umask 077 && mktemp "$GSG_STATE_DIR/reenabled.tmp.XXXXXX")"; then
        REEN_TMP=""
        REEN_WRITE_ERR="cannot write the record of the last install in $GSG_STATE_DIR; status and doctor do not list these lines"
        return 0
    fi
    if ! printf '%s\n' "$GSG_REEN_MAGIC" "${lines[@]}" >"$REEN_TMP" || ! mv -f -- "$REEN_TMP" "$f"; then
        REEN_WRITE_ERR="cannot write the record $f of the last install; status and doctor do not list these lines"
        return 0
    fi
    REEN_TMP=""
}

reen_print() {
    local line
    for line in "${REEN_LINES[@]}"; do
        if [ "${line%%$'\t'*}" = WARNING ]; then
            ui_prefix 1 WARNING
            printf '%s%s: WARNING: %s\n' "$REPLY" "$GSG_NAME" "${line#*$'\t'}"
        else
            ui_prefix 1 info
            printf '%s%s: %s\n' "$REPLY" "$GSG_NAME" "${line#*$'\t'}"
        fi
    done
    if [ -n "$REEN_WRITE_ERR" ]; then
        ui_prefix 1 WARNING
        printf '%s%s: WARNING: %s\n' "$REPLY" "$GSG_NAME" "${REEN_WRITE_ERR//[[:cntrl:]]/?}"
    fi
}

# ^ invariant rc 0 = REEN_REC holds the validated lines (none without a file); rc 1 = invalid, REPLY says why in fixed words
reen_record_read() {
    local f line level text
    local -a lines=()
    REEN_REC=()
    reen_record_path
    f="$REPLY"
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then return 0; fi
    if [ -L "$f" ] || [ ! -f "$f" ]; then REPLY="it is not a regular file"; return 1; fi
    if ! mapfile -t -n "$((GSG_REEN_MAX_LINES + 2))" lines <"$f"; then REPLY="it cannot be read"; return 1; fi
    if [ "${#lines[@]}" -gt "$((GSG_REEN_MAX_LINES + 1))" ]; then REPLY="it has too many lines"; return 1; fi
    if [ "${lines[0]:-}" != "$GSG_REEN_MAGIC" ]; then REPLY="line 1 is not its header"; return 1; fi
    for line in "${lines[@]:1}"; do
        level="${line%%$'\t'*}" text="${line#*$'\t'}"
        if [[ $line != *$'\t'* ]] || [ -z "$text" ] || [[ $text == *[[:cntrl:]]* ]] || [ "${#text}" -gt "$((GSG_REEN_TEXT_MAX + 8))" ] ||
            { [ "$level" != re-enabled ] && [ "$level" != WARNING ]; }; then
            REPLY="a line is malformed"
            return 1
        fi
        REEN_REC+=("$line")
    done
}

# ^ invariant reen_record_emit CALLBACK = CALLBACK level text per record line, re-enabled as info; an invalid record is one WARNING
reen_record_emit() {
    local line level why
    if ! reen_record_read; then
        why="$REPLY"
        reen_record_path
        "$1" WARNING "the record of the last install ($REPLY) is not valid ($why); the next install replaces it"
        return 0
    fi
    for line in "${REEN_REC[@]}"; do
        level="${line%%$'\t'*}"
        if [ "$level" = re-enabled ]; then level=info; fi
        "$1" "$level" "${line#*$'\t'}"
    done
}

reen_status_line() { status_line "$1" "last install" "$2"; }

reen_doctor_line() { doctor_machine_line "$1" "last install: $2"; }

# ^ security regular files of the record's names only, never through a link => a user's file of another shape stays
uninstall_reenable_record() {
    local f
    reen_record_path
    for f in "$REPLY" "$GSG_STATE_DIR"/reenabled.tmp.??????; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
            rm -f -- "$f" || {
                printf '%s: cannot remove %s\n' "$GSG_NAME" "$f" >&2
                return 1
            }
        fi
    done
}
