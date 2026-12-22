# shellcheck shell=bash

# ^ invariant #190 the Windows bodies of --system; the shared functions of lib/install/install_system*.sh dispatch here through sys_is_windows
# ^ order after winpath.sh (win_powershell), before install_system_paths.sh; the clean start of bin/git-secret-guard judges the tree first
# ^ external MSYS mounts are noacl; ls, stat, chmod and [ -O ] say nothing about access => every verdict comes from bin/gsg-system.ps1

# ^ security assigned at load, never read from the environment; WIN_PRIVILEGED "" = not asked yet, 1 = an elevated administrator or SYSTEM, 0 = neither
WIN_PRIVILEGED="" WIN_SID="" WIN_PROGRAM_FILES="" WIN_PROGRAM_DATA="" WIN_GIT_RECORD=""
WIN_HELPER="${BASH_SOURCE[0]%/*/*/*}/bin/gsg-system.ps1"
# ^ invariant one start of PowerShell is bounded; a cold start takes a few seconds, 2000 access lists less than one
WIN_HELPER_SECONDS=120
WIN_MAX_ANSWER=4000
WIN_OUT=()
# ^ invariant "KIND|PATH" of each static path judged protected in this process; a path below SYS_OPT or SYS_VAR never gets in (they change during a run)
declare -A WIN_JUDGED=()

# ^ invariant win_helper VERB LINE... sends the LINEs and sets WIN_OUT = the answer lines before the final ok; rc 1 sets REPLY = why, never a pass
# ^ external cygpath -S is the System32 folder of Windows itself, no environment value; PATH is not searched
win_helper() {
    local verb="$1" sysdir script out last
    local -a req=()
    shift
    WIN_OUT=()
    if [ "$verb" != identity ] && sys_test_mode; then
        win_canon "${GSG_SYSTEM_TEST_ROOT%/*}" || return 1
        req=("seam"$'\t'"$REPLY")
    fi
    req+=("$@")
    if [ ! -f "$WIN_HELPER" ]; then REPLY="the Windows check helper $WIN_HELPER is missing"; return 1; fi
    if ! sysdir="$(/usr/bin/cygpath -u -S)" || ! script="$(/usr/bin/cygpath -w -- "$WIN_HELPER")"; then
        REPLY="cygpath cannot name the Windows check helper"
        return 1
    fi
    # ^ why the status word decides, not the exit status; a killed or blocked PowerShell leaves no ok line, whatever status it ends with
    out="$(printf '%s\n' "${req[@]}" |
        win_powershell /usr/bin/timeout "$WIN_HELPER_SECONDS" "$sysdir/$GSG_WINPATH_POWERSHELL" "$script" "$verb" 2>/dev/null)" || :
    mapfile -t -n "$((WIN_MAX_ANSWER + 1))" WIN_OUT < <(printf '%s\n' "$out")
    if [ "${#WIN_OUT[@]}" -gt "$WIN_MAX_ANSWER" ]; then WIN_OUT=() REPLY="the Windows check helper answered too much"; return 1; fi
    last="${WIN_OUT[-1]:-}"
    unset 'WIN_OUT[-1]'
    if [ "$last" = ok ]; then return 0; fi
    WIN_OUT=()
    case "$last" in
        "fail"$'\t'*) REPLY="the Windows check helper failed: ${last#*$'\t'}" ;;
        *) REPLY="the Windows check helper gave no answer" ;;
    esac
    REPLY="${REPLY//[[:cntrl:]]/?}"
    return 1
}

# ^ invariant win_identity_take LINE... reads the answer lines of the verb identity into the WIN_* values; rc 1 = one is missing or odd
# ^ coupled bin/git-secret-guard asks once before any library and hands its lines over => no second PowerShell start
win_identity_take() {
    local line priv="" sid="" pf="" pd="" git=""
    for line in "$@"; do
        case "$line" in
            sid$'\t'S-1-*) sid="${line#*$'\t'}" ;;
            privileged$'\t'yes) priv=1 ;;
            privileged$'\t'no) priv=0 ;;
            programfiles$'\t'[A-Za-z]:/?*) pf="${line#*$'\t'}" ;;
            programdata$'\t'[A-Za-z]:/?*) pd="${line#*$'\t'}" ;;
            gitforwindows$'\t'*) git="${line#*$'\t'}" ;;
        esac
    done
    if [ -z "$sid" ] || [ -z "$priv" ] || [ -z "$pf" ] || [ -z "$pd" ]; then REPLY="the identity of this process cannot be read"; return 1; fi
    # shellcheck disable=SC2034 # read by lib/install/install_system_git.sh and lib/platform/win_accounts.sh
    WIN_PRIVILEGED="$priv" WIN_SID="$sid" WIN_PROGRAM_FILES="$pf" WIN_PROGRAM_DATA="$pd" WIN_GIT_RECORD="$git"
}

win_identity() {
    if [ -n "$WIN_PRIVILEGED" ]; then return 0; fi
    win_helper identity && win_identity_take "${WIN_OUT[@]}"
}

# ^ invariant win_canon PATH sets REPLY = the C:/ long form, no slash at the end; the one form records, config values and comparisons use
# ^ external the Git folder is the root of MSYS => two Git installs give one POSIX name to different files, C:/ names never do
# ^ external cygpath under LC_ALL=C drops a character outside ASCII from its output (probed) => such a path is refused, not changed
win_canon() {
    local p="${1//\\//}" out
    if ! sys_abs_path "$p" || [[ $p == *[[:cntrl:]]* ]]; then REPLY="[${p//[[:cntrl:]]/?}] is not an absolute path"; return 1; fi
    if [[ $p == *[![:ascii:]]* ]]; then REPLY="a path holds characters outside ASCII"; return 1; fi
    if ! out="$(/usr/bin/cygpath -m -l -- "$p")" || [[ $out != [A-Za-z]:/* ]]; then REPLY="[$p] cannot be named as a Windows path"; return 1; fi
    out="${out^}"
    REPLY="${out%/}"
    if [[ $REPLY == [A-Za-z]: ]]; then REPLY+=/; fi
}

# ^ invariant win_static PATH; rc 0 = PATH (canonical) lies outside the machine folders of --system
win_static() {
    case "$1" in
        "$SYS_OPT" | "$SYS_OPT"/* | "$SYS_VAR" | "$SYS_VAR"/*) return 1 ;;
    esac
}

# ^ invariant win_request KIND PATH [ITEM...] sets REPLY = one line of the verb protect
win_request() {
    local kind="$1" item
    win_canon "$2" || return 1
    shift 2
    REPLY="$kind"$'\t'"$REPLY"
    for item in "$@"; do REPLY+=$'\t'"$item"; done
}

# ^ invariant win_protected KIND PATH [ITEM...]; KIND dir, file, exec, parent, private or tree; rc 0 sets REPLY = PATH as given, rc 1 = the reason
win_protected() {
    local kind="$1" given="$2" key="" line
    win_request "$@" || return 1
    line="$REPLY"
    if [ "$kind" != tree ] && win_static "${line#*$'\t'}"; then key="$kind|${line#*$'\t'}"; fi
    if [ -n "$key" ] && [ -n "${WIN_JUDGED[$key]:-}" ]; then REPLY="$given"; return 0; fi
    win_helper protect "$line" || return 1
    if [ "${#WIN_OUT[@]}" -gt 0 ]; then REPLY="${WIN_OUT[0]#bad*$'\t'*$'\t'}"; return 1; fi
    if [ -n "$key" ]; then WIN_JUDGED[$key]=1; fi
    REPLY="$given"
}

# ^ perf win_prime KIND PATH... judges many static paths in one PowerShell start (0.3 s each); a failing one is only not remembered => its own check says why
win_prime() {
    local kind="$1" p line n
    local -a lines=() keys=()
    shift
    for p in "$@"; do
        win_request "$kind" "$p" || continue
        line="${REPLY#*$'\t'}"
        if ! win_static "$line" || [ -n "${WIN_JUDGED["$kind|$line"]:-}" ]; then continue; fi
        lines+=("$REPLY") keys+=("$kind|$line")
    done
    if [ "${#lines[@]}" -eq 0 ]; then return 0; fi
    win_helper protect "${lines[@]}" || return 1
    for line in "${WIN_OUT[@]}"; do
        n="${line#bad$'\t'}" n="${n%%$'\t'*}"
        [[ $n =~ ^[1-9][0-9]{0,3}$ ]] && [ "$n" -le "${#keys[@]}" ] || return 1
        keys[n - 1]=""
    done
    for p in "${keys[@]}"; do if [ -n "$p" ]; then WIN_JUDGED[$p]=1; fi; done
}

# ^ invariant every program a --system command runs by name on Windows; a name missing here only costs its own PowerShell start
WIN_START_TOOLS=(bash sha256sum tar unzip ls stat cp mv install find chmod mkdir rm rmdir ln cmp mktemp sort env readlink sleep timeout cygpath git jq
    curl ssh-keygen taskkill)

# ^ perf judges the folders and programs above in one start; a failing one is not remembered and its own check names the reason
win_start_tools() {
    local t d
    local -a progs=()
    for t in "${WIN_START_TOOLS[@]}"; do
        for d in "${SYS_TRUSTED_DIRS[@]}"; do if [ -f "$d/$t" ]; then progs+=("$d/$t") && break; fi; done
    done
    if ! win_prime dir "${SYS_TRUSTED_DIRS[@]}" || ! win_prime exec "${progs[@]}"; then sys_say "$REPLY"; return 1; fi
}

# ^ invariant win_machine_paths ROOT sets SYS_OPT and SYS_VAR; ROOT = the seam's machine folder or ""; rc 1 sets REPLY
win_machine_paths() {
    win_identity || return 1
    if [ -z "$1" ]; then
        SYS_OPT="$WIN_PROGRAM_FILES/git-secret-guard" SYS_VAR="$WIN_PROGRAM_DATA/git-secret-guard"
        return 0
    fi
    win_canon "$1" || return 1
    SYS_OPT="$REPLY/Program Files/git-secret-guard" SYS_VAR="$REPLY/ProgramData/git-secret-guard"
}

# ^ invariant the folder win_private_tmp made for this run, "" = none
WIN_TMP_MADE=""

# ^ security /tmp of an elevated MSYS process is the Temp folder of the person (measured) => TMPDIR is SYS_VAR, or a private folder of this run without it
# ^ security any account can add git-secret-guard to ProgramData => without SYS_VAR the home below it could be theirs; HOME moves to the folder of this run
# ^ order lib/install/install_system_start.sh:system_start_verify calls it before the first mktemp or git; rc 1 sets REPLY, there is no other folder to try
win_private_tmp() {
    local d="$SYS_VAR" n
    if [ -e "$d" ] || [ -L "$d" ]; then
        # ^ why a delete hint after a verdict only (WIN_OUT set), not after a helper failure; a failed helper says nothing about the folder (doc:rarities)
        WIN_OUT=()
        if ! win_protected private "$d"; then
            if [ "${#WIN_OUT[@]}" -gt 0 ] && n="$(/usr/bin/cygpath -w -- "$d")"; then
                REPLY+="; look at it with: icacls \"$n\"; if no install --system made it, delete it with: rmdir /S /Q \"$n\""
            fi
            return 1
        fi
    else
        d="$SYS_VAR-tmp.$$.$RANDOM$RANDOM"
        if sys_test_mode && ! mkdir -p -- "${d%/*}"; then REPLY="the sandbox folders"; return 1; fi
        win_helper mkdir "private"$'\t'"$d" || return 1
        WIN_TMP_MADE="$d"
        export HOME="$d"
    fi
    TMPDIR="$(/usr/bin/cygpath -u -- "$d")" || { REPLY="$d cannot be named"; return 1; }
    export TMPDIR
}

# ^ invariant removes the folder of this run; the EXIT trap of the start, and part of sys_install_exit, the one later trap a run without SYS_VAR reaches
win_tmp_drop() {
    if [ -z "$WIN_TMP_MADE" ]; then return 0; fi
    if ! rm -rf -- "$WIN_TMP_MADE"; then sys_say "cannot remove $WIN_TMP_MADE"; return 1; fi
    WIN_TMP_MADE=""
}

# ^ invariant win_paths ROOT sets SYS_OPT, SYS_VAR, SYS_TRUSTED_DIRS and SYS_BASH_CANDS; ROOT as above; rc 1 = refused, said
# ^ external the programs of the native half sit in ucrt64, mingw64 or clangarm64 by release => asked from cmd/git.exe, never written down
# ^ coupled bin/git-secret-guard builds the same PATH before any library; system_start_verify refuses a difference
win_paths() {
    local half sysdir
    if ! win_machine_paths "$1"; then sys_say "$REPLY"; return 1; fi
    if [ ! -f /cmd/git.exe ] || ! half="$(/usr/bin/env -i /cmd/git.exe --exec-path 2>/dev/null)" || [[ $half != [A-Za-z]:/*/libexec/git-core ]] ||
        ! half="$(/usr/bin/cygpath -u -- "${half%/libexec/git-core}/bin")" || ! sysdir="$(/usr/bin/cygpath -u -S)"; then
        sys_say "the running bash belongs to no Git for Windows (no cmd/git.exe beside it); --system manages the machine-wide Git for Windows only"
        return 1
    fi
    SYS_TRUSTED_DIRS=(/usr/bin "$half" "$sysdir")
    win_canon "$half" || { sys_say "$REPLY"; return 1; }
    # shellcheck disable=SC2034 # read by lib/install/install_system_git.sh:sys_git_dirs
    WIN_GIT_BIN="$REPLY"
    # shellcheck disable=SC2034 # read by lib/install/install_system_start.sh:sys_bash_verdict
    SYS_BASH_CANDS=(/usr/bin/bash)
}

# ^ invariant win_machine_dirs check judges the four machine folders, a missing one by its nearest existing parent; rc 1 sets REPLY
# ^ invariant win_machine_dirs make creates each missing one with its final access list (the state private, the generations readable by every account)
# ^ security an existing private folder must be private and ours already; one with another owner or an open list is refused, never repaired
win_machine_dirs() {
    local d kind a n
    local -a judge=() missing=()
    for d in "private $SYS_VAR" "private $SYS_GENRECS" "public $SYS_OPT" "public $SYS_RELEASES"; do
        kind="${d%% *}" d="${d#* }"
        if [ -e "$d" ] || [ -L "$d" ]; then
            if [ "$kind" = public ]; then kind=dir; fi
            judge+=("$kind"$'\t'"$d")
            continue
        fi
        missing+=("$kind"$'\t'"$d") a="$d"
        for ((n = 0; n < SYS_MAX_PATH_STEPS; n++)); do
            if [ -e "$a" ]; then break; fi
            a="${a%/*}"
        done
        judge+=("parent"$'\t'"$a")
    done
    if [ "$1" = check ]; then
        win_helper protect "${judge[@]}" || return 1
        if [ "${#WIN_OUT[@]}" -gt 0 ]; then REPLY="${WIN_OUT[0]#bad*$'\t'*$'\t'}"; return 1; fi
        return 0
    fi
    # ^ external Windows itself makes Program Files and ProgramData; only the seam's sandbox lacks them
    if sys_test_mode && ! mkdir -p -- "${SYS_VAR%/*}" "${SYS_OPT%/*}"; then REPLY="the sandbox folders"; return 1; fi
    # ^ security judged again in the same helper run, before it creates one; an account may have made ProgramData/git-secret-guard since the check
    win_helper mkdir "${judge[@]/#/have$'\t'}" "${missing[@]}"
}

# ^ invariant win_seal PATH... gives owner Administrators, no entry of its own, the rights of the folder it lies in for every entry below PATH
win_seal() {
    local p
    local -a lines=()
    for p in "$@"; do win_request seal "$p" && lines+=("$REPLY") || return 1; done
    win_helper seal "${lines[@]}"
}

# ^ invariant win_acl_read FILE sets REPLY = its owner, group and access list as SDDL
win_acl_read() {
    win_request file "$1" && win_helper acl-read "$REPLY" || return 1
    if [ "${#WIN_OUT[@]}" -ne 1 ] || [[ ${WIN_OUT[0]} != sddl$'\t'O:* ]]; then REPLY="the access list of $1 cannot be read"; return 1; fi
    REPLY="${WIN_OUT[0]#*$'\t'}"
}

# ^ invariant win_acl_keep FILE SDDL gives FILE the access list of SDDL and a trusted owner, both read back by the helper; rc 1 sets REPLY
win_acl_keep() {
    local c k kind
    win_canon "$1" || return 1
    c="$REPLY"
    # ^ invariant a protection verdict cached for c is stale once its access list is written => judged again (#190 r9b N21)
    # ^ why an empty value, not unset; unset expands a path in its subscript again => $( runs, ] keeps the verdict (#190 r9c N28)
    for kind in file exec; do k="$kind|$c" && WIN_JUDGED["$k"]=""; done
    win_helper acl-write "acl"$'\t'"$2"$'\t'"$c"
}

# ^ invariant win_acl_restore_text FILE [SDDL] sets REPLY = a Command Prompt line an administrator runs to give FILE back its protection; rc 1 = unnamed
# ^ invariant no SDDL => owner Administrators, icacls /reset to the list of its folder; SDDL => its DACL, owner Administrators (both probed, #190 r9)
# ^ security a path with " or % or an SDDL outside [A-Za-z0-9:;()-] is refused => the printed line holds no text cmd or PowerShell reads as code
win_acl_restore_text() {
    local w q="'" d="${2:-}"
    win_canon "$1" || return 1
    w="${REPLY//\//\\}"
    if [[ $w == *[\"%]* ]]; then REPLY="the path $w cannot be written into a command line"; return 1; fi
    if [ -z "$d" ]; then
        REPLY="icacls \"$w\" /setowner *S-1-5-32-544 && icacls \"$w\" /reset"
        return 0
    fi
    d="D:${d#*D:}"
    if [[ $d == *[!A-Za-z0-9:\;\(\)-]* ]]; then REPLY="the recorded access list cannot be written into a command line"; return 1; fi
    w="${w//$q/$q$q}"
    REPLY="powershell -NoProfile -Command \"\$a = Get-Acl -LiteralPath '$w'; \$a.SetSecurityDescriptorSddlForm('O:BA$d'); Set-Acl -LiteralPath '$w' -AclObject \$a\""
}

# ^ invariant win_git_root PATH sets REPLY = the canonical folder of a Git for Windows, from the folder or a git.exe in cmd, bin or its native half
win_git_root() {
    win_canon "$1" || return 1
    REPLY="${REPLY%.exe}"
    case "$REPLY" in
        */ucrt64/bin/git | */mingw64/bin/git | */clangarm64/bin/git) REPLY="${REPLY%/*/bin/git}" ;;
        */cmd/git | */bin/git) REPLY="${REPLY%/*/git}" ;;
    esac
}

# ^ invariant rc 0 sets REPLY = the root of the running Git, below Program Files or the one its all-users setup recorded; rc 1 = the reason
# ^ why the running Git, not another installation; / belongs to it => judging a second one would double every path rule
win_git_machine_wide() {
    local root
    win_canon / || return 1
    root="$REPLY"
    if [[ $root == "$WIN_PROGRAM_FILES"/* ]]; then return 0; fi
    if [ -n "$WIN_GIT_RECORD" ] && win_canon "$WIN_GIT_RECORD" && [ "$REPLY" = "$root" ]; then return 0; fi
    REPLY="$root is not a machine-wide Git for Windows (a portable, per-user, Cygwin or MSYS2 one); install Git for Windows for all users"
    return 1
}

# ^ invariant win_git_binding sets REPLY = "VERSION ID ID" of SYS_GIT and the running bash (NTFS file ids); a Git setup replaces both files
win_git_binding() {
    local v g b
    if ! v="$(install_git_version "$SYS_GIT")" || ! g="$(stat -c '%d:%i' -- "$SYS_GIT")" || ! b="$(stat -c '%d:%i' -- /usr/bin/bash.exe)"; then
        REPLY="the version and file ids of $SYS_GIT cannot be read"
        return 1
    fi
    REPLY="$v $g $b"
}

# ^ invariant win_git_rebind_check BINDING sets SYS_GIT_BINDING and SYS_REBIND (1 = the record must name the Git now installed); rc 1 = refused, said
# ^ security a Git exchanged since the install is accepted only by an explicit --git ROOT, after sys_git_select judged it (#190)
win_git_rebind_check() {
    local root asked="${SYS_GIT_ASKED:-}"
    SYS_REBIND=0
    if ! win_git_machine_wide; then sys_say "$REPLY"; return 1; fi
    root="$REPLY"
    if [ -n "$asked" ] && [ "$asked" != "$root" ]; then
        sys_say "--git names $asked, this command runs with $root; nothing changed; start it with the other Git:"
        printf '  "%s/usr/bin/env.exe" -i %s /usr/bin/bash --norc --noprofile "%s/bin/git-secret-guard" install --system --git "%s"\n' "$asked" "$WIN_FLAVOUR" "$GSG_ROOT" "$asked" >&2
        return 1
    fi
    if ! win_git_binding; then sys_say "$REPLY"; return 1; fi
    # shellcheck disable=SC2034 # read by lib/install/install_system.sh:sys_state_save
    SYS_GIT_BINDING="$REPLY"
    if [ -z "$1" ] || [ "$1" = "$REPLY" ]; then return 0; fi
    if [ -z "$asked" ]; then
        sys_say "Git for Windows changed since the install (git ${1%% *} then, git ${REPLY%% *} at $root now); if you changed it, run install --system --git \"$root\"; nothing changed"
        return 1
    fi
    # shellcheck disable=SC2034 # read by lib/install/install_system.sh:system_install_run
    SYS_REBIND=1
}

# ^ invariant win_self_pid PID sets REPLY = the Windows pid of the MSYS process PID
win_self_pid() {
    { read -r REPLY <"/proc/$1/winpid"; } 2>/dev/null && [[ $REPLY =~ ^[0-9]{1,10}$ ]]
}

# ^ invariant win_proc_identity WINPID sets REPLY = WINPID:<creation time>; rc 1 = no such process, rc 2 = Windows gave no answer (a lock stays held)
win_proc_identity() {
    [[ $1 =~ ^[0-9]{1,10}$ ]] || return 1
    win_helper proc "pid"$'\t'"$1" || return 2
    if [ "${WIN_OUT[*]}" = "gone"$'\t'"$1" ]; then return 1; fi
    if [ "${#WIN_OUT[@]}" -ne 1 ] || [[ ! ${WIN_OUT[0]} =~ ^time$'\t'"$1"$'\t'([0-9]{1,20})$ ]]; then return 2; fi
    REPLY="$1:${BASH_REMATCH[1]}"
}

# ^ invariant win_is_ancestor PID START; rc 0 = the parent or grandparent of this process is the Windows process PID created at START
# ^ see lib/autoupdate/autoupdate.sh:autoupdate_is_ancestor, the same rule for the pids of the other systems
win_is_ancestor() {
    local grand
    win_self_pid "$PPID" || return 1
    if [ "$REPLY" != "$1" ]; then
        { read -r grand <"/proc/$PPID/ppid"; } 2>/dev/null || return 1
        if [[ ! $grand =~ ^[0-9]{1,10}$ ]] || ! win_self_pid "$grand" || [ "$REPLY" != "$1" ]; then return 1; fi
    fi
    win_proc_identity "$1" || return 1
    [ "$REPLY" = "$1:$2" ]
}

# ^ invariant the script a task runs gets this environment and nothing else; the array holds NAME=VALUE words
WIN_RUN_ENV=(PATH=/usr/bin:/bin HOME=/ LC_ALL=C)
# ^ external env.exe started without a Git Bash parent and without MSYSTEM => uname MSYS_NT-*, gsg_is_windows false (#190 r8, the check probed setsid)
# ^ coupled bin/git-secret-guard.cmd :system, lib/autoupdate/sysupdate_schtasks.sh:sys_wt_texts; every start without a Git Bash parent names it
WIN_FLAVOUR=MSYSTEM=MINGW64
WIN_RUN_MAX_BYTES=1048576
WIN_RUN_MAX_LINES=20000
# ^ coupled larger than RunGraceSeconds of bin/gsg-system.ps1 plus its start and clean-up => timeout never ends the helper before it removed the task
WIN_RUN_GRACE=60
# ^ invariant the status of win_run_as for "it did not run or gave no complete answer", REPLY says why; no script started here ends with it
WIN_RUN_FAILED=125

# ^ invariant win_run_as SID service|s4u SECONDS SCRIPT ARGS... runs bash SCRIPT ARGS as the account SID, stdout passed on; rc = its status or WIN_RUN_FAILED
# ^ why a task of its own, not runas; it needs no password and grants no right; bin/gsg-system.ps1 deletes the task and its folder in finally
# ^ invariant a process without administrator rights cannot start another account => the script runs as the current one, as sys_drop_cmd for non-root
win_run_as() {
    local sid="$1" kind="$2" seconds="$3" worker windir tag rc=0 line WIN_MAX_ANSWER="$WIN_RUN_MAX_LINES"
    local WIN_HELPER_SECONDS="$(($3 + WIN_RUN_GRACE))"
    shift 3
    sys_privileged || rc=$?
    if [ "$rc" -eq 1 ]; then
        (cd / && exec /usr/bin/timeout -k 5 "$seconds" /usr/bin/env -i "${WIN_RUN_ENV[@]}" "$WIN_FLAVOUR" /usr/bin/bash --norc --noprofile "$@") </dev/null 2>/dev/null
        return
    fi
    if [ "$rc" -ne 0 ]; then return "$WIN_RUN_FAILED"; fi
    if ! worker="$(/usr/bin/cygpath -u -- "$GSG_ROOT/lib/platform/win_task_worker.sh")" || ! windir="$(/usr/bin/cygpath -m -W)" || ! win_self_pid "$$"; then
        REPLY="the worker script or this process cannot be named"
        return "$WIN_RUN_FAILED"
    fi
    tag="$REPLY"
    win_canon /usr/bin/env.exe || return "$WIN_RUN_FAILED"
    printf -v line '%s\t' run "$sid" "$kind" "$seconds" "$WIN_RUN_MAX_BYTES" "$SYS_VAR" "$tag" "$REPLY" -i "${WIN_RUN_ENV[@]}" "SYSTEMROOT=$windir" \
        "$WIN_FLAVOUR" /usr/bin/bash --norc --noprofile "$worker" @OUT@ @NONCE@ "$@"
    win_helper run-as "${line%$'\t'}" || return "$WIN_RUN_FAILED"
    if [[ ! ${WIN_OUT[-1]:-} =~ ^exit$'\t'([0-9]{1,3})$ ]]; then REPLY="the task gave no exit status"; return "$WIN_RUN_FAILED"; fi
    rc="${BASH_REMATCH[1]}"
    unset 'WIN_OUT[-1]'
    for line in "${WIN_OUT[@]}"; do printf '%s\n' "${line#out$'\t'}"; done
    return "$rc"
}
