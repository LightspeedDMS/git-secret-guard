# shellcheck shell=bash
# ^ coupled lib/inspect/system_account.sh defines ACCT_MAGIC, ACCT_CLASSES and ACCT_FILE_MAX; the frame schema lives there once

SYS_AUDIT_MAX_ACCOUNTS=500
SYS_PASSWD_MAX_LINES=10000
SYS_AUDIT_PARALLEL=4
SYS_AUDIT_SECONDS=120
SYS_AUDIT_ID_SECONDS=10
SYS_FRAME_MAX_BYTES=65536
# ^ security uid or gid 4294967295 = (uid_t)-1 => setresuid keeps root; such a passwd line is bad (F2 of review E)
SYS_ID_INVALID=4294967295
SYS_SNAP_MAGIC="git-secret-guard accounts 1"
SYS_SNAP_MAX_AGE=86400
SYS_SNAP_MAX_LINES=200000
SYS_FRAME_END_RE=$'^end\t([0-9]{1,6})$'
# ^ invariant frame row groups = 1 class, 2 key, 3 scope, 4 file, 5 event; a row names no account
SYS_FRAME_ROW_RE=$'^row\t([a-z-]{1,32})\t([a-z.-]{1,64})\t(system|global|local|worktree|command|-)\t([[:print:]]+)\t(pre-commit|commit-msg|-)$'
SYS_AUDIT_WORK=""
SYS_SNAP_TMP=""
SYS_AUDIT_PIDS=()

# ^ invariant sys_frame_validate FILE; rc 0 fills SYS_FRAME_ROWS (rows without "row TAB"); rc 1 sets REPLY = the fault in fixed words
# ^ security the byte count of the lines read must equal the file size => a NUL byte or a missing last newline cannot slip through
sys_frame_validate() {
    local file="$1" size i n buf=""
    local -a lines=()
    local -x LC_ALL=C
    SYS_FRAME_ROWS=()
    size="$(stat -c %s -- "$file" 2>/dev/null)" || { REPLY="the report cannot be read"; return 1; }
    # ^ why named, not "no header"; an empty report => the worker stopped before its frame (MT-F5 of manual test E)
    if [ "$size" -eq 0 ]; then REPLY="the worker gave no report (for example git cannot read this account's config)"; return 1; fi
    if [ "$size" -gt "$SYS_FRAME_MAX_BYTES" ]; then REPLY="the report is larger than $SYS_FRAME_MAX_BYTES bytes"; return 1; fi
    # ^ security read -N bounds the bytes read (F3 of review E); a file grown after the stat != size => refused; read drops NUL => != size
    { IFS= read -r -d '' -N "$((SYS_FRAME_MAX_BYTES + 1))" buf <"$file"; } 2>/dev/null || [ -n "$buf" ] || { REPLY="the report cannot be read"; return 1; }
    if [ "${#buf}" -ne "$size" ] || [[ $buf != *$'\n' ]]; then REPLY="the report holds a NUL byte or ends without a newline"; return 1; fi
    split_lines "${buf%$'\n'}"
    lines=("${SPLIT_LINES[@]}")
    n="${#lines[@]}"
    if [ "$n" -lt 2 ] || [ "${lines[0]}" != "$ACCT_MAGIC" ]; then REPLY="the report has no header"; return 1; fi
    if ! gsg_re "${lines[n - 1]}" "$SYS_FRAME_END_RE" SYS_FRAME_END_RE || [ "$((10#${BASH_REMATCH[1]}))" -ne $((n - 2)) ]; then
        REPLY="the report has no trailer or a wrong row count"
        return 1
    fi
    for ((i = 1; i < n - 1; i++)); do
        if ! gsg_re "${lines[i]}" "$SYS_FRAME_ROW_RE" SYS_FRAME_ROW_RE || [[ $ACCT_CLASSES != *" ${BASH_REMATCH[1]} "* ]] ||
            [ "${#BASH_REMATCH[4]}" -gt "$ACCT_FILE_MAX" ]; then
            REPLY="line $((i + 1)) of the report breaks the schema"
            return 1
        fi
        SYS_FRAME_ROWS+=("${lines[i]#row$'\t'}")
    done
}

# ^ invariant sys_audit_worker_ok RC FILE; rc 0 = the worker ended 0, 1 or 2 with a valid frame; rc 1 sets REPLY = why the account is incomplete
sys_audit_worker_ok() {
    case "$1" in
        0 | 1 | 2) ;;
        124 | 137) REPLY="the worker did not finish within $SYS_AUDIT_SECONDS seconds"; return 1 ;;
        *) REPLY="the worker failed (status $1)"; return 1 ;;
    esac
    sys_frame_validate "$2"
}

# ^ invariant sys_passwd_read FILE fills SYS_ACCT_NAME, _UID, _GID and _HOME from passwd lines in FILE, read as data
# ^ invariant SYS_ACCT_CAPPED=1 = more than SYS_AUDIT_MAX_ACCOUNTS accounts or lines; SYS_ACCT_BAD = lines of no passwd shape; rc 1 = unreadable
sys_passwd_read() {
    local line rest name uid gid home
    local -a lines=()
    SYS_ACCT_NAME=() SYS_ACCT_UID=() SYS_ACCT_GID=() SYS_ACCT_HOME=() SYS_ACCT_CAPPED=0 SYS_ACCT_BAD=0
    { mapfile -t -n $((SYS_PASSWD_MAX_LINES + 1)) lines <"$1"; } 2>/dev/null || return 1
    if [ "${#lines[@]}" -gt "$SYS_PASSWD_MAX_LINES" ]; then SYS_ACCT_CAPPED=1 && lines=("${lines[@]:0:SYS_PASSWD_MAX_LINES}"); fi
    for line in "${lines[@]}"; do
        case "$line" in "" | "#"*) continue ;; esac
        name="${line%%:*}" rest="${line#*:}" rest="${rest#*:}"
        uid="${rest%%:*}" rest="${rest#*:}" gid="${rest%%:*}" rest="${rest#*:}" rest="${rest#*:}" home="${rest%%:*}"
        if [ -z "$name" ] || [[ ! $uid =~ ^[0-9]{1,10}$ ]] || [[ ! $gid =~ ^[0-9]{1,10}$ ]]; then SYS_ACCT_BAD=$((SYS_ACCT_BAD + 1)) && continue; fi
        if [ "$((10#$uid))" -ge "$SYS_ID_INVALID" ] || [ "$((10#$gid))" -ge "$SYS_ID_INVALID" ]; then SYS_ACCT_BAD=$((SYS_ACCT_BAD + 1)) && continue; fi
        if [ "${#SYS_ACCT_NAME[@]}" -ge "$SYS_AUDIT_MAX_ACCOUNTS" ]; then SYS_ACCT_CAPPED=1 && break; fi
        SYS_ACCT_NAME+=("$name") SYS_ACCT_UID+=("$uid") SYS_ACCT_GID+=("$gid") SYS_ACCT_HOME+=("$home")
    done
}

# ^ security the worker runs as the account (sys_drop_cmd); Linux setpriv = no capability, no_new_privs; macOS sudo -n; env -i, no login shell
# ^ invariant sys_audit_launch I starts the worker of account I in the background (SYS_AUDIT_PIDS[I]); rc 1 sets REPLY = why it did not start
# ^ invariant under the seam the worker runs as the caller without setpriv (design §7.5); its seam variables pass, nothing else does
sys_audit_launch() {
    local i="$1" line gids=""
    local -a seam=() repos=()
    if [ "$SYS_AUDIT_REPOS" -eq 1 ]; then repos=(--with-repos); fi
    if sys_is_windows; then
        win_audit_launch "$i" "${repos[@]}"
        return "$?"
    fi
    if sys_test_mode; then
        seam=("GSG_SYSTEM_TEST_ROOT=$GSG_SYSTEM_TEST_ROOT" "TMPDIR=${TMPDIR:-/tmp}")
        if [ -n "${GIT_CONFIG_SYSTEM:-}" ]; then seam+=("GIT_CONFIG_SYSTEM=$GIT_CONFIG_SYSTEM"); fi
    elif ! sys_is_darwin; then
        line="$("$SYS_AUDIT_TIMEOUT" "$SYS_AUDIT_ID_SECONDS" "$SYS_AUDIT_ID" -G -- "${SYS_ACCT_NAME[i]}" 2>/dev/null)" ||
            { REPLY="the groups of the account cannot be read" && return 1; }
        gids="${line// /,}"
        if [[ ! $gids =~ ^[0-9]{1,10}(,[0-9]{1,10})*$ ]]; then REPLY="the groups of the account cannot be read" && return 1; fi
    fi
    sys_drop_cmd "$SYS_EXEC_SETSID" "$SYS_AUDIT_TIMEOUT" "$SYS_AUDIT_SECONDS" "${SYS_ACCT_UID[i]}" "${SYS_ACCT_GID[i]}" "$gids" || return 1
    # ^ security F1 of review E, G1 of E2; fds > 2 closed before setsid => no root descriptor, no controlling terminal; no fork => PIDS = the worker
    (cd / && sys_close_fds && exec "${SYS_DROP[@]}" "$SYS_EXEC_ENV" -i "HOME=${SYS_ACCT_HOME[i]}" "PATH=$PATH" LC_ALL=C "${seam[@]}" \
        "$SYS_BASH" --norc --noprofile "$SYS_AUDIT_CLI" doctor --account-report --frame "${repos[@]}" </dev/null >"$SYS_AUDIT_WORK/acct.$i" 2>/dev/null) &
    SYS_AUDIT_PIDS[i]=$!
}

# ^ invariant sys_audit_collect I waits for worker I; SYS_ACCT_RESULT[I] = the worse of its exit status and its rows; a bad frame = incomplete
sys_audit_collect() {
    local i="$1" rc=0 v=0 r
    wait "${SYS_AUDIT_PIDS[i]}" || rc=$?
    SYS_AUDIT_PIDS[i]=""
    SYS_ACCT_ROWS[i]=""
    if ! sys_audit_worker_ok "$rc" "$SYS_AUDIT_WORK/acct.$i"; then
        # ^ coupled lib/platform/win_accounts.sh:win_audit_launch writes why.I; no other platform has the file
        if [ -s "$SYS_AUDIT_WORK/why.$i" ]; then REPLY="$(<"$SYS_AUDIT_WORK/why.$i")"; fi
        SYS_ACCT_RESULT[i]=incomplete SYS_ACCT_WHY[i]="$REPLY"
        return 0
    fi
    acct_verdict "${SYS_FRAME_ROWS[@]}" || v=$?
    if [ "$rc" -gt "$v" ]; then v="$rc"; fi
    for r in "${SYS_FRAME_ROWS[@]}"; do SYS_ACCT_ROWS[i]+="$r"$'\n'; done
    case "$v" in
        0) SYS_ACCT_RESULT[i]=complete ;;
        1) SYS_ACCT_RESULT[i]=gap ;;
        *) SYS_ACCT_RESULT[i]=incomplete SYS_ACCT_WHY[i]="the account's report is incomplete" ;;
    esac
}

# ^ invariant sys_account_skip I; rc 0 = account I needs no worker, its result is set; rc 1 = it gets one
sys_account_skip() {
    local i="$1"
    if sys_is_windows; then win_account_skip "$i"; return; fi
    if [ "${SYS_ACCT_UID[i]}" -eq 0 ]; then SYS_ACCT_RESULT[i]=privileged && return 0; fi
    case "${SYS_ACCT_HOME[i]}" in
        /*) return 1 ;;
    esac
    SYS_ACCT_RESULT[i]=incomplete SYS_ACCT_WHY[i]="the home in the passwd database is not an absolute path"
}

# ^ invariant every account gets a result; at most SYS_AUDIT_PARALLEL workers run, the oldest is collected first; each worker is bounded by timeout
sys_audit_accounts() {
    local i n="${#SYS_ACCT_NAME[@]}"
    local -a queue=()
    SYS_ACCT_RESULT=() SYS_ACCT_ROWS=() SYS_ACCT_WHY=() SYS_AUDIT_PIDS=()
    for ((i = 0; i < n; i++)); do
        SYS_ACCT_ROWS[i]="" SYS_ACCT_WHY[i]=""
        if sys_account_skip "$i"; then continue; fi
        if [ "${#queue[@]}" -ge "$SYS_AUDIT_PARALLEL" ]; then sys_audit_collect "${queue[0]}" && queue=("${queue[@]:1}"); fi
        if sys_audit_launch "$i"; then queue+=("$i"); else SYS_ACCT_RESULT[i]=incomplete SYS_ACCT_WHY[i]="$REPLY"; fi
    done
    for i in "${queue[@]}"; do sys_audit_collect "$i"; done
}

# ^ invariant SYS_BASE_ROWS = "LEVEL TAB text" per trusted git (one per physical folder) and the generation's execution check
# ^ invariant SYS_BASE_RESULT 0 = every git runs both events with our current command, 1 = a known gap, 2 = a probe failed
sys_audit_baseline() {
    local d g real seen=" " out probe class rest pre msg cmd lvl
    SYS_BASE_ROWS=() SYS_BASE_RESULT=0
    sys_git_dirs
    for d in "${SYS_GIT_DIRS[@]}"; do
        g="$d/git"
        if [ ! -f "$g" ] || [ ! -x "$g" ]; then continue; fi
        real="$(CDPATH='' cd -P -- "$d" 2>/dev/null && pwd -P)" || real="$d"
        if [[ $seen == *" $real "* ]]; then continue; fi
        seen+="$real "
        if ! install_git_is_new_enough "$g"; then
            SYS_BASE_ROWS+=("PROBLEM"$'\t'"git $g: older than $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR; it runs no config hook, its commits are not scanned")
            if [ "$SYS_BASE_RESULT" -lt 1 ]; then SYS_BASE_RESULT=1; fi
            continue
        fi
        out="$(SYS_GIT="$g" sys_status_probe)"
        probe="${out%%$'\n'*}"
        class="${out#*$'\n'}"
        if [[ $probe != ok$'\t'*$'\t'* ]]; then
            SYS_BASE_ROWS+=("PROBLEM"$'\t'"git $g: the neutral git hook list of the system scope failed") && SYS_BASE_RESULT=2
            continue
        fi
        rest="${probe#ok$'\t'}"
        pre="${rest%%$'\t'*}"
        msg="${rest#*$'\t'}"
        msg="${msg%%$'\t'*}"
        lvl=PROBLEM
        case "$class" in
            gen$'\t'"$SYS_ST_GENERATION") cmd="ours (generation $SYS_ST_GENERATION)" ;;
            gen$'\t'*) cmd="ours, another generation (${class#*$'\t'})" ;;
            none$'\t'*) cmd="missing" ;;
            *) cmd="foreign" ;;
        esac
        if [ "$pre" = effective ] && [ "$msg" = effective ] && [ "$cmd" = "ours (generation $SYS_ST_GENERATION)" ]; then lvl=ok; fi
        if [ "$lvl" != ok ] && [ "$SYS_BASE_RESULT" -lt 1 ]; then SYS_BASE_RESULT=1; fi
        SYS_BASE_ROWS+=("$lvl"$'\t'"git $g: pre-commit $pre, commit-msg $msg, command $cmd")
    done
    if GSG_STAGE="$SYS_AUDIT_WORK" INSTALL_TIMEOUT_BIN="$SYS_AUDIT_TIMEOUT" sys_gen_exec_check "$SYS_ST_GENERATION"; then
        SYS_BASE_ROWS+=("ok"$'\t'"generation $SYS_ST_GENERATION: runs as an ordinary account")
    else
        SYS_BASE_ROWS+=("PROBLEM"$'\t'"generation $SYS_ST_GENERATION: does not run as an ordinary account (cause above)")
        if [ "$SYS_BASE_RESULT" -lt 1 ]; then SYS_BASE_RESULT=1; fi
    fi
}

# ^ invariant sys_account_id ID sets REPLY = the id with its kind for a row
sys_account_id() {
    REPLY="uid $1"
    if sys_is_windows; then REPLY="SID $1"; fi
}

# ^ invariant prints the machine baseline; per account one header line and its rows; names keep printable bytes only
sys_audit_print() {
    local i r name
    local -x LC_ALL=C
    printf 'machine baseline:\n'
    for r in "${SYS_BASE_ROWS[@]}"; do
        ui_mark 1 "${r%%$'\t'*}"
        printf '  %s %s\n' "$REPLY" "${r#*$'\t'}"
    done
    for i in "${!SYS_ACCT_NAME[@]}"; do
        name="${SYS_ACCT_NAME[i]//[^[:print:]]/?}"
        case "${SYS_ACCT_RESULT[i]}" in
            complete) r="complete, no gap" ;;
            gap) r="known gap" ;;
            privileged) r="privileged, machine baseline only" ;;
            *) r="incomplete" ;;
        esac
        if [ -n "${SYS_ACCT_MARK[i]:-}" ]; then r+=" [${SYS_ACCT_MARK[i]//,/, }]"; fi
        sys_account_id "${SYS_ACCT_UID[i]}"
        printf 'account %s (%s): %s\n' "$name" "$REPLY" "$r"
        if [ -n "${SYS_ACCT_WHY[i]}" ]; then acct_print_rows "  " "incomplete"$'\t-\t-\t'"${SYS_ACCT_WHY[i]}"$'\t-'; fi
        if [ -z "${SYS_ACCT_ROWS[i]}" ]; then continue; fi
        split_lines "${SYS_ACCT_ROWS[i]%$'\n'}"
        acct_print_rows "  " "${SPLIT_LINES[@]}"
    done
}

# ^ invariant every program the audit runs by path is protected in the trusted folders; setpriv, id and getent only outside the seam; rc 1 = named
sys_audit_tools() {
    local t bad=0
    local -a want=(timeout env setsid sha256sum readlink sleep)
    if sys_is_windows; then
        want=(timeout env sha256sum readlink sleep)
    elif ! sys_test_mode && ! sys_is_darwin; then
        want+=(setpriv id getent)
    fi
    for t in "${want[@]}"; do
        if ! sys_find_tool "$t"; then sys_say "$t was not found as a protected program in ${SYS_TRUSTED_DIRS[*]}" && bad=1 && continue; fi
        # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh and lib/install/install_system_gen.sh:sys_gen_exec_check
        case "$t" in
            timeout) SYS_AUDIT_TIMEOUT="$REPLY" ;;
            env) SYS_EXEC_ENV="$REPLY" ;;
            setsid) SYS_EXEC_SETSID="$REPLY" ;;
            sha256sum) SYS_AUDIT_SHA="$REPLY" ;;
            readlink) SYS_LOCK_READLINK="$REPLY" ;;
            sleep) SYS_LOCK_SLEEP="$REPLY" ;;
            id) SYS_AUDIT_ID="$REPLY" ;;
            getent) SYS_AUDIT_GETENT="$REPLY" ;;
        esac
    done
    return "$bad"
}

# ^ invariant EXIT trap of doctor --system; running workers get TERM and are reaped, the private work dir and a snapshot temp go, the lock is released
sys_audit_exit() {
    local p
    for p in "${SYS_AUDIT_PIDS[@]}"; do
        if [ -n "$p" ]; then kill -TERM "$p" 2>/dev/null || :; fi
    done
    for p in "${SYS_AUDIT_PIDS[@]}"; do
        if [ -n "$p" ]; then wait "$p" 2>/dev/null || :; fi
    done
    if sys_is_windows; then win_audit_stop || :; fi
    if [ -n "$SYS_SNAP_TMP" ]; then rm -f -- "$SYS_SNAP_TMP" || :; fi
    if [ -n "$SYS_AUDIT_WORK" ]; then rm -rf -- "$SYS_AUDIT_WORK" || :; fi
    if [ -n "$SYS_LOCK_ID" ]; then SYS_LOCK="$SYS_VAR/accounts.lock" sys_lock_release || :; fi
}

# ^ invariant sys_snapshot_write NOW WORD; mode 600 in SYS_VAR, moved over the last one under accounts.lock only if state and target still match
# ^ security the snapshot holds classes, keys, scopes and paths, never a config value; rc 1 sets REPLY = why it was not saved
sys_snapshot_write() {
    local now="$1" word="$2" i r name yn=no
    local SYS_LOCK="$SYS_VAR/accounts.lock"
    local -x LC_ALL=C
    if [ "$SYS_AUDIT_REPOS" -eq 1 ]; then yn=yes; fi
    SYS_SNAP_TMP="$(mktemp "$SYS_VAR/accounts.tmp.XXXXXX")" || { SYS_SNAP_TMP="" && REPLY="cannot create a file in $SYS_VAR" && return 1; }
    if {
        printf '%s\n' "$SYS_SNAP_MAGIC" "generation=$SYS_ST_GENERATION" "target_identity=$SYS_AUDIT_IDENT" "target_sha256=$SYS_AUDIT_SHA256" "time=$now" \
            "bounds=accounts:${#SYS_ACCT_NAME[@]}/$SYS_AUDIT_MAX_ACCOUNTS repos:$yn" "result=$word"
        for i in "${!SYS_ACCT_NAME[@]}"; do
            name="${SYS_ACCT_NAME[i]//[^[:print:]]/?}"
            printf 'acct\t%s\t%s\t%s\n' "${SYS_ACCT_UID[i]}" "$name" "${SYS_ACCT_RESULT[i]}"
            if [ -z "${SYS_ACCT_ROWS[i]}" ]; then continue; fi
            split_lines "${SYS_ACCT_ROWS[i]%$'\n'}"
            for r in "${SPLIT_LINES[@]}"; do printf 'row\t%s\t%s\n' "${SYS_ACCT_UID[i]}" "$r"; done
        done
    } >"$SYS_SNAP_TMP"; then
        chmod 600 -- "$SYS_SNAP_TMP" || { REPLY="cannot write $SYS_SNAP_TMP" && return 1; }
    else
        REPLY="cannot write $SYS_SNAP_TMP"
        return 1
    fi
    sys_lock_take 2 2>/dev/null || { REPLY="another doctor --system holds $SYS_LOCK" && return 1; }
    if ! sys_state_load 2>/dev/null || [ "$SYS_ST_GENERATION" != "$SYS_AUDIT_GEN" ] || ! sys_audit_target_ids || [ "$REPLY" != "$SYS_AUDIT_IDENT $SYS_AUDIT_SHA256" ]; then
        sys_lock_release || :
        REPLY="the machine changed during the audit; run doctor --system again"
        return 1
    fi
    mv -f -- "$SYS_SNAP_TMP" "$SYS_VAR/accounts" || { sys_lock_release || : && REPLY="cannot replace $SYS_VAR/accounts" && return 1; }
    SYS_SNAP_TMP=""
    sys_lock_release || { REPLY="cannot release $SYS_LOCK" && return 1; }
}

# ^ invariant REPLY = "IDENTITY SHA256" of the system config target; rc 1 = either cannot be read
sys_audit_target_ids() {
    local ident out
    sys_target_identity "$SYS_TARGET" 2>/dev/null || return 1
    ident="$REPLY"
    out="$("$SYS_AUDIT_SHA" -- "$SYS_TARGET" 2>/dev/null)" || return 1
    out="${out%% *}"
    if [[ ! $out =~ ^[0-9a-f]{64}$ ]]; then return 1; fi
    REPLY="$ident $out"
}

# ^ invariant REPLY = the passwd lines to read; the seam's etc/passwd, else getent passwd (LDAP and SSSD accounts too) bounded by timeout
sys_audit_passwd_source() {
    if sys_test_mode; then REPLY="$GSG_SYSTEM_TEST_ROOT/etc/passwd" && return 0; fi
    if sys_is_darwin; then
        sys_passwd_text || return 1
        printf '%s\n' "$REPLY" >"$SYS_AUDIT_WORK/passwd" || return 1
        REPLY="$SYS_AUDIT_WORK/passwd"
        return 0
    fi
    REPLY="$SYS_AUDIT_WORK/passwd"
    "$SYS_AUDIT_TIMEOUT" "$SYS_GETENT_SECONDS" "$SYS_AUDIT_GETENT" passwd >"$REPLY" 2>/dev/null
}

# ^ invariant sys_audit_account_list fills the SYS_ACCT arrays; rc 1 = the list cannot be read, said
sys_audit_account_list() {
    if sys_is_windows; then
        win_accounts_read || { sys_say "the accounts of Windows cannot be read: $REPLY; nothing audited" && return 1; }
        return 0
    fi
    if ! sys_audit_passwd_source || ! sys_passwd_read "$REPLY"; then sys_say "the passwd database cannot be read; nothing audited" && return 1; fi
}

# ^ invariant doctor --system [--with-repos] as root (or the seam); exit 0 every account complete, 1 a known gap, 2 an incomplete account or audit
# ^ security a cap, a bad frame, a timeout or a lost snapshot is exit 2, never an all-clear (design §7.5)
system_audit_run() {
    local now word rc=0 c=0 g=0 inc=0 p=0 i saved="snapshot saved"
    SYS_AUDIT_REPOS="$1" SYS_AUDIT_PIDS=() SYS_AUDIT_WORK="" SYS_SNAP_TMP="" SYS_LOCK_ID=""
    sys_paths_init || return 2
    umask 077
    if ! sys_git_select >/dev/null 2>&1; then sys_say "no trusted git $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR or newer in ${SYS_TRUSTED_DIRS[*]}; nothing audited" && return 2; fi
    sys_target_resolve >/dev/null || return 2
    sys_state_load || return 2
    if [ "$SYS_ST_EXISTS" -ne 1 ]; then sys_say "no system install (no machine state at $SYS_STATE); nothing audited" && return 2; fi
    sys_audit_tools || return 2
    sys_audit_target_ids || { sys_say "cannot read $SYS_TARGET; nothing audited" && return 2; }
    SYS_AUDIT_IDENT="${REPLY% *}" SYS_AUDIT_SHA256="${REPLY#* }" SYS_AUDIT_GEN="$SYS_ST_GENERATION"
    SYS_AUDIT_CLI="$SYS_RELEASES/$SYS_ST_GENERATION/share/bin/$GSG_NAME"
    trap sys_audit_exit EXIT
    sys_signal_traps || return 2
    SYS_AUDIT_WORK="$(mktemp -d "$SYS_VAR/audit.XXXXXX")" || { SYS_AUDIT_WORK="" && sys_say "cannot create a work dir in $SYS_VAR" && return 2; }
    sys_audit_account_list || return 2
    sys_audit_baseline
    sys_audit_accounts
    sys_audit_print
    # ^ invariant design §5; the auto-update rows follow the baseline and never feed rc (#193's 0/1/2)
    # shellcheck disable=SC2034 # read by lib/inspect/status.sh:status_line
    STATUS_PROBLEMS=0 STATUS_WARNINGS=0 STATUS_SECTION=""
    sys_status_au_load
    sys_status_update_rows 1 doctor
    for i in "${!SYS_ACCT_NAME[@]}"; do
        case "${SYS_ACCT_RESULT[i]}" in complete) c=$((c + 1)) ;; gap) g=$((g + 1)) ;; privileged) p=$((p + 1)) ;; *) inc=$((inc + 1)) ;; esac
    done
    rc="$SYS_BASE_RESULT"
    if [ "$g" -gt 0 ] && [ "$rc" -lt 1 ]; then rc=1; fi
    if [ "$inc" -gt 0 ] || [ "$SYS_ACCT_CAPPED" -eq 1 ] || [ "$SYS_ACCT_BAD" -gt 0 ]; then rc=2; fi
    if [ "$SYS_ACCT_CAPPED" -eq 1 ]; then printf 'incomplete: more than %s accounts; the rest were not audited\n' "$SYS_AUDIT_MAX_ACCOUNTS"; fi
    word=passwd
    if sys_is_windows; then word="Windows account"; fi
    if [ "$SYS_ACCT_BAD" -gt 0 ]; then printf 'incomplete: %s %s lines could not be read as an account\n' "$SYS_ACCT_BAD" "$word"; fi
    if sys_is_darwin && ! sys_test_mode; then
        sys_dscl_extra_nodes "$SYS_AUDIT_TIMEOUT"
        case "$?" in
            0) printf 'incomplete: accounts from directory services (%s) are not audited\n' "$REPLY" && rc=2 ;;
            2) printf 'incomplete: the directory search policy cannot be read\n' && rc=2 ;;
        esac
    fi
    word=complete
    if [ "$rc" -eq 1 ]; then word=gap; elif [ "$rc" -eq 2 ]; then word=incomplete; fi
    printf -v now '%(%s)T' -1
    if ! sys_snapshot_write "$now" "$word"; then saved="snapshot not saved: $REPLY" && rc=2; fi
    printf 'summary: %s accounts: %s complete without a gap, %s with a known gap, %s incomplete, %s privileged; %s\n' \
        "${#SYS_ACCT_NAME[@]}" "$c" "$g" "$inc" "$p" "$saved"
    printf 'search: each account as itself: every git on the trusted PATH, its global and system config'
    if [ "$SYS_AUDIT_REPOS" -eq 1 ]; then printf ', the repositories under its home'; fi
    printf '; a session started before a change is not seen\n'
    return "$rc"
}

# ^ invariant sys_time_text EPOCH sets REPLY = the time in UTC to the minute
sys_time_text() {
    local -x TZ=UTC0
    printf -v REPLY '%(%Y-%m-%d %H:%M UTC)T' "$1"
}

# ^ invariant sys_snapshot_unknown WHEN SEEN; a WARNING row per account of the local passwd file whose "uid:name" is not in SEEN
# ^ why the local passwd file, not getent; status runs no account lookup, an LDAP account missing here is listed by doctor --system
# ^ why macOS reads the local directory node (sys_passwd_text), not /etc/passwd; the macOS file lists no account a person uses (#189)
sys_snapshot_unknown() {
    local when="$1" seen="$2" root="" i name
    local -x LC_ALL=C
    if sys_is_windows; then
        win_accounts_read || return 0
    elif sys_is_darwin; then
        sys_passwd_text || return 0
        sys_passwd_read <(printf '%s\n' "$REPLY") || return 0
    else
        if sys_test_mode; then root="$GSG_SYSTEM_TEST_ROOT"; fi
        sys_passwd_read "$root/etc/passwd" || return 0
    fi
    for i in "${!SYS_ACCT_NAME[@]}"; do
        name="${SYS_ACCT_NAME[i]//[^[:print:]]/?}"
        if [[ $seen == *" ${SYS_ACCT_UID[i]}:$name "* ]]; then continue; fi
        sys_account_id "${SYS_ACCT_UID[i]}" || continue
        status_line WARNING "account $name ($REPLY)" "unknown (not in the audit of $when)"
    done
}

# ^ invariant sys_snapshot_account_rows WHEN STALE LINE...; one row per acct line; SEEN = " uid:name ..." of the accounts listed
sys_snapshot_account_rows() {
    local when="$1" stale="$2" line rest uid name res word lvl
    shift 2
    SEEN=" "
    for line in "$@"; do
        if [[ $line != acct$'\t'*$'\t'*$'\t'* ]]; then continue; fi
        rest="${line#acct$'\t'}"
        uid="${rest%%$'\t'*}"
        rest="${rest#*$'\t'}"
        name="${rest%%$'\t'*}"
        res="${rest#*$'\t'}"
        SEEN+="$uid:$name "
        lvl=WARNING
        case "$res" in
            complete) word="complete, no gap" lvl=ok ;;
            privileged) word="privileged, machine baseline only" lvl=ok ;;
            gap) word="known gap" ;;
            *) word="incomplete" ;;
        esac
        sys_account_id "$uid"
        if [ -n "$stale" ]; then
            status_line WARNING "account $name ($REPLY)" "stale ($stale; $word at $when)"
        else
            status_line "$lvl" "account $name ($REPLY)" "$word (audit $when)"
        fi
    done
}

# ^ invariant status --system as root lists the accounts of the last doctor --system; WARNING at most, the exit status never changes (design §7.5)
# ^ invariant stale = another generation or system config than the audit saw, else older than SYS_SNAP_MAX_AGE seconds
sys_snapshot_rows() {
    local f="$SYS_VAR/accounts" line gen="" ident="" cur="" t="" bounds="" when stale="" now
    local -a lines=()
    status_section accounts
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then
        sys_cli_name "${SYS_ST_GENERATION:-<generation>}"
        status_line info accounts "no audit yet; run $REPLY doctor --system"
        return 0
    fi
    { mapfile -t -n $((SYS_SNAP_MAX_LINES + 1)) lines <"$f"; } 2>/dev/null || lines=()
    for line in "${lines[@]:1:7}"; do
        case "$line" in
            generation=*) gen="${line#*=}" ;;
            target_identity=*) ident="${line#*=}" ;;
            time=*) t="${line#*=}" ;;
            bounds=*) bounds="${line#*=}" ;;
        esac
    done
    if [ "${#lines[@]}" -gt "$SYS_SNAP_MAX_LINES" ] || [ "${lines[0]:-}" != "$SYS_SNAP_MAGIC" ] || [[ ! $t =~ ^[0-9]{1,12}$ ]]; then
        status_line WARNING accounts "the last audit in $f cannot be read; run doctor --system again"
        return 0
    fi
    if sys_target_identity "$SYS_TARGET" 2>/dev/null; then cur="$REPLY"; fi
    sys_time_text "$t"
    when="$REPLY"
    printf -v now '%(%s)T' -1
    # ^ invariant system config compared by dev:inode only (git's writes rename); an in-place edit keeping the inode = not stale (doc:system-install)
    if [ "$gen" != "${SYS_ST_GENERATION:-}" ] || [ -z "$cur" ] || [ "$cur" != "$ident" ]; then
        stale="another generation or system config"
    elif [ $((now - 10#$t)) -gt "$SYS_SNAP_MAX_AGE" ]; then
        stale="older than 24 hours"
    fi
    status_line info accounts "last audit $when (generation ${gen//[^[:print:]]/?}, ${bounds//[^[:print:]]/?})"
    sys_snapshot_account_rows "$when" "$stale" "${lines[@]}"
    sys_snapshot_unknown "$when" "$SEEN"
}
