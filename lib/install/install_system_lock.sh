# shellcheck shell=bash

SYS_LOCK_WAIT=30
SYS_RECORD_MAX_LINES=20
SYS_RECORD_MAX_CHARS=8192
# shellcheck disable=SC2034 # read by lib/install/install_system_gen.sh:sys_state_load and lib/install/install_system.sh:sys_finalize
SYS_STATE_MAGIC="git-secret-guard system state 1"
SYS_PENDING_MAGIC="git-secret-guard system pending 1"
# shellcheck disable=SC2034 # read by lib/install/install_system_gen.sh:sys_state_load and lib/install/install_system_config.sh:sys_rollback_pending
SYS_STATE_KEYS=(version generation previous git target target_created target_identity command)
SYS_BINDING_RE='^[0-9]+\.[0-9]+(\.[0-9]+)? [0-9]+:[0-9]+ [0-9]+:[0-9]+$'
# shellcheck disable=SC2034 # read by lib/install/install_system_config.sh:sys_rollback_pending
SYS_PENDING_KEYS=(op target target_existed target_identity previous proposed command previous_command phases)
SYS_PHASES=" planned published checked command pre-commit commit-msg switched probed job-stopped job-gone action-gone checkout-gone commit-msg-gone pre-commit-gone command-gone config-deleted "
SYS_VERSION_RE='^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$'
SYS_IDENTITY_RE='^[0-9]+:[0-9]+$'
SYS_LOCK_ID=""
# ^ coupled lib/autoupdate/sysupdate*.sh and lib/install/install_system_update.sh write and read these records (#188, design §2)
# shellcheck disable=SC2034 # read by lib/autoupdate/sysupdate_enrol.sh:sys_autoupdate_load and lib/autoupdate/sysupdate.sh:sys_update_finish
SYS_AUTOUPDATE_MAGIC="git-secret-guard system autoupdate 1" SYS_UPDATE_MAGIC="git-secret-guard system update 1"
# shellcheck disable=SC2034 # read by lib/install/install_system_update.sh:sys_update_letin, written by lib/autoupdate/sysupdate.sh:sys_update_child
SYS_UPDATE_AUTH_MAGIC="git-secret-guard system update-auth 1"
# ^ coupled design §6; the per-user codes the system cycle reuses, its own after them; "" = current or updated
SYS_UPDATE_REASONS=" locked shallow no-origin not-on-main dirty fetch-failed ahead-of-tag bad-version not-at-tag bad-signature bad-signing-key \
no-signing-key no-ssh-keygen install-failed untrusted-checkout config-drift pending generation-changed tools "
# ^ coupled design §3.7 origin check; file:// only under the seam (root refuses every seam)
SYS_ORIGIN_RE='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/[A-Za-z0-9._/~-]+$'
SYS_SEAM_ORIGIN_RE='^file:///[A-Za-z0-9._/~-]+$'
# ^ external /proc/PID/stat has 52 fields (proc(5)); a field index above this is refused
SYS_PROC_STAT_MAX_FIELD=60

SYS_PS=/bin/ps
SYS_MONTHS=" Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec "
SYS_LSTART_RE='^[A-Z][a-z]{2} +([A-Z][a-z]{2}) +([0-9]{1,2}) +([0-9]{2}):([0-9]{2}):([0-9]{2}) +([0-9]{4})$'
# ^ invariant sys_civil_epoch Y M D HH MM SS (decimal numbers, a checked date) sets REPLY = its UTC Unix time; days from civil
# ^ why bash arithmetic, not date -d; one program less to judge, and the same on both platforms
sys_civil_epoch() {
    local y="$1" m="$2" era yoe doy
    if [ "$m" -le 2 ]; then y=$((y - 1)); fi
    era=$((y / 400)) yoe=$((y % 400))
    if [ "$m" -gt 2 ]; then doy=$(((153 * (m - 3) + 2) / 5 + $3 - 1)); else doy=$(((153 * (m + 9) + 2) / 5 + $3 - 1)); fi
    REPLY=$(((era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468) * 86400 + $4 * 3600 + $5 * 60 + $6))
}

# ^ invariant sys_lstart_epoch TEXT sets REPLY = the UTC epoch of a ps lstart text ("Fri Dec 18 10:00:00 2026"); rc 1 = any other text
sys_lstart_epoch() {
    local mon pre y m d hh mm ss
    gsg_re "$1" "$SYS_LSTART_RE" SYS_LSTART_RE || return 1
    mon="${BASH_REMATCH[1]}" d=$((10#${BASH_REMATCH[2]})) hh=$((10#${BASH_REMATCH[3]})) mm=$((10#${BASH_REMATCH[4]}))
    ss=$((10#${BASH_REMATCH[5]})) y=$((10#${BASH_REMATCH[6]}))
    pre="${SYS_MONTHS%% "$mon" *}"
    if [ "$pre" = "$SYS_MONTHS" ]; then return 1; fi
    m=$((${#pre} / 4 + 1))
    if [ "$d" -lt 1 ] || [ "$d" -gt 31 ] || [ "$hh" -gt 23 ] || [ "$mm" -gt 59 ] || [ "$ss" -gt 60 ]; then return 1; fi
    sys_civil_epoch "$y" "$m" "$d" "$hh" "$mm" "$ss"
}

# ^ invariant sys_proc_ps PID sets SYS_PS_PPID and REPLY = the start epoch of PID from one /bin/ps read; rc 1 = no such process or an unjudged ps
# ^ external macOS ps prints lstart in TZ to the second (no /proc) => a pid reused within one second keeps its identity (rarities)
sys_proc_ps() {
    local line
    [[ $1 =~ ^[0-9]{1,10}$ ]] || return 1
    sys_path_protected "$SYS_PS" exec || return 1
    line="$(TZ=UTC0 LC_ALL=C "$SYS_PS" -o ppid=,lstart= -p "$1" 2>/dev/null)" || return 1
    [[ $line =~ ^\ *([0-9]+)\ +(.*[^ ])\ *$ ]] || return 1
    SYS_PS_PPID="${BASH_REMATCH[1]}"
    sys_lstart_epoch "${BASH_REMATCH[2]}"
}

# ^ invariant sys_proc_alive PID; rc 0 = the process exists
sys_proc_alive() {
    if sys_is_darwin; then sys_proc_ps "$1" >/dev/null; return; fi
    [ -e "/proc/$1" ]
}

# ^ invariant sys_proc_stat PID N sets REPLY = the Nth field after the comm of /proc/PID/stat (1 = ppid, 19 = start time); rc 1 = none or not a number
# ^ external the comm field may hold spaces and parentheses => the fields are read after the last ")"; macOS reads fields 1 and 19 from ps
sys_proc_stat() {
    local stat="" rest i
    if [[ ! $2 =~ ^[0-9]{1,2}$ ]] || [ "$2" -lt 1 ] || [ "$2" -gt "$SYS_PROC_STAT_MAX_FIELD" ]; then return 1; fi
    if sys_is_darwin; then
        case "$2" in 1 | 19) ;; *) return 1 ;; esac
        sys_proc_ps "$1" || return 1
        if [ "$2" = 1 ]; then REPLY="$SYS_PS_PPID"; fi
        return 0
    fi
    { IFS= read -r stat <"/proc/$1/stat"; } 2>/dev/null || return 1
    rest="${stat##*) }"
    for ((i = 0; i < $2; i++)); do
        if [ "${rest#* }" = "$rest" ]; then return 1; fi
        rest="${rest#* }"
    done
    rest="${rest%% *}"
    if [[ ! $rest =~ ^[0-9]+$ ]]; then return 1; fi
    REPLY="$rest"
}

# ^ invariant sys_proc_identity PID sets REPLY = PID:STARTTIME (field 22 of /proc/PID/stat); rc 1 = no such process
# ^ invariant on Windows PID is a Windows pid (MSYS pids differ per Git and session); rc 2 = Windows gave no answer
sys_proc_identity() {
    if sys_is_windows; then win_proc_identity "$1"; return; fi
    sys_proc_stat "$1" 19 || return 1
    REPLY="$1:$REPLY"
}

# ^ invariant sys_self_identity sets REPLY = the identity of this process, the text of its lock
sys_self_identity() {
    if sys_is_windows; then win_self_pid "$$" && win_proc_identity "$REPLY"; return; fi
    sys_proc_identity "$$"
}

# ^ invariant sys_link TEXT PATH makes the link PATH naming TEXT, never inside a folder at PATH; rc 1 = PATH exists
# ^ external MSYS ln -s copies its target and refuses a missing one unless winsymlinks:sys; other systems ignore the variable
sys_link() { MSYS=winsymlinks:sys ln -sT -- "$1" "$2"; }

# ^ invariant sys_lock_take [WAIT] takes SYS_LOCK (a link naming PID:STARTTIME) or refuses; a live holder is waited for at most WAIT tries of 1 s
# ^ security a dead holder or a reused pid (start time differs) is broken by mv -T and a re-read => a lock taken meanwhile is never removed
# ^ invariant SYS_LOCK_READLINK and SYS_LOCK_SLEEP = the judged paths of lib/install/install_system.sh:sys_install_tools_check (review F4)
sys_lock_take() {
    local wait="${1:-$SYS_LOCK_WAIT}" try held moved stale="$SYS_LOCK.stale.$$" rc
    sys_self_identity || { printf '%s: cannot read the identity of this process\n' "$GSG_NAME" >&2; return 1; }
    SYS_LOCK_ID="$REPLY"
    for ((try = 0; try <= wait; try++)); do
        held=""
        # ^ hazard ln -s without -T and a directory at SYS_LOCK => the link lands inside it, rc 0 (review F5; see lib/inspect/doctor_findings.sh)
        if sys_link "$SYS_LOCK_ID" "$SYS_LOCK" 2>/dev/null; then return 0; fi
        # ^ invariant a lock gone before its read was released between ln and readlink => retried within the bound, never refused
        if ! held="$("$SYS_LOCK_READLINK" -- "$SYS_LOCK" 2>/dev/null)" && [ ! -e "$SYS_LOCK" ] && [ ! -L "$SYS_LOCK" ]; then continue; fi
        if [ -z "$held" ] || [[ ! $held =~ $SYS_IDENTITY_RE ]]; then
            printf '%s: the lock %s names no process; remove it once no lifecycle command runs; nothing changed\n' "$GSG_NAME" "$SYS_LOCK" >&2
            SYS_LOCK_ID=""
            return 1
        fi
        rc=0
        sys_proc_identity "${held%%:*}" || rc=$?
        if [ "$rc" -eq 2 ] || { [ "$rc" -eq 0 ] && [ "$REPLY" = "$held" ]; }; then
            if [ "$try" -ge "$wait" ]; then break; fi
            "$SYS_LOCK_SLEEP" 1
            continue
        fi
        if ! mv -T -- "$SYS_LOCK" "$stale" 2>/dev/null; then continue; fi
        if ! moved="$("$SYS_LOCK_READLINK" -- "$stale")" || [ "$moved" != "$held" ]; then
            printf '%s: the lock %s changed while it was broken; it is kept as %s; nothing changed\n' "$GSG_NAME" "$SYS_LOCK" "$stale" >&2
            SYS_LOCK_ID=""
            return 1
        fi
        rm -f -- "$stale" || return 1
    done
    printf '%s: another lifecycle command (pid %s) holds %s; nothing changed\n' "$GSG_NAME" "${held%%:*}" "$SYS_LOCK" >&2
    SYS_LOCK_ID=""
    return 1
}

# ^ invariant removes SYS_LOCK only as long as it names this process, read before and after; rc 1 = it still names us, said on stderr
sys_lock_release() {
    local pass held
    if [ -z "$SYS_LOCK_ID" ]; then return 0; fi
    for pass in before after; do
        if [ ! -L "$SYS_LOCK" ]; then break; fi
        if ! held="$("$SYS_LOCK_READLINK" -- "$SYS_LOCK")"; then
            printf '%s: cannot read the lock %s; remove it once no lifecycle command runs\n' "$GSG_NAME" "$SYS_LOCK" >&2
            return 1
        fi
        if [ "$held" != "$SYS_LOCK_ID" ]; then break; fi
        if [ "$pass" = after ]; then
            printf '%s: the lock %s still names this run; remove it once no lifecycle command runs\n' "$GSG_NAME" "$SYS_LOCK" >&2
            return 1
        fi
        rm -f -- "$SYS_LOCK" || return 1
    done
    SYS_LOCK_ID=""
}

# ^ invariant sys_record_value_ok KEY VALUE; rc 0 = VALUE fits KEY of the state, pending, autoupdate, update or update-auth record
# ^ security no key of the three #188 records holds free text => git stderr or install output never reaches a record status reads
sys_record_value_ok() {
    local k="$1" v="$2" w
    if [ "${#v}" -gt "$SYS_RECORD_MAX_CHARS" ] || [[ $v == *[[:cntrl:]]* ]]; then return 1; fi
    case "$k" in
        version) gsg_re "$v" "$SYS_VERSION_RE" SYS_VERSION_RE ;;
        from | to) [ -z "$v" ] || gsg_re "$v" "$SYS_VERSION_RE" SYS_VERSION_RE ;;
        tag) [ "${v#v}" != "$v" ] && gsg_re "${v#v}" "$SYS_VERSION_RE" SYS_VERSION_RE ;;
        generation) sys_gen_id_valid "$v" ;;
        previous | proposed) [ -z "$v" ] || sys_gen_id_valid "$v" ;;
        git | target | checkout | target_dir | export) sys_abs_path "$v" ;;
        git_binding) gsg_re "$v" "$SYS_BINDING_RE" SYS_BINDING_RE ;;
        target_created | target_existed) [ "$v" = yes ] || [ "$v" = no ] ;;
        target_identity) [ -z "$v" ] || gsg_re "$v" "$SYS_IDENTITY_RE" SYS_IDENTITY_RE ;;
        checkout_identity | lock) gsg_re "$v" "$SYS_IDENTITY_RE" SYS_IDENTITY_RE ;;
        action_sha256 | service_sha256 | timer_sha256 | digest) gsg_re "$v" '^[0-9a-f]{64}$' SYS_SHA256_RE ;;
        commit) gsg_re "$v" '^[0-9a-f]{40}([0-9a-f]{24})?$' SYS_COMMIT_RE ;;
        origin) gsg_re "$v" "$SYS_ORIGIN_RE" SYS_ORIGIN_RE || { sys_test_mode && gsg_re "$v" "$SYS_SEAM_ORIGIN_RE" SYS_SEAM_ORIGIN_RE; } ;;
        job) [ "$v" = pending ] || [ "$v" = enabled ] ;;
        checked_at | window_start) gsg_re "$v" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' SYS_STAMP_RE ;;
        result) [[ " current updated skipped failed " == *" $v "* ]] && [ -n "$v" ] ;;
        reason) [ -z "$v" ] || [[ $SYS_UPDATE_REASONS == *" $v "* ]] ;;
        pending_seen) gsg_re "$v" '^[0-9]{1,9}$' SYS_COUNT_RE ;;
        cfg_owner) gsg_re "$v" '^[0-9]{1,10}:[0-9]{1,10}$' SYS_OWNER_RE ;;
        # ^ security only these characters => lib/platform/win_system.sh:win_acl_restore_text prints it in a command line unchanged
        target_acl) [ -z "$v" ] || gsg_re "$v" '^O:[A-Za-z0-9-]+G:[A-Za-z0-9-]+D:[A-Z]*(\([A-Za-z0-9;-]+\))*$' SYS_SDDL_RE ;;
        op) [ "$v" = install ] || [ "$v" = uninstall ] ;;
        phases)
            for w in $v; do [[ $SYS_PHASES == *" $w "* ]] || return 1; done
            ;;
        command | previous_command) return 0 ;;
        *) return 1 ;;
    esac
}

# ^ invariant sys_record_read FILE MAGIC KEY... fills the array SR with every KEY exactly once; rc 1 = REPLY says why in fixed words
sys_record_read() {
    local file="$1" magic="$2" line k v
    local -a lines=()
    shift 2
    declare -gA SR=()
    if ! mapfile -t -n $((SYS_RECORD_MAX_LINES + 1)) lines <"$file"; then REPLY="$file cannot be read"; return 1; fi
    if [ "${#lines[@]}" -gt "$SYS_RECORD_MAX_LINES" ] || [ "${lines[0]:-}" != "$magic" ]; then REPLY="$file is not a $magic record"; return 1; fi
    for line in "${lines[@]:1}"; do
        k="${line%%=*}" v="${line#*=}"
        if [ "$k" = "$line" ] || [[ " $* " != *" $k "* ]] || [ -n "${SR[$k]+set}" ]; then REPLY="$file holds an unknown or repeated line"; return 1; fi
        if ! sys_record_value_ok "$k" "$v"; then REPLY="$file holds a bad value for $k"; return 1; fi
        SR[$k]="$v"
    done
    for k in "$@"; do
        if [ -z "${SR[$k]+set}" ]; then REPLY="$file has no $k"; return 1; fi
    done
}

# ^ invariant sys_record_write FILE MAGIC KEY=VALUE... replaces FILE atomically (mktemp beside it with umask 077, chmod 600, mv -f)
sys_record_write() {
    local file="$1" magic="$2" tmp kv
    shift 2
    for kv in "$@"; do
        if ! sys_record_value_ok "${kv%%=*}" "${kv#*=}"; then printf '%s: refusing to record a bad value for %s\n' "$GSG_NAME" "${kv%%=*}" >&2; return 1; fi
    done
    if tmp="$(umask 077 && mktemp "$file.tmp.XXXXXX")" && printf '%s\n' "$magic" "$@" >"$tmp" && chmod 600 -- "$tmp" && mv -f -- "$tmp" "$file"; then
        return 0
    fi
    if [ -n "${tmp:-}" ]; then rm -f -- "$tmp" || :; fi
    printf '%s: cannot write %s\n' "$GSG_NAME" "$file" >&2
    return 1
}

# ^ invariant writes the pending record from the SYS_PEND_* globals
sys_pending_save() {
    local -a extra=()
    if sys_is_darwin; then extra=("cfg_owner=$SYS_CFG_OWNER"); fi
    if sys_is_windows; then extra=("target_acl=$SYS_CFG_ACL"); fi
    sys_record_write "$SYS_PENDING" "$SYS_PENDING_MAGIC" "op=$SYS_PEND_OP" "target=$SYS_TARGET" "target_existed=$SYS_PEND_EXISTED" \
        "target_identity=$SYS_PEND_IDENTITY" "previous=$SYS_PEND_PREVIOUS" "proposed=$SYS_PEND_PROPOSED" "command=$SYS_PEND_COMMAND" \
        "previous_command=$SYS_PEND_PREVIOUS_COMMAND" "phases=$SYS_PEND_PHASES" "${extra[@]}"
}

# ^ invariant sys_pending_load reads the pending record into SR; macOS adds cfg_owner (SYS_CFG_OWNER, #189 design §6), Windows target_acl (SYS_CFG_ACL)
sys_pending_load() {
    local -a keys=("${SYS_PENDING_KEYS[@]}")
    SYS_CFG_OWNER="" SYS_CFG_ACL=""
    if sys_is_darwin; then keys+=(cfg_owner); fi
    if sys_is_windows; then keys+=(target_acl); fi
    sys_record_read "$SYS_PENDING" "$SYS_PENDING_MAGIC" "${keys[@]}" || return 1
    if sys_is_darwin; then SYS_CFG_OWNER="${SR[cfg_owner]}"; fi
    if sys_is_windows; then SYS_CFG_ACL="${SR[target_acl]}"; fi
}

# ^ order the phase is recorded after its change and before the next one; the seam's injected stop comes right after the record
sys_pending_phase() {
    SYS_PEND_PHASES="${SYS_PEND_PHASES:+$SYS_PEND_PHASES }$1"
    sys_pending_save || return 1
    sys_test_stop "$1"
}

# ^ invariant sys_test_stop POINT ends the run with status 1 only under the seam with GSG_SYSTEM_TEST_FAIL_AT = POINT; root never has the seam
sys_test_stop() {
    if sys_test_mode && [ "${GSG_SYSTEM_TEST_FAIL_AT:-}" = "$1" ]; then
        printf '%s: TEST OVERRIDE: stopped after phase %s\n' "$GSG_NAME" "$1" >&2
        exit 1
    fi
}

# ^ invariant sys_prune_left WHAT RE KEEP PATH...; removes each PATH named by RE, a directory of this uid reached without a link, never KEEP
# ^ security a link, a non-directory, a foreign owner or a name not made by its mktemp is left alone; rm -rf never follows a link inside
sys_prune_left() {
    local what="$1" re="$2" keep="$3" d
    shift 3
    for d in "$@"; do
        if [ "$d" = "$keep" ] || [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then continue; fi
        gsg_re "${d##*/}" "$re" SYS_PRUNE_RE || continue
        if rm -rf -- "$d"; then
            printf '%s: removed the leftover %s %s\n' "$GSG_NAME" "$what" "$d"
        else
            printf '%s: warning: cannot remove the leftover %s %s\n' "$GSG_NAME" "$what" "$d" >&2
        fi
    done
}

# ^ invariant caller holds SYS_LOCK => no other lifecycle run owns a stage folder; a killed run's one (58-101 MB) goes here, GSG_STAGE stays (review MC1)
# ^ invariant a killed enrolment's checkout build and a killed update's work dir and update-auth go too (design §3.7, §3.8)
# ^ hazard the update child pruning update-work.* or update-auth => its own export and its live parent's authorization are deleted
sys_stage_prune() {
    local d
    sys_prune_left "stage folder" '^gsg-stage\.[0-9a-f]{12}$' "${GSG_STAGE:-}" "$SYS_VAR"/gsg-stage.*
    sys_prune_left "checkout build" '^\.checkout\.build\.[A-Za-z0-9]{6}$' "${SYS_ENROL_BUILD:-}" "$SYS_OPT"/.checkout.build.*
    if [ "${SYS_UPDATE_CHILD:-0}" != 1 ]; then
        sys_prune_left "update work folder" '^update-work\.[A-Za-z0-9]{6}$' "${AU_WORK:-}" "$SYS_VAR"/update-work.*
        if [ -f "$SYS_VAR/update-auth" ] && ! rm -f -- "$SYS_VAR/update-auth"; then
            printf '%s: warning: cannot remove the leftover %s\n' "$GSG_NAME" "$SYS_VAR/update-auth" >&2
        fi
    fi
    # ^ invariant a handover aside of a dead child (lib/install/install_system_update.sh:sys_update_letin) goes; a live child's stays
    for d in "$SYS_LOCK".handover.*; do
        if [ ! -L "$d" ] || ! gsg_re "${d##*.handover.}" '^[0-9]{1,9}$' SYS_HANDOVER_RE || sys_proc_alive "${d##*.handover.}"; then continue; fi
        if rm -f -- "$d"; then
            printf '%s: removed the leftover lock handover %s\n' "$GSG_NAME" "$d"
        else
            printf '%s: warning: cannot remove the leftover lock handover %s\n' "$GSG_NAME" "$d" >&2
        fi
    done
    return 0
}
