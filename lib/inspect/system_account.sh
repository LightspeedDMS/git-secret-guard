# shellcheck shell=bash

ACCT_MAGIC="gsg-account-report 1"
# ^ coupled lib/inspect/system_audit.sh:sys_frame_validate reads ACCT_CLASSES; a class goes into acct_text too
ACCT_CLASSES=" git git-old effective disabled event-disabled absent probe-failed origin origin-empty wins-per-user wins-system wins-unrecognised wins-none "
ACCT_CLASSES+="system-stanza system-unrecognised candidate repo repo-broken unreadable no-profile incomplete scope-skipped "
ACCT_GAP_CLASSES=" git-old disabled event-disabled absent wins-unrecognised wins-none repo-broken unreadable "
ACCT_INCOMPLETE_CLASSES=" probe-failed incomplete "
ACCT_ORIGIN_RE='^hook\.(git-secret-guard|pre-commit|commit-msg)\.|^core\.hookspath$'
ACCT_KEY_RE='^[a-z.-]{1,64}$'
ACCT_PLAIN_PATH_RE='^BASH_BIN=(/[A-Za-z0-9._/+-]+)$'
ACCT_MAX_PATH_DIRS=64
ACCT_MAX_GITS=8
ACCT_FILE_MAX=4096
ACCT_SETTINGS_MAX_LINES=200
ACCT_ROWS=()
ACCT_GITS=()
ACCT_USER_CMD=""

# ^ invariant acct_row CLASS KEY SCOPE FILE EVENT appends one row; FILE keeps printable bytes only (C locale), at most ACCT_FILE_MAX, "" = -
acct_row() {
    local -x LC_ALL=C
    local f="${4//[^[:print:]]/?}"
    f="${f:0:ACCT_FILE_MAX}"
    ACCT_ROWS+=("$1"$'\t'"$2"$'\t'"$3"$'\t'"${f:--}"$'\t'"$5")
}

# ^ invariant acct_text ROW sets ACCT_LEVEL (PROBLEM WARNING ok info) and REPLY = the text; class, key, scope, file and event only, never a value
# ^ invariant scope-skipped = a search left out by rule (MT-F1, MT-F2 of manual test E); info, never a gap or incomplete
acct_text() {
    local r="$1" c k s f e
    c="${r%%$'\t'*}" r="${r#*$'\t'}" k="${r%%$'\t'*}" r="${r#*$'\t'}" s="${r%%$'\t'*}" r="${r#*$'\t'}" f="${r%%$'\t'*}" e="${r#*$'\t'}"
    ACCT_LEVEL=info
    case "$c" in
        scope-skipped) REPLY="not searched: $f" ;;
        git) REPLY="git: $f" ;;
        git-old) ACCT_LEVEL=PROBLEM REPLY="git: $f is older than $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR and runs no config hook; its commits are not scanned" ;;
        effective) ACCT_LEVEL=ok REPLY="$e: effective ($f)" ;;
        disabled | event-disabled | absent) ACCT_LEVEL=PROBLEM REPLY="$e: $c ($f)" ;;
        probe-failed) ACCT_LEVEL=PROBLEM REPLY="incomplete: git hook list failed ($f)" ;;
        origin) REPLY="$k in $s config ($f)" && if [ "$e" != - ]; then REPLY+=": $e"; fi ;;
        origin-empty) REPLY="$k in $s config ($f): empty, clears the earlier values" ;;
        wins-per-user) ACCT_LEVEL=ok REPLY="command: a per-user copy wins ($s config, $f)" ;;
        wins-system) ACCT_LEVEL=ok REPLY="command: the system generation wins ($s config, $f)" ;;
        wins-unrecognised) ACCT_LEVEL=PROBLEM REPLY="command: an unrecognised command wins ($s config, $f)" ;;
        wins-none) ACCT_LEVEL=PROBLEM REPLY="command: no hook.git-secret-guard.command reaches it ($f)" ;;
        system-stanza) REPLY="system install: $f" ;;
        system-unrecognised) REPLY="system install: the system config holds a stanza no protected generation wrote" ;;
        candidate) ACCT_LEVEL=WARNING REPLY="$f: a git in the account's own folders; not run, its coverage is unknown" ;;
        repo) REPLY="repository $f" ;;
        repo-broken) ACCT_LEVEL=PROBLEM REPLY="repository $f cannot be inspected" ;;
        unreadable) ACCT_LEVEL=PROBLEM REPLY="cannot read $f; repositories below it are not checked" ;;
        no-profile) ACCT_LEVEL=WARNING REPLY="no usable profile: the home $f does not exist" ;;
        incomplete) ACCT_LEVEL=PROBLEM REPLY="incomplete: $f" ;;
        *) ACCT_LEVEL=PROBLEM REPLY="incomplete: a row of an unknown class" ;;
    esac
}

# ^ invariant acct_verdict ROW...; rc 2 = an incomplete or unknown class, 1 = a known gap, 0 = neither
acct_verdict() {
    local r c rc=0
    for r in "$@"; do
        c="${r%%$'\t'*}"
        if [[ $ACCT_INCOMPLETE_CLASSES == *" $c "* || $ACCT_CLASSES != *" $c "* ]]; then return 2; fi
        if [[ $ACCT_GAP_CLASSES == *" $c "* ]]; then rc=1; fi
    done
    return "$rc"
}

# ^ security the per-user settings are read as data, never sourced; only a plain BASH_BIN=/path line counts (a quoted path => doc:rarities)
# ^ invariant ACCT_USER_CMD = the hook command of the default per-user share; "" for missing files, a longer settings file or a quoted bash
acct_user_command() {
    local line bash_bin="" found=0
    local -a lines=()
    ACCT_USER_CMD=""
    if [ ! -f "$GSG_SHARE/hooks/secret-scan" ] || [ ! -r "$GSG_SHARE/VERSION" ] || [ ! -f "$GSG_SHARE/settings" ]; then return 0; fi
    { mapfile -t -n $((ACCT_SETTINGS_MAX_LINES + 1)) lines <"$GSG_SHARE/settings"; } 2>/dev/null || return 0
    if [ "${#lines[@]}" -gt "$ACCT_SETTINGS_MAX_LINES" ]; then return 0; fi
    for line in "${lines[@]}"; do
        if [[ $line != BASH_BIN=* ]]; then continue; fi
        found=1
        if gsg_re "$line" "$ACCT_PLAIN_PATH_RE" ACCT_PLAIN_PATH_RE; then bash_bin="${BASH_REMATCH[1]}"; fi
    done
    if [ "$found" -eq 1 ] && [ -z "$bash_bin" ]; then return 0; fi
    ACCT_USER_CMD="$(hook_command_text "$GSG_SHARE" "$bash_bin" 2>/dev/null)" || ACCT_USER_CMD=""
}

# ^ invariant acct_config_rows WHERE KEEP LABEL; origin rows of the scopes in KEEP, last the winning command's class; WHERE = the git -C folder
acct_config_rows() {
    local where="$1" keep="$2" label="$3" i s f rc=0 cls ev win_s=- win_f="$3"
    hp_records -C "$where" config --show-scope --show-origin -z --get-regexp "$ACCT_ORIGIN_RE" || rc=$?
    if [ "$rc" -gt 1 ]; then acct_row incomplete - - "git config failed ($label)" -; return 0; fi
    for ((i = 0; i + 2 < ${#GSG_HP_OUT[@]}; i += 3)); do
        s="${GSG_HP_OUT[i]}" f="${GSG_HP_OUT[i + 1]#file:}"
        doctor_split_record "${GSG_HP_OUT[i + 2]}"
        if [[ " system global local worktree command " != *" $s "* ]]; then s=-; fi
        if [ "$REC_KEY" = hook.git-secret-guard.command ]; then win_s="$s" win_f="$f"; fi
        if [[ $keep != *" $s "* ]]; then continue; fi
        cls=origin ev=-
        if [ -z "$REC_VALUE" ]; then cls=origin-empty; fi
        if [ "$REC_KEY" = hook.git-secret-guard.event ] && { [ "$REC_VALUE" = pre-commit ] || [ "$REC_VALUE" = commit-msg ]; }; then ev="$REC_VALUE"; fi
        if ! gsg_re "$REC_KEY" "$ACCT_KEY_RE" ACCT_KEY_RE; then REC_KEY=other; fi
        acct_row "$cls" "$REC_KEY" "$s" "$f" "$ev"
    done
    rc=0
    hp_records -C "$where" config -z --get hook.git-secret-guard.command || rc=$?
    if [ "$rc" -eq 1 ]; then acct_row wins-none hook.git-secret-guard.command - "$label" -; return 0; fi
    if [ "$rc" -ne 0 ]; then acct_row incomplete - - "git config failed ($label)" -; return 0; fi
    cls=wins-unrecognised
    if [ -n "$ACCT_USER_CMD" ] && [ "${GSG_HP_OUT[0]:-}" = "$ACCT_USER_CMD" ]; then
        cls=wins-per-user
    elif [ "$SV_OK" -eq 1 ] && [ "${GSG_HP_OUT[0]:-}" = "$SV_CMD" ]; then
        cls=wins-system
    fi
    acct_row "$cls" hook.git-secret-guard.command "$win_s" "$win_f" -
}

# ^ invariant acct_git_rows GIT N; the neutral bare repository of hooklist_probe_line in the account's own env, its origins and winner
acct_git_rows() {
    local g="$1" line rest
    GSG_GIT="$g"
    acct_row git - - "$g" -
    if ! install_git_is_new_enough "$g"; then acct_row git-old - - "$g" -; return 0; fi
    # ^ invariant the first git >= 2.54 on PATH (the baseline's) probes the repositories, never the last (MT-F1 of manual test E)
    if [ -z "${ACCT_REPO_GIT:-}" ]; then ACCT_REPO_GIT="$g"; fi
    if ! mkdir -- "$DR_WORK/probe.$2"; then acct_row probe-failed - - "$g" -; return 0; fi
    line="$(hooklist_probe_line "$DR_WORK/probe.$2")"
    case "$line" in
        ok$'\t'*$'\t'*)
            rest="${line#ok$'\t'}"
            acct_row "${rest%%$'\t'*}" - - "$g" pre-commit
            acct_row "${rest#*$'\t'}" - - "$g" commit-msg
            ;;
        *) acct_row probe-failed - - "$g" -; return 0 ;;
    esac
    acct_config_rows / " system global command " "$g"
}

# ^ invariant ACCT_GITS = git in each absolute PATH folder, one per physical folder; a skipped folder past a bound or no git at all = an incomplete row
acct_git_list() {
    local rest="$PATH:" d real seen=" " n=0
    ACCT_GITS=()
    while [ -n "$rest" ]; do
        n=$((n + 1))
        if [ "$n" -gt "$ACCT_MAX_PATH_DIRS" ]; then acct_row incomplete - - "PATH has more than $ACCT_MAX_PATH_DIRS folders" -; return 0; fi
        d="${rest%%:*}" rest="${rest#*:}"
        case "$d" in /*) ;; *) continue ;; esac
        if [ ! -f "$d/git" ] || [ ! -x "$d/git" ]; then continue; fi
        real="$(CDPATH='' cd -P -- "$d" 2>/dev/null && pwd -P)" || continue
        if [[ $seen == *" $real "* ]]; then continue; fi
        seen+="$real "
        if [ "${#ACCT_GITS[@]}" -ge "$ACCT_MAX_GITS" ]; then acct_row incomplete - - "more than $ACCT_MAX_GITS gits on PATH" -; return 0; fi
        ACCT_GITS+=("$d/git")
    done
    if [ "${#ACCT_GITS[@]}" -eq 0 ]; then acct_row incomplete - - "no git in an absolute PATH folder" -; fi
}

# ^ invariant ACCT_HOME_SKIP = why the account's own folders are out of scope ("" = searched); a home of / or one it does not own (MT-F2, MT-F6)
# ^ why skipped, not walked; a service account's home / => the whole disk as unreadable rows past the 64 KiB frame, /bin/git as its own git
# ^ external a macOS home under /Network or /net is an automount => judged by its name before any stat (#189 design §7.3)
acct_home_scope() {
    local real
    ACCT_HOME_SKIP=""
    if brew_is_macos; then
        case "$HOME" in
            /Network/* | /net/*)
                ACCT_HOME_SKIP="a network home"
                acct_row scope-skipped - - "the account's own folders and repositories: $ACCT_HOME_SKIP" -
                return 0
                ;;
        esac
    fi
    if [ ! -d "$HOME" ]; then return 0; fi
    real="$(CDPATH='' cd -P -- "$HOME" 2>/dev/null && pwd -P)" || real=""
    if [ "$real" = / ]; then
        ACCT_HOME_SKIP="the home is /"
    elif [ ! -O "$HOME" ]; then
        ACCT_HOME_SKIP="the home is not owned by the account"
    fi
    if [ -n "$ACCT_HOME_SKIP" ]; then acct_row scope-skipped - - "the account's own folders and repositories: $ACCT_HOME_SKIP" -; fi
}

# ^ security a git in the account's own folders is named, never run by the central audit (its PATH holds the trusted folders only)
acct_candidates() {
    local f g
    for f in "$HOME/.local/bin/git" "$HOME/bin/git" "$HOME/AppData/Local/Programs/Git/cmd/git"; do
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
        for g in "${ACCT_GITS[@]}"; do if [ "$g" = "$f" ]; then continue 2; fi; done
        acct_row candidate - - "$f" -
    done
}

# ^ invariant acct_repo_dir DIR; both event verdicts of git hook list in DIR and its local and worktree origins, through the bounded git shim
acct_repo_dir() {
    local dir="$1" ev rc
    if ! cd -- "$dir"; then acct_row incomplete - - "cannot enter $dir" -; return 0; fi
    for ev in "${GSG_HOOK_EVENTS[@]}"; do
        rc=0
        hooklist_read "$DR_WORK/hook.err" "$ev" || rc=$?
        case "$rc" in
            0) acct_row "$HL_STATUS" - - "$dir" "$ev" ;;
            2) acct_row absent - - "$dir" "$ev" ;;
            *) acct_row probe-failed - - "$dir" "$ev" ;;
        esac
    done
    acct_config_rows . " local worktree " "$dir"
}

# ^ external a root process entering these folders raises privacy prompts or fails (#189 Q6); Library/Mobile Documents lies below Library
ACCT_TCC_DIRS=(Desktop Documents Downloads Library Movies Music Pictures)

# ^ invariant acct_tcc_scope sets DR_TCC_SKIP (lib/inspect/doctor_repos.sh:doctor_prune_args) and one scope-skipped row per existing folder; macOS only
# shellcheck disable=SC2034 # DR_TCC_SKIP is read by lib/inspect/doctor_repos.sh:doctor_prune_args
acct_tcc_scope() {
    local d
    DR_TCC_SKIP=()
    if ! brew_is_macos; then return 0; fi
    DR_TCC_SKIP=("${ACCT_TCC_DIRS[@]}")
    for d in "${ACCT_TCC_DIRS[@]}"; do
        if [ -d "$HOME/$d" ]; then acct_row scope-skipped - - "$HOME/$d (macOS privacy protection)" -; fi
    done
}

# ^ invariant the repositories under HOME (doctor_discover, its depth and entry caps) with each linked worktree; a cap or read failure = incomplete
# ^ security every git here runs through doctor_bound_git (timeout, no configured command; doctor_start pinned fsmonitor off)
acct_repo_rows() {
    local show key tree
    if [ ! -d "$HOME" ]; then return 0; fi
    # ^ why skipped, not probed; without a git >= 2.54 every repository gives probe-failed and each git is already a git-old gap
    if [ -z "${ACCT_REPO_GIT:-}" ]; then
        acct_row scope-skipped - - "repositories: no git of $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR or newer on PATH" -
        return 0
    fi
    GSG_GIT="$ACCT_REPO_GIT"
    # shellcheck disable=SC2034 # read by lib/inspect/doctor_repos.sh:doctor_bound_git
    TIMEOUT_BIN="" DR_TIMEOUT_OK=0 DR_LIMIT="$GSG_DOCTOR_TIMEOUT_DEFAULT"
    # shellcheck disable=SC2034 # read by lib/inspect/doctor_repos.sh:doctor_bound_git
    if install_find_bin timeout; then TIMEOUT_BIN="$REPLY" DR_TIMEOUT_OK=1; fi
    acct_tcc_scope
    if ! doctor_resolve_roots 2>/dev/null || ! doctor_bound_git "" 2>/dev/null; then acct_row incomplete - - "the repository search could not start" -; return 0; fi
    if ! doctor_discover 2>/dev/null; then acct_row incomplete - - "the repository search hit a limit or a read failure" -; return 0; fi
    for tree in "${DR_UNREADABLE[@]}"; do acct_row unreadable - - "$tree" -; done
    for show in "${DR_SORTED[@]}"; do
        key="${DR_KEY_OF[$show]}"
        acct_row repo - - "$show" -
        if [[ -n ${DR_BROKEN[$key]:-} ]]; then acct_row repo-broken - - "$show" - && continue; fi
        acct_repo_dir "${DR_MAIN[$key]:-${DR_FIRST[$key]}}"
        if [[ -z ${DR_LINKED[$key]:-} ]]; then continue; fi
        split_lines "${DR_LINKED[$key]}"
        for tree in "${SPLIT_LINES[@]}"; do acct_repo_dir "$tree"; done
    done
    cd / || return 1
}

# ^ invariant acct_print_rows INDENT ROW...; one line per row in the plain doctor style (ui_mark)
acct_print_rows() {
    local ind="$1" r text
    shift
    for r in "$@"; do
        acct_text "$r"
        text="$REPLY"
        ui_mark 1 "$ACCT_LEVEL"
        printf '%s%s %s\n' "$ind" "$REPLY" "$text"
    done
}

# ^ invariant prints the frame (FRAME = 1) or the plain report; rc = acct_verdict of the rows
acct_emit() {
    local frame="$1" r rc=0
    acct_verdict "${ACCT_ROWS[@]}" || rc=$?
    if [ "$frame" -eq 1 ]; then
        printf '%s\n' "$ACCT_MAGIC"
        for r in "${ACCT_ROWS[@]}"; do printf 'row\t%s\n' "$r"; done
        printf 'end\t%s\n' "${#ACCT_ROWS[@]}"
        return "$rc"
    fi
    printf 'account report (%s):\n' "${HOME//[[:cntrl:]]/?}"
    acct_print_rows "  " "${ACCT_ROWS[@]}"
    case "$rc" in
        0) printf 'summary: complete, no gap\n' ;;
        1) printf 'summary: complete with a known gap\n' ;;
        *) printf 'summary: incomplete\n' ;;
    esac
    printf 'search: a neutral repository per git on PATH; a zero exit covers no repository and no session beyond it\n'
    return "$rc"
}

# ^ invariant flags of doctor --account-report; --with-repos only with --frame (the central worker), anything else is a usage error (exit 2)
# ^ coupled bin/git-secret-guard:cmd_doctor hands its whole argument list here at --account-report
account_report_cli() {
    local arg frame=0 repos=0
    for arg in "$@"; do
        case "$arg" in
            --account-report) ;;
            --frame) frame=1 ;;
            --with-repos) repos=1 ;;
            --recheck | --roots | --system) usage_error "doctor: --account-report cannot be used with $arg"; return ;;
            -*) usage_error "doctor: unknown option [$arg]"; return ;;
            *) usage_error "doctor: unexpected argument [$arg]"; return ;;
        esac
    done
    if [ "$repos" -eq 1 ] && [ "$frame" -ne 1 ]; then usage_error "doctor: --account-report cannot be used with --with-repos"; return; fi
    account_report_run "$frame" "$repos"
}

# ^ invariant doctor --account-report [--frame [--with-repos]] as the calling account; exit 0 complete, 1 a known gap, 2 incomplete
# ^ security reads and writes no LLM state, starts no Claude, sources no per-user settings and runs no scanner (#87 design §7.5)
account_report_run() {
    local frame="$1" repos="$2" g n=0
    ACCT_ROWS=() ACCT_REPO_GIT=""
    paths_init || return 2
    if ! lifecycle_require_git 2>/dev/null; then
        acct_row incomplete - - "no git on PATH" -
        acct_emit "$frame"
        return
    fi
    doctor_start || return 2
    if [ ! -d "$HOME" ]; then acct_row no-profile - - "$HOME" -; fi
    acct_user_command
    acct_git_list
    for g in "${ACCT_GITS[@]}"; do
        n=$((n + 1))
        if [ "$n" -eq 1 ]; then
            # shellcheck disable=SC2034 # read by lib/inspect/system_view.sh:sv_detect
            GSG_GIT="$g"
            sv_detect 2>/dev/null
            if [ "$SV_OK" -eq 1 ]; then acct_row system-stanza - system "$SV_SHARE" -; elif [ "$SV_FOUND" -eq 1 ]; then acct_row system-unrecognised - system - -; fi
        fi
        acct_git_rows "$g" "$n"
    done
    acct_home_scope
    if [ -z "$ACCT_HOME_SKIP" ]; then acct_candidates; fi
    if [ "$repos" -eq 1 ] && [ -z "$ACCT_HOME_SKIP" ]; then acct_repo_rows || return 2; fi
    acct_emit "$frame"
}
