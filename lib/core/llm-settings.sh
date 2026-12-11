# shellcheck shell=bash

if ! declare -p GSG_LLM_CLIS >/dev/null 2>&1 || ! declare -F gsg_re >/dev/null; then
    printf 'lib/core/llm-settings.sh: lib/core/common.sh and lib/core/llm-cli/registry.sh must be sourced first\n' >&2
    return 1
fi

# ^ invariant raised only when what is sent changes, never with a release; install and the hook compare the file's notice_rev with it
GSG_LLM_NOTICE_REV=2
GSG_LLM_TIMEOUT_MIN=10
GSG_LLM_TIMEOUT_MAX=600
GSG_LLM_TIMEOUT_DEFAULT=60
# ^ invariant bounds on what a settings file may hold => a reader never loops over a file of ours grown without end
GSG_LLM_FILE_MAX_LINES=64
GSG_LLM_LINE_MAX=200

# ^ invariant sets LLM_DIR, LLM_SETTINGS_FILE, LLM_RECORD_FILE and LLM_LOCK_DIR from state_dir_path alone, as paths_init does for the CLI
# ^ hazard reading an inherited GSG_STATE_DIR => the hook and the CLI read different switches; test:test_an_inherited_state_dir_never_replaces_the_canonical_one
llm_paths_fill() {
    local dir
    dir="$(state_dir_path)" || return 1
    LLM_DIR="$dir"
    LLM_SETTINGS_FILE="$dir/llm-scan"
    LLM_RECORD_FILE="$dir/llm-scan.last"
    LLM_LOCK_DIR="$dir/llm-scan.lock"
}

# ^ see lib/core/llm-cli/registry.sh:llm_cli_registered, the one registered-name check

llm_settings_bad() {
    LLM_S_WHY="$1"
    return 2
}

# ^ invariant rc 0 = the value is valid for the known key, an unknown key is valid (kept, never read)
llm_settings_key_ok() {
    case "$1" in
        enabled) [[ $2 == [01] ]] ;;
        timeout)
            gsg_re "$2" '^[1-9][0-9]{1,2}$' || return 1
            [ "$2" -ge "$GSG_LLM_TIMEOUT_MIN" ] && [ "$2" -le "$GSG_LLM_TIMEOUT_MAX" ]
            ;;
        cli) llm_cli_registered "$2" ;;
        notice_rev) gsg_re "$2" '^(0|[1-9][0-9]{0,8})$' ;;
        *) return 0 ;;
    esac
}

# ^ invariant rc 0 = the line is stored in LLM_S_KEYS/LLM_S_VALS and a known key sets its LLM_S_ value; rc 2 = malformed, LLM_S_WHY says why
# ^ why cooldown.* skips the duplicate and value rules, not the rest; a bad cooldown counts as none and never makes the file malformed (C6)
llm_settings_line() {
    local line="$1" key val rc=0
    if [[ $line == cooldown.* ]]; then
        # ^ why a structurally malformed cooldown line is dropped here, not rejected; C6 says malformed = none and the rewrite must not carry it on
        if [ "${#line}" -gt "$GSG_LLM_LINE_MAX" ] || [[ $line == *[[:cntrl:]]* ]] || [[ $line != *=* ]]; then return 0; fi
        gsg_re "${line%%=*}" '^[A-Za-z0-9_.-]+$' || rc=$?
        if [ "$rc" -ne 0 ]; then return 0; fi
    fi
    if [ "${#line}" -gt "$GSG_LLM_LINE_MAX" ] || [[ $line == *[[:cntrl:]]* ]]; then
        llm_settings_bad "has a line that is too long or holds a control character"
        return
    fi
    if [[ $line != *=* ]]; then
        llm_settings_bad "has a line without ="
        return
    fi
    key="${line%%=*}" val="${line#*=}"
    gsg_re "$key" '^[A-Za-z0-9_.-]+$' || rc=$?
    if [ "$rc" -ne 0 ]; then
        llm_settings_bad "has a line with an empty or invalid key"
        return
    fi
    if [[ $key != cooldown.* ]]; then
        if [[ $LLM_S_SEEN == *" $key "* ]]; then
            llm_settings_bad "has a duplicate key"
            return
        fi
        LLM_S_SEEN+="$key "
        if ! llm_settings_key_ok "$key" "$val"; then
            llm_settings_bad "has a value out of range or not valid for a key"
            return
        fi
        case "$key" in
            enabled) LLM_S_ENABLED="$val" ;;
            timeout) LLM_S_TIMEOUT="$val" ;;
            cli) LLM_S_CLI="$val" ;;
            notice_rev) LLM_S_NOTICE_REV="$val" ;;
        esac
    fi
    LLM_S_KEYS+=("$key") LLM_S_VALS+=("$val")
}

# ^ invariant llm_path_state PATH = rc 0 exists (a dangling link too), 1 provably absent, 2 unknown (an ancestor cannot be searched)
# ^ why walk to the first existing ancestor and demand x on it, not -e alone; -e is false for a missing file and for one behind a closed directory
GSG_LLM_PATH_DEPTH_MAX=4096
llm_path_state() {
    local p="$1" i path_rc=2
    if [ -e "$p" ] || [ -L "$p" ]; then return 0; fi
    for ((i = 0; i < GSG_LLM_PATH_DEPTH_MAX; i++)); do
        if [ "${p%/*}" = "$p" ]; then break; fi
        p="${p%/*}"
        if [ -z "$p" ]; then p=/; fi
        if [ -d "$p" ]; then
            if [ -x "$p" ]; then path_rc=1; fi
            break
        fi
    done
    return "$path_rc"
}

# ^ invariant rc 0 = read (absent file = the defaults), 1 = cannot be read, 2 = malformed; LLM_S_WHY names the cause in fixed words, never a value
# ^ invariant fills LLM_S_ENABLED, LLM_S_TIMEOUT, LLM_S_CLI, LLM_S_NOTICE_REV and every line in LLM_S_KEYS/LLM_S_VALS, in order, unknown keys too
# ^ invariant the values are meaningful on rc 0 only
llm_settings_read() {
    local path_rc=0
    llm_settings_reset
    if ! llm_paths_fill; then
        LLM_S_WHY="the state directory cannot be determined"
        return 1
    fi
    llm_path_state "$LLM_SETTINGS_FILE" || path_rc=$?
    if [ "$path_rc" -eq 1 ]; then return 0; fi
    if [ "$path_rc" -ne 0 ]; then
        LLM_S_WHY="cannot be read"
        return 1
    fi
    llm_settings_parse "$LLM_SETTINGS_FILE"
}

llm_settings_reset() {
    # shellcheck disable=SC2034 # settings outputs read by the callers that source this file
    LLM_S_ENABLED=1 LLM_S_TIMEOUT="$GSG_LLM_TIMEOUT_DEFAULT" LLM_S_CLI="${GSG_LLM_CLIS[0]}" LLM_S_NOTICE_REV=0
    LLM_S_KEYS=() LLM_S_VALS=() LLM_S_WHY="" LLM_S_SEEN=" "
}

# ^ invariant a file of this many bytes or more is never a valid settings file; the snapshot reads at most this many bytes
GSG_LLM_FILE_MAX_BYTES=$(((GSG_LLM_FILE_MAX_LINES + 1) * (GSG_LLM_LINE_MAX + 1)))

# ^ invariant llm_settings_snapshot FILE = LLM_SNAP holds one open of FILE; rc 0 clean, 1 cannot be read, 2 holds a NUL or reaches the byte bound
# ^ hazard read -n counts characters in UTF-8 => a file over the byte cap passes; test:test_a_utf8_file_over_the_byte_cap_is_malformed
# ^ hazard mapfile drops what follows a NUL => enabled=0 plus NUL plus junk reads as enabled=0; test:test_a_file_holding_a_nul_byte_is_malformed
llm_settings_snapshot() {
    local LC_ALL=C fd read_rc=0
    LLM_SNAP=""
    exec {fd}<"$1" || return 1
    IFS= read -r -d '' -n "$GSG_LLM_FILE_MAX_BYTES" -u "$fd" LLM_SNAP || read_rc=$?
    exec {fd}<&-
    if [ "$read_rc" -eq 0 ]; then return 2; fi
    if [ "$read_rc" -ne 1 ]; then return 1; fi
    return 0
}

# ^ invariant llm_settings_parse FILE = the validation of one file, the reader's and the writer's candidate check; same rc and fills as llm_settings_read
# ^ invariant FILE is opened once; checks and lines come from the one snapshot => a replacement between two opens cannot pass a prefix
llm_settings_parse() {
    local line rest snap_rc=0 count=0
    local -a lines=()
    llm_settings_reset
    if [ -f "$1" ] && [ -r "$1" ]; then llm_settings_snapshot "$1" || snap_rc=$?; else snap_rc=1; fi
    if [ "$snap_rc" -eq 2 ]; then
        llm_settings_bad "has a NUL byte or is too long"
        return
    fi
    if [ "$snap_rc" -ne 0 ]; then
        # shellcheck disable=SC2034 # read by status and doctor
        LLM_S_WHY="cannot be read"
        return 1
    fi
    rest="$LLM_SNAP"
    while [ -n "$rest" ]; do
        if [ "$count" -ge "$GSG_LLM_FILE_MAX_LINES" ]; then
            llm_settings_bad "has too many lines"
            return
        fi
        if [[ $rest == *$'\n'* ]]; then
            line="${rest%%$'\n'*}" rest="${rest#*$'\n'}"
        else
            line="$rest" rest=""
        fi
        lines+=("$line")
        count=$((count + 1))
    done
    for line in "${lines[@]}"; do
        llm_settings_line "$line" || return
    done
    return 0
}

# ^ invariant 50 polls of 0.1 s = the 5 s bound of C6; a test lowers the tries after sourcing, never through the environment
GSG_LLM_LOCK_TRIES=50
GSG_LLM_LOCK_POLL=0.1
LLM_LOCK_HELD=0
LLM_TMP=""

# ^ invariant rc 0 = this process made the lock dir (a mkdir lock, atomic on every platform); rc 1 = still held after the bound
llm_lock_take() {
    local i
    for ((i = 0; i < GSG_LLM_LOCK_TRIES; i++)); do
        if mkdir -- "$LLM_LOCK_DIR" 2>/dev/null; then
            LLM_LOCK_HELD=1
            return 0
        fi
        sleep "$GSG_LLM_LOCK_POLL"
    done
    return 1
}

llm_lock_release() {
    if [ "$LLM_LOCK_HELD" -eq 1 ]; then
        rmdir -- "$LLM_LOCK_DIR" 2>/dev/null || return 1
        LLM_LOCK_HELD=0
    fi
    return 0
}

# ^ invariant idempotent; removes this process's temp file and releases its lock, for the callers' HUP/INT/TERM traps and exits; rc 1 = something stayed
llm_settings_cleanup() {
    local rc=0
    if [ -n "$LLM_TMP" ]; then
        if rm -f -- "$LLM_TMP"; then LLM_TMP=""; else rc=1; fi
    fi
    llm_lock_release || rc=1
    return "$rc"
}

# ^ coupled the causes of the failure model (docs/llm-scan.md once T11 lands) the hook writes into a cooldown and the outcome record
GSG_LLM_CAUSES=(not-installed refused version login quota rate-limit provider-down network timeout broken local)

llm_cause_valid() {
    local cause
    for cause in "${GSG_LLM_CAUSES[@]}"; do
        if [ "$cause" = "$1" ]; then return 0; fi
    done
    return 1
}

# ^ invariant llm_set_key KEY VALUE replaces the line of KEY in place, or appends it; the other lines keep their order
llm_set_key() {
    local i
    for i in "${!LLM_S_KEYS[@]}"; do
        if [ "${LLM_S_KEYS[i]}" = "$1" ]; then
            LLM_S_VALS[i]="$2"
            return 0
        fi
    done
    LLM_S_KEYS+=("$1") LLM_S_VALS+=("$2")
}

llm_drop_cooldowns() {
    local i
    local -a keys=() vals=()
    for i in "${!LLM_S_KEYS[@]}"; do
        if [[ ${LLM_S_KEYS[i]} == cooldown.* ]]; then continue; fi
        keys+=("${LLM_S_KEYS[i]}") vals+=("${LLM_S_VALS[i]}")
    done
    LLM_S_KEYS=("${keys[@]}") LLM_S_VALS=("${vals[@]}")
}

# ^ invariant llm_settings_mutate OP [ARGS] changes the arrays only; rc 0 = changed, 2 = unknown operation or invalid argument
# ^ invariant rc 4 = nothing to do; notice-claim with the revision already recorded, reenable when the step is not off
# ^ why a case over named operations, not a callback passed in; no dispatch on a name from outside (foundations 17)
llm_settings_mutate() {
    case "$1" in
        enable)
            llm_set_key enabled 1
            llm_drop_cooldowns
            ;;
        disable) llm_set_key enabled 0 ;;
        # ^ why its own operation, not enable; enable drops every cooldown and install must keep them (#148)
        reenable)
            if [ "$LLM_S_ENABLED" -ne 0 ]; then return 4; fi
            llm_set_key enabled 1
            ;;
        timeout)
            llm_settings_key_ok timeout "${2:-}" || return 2
            llm_set_key timeout "$2"
            ;;
        cli)
            llm_cli_registered "${2:-}" || return 2
            llm_set_key cli "$2"
            ;;
        notice-claim)
            if [ "$LLM_S_NOTICE_REV" -ge "$GSG_LLM_NOTICE_REV" ]; then return 4; fi
            llm_set_key notice_rev "$GSG_LLM_NOTICE_REV"
            ;;
        cooldown-set)
            llm_cli_registered "${2:-}" && gsg_re "${3:-}" '^[0-9]{1,12}$' && llm_cause_valid "${4:-}" || return 2
            llm_set_key "cooldown.$2" "$3 $4"
            ;;
        *) return 2 ;;
    esac
}

# ^ invariant a temp file in the state dir renamed over the file (same filesystem); a directory where the file belongs is refused, mv would move into it
llm_settings_write() {
    local i
    if [ -d "$LLM_SETTINGS_FILE" ]; then return 1; fi
    LLM_TMP="$(umask 077 && mktemp "$LLM_DIR/llm-scan.tmp.XXXXXX")" || {
        LLM_TMP=""
        return 1
    }
    for i in "${!LLM_S_KEYS[@]}"; do
        printf '%s=%s\n' "${LLM_S_KEYS[i]}" "${LLM_S_VALS[i]}" || return 1
    done >"$LLM_TMP" || return 1
    # ^ invariant the candidate passes the hook's own reader before the rename, else the old file stays; the parse overwrites LLM_S_*
    llm_settings_parse "$LLM_TMP" || return 1
    mv -f -- "$LLM_TMP" "$LLM_SETTINGS_FILE" || return 1
    LLM_TMP=""
}

# ^ invariant llm_settings_apply OP [ARGS]; rc 0 = saved, 1 = lock held after 5 s, 2 = not saved (write failed, bad OP), 3 = unclear file, OP not enable/disable
# ^ invariant rc 4 = nothing to do (notice-claim with the revision recorded, reenable when not off); the lock and the temp file are gone on every return
# ^ order lock before re-read before write => a notice claim never overwrites a concurrent disable (C6)
llm_settings_apply() {
    local rc=0 read_rc=0
    llm_paths_fill || return 2
    (umask 077 && mkdir -p -- "$LLM_DIR") 2>/dev/null || return 2
    llm_lock_take || return 1
    llm_settings_read || read_rc=$?
    if [ "$read_rc" -ne 0 ]; then
        case "$1" in
            enable | disable) LLM_S_KEYS=() LLM_S_VALS=() ;;
            *) rc=3 ;;
        esac
    fi
    if [ "$rc" -eq 0 ]; then llm_settings_mutate "$@" || rc=$?; fi
    if [ "$rc" -eq 0 ]; then llm_settings_write || rc=2; fi
    llm_settings_cleanup || rc=2
    return "$rc"
}

GSG_LLM_COOLDOWN_MAX_AHEAD=86400

# ^ invariant llm_cooldown_get ADAPTER after llm_settings_read; rc 0 = a cooldown runs (LLM_COOL_UNTIL, LLM_COOL_CAUSE), rc 1 = none
# ^ why a repeated, malformed, past or over-24-h line is none, not a malformed file; a clock jump or a hand edit must never switch the step off (C6)
llm_cooldown_get() {
    local i found=-1 n=0 now until
    LLM_COOL_UNTIL="" LLM_COOL_CAUSE=""
    llm_cli_registered "$1" || return 1
    for i in "${!LLM_S_KEYS[@]}"; do
        if [ "${LLM_S_KEYS[i]}" = "cooldown.$1" ]; then
            found="$i"
            n=$((n + 1))
        fi
    done
    if [ "$n" -ne 1 ]; then return 1; fi
    gsg_re "${LLM_S_VALS[found]}" '^([0-9]{1,12}) ([a-z-]+)$' || return 1
    until=$((10#${BASH_REMATCH[1]}))
    llm_cause_valid "${BASH_REMATCH[2]}" || return 1
    printf -v now '%(%s)T' -1
    if [ "$until" -le "$now" ] || [ "$until" -gt $((now + GSG_LLM_COOLDOWN_MAX_AHEAD)) ]; then return 1; fi
    # shellcheck disable=SC2034 # cooldown outputs read by status and the hook
    LLM_COOL_UNTIL="$until" LLM_COOL_CAUSE="${BASH_REMATCH[2]}"
}

# ^ invariant llm_clock_text EPOCH sets REPLY = HH:MM on today's local date, else YYYY-MM-DD HH:MM; a 24 h cooldown never reads as already over
llm_clock_text() {
    local day today
    printf -v day '%(%Y-%m-%d)T' "$1" && printf -v today '%(%Y-%m-%d)T' -1 || return 1
    if [ "$day" = "$today" ]; then
        printf -v REPLY '%(%H:%M)T' "$1"
    else
        printf -v REPLY '%(%Y-%m-%d %H:%M)T' "$1"
    fi
}

# ^ invariant llm_cause_text CAUSE [DETAIL] sets REPLY = the fixed phrase of the failure model; DETAIL is cleaned, a version is digits and dots or unknown
# ^ invariant rc 1 = not a cause of GSG_LLM_CAUSES; no engine output ever reaches REPLY, only the caller's own detail
llm_cause_text() {
    local detail="${2:-}"
    detail="${detail//[^[:print:]]/?}"
    case "$1" in
        not-installed) REPLY="not found" ;;
        refused) REPLY="refused${detail:+: $detail}" ;;
        version)
            if ! gsg_re "$detail" '^[0-9]+(\.[0-9]+)*$'; then detail=unknown; fi
            REPLY="version $detail not supported"
            ;;
        login) REPLY="not logged in" ;;
        quota) REPLY="usage limit reached" ;;
        rate-limit) REPLY="rate limited" ;;
        provider-down) REPLY="service unavailable" ;;
        network) REPLY="network unreachable" ;;
        timeout)
            REPLY="no answer within the time limit"
            if gsg_re "$detail" '^[0-9]{1,3}$'; then REPLY="no answer within $detail s"; fi
            ;;
        broken)
            REPLY="did not run correctly"
            if gsg_re "$detail" '^[0-9]{1,3}$'; then REPLY="did not run correctly (exit $detail)"; fi
            ;;
        local) REPLY="local problem${detail:+: $detail}" ;;
        *) return 1 ;;
    esac
}

# ^ coupled the outcome vocabulary of C6b; the hook (T6) writes these words and status and doctor read them back
GSG_LLM_OUTCOMES=(clean findings unavailable invalid-answer hook-error allow-invalid cooldown notice stopped)
GSG_LLM_RECORD_KEYS=(time adapter outcome cause findings chunks clean unavailable cooldown_end)

# ^ invariant llm_record_valid TIME ADAPTER OUTCOME CAUSE FINDINGS CHUNKS CLEAN UNAVAILABLE COOLDOWN_END; rc 0 = every value is inside the fixed vocabulary
# ^ security only epochs, counts and the words of GSG_LLM_* pass => the record never holds a value, a path, engine output or model text
llm_record_valid() {
    local word found=0
    if [ "$#" -ne 9 ]; then return 1; fi
    gsg_re "$1" '^[0-9]{1,12}$' && llm_cli_registered "$2" || return 1
    for word in "${GSG_LLM_OUTCOMES[@]}"; do
        if [ "$word" = "$3" ]; then found=1; fi
    done
    if [ "$found" -ne 1 ]; then return 1; fi
    if [ "$4" != none ]; then llm_cause_valid "$4" || return 1; fi
    gsg_re "$5 $6 $7 $8" '^[0-9]{1,9} [0-9]{1,9} [0-9]{1,9} [0-9]{1,9}$' || return 1
    if [ "$9" != none ]; then gsg_re "$9" '^[0-9]{1,12}$' || return 1; fi
    return 0
}

# ^ invariant rc 0 = written, 1 = a value is outside the vocabulary (nothing written), 2 = the write failed; last writer wins, no lock (C6b)
llm_record_write() {
    local i
    local -a values=("$@")
    llm_record_valid "$@" || return 1
    llm_paths_fill || return 2
    (umask 077 && mkdir -p -- "$LLM_DIR") 2>/dev/null || return 2
    if [ -d "$LLM_RECORD_FILE" ]; then return 2; fi
    LLM_TMP="$(umask 077 && mktemp "$LLM_DIR/llm-scan.last.tmp.XXXXXX")" || {
        LLM_TMP=""
        return 2
    }
    for i in "${!GSG_LLM_RECORD_KEYS[@]}"; do
        printf '%s=%s\n' "${GSG_LLM_RECORD_KEYS[i]}" "${values[i]}"
    done >"$LLM_TMP" || { llm_settings_cleanup; return 2; }
    mv -f -- "$LLM_TMP" "$LLM_RECORD_FILE" || { llm_settings_cleanup; return 2; }
    LLM_TMP=""
}

# ^ invariant rc 0 = read into LLM_R_TIME ADAPTER OUTCOME CAUSE FINDINGS CHUNKS CLEAN UNAVAILABLE COOLDOWN_END (the key names in upper case, prefix LLM_R_)
# ^ invariant rc 1 = no record, rc 2 = unreadable or outside the vocabulary; the caller says "unreadable", the bad value is never printed
llm_record_read() {
    local i path_rc=0
    local -a lines=() values=()
    llm_paths_fill || return 2
    llm_path_state "$LLM_RECORD_FILE" || path_rc=$?
    if [ "$path_rc" -eq 1 ]; then return 1; fi
    if [ "$path_rc" -ne 0 ] || [ ! -f "$LLM_RECORD_FILE" ]; then return 2; fi
    # ^ why count NUL bytes in the file, not in the mapfile lines; mapfile drops NULs => a record with bytes hidden after one would pass
    if [ "$(tr -cd '\000' <"$LLM_RECORD_FILE" 2>/dev/null | wc -c)" -ne 0 ]; then return 2; fi
    if [ ! -f "$LLM_RECORD_FILE" ] || ! mapfile -t -n 12 lines <"$LLM_RECORD_FILE" || [ "${#lines[@]}" -ne "${#GSG_LLM_RECORD_KEYS[@]}" ]; then return 2; fi
    for i in "${!GSG_LLM_RECORD_KEYS[@]}"; do
        if [[ ${lines[i]} != "${GSG_LLM_RECORD_KEYS[i]}="* ]]; then return 2; fi
        values+=("${lines[i]#*=}")
    done
    llm_record_valid "${values[@]}" || return 2
    # shellcheck disable=SC2034 # record fields read by status and the hook
    LLM_R_TIME="${values[0]}" LLM_R_ADAPTER="${values[1]}" LLM_R_OUTCOME="${values[2]}" LLM_R_CAUSE="${values[3]}" LLM_R_FINDINGS="${values[4]}"
    # shellcheck disable=SC2034 # record fields read by status and the hook
    LLM_R_CHUNKS="${values[5]}" LLM_R_CLEAN="${values[6]}" LLM_R_UNAVAILABLE="${values[7]}" LLM_R_COOLDOWN_END="${values[8]}"
}

# ^ invariant llm-notice.md sits beside this file in the share dir as in a checkout; the hook lists it in GSG_HOOK_FILES
GSG_LLM_NOTICE_FILE="${BASH_SOURCE[0]%/*}/llm-notice.md"

# ^ invariant sets LLM_OPTOUT = unset, true, false or unreadable; only the local scope of the repository in the current directory counts
# ^ external git config --type=bool exits 1 for a missing key and 128 for a value it cannot read as a boolean (git 2.56); 128 stays unreadable
llm_optout_read() {
    local value rc=0
    LLM_OPTOUT=unreadable
    value="$("${GSG_GIT:-git}" config --local --type=bool gsg.llmScan 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 1 ]; then LLM_OPTOUT="unset"; fi
    if [ "$rc" -eq 0 ]; then
        # shellcheck disable=SC2034 # read by status, doctor and the hook
        case "$value" in
            true | false) LLM_OPTOUT="$value" ;;
        esac
    fi
    return 0
}

# ^ invariant prints the first-use notice with {adapter} replaced by the display name given; rc 1 = the shipped notice cannot be read
llm_notice_text() {
    local text
    text="$(<"$GSG_LLM_NOTICE_FILE")" || return 1
    printf '%s\n' "${text//"{adapter}"/$1}"
}

# ^ invariant REPLY = the display name the adapter's describe function sets; rc 1 = not a registered name or no descriptor
# ^ coupled llm_locate_describe in lib/core/llm-locate.sh = the one dispatch table => llm-locate.sh is sourced wherever this file is
llm_adapter_display() {
    local LLM_CLI_DISPLAY=""
    # shellcheck disable=SC2034 # filled by the describe function called below, never read here
    local -a LLM_CLI_NAMES=() LLM_CLI_KNOWN_DIRS=()
    declare -F llm_locate_describe >/dev/null || return 1
    gsg_os_fill || return 1
    llm_locate_describe "$1" || return 1
    REPLY="$LLM_CLI_DISPLAY"
}
