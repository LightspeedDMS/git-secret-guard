# shellcheck shell=bash

# ^ invariant #190 the Windows bodies of the account audit; lib/inspect/system_audit.sh dispatches here through sys_is_windows
# ^ invariant SYS_ACCT_UID holds the SID, SYS_ACCT_GID stays "", SYS_ACCT_MARK the marks of the helper (disabled service no-profile profile-unloaded or "")

# ^ external the regcomp of Git for Windows refuses a repetition count above 255 (measured) => the length is bounded by WIN_ACCT_LINE_MAX
WIN_ACCT_LINE_RE=$'^account\t(S-1-[0-9-]{1,180})\t([^\t]+)\t([^\t]+)\t([a-z,-]{1,64})$'
WIN_ACCT_LINE_MAX=2048
WIN_SID_SYSTEM=S-1-5-18
# ^ external service SIDs of virtual accounts (one per service, per IIS pool, per virtual machine); no logon type of a task gives their token (not proven)
WIN_VIRTUAL_SID_RE='^S-1-5-(80|82|83|90|96)-'

# ^ invariant win_accounts_read fills SYS_ACCT_NAME, _UID, _GID, _HOME and _MARK; rc 1 sets REPLY; SYS_ACCT_CAPPED and SYS_ACCT_BAD as sys_passwd_read
# ^ invariant under the seam the list is etc/accounts of the sandbox in the helper's own line format, as etc/passwd on Linux
win_accounts_read() {
    local line sid name home marks
    local -a lines=()
    SYS_ACCT_NAME=() SYS_ACCT_UID=() SYS_ACCT_GID=() SYS_ACCT_HOME=() SYS_ACCT_MARK=() SYS_ACCT_CAPPED=0 SYS_ACCT_BAD=0
    if sys_test_mode; then
        { mapfile -t -n "$WIN_MAX_ANSWER" lines <"$GSG_SYSTEM_TEST_ROOT/etc/accounts"; } 2>/dev/null || { REPLY="etc/accounts of the sandbox cannot be read"; return 1; }
    else
        win_helper accounts || return 1
        lines=("${WIN_OUT[@]}")
    fi
    # shellcheck disable=SC2034 # SYS_ACCT_CAPPED and the SYS_ACCT arrays are read by lib/inspect/system_audit.sh
    for line in "${lines[@]}"; do
        if [ "${#line}" -gt "$WIN_ACCT_LINE_MAX" ] || ! gsg_re "$line" "$WIN_ACCT_LINE_RE" WIN_ACCT_LINE_RE; then SYS_ACCT_BAD=$((SYS_ACCT_BAD + 1)); continue; fi
        sid="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}" home="${BASH_REMATCH[3]}" marks="${BASH_REMATCH[4]}"
        if [ "${#SYS_ACCT_NAME[@]}" -ge "$SYS_AUDIT_MAX_ACCOUNTS" ]; then SYS_ACCT_CAPPED=1; break; fi
        if [ "$marks" = - ]; then marks=""; fi
        SYS_ACCT_NAME+=("$name") SYS_ACCT_UID+=("$sid") SYS_ACCT_GID+=("") SYS_ACCT_HOME+=("$home") SYS_ACCT_MARK+=("$marks")
    done
    if [ "${#SYS_ACCT_NAME[@]}" -eq 0 ]; then REPLY="Windows listed no account"; return 1; fi
}

# ^ invariant win_account_skip I; rc 0 = account I needs no worker, SYS_ACCT_RESULT[I] and SYS_ACCT_WHY[I] are set; rc 1 = SYS_ACCT_HOME[I] is its POSIX home
# ^ why no-profile = complete, not incomplete; without a profile there is no home and no per-user git config, the machine baseline is all it has
win_account_skip() {
    local i="$1" marks=",${SYS_ACCT_MARK[$1]}," why="" home
    if [ "${SYS_ACCT_UID[i]}" = "$WIN_SID_SYSTEM" ]; then SYS_ACCT_RESULT[i]=privileged; return 0; fi
    if [[ $marks == *,no-profile,* ]]; then SYS_ACCT_RESULT[i]=complete; return 0; fi
    if [[ $marks == *,disabled,* ]]; then
        why="the account is disabled; Windows starts nothing as it"
    elif [[ ${SYS_ACCT_UID[i]} =~ $WIN_VIRTUAL_SID_RE ]]; then
        why="the virtual account of a service; no task runs as it"
    elif ! win_canon "${SYS_ACCT_HOME[i]}"; then
        why="its profile folder cannot be used: $REPLY"
    elif [ ! -d "$REPLY" ]; then
        why="its profile folder $REPLY does not exist"
    elif ! home="$(/usr/bin/cygpath -u -- "$REPLY")"; then
        why="its profile folder cannot be named"
    else
        SYS_ACCT_HOME[i]="$home"
        return 1
    fi
    # shellcheck disable=SC2034 # the result arrays are read by lib/inspect/system_audit.sh
    SYS_ACCT_RESULT[i]=incomplete SYS_ACCT_WHY[i]="$why"
}

# ^ invariant win_audit_launch I [--with-repos] starts the worker of account I in the background (SYS_AUDIT_PIDS[I]), its frame in acct.I
# ^ why a file why.I, not REPLY; the worker runs in a subshell, its reason for not running is lost there otherwise
# ^ coupled lib/platform/win_system.sh:win_run_as reads the local WIN_RUN_ENV of its caller
win_audit_launch() {
    local i="$1" kind=s4u cli rows="$SYS_AUDIT_WORK/acct.$1" why="$SYS_AUDIT_WORK/why.$1"
    local -a report=(doctor --account-report --frame) WIN_RUN_ENV=("PATH=$PATH" "HOME=${SYS_ACCT_HOME[$1]}" LC_ALL=C)
    if [ "${2:-}" = --with-repos ]; then report+=(--with-repos); fi
    case "${SYS_ACCT_UID[i]}" in S-1-5-19 | S-1-5-20) kind=service ;; esac
    if sys_test_mode; then WIN_RUN_ENV+=("GSG_SYSTEM_TEST_ROOT=$GSG_SYSTEM_TEST_ROOT" "TMPDIR=${TMPDIR:-/tmp}" "GIT_CONFIG_SYSTEM=${GIT_CONFIG_SYSTEM:-}"); fi
    cli="$(/usr/bin/cygpath -u -- "$SYS_AUDIT_CLI")" || { REPLY="the command of the generation cannot be named"; return 1; }
    (
        rc=0
        win_run_as "${SYS_ACCT_UID[i]}" "$kind" "$SYS_AUDIT_SECONDS" "${cli%/bin/*}" "$cli" "${report[@]}" >"$rows" || rc=$?
        if [ "$rc" -eq "$WIN_RUN_FAILED" ]; then
            printf '%s; run doctor --account-report as this account\n' "${REPLY#the Windows check helper failed: }" >"$why"
        fi
        exit "$rc"
    ) </dev/null 2>/dev/null &
    # shellcheck disable=SC2034 # read by lib/inspect/system_audit.sh:sys_audit_collect
    SYS_AUDIT_PIDS[i]=$!
}

# ^ invariant win_audit_stop ends and removes every task of this command, and those a killed command left more than an hour ago; a failure is said
win_audit_stop() {
    if sys_test_mode; then return 0; fi
    if win_self_pid "$$" && win_helper run-clean "clean"$'\t'"$REPLY"$'\t'"$SYS_VAR"; then return 0; fi
    sys_say "tasks named git-secret-guard-run-* may be left in the Task Scheduler: $REPLY"
    return 1
}
