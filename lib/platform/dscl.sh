# shellcheck shell=bash
# ^ invariant #189 macOS accounts of the local directory node as passwd lines (name:*:uid:gid::home:shell), the shape getent passwd prints
# ^ coupled lib/install/install_system_start.sh:sys_home_holding and lib/inspect/system_audit.sh:sys_passwd_read read these lines

DSCL_BIN=/usr/bin/dscl
DSCL_PLUTIL=/usr/bin/plutil
DSCL_SECONDS=30
DSCL_LOCAL_NODE=/Local/Default
DSCL_MAX_NODES=32
# ^ external dscl writes nobody's uid and gid as -2; the kernel's id is 4294967294 (uid_t), the number Linux tools print
# ^ invariant a record with an empty or colon field (a newline too) becomes ?:*:bad:bad::?:? => sys_passwd_read counts it bad, never drops it
# shellcheck disable=SC2016 # a jq program, single-quoted on purpose; $k is a jq variable
DSCL_JQ='def a($k): (.["dsAttrTypeStandard:" + $k] // []) | (.[0] // "");
def id: if . == "-2" then "4294967294" else . end;
.[] | [a("RecordName"), (a("UniqueID") | id), (a("PrimaryGroupID") | id), a("NFSHomeDirectory"), a("UserShell")]
| if (.[0:4] | all(test("^[^:\n]+$"))) and (.[4] | test("^[^:\n]*$"))
  then "\(.[0]):*:\(.[1]):\(.[2])::\(.[3]):\(.[4])" else "?:*:bad:bad::?:?" end'

# ^ invariant sys_dscl_passwd JQ reads plutil's JSON of dscl -readall /Users on stdin and prints one passwd line per record
sys_dscl_passwd() { "$1" -r "$DSCL_JQ"; }

# ^ invariant sys_accounts_read TIMEOUT JQ prints the passwd lines of the local node; rc 1 = a step failed or ran out of time (nothing trusted)
# ^ why a pipe plus PIPESTATUS, not a process substitution; a pipe's statuses are all known (CLAUDE.md, never wait on a substitution)
sys_accounts_read() {
    local timeout="$1" jq="$2"
    local -a st
    "$timeout" "$DSCL_SECONDS" "$DSCL_BIN" -plist . -readall /Users RecordName UniqueID PrimaryGroupID NFSHomeDirectory UserShell 2>/dev/null |
        "$timeout" "$DSCL_SECONDS" "$DSCL_PLUTIL" -convert json -o - - 2>/dev/null | sys_dscl_passwd "$jq"
    st=("${PIPESTATUS[@]}")
    [ "${st[0]}" -eq 0 ] && [ "${st[1]}" -eq 0 ] && [ "${st[2]}" -eq 0 ]
}

DSCL_NOBODY_ID=4294967294
# ^ invariant sys_dscl_ids TIMEOUT NAME sets REPLY = "uid gid" of a local account, -2 mapped; rc 1 = unknown account or an unreadable answer
sys_dscl_ids() {
    local out line uid="" gid="" n=0 v
    out="$("$1" "$DSCL_SECONDS" "$DSCL_BIN" . -read "/Users/$2" PrimaryGroupID UniqueID 2>/dev/null)" || return 1
    while IFS= read -r line; do
        n=$((n + 1))
        if [ "$n" -gt 4 ]; then return 1; fi
        v="${line#*: }"
        if [ "$v" = -2 ]; then v="$DSCL_NOBODY_ID"; fi
        if [[ ! $v =~ ^[0-9]{1,10}$ ]]; then continue; fi
        case "$line" in
            "UniqueID: "*) uid="$v" ;;
            "PrimaryGroupID: "*) gid="$v" ;;
        esac
    done < <(printf '%s\n' "$out")
    [ -n "$uid" ] && [ -n "$gid" ] || return 1
    REPLY="$uid $gid"
}

# ^ invariant sys_dscl_extra_nodes TIMEOUT; rc 0 = the search policy names a node besides the local one (REPLY = those), rc 1 = none, rc 2 = unreadable
# ^ why incomplete, not an all-clear (#189 Q5); the local node lists no account of a directory server
sys_dscl_extra_nodes() {
    local out line node n=0
    REPLY=""
    out="$("$1" "$DSCL_SECONDS" "$DSCL_BIN" /Search -read / CSPSearchPath 2>/dev/null)" || return 2
    case "$out" in CSPSearchPath:*) ;; *) return 2 ;; esac
    out="${out#CSPSearchPath:}"
    while IFS= read -r line; do
        n=$((n + 1))
        if [ "$n" -gt "$DSCL_MAX_NODES" ]; then return 2; fi
        node="${line# }"
        if [ -z "$node" ] || [ "$node" = "$DSCL_LOCAL_NODE" ]; then continue; fi
        REPLY="${REPLY:+$REPLY, }$node"
    done < <(printf '%s\n' "$out")
    [ -n "$REPLY" ]
}
