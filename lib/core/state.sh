# shellcheck shell=bash disable=SC2034

GSG_STATE_MAX_LINES=100
# ^ why a cap per line, not only per file; the tools_* values go through read -a <<<, and Git for Windows bash hangs at 64 KiB + 1 to 128 bytes
GSG_STATE_LINE_MAX=8192
GSG_STATE_VALUES=12
GSG_LAUNCHD_LABEL=com.lightspeeddms.git-secret-guard.doctor
# ^ coupled the Windows updater's Task Scheduler task (lib/platform/schtasks.sh); one per user, like the units of Linux
GSG_UPDATE_TASK_NAME=git-secret-guard-update
GSG_LAUNCHD_UPDATE_LABEL=com.lightspeeddms.git-secret-guard.update
GSG_ASIDE_RE='^[a-z][a-z0-9-]*\.gsg-replaced-[0-9]{8}T[0-9]{6}Z$'

# ^ invariant the one rule for a folder the Windows user Path may carry; absolute (drive or UNC), no ; % " or control character anywhere
# ^ coupled bin/gsg-path.ps1 holds the same rule as $FolderPattern, DEL (0x7f) included; lib/platform/winpath.sh and state_read read this one
GSG_WINDIR_RE='^([A-Za-z]:\\|\\\\[^\\;%"[:cntrl:]])[^;%"[:cntrl:]]*$'
ST_WINREC_MODE="" ST_WINREC_FOLDER=""

# ^ invariant $1 = a "windows-user-path ..." record; sets ST_WINREC_MODE (sep, bare or create) and ST_WINREC_FOLDER, rc 1 and both empty for any other shape
# ^ invariant the forms are ";FOLDER" (sep), "FOLDER" (bare) and "created FOLDER" (create); FOLDER must match GSG_WINDIR_RE
state_winrec_split() {
    local rest="${1#windows-user-path }"
    ST_WINREC_MODE="" ST_WINREC_FOLDER=""
    if [ "$rest" = "$1" ]; then return 1; fi
    case "$rest" in
        ";"*) ST_WINREC_MODE=sep ST_WINREC_FOLDER="${rest#;}" ;;
        "created "*) ST_WINREC_MODE=create ST_WINREC_FOLDER="${rest#created }" ;;
        *) ST_WINREC_MODE=bare ST_WINREC_FOLDER="$rest" ;;
    esac
    if [[ ! $ST_WINREC_FOLDER =~ $GSG_WINDIR_RE ]]; then
        ST_WINREC_MODE="" ST_WINREC_FOLDER=""
        return 1
    fi
}

# ^ invariant a created_by_install word is the kind (file or dir), a colon and an absolute path with % space and tab written %25 %20 %09; sets REPLY
# ^ why an encoding, not a path per key; the value is one line of space-separated words, and a home on Windows often holds a space
state_created_encode() {
    local p="${1//%/%25}"
    p="${p// /%20}"
    REPLY="${p//$'\t'/%09}"
}

state_created_decode() {
    local p="${1//%20/ }"
    p="${p//%09/$'\t'}"
    REPLY="${p//%25/%}"
}

GSG_CREATED_WORD_RE='^(file|dir):/([^%]|%25|%20|%09)*$'

# ^ invariant true when every word of $1 has the shape state_created_encode gives; a hand-edited record is refused at read, never half used
# ^ invariant ST_CREATED is "" or words of this shape; an older state file reads "", nothing recorded as created
state_created_valid() {
    local w
    local -a words=()
    read -r -a words <<<"$1"
    for w in "${words[@]}"; do
        if [[ ! $w =~ $GSG_CREATED_WORD_RE ]]; then return 1; fi
    done
}

# ^ invariant sets ST_* for every key (ST_PREV_SET, ST_TIMER and ST_AUTO_UPDATE are yes|no); the keys after backup_path are optional
# ^ invariant ST_SOURCE_CHECKOUT is an absolute path or "" (no checkout recorded); an older state file reads as auto_update=no and no checkout
# ^ invariant ST_CLI_PATH is "", "macos-block <created 0|1> <no final newline 0|1> <file>" or "windows-user-path <text>"; an older file reads ""
state_read() {
    local line key val missing="" seen=" "
    local -a lines=()
    ST_EXISTS=0 ST_VERSION="" ST_PREV_SET=no ST_PREV="" ST_TOOLS="" ST_BACKUP="" ST_REPLACED="" ST_PLACED="" ST_TIMER=no
    ST_AUTO_UPDATE=no ST_SOURCE_CHECKOUT="" ST_CLI_PATH="" ST_CREATED=""
    if [ ! -e "$GSG_STATE_FILE" ]; then return 0; fi
    mapfile -t -n "$((GSG_STATE_MAX_LINES + 1))" lines <"$GSG_STATE_FILE" || return 1
    if [ "${#lines[@]}" -gt "$GSG_STATE_MAX_LINES" ]; then
        printf '%s: the state file %s is too long to be ours\n' "$GSG_NAME" "$GSG_STATE_FILE" >&2
        return 1
    fi
    for line in "${lines[@]}"; do
        if [ "${#line}" -gt "$GSG_STATE_LINE_MAX" ]; then
            printf '%s: the state file %s has a line longer than %s characters to be ours; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" "$GSG_STATE_LINE_MAX" >&2
            return 1
        fi
        key="${line%%=*}"
        val="${line#*=}"
        case "$key" in
            version) ST_VERSION="$val" ;;
            previous_hooks_path_set) ST_PREV_SET="$val" ;;
            previous_hooks_path) ST_PREV="$val" ;;
            tools_installed_by_us) ST_TOOLS="$val" ;;
            backup_path) ST_BACKUP="$val" ;;
            tools_replaced) ST_REPLACED="$val" ;;
            tools_placed) ST_PLACED="$val" ;;
            timer_installed) ST_TIMER="$val" ;;
            auto_update) ST_AUTO_UPDATE="$val" ;;
            source_checkout) ST_SOURCE_CHECKOUT="$val" ;;
            cli_path) ST_CLI_PATH="$val" ;;
            created_by_install) ST_CREATED="$val" ;;
            *) key="" ;;
        esac
        if [[ $line != *=* ]] || [ -z "$key" ] || [[ $seen == *" $key "* ]]; then
            printf '%s: the state file %s is malformed at [%s]; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" "${line:0:80}" >&2
            return 1
        fi
        seen+="$key "
    done
    for key in version previous_hooks_path_set previous_hooks_path tools_installed_by_us backup_path; do
        if [[ $seen != *" $key "* ]]; then missing="$key"; fi
    done
    if [ -n "$missing" ] || { [ "$ST_PREV_SET" != yes ] && [ "$ST_PREV_SET" != no ]; } || { [ "$ST_TIMER" != yes ] && [ "$ST_TIMER" != no ]; }; then
        printf '%s: the state file %s is incomplete or has a bad previous_hooks_path_set or timer_installed; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" >&2
        return 1
    fi
    if { [ "$ST_AUTO_UPDATE" != yes ] && [ "$ST_AUTO_UPDATE" != no ]; } || { [ -n "$ST_SOURCE_CHECKOUT" ] && [ "${ST_SOURCE_CHECKOUT#/}" = "$ST_SOURCE_CHECKOUT" ]; }; then
        printf '%s: the state file %s has a bad auto_update or source_checkout; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" >&2
        return 1
    fi
    if ! state_created_valid "$ST_CREATED"; then
        printf '%s: the state file %s has a bad created_by_install; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" >&2
        return 1
    fi
    case "$ST_CLI_PATH" in
        "" | "macos-block "[01]" "[01]" /"*)
            ST_EXISTS=1
            return 0
            ;;
        "windows-user-path "?*)
            if state_winrec_split "$ST_CLI_PATH"; then
                ST_EXISTS=1
                return 0
            fi
            ;;
    esac
    printf '%s: the state file %s has a bad cli_path; fix or remove it\n' "$GSG_NAME" "$GSG_STATE_FILE" >&2
    return 1
}

# ^ security umask 077 and a 700 dir => the recorded hooksPath and backup tarballs are readable by this user only
# ^ order state_make_dir before any file moves => the refusal changed nothing of ours; brew_unchanged_text adds the brew install; reason = last mkdir field
state_make_dir() {
    local err
    err="$( (umask 077 && mkdir -p -- "$GSG_STATE_DIR") 2>&1)" || {
        printf '%s: cannot create the state dir %s (%s); %s\n' "$GSG_NAME" "$GSG_STATE_DIR" "${err##*: }" "$(brew_unchanged_text)" >&2
        return 1
    }
    chmod 700 -- "$GSG_STATE_DIR" || return 1
}

# ^ invariant every caller passes all GSG_STATE_VALUES (12) values; one written before auto_update, source_checkout, cli_path or created_by_install is refused
# ^ why refuse a short call, not default the new values; a default would silently turn a recorded auto_update=yes into no, or drop a recorded PATH entry
state_write() {
    local version prev_set prev tools backup replaced placed timer auto checkout clipath created tmp all
    if [ "$#" -ne "$GSG_STATE_VALUES" ]; then
        printf '%s: state_write needs %s values, got %s; refusing to write the state file\n' "$GSG_NAME" "$GSG_STATE_VALUES" "$#" >&2
        return 1
    fi
    version="$1" prev_set="$2" prev="$3" tools="$4" backup="$5" replaced="$6" placed="$7" timer="$8" auto="$9" checkout="${10}" clipath="${11}" created="${12}"
    all="$version$prev_set$prev$tools$backup$replaced$placed$timer$auto$checkout$clipath$created"
    if [[ $all == *$'\n'* ]]; then
        printf '%s: a value to record contains a newline; refusing to write the state file\n' "$GSG_NAME" >&2
        return 1
    fi
    state_make_dir || return 1
    tmp="$(umask 077 && mktemp "$GSG_STATE_DIR/state.XXXXXX")" || return 1
    {
        printf 'version=%s\n' "$version"
        printf 'previous_hooks_path_set=%s\n' "$prev_set"
        printf 'previous_hooks_path=%s\n' "$prev"
        printf 'tools_installed_by_us=%s\n' "$tools"
        printf 'backup_path=%s\n' "$backup"
        printf 'tools_replaced=%s\n' "$replaced"
        printf 'tools_placed=%s\n' "$placed"
        printf 'timer_installed=%s\n' "$timer"
        printf 'auto_update=%s\n' "$auto"
        printf 'source_checkout=%s\n' "$checkout"
        printf 'cli_path=%s\n' "$clipath"
        printf 'created_by_install=%s\n' "$created"
    } >"$tmp" || { rm -f -- "$tmp"; return 1; }
    mv -f -- "$tmp" "$GSG_STATE_FILE"
}

# ^ external XDG says a relative XDG_*_HOME is to be ignored; refusing is safer than guessing where the share dir and state go
paths_init() {
    local name val
    for name in HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CONFIG_HOME; do
        val="${!name:-}"
        if [ -z "$val" ] && [ "$name" != HOME ]; then continue; fi
        val="$(gsg_posix_path "$val")"
        printf -v "$name" '%s' "$val"
        if [ "${val#/}" = "$val" ]; then
            printf '%s: %s must be an absolute path, got [%s]\n' "$GSG_NAME" "$name" "$val" >&2
            return 1
        fi
    done
    GSG_BIN_DIR="$HOME/.local/bin"
    GSG_SHARE="${XDG_DATA_HOME:-$HOME/.local/share}/git-secret-guard"
    GSG_STATE_DIR="$(state_dir_path)" || return 1
    GSG_STATE_FILE="$GSG_STATE_DIR/state"
    GSG_FINDINGS_FILE="$GSG_STATE_DIR/findings"
    GSG_FINDINGS_LOCK="$GSG_STATE_DIR/findings.lock"
    # ^ coupled lib/autoupdate/autoupdate.sh writes the record on every update run and holds the lock for a whole run; install and uninstall take the same lock
    GSG_UPDATE_RECORD="$GSG_STATE_DIR/update"
    GSG_UPDATE_LOCK="$GSG_STATE_DIR/update.lock"
    # ^ security the release key install recorded (#104); every update checks a tag with this file, never with the key file of the release itself
    GSG_RELEASE_KEY_RECORD="$GSG_STATE_DIR/allowed_signers"
    GSG_UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    GSG_AGENT_DIR="$HOME/Library/LaunchAgents"
    GSG_AGENT_PLIST="$GSG_AGENT_DIR/$GSG_LAUNCHD_LABEL.plist"
    GSG_AGENT_LOG="$GSG_STATE_DIR/doctor.log"
    # ^ coupled the task's action is the wrapper, in the state dir and not the share (a running wrapper would pin the share); its output goes to the log
    GSG_UPDATE_TASK_CMD="$GSG_STATE_DIR/update-task.cmd"
    GSG_UPDATE_LOG="$GSG_STATE_DIR/update.log"
    GSG_UPDATE_AGENT_PLIST="$GSG_AGENT_DIR/$GSG_LAUNCHD_UPDATE_LABEL.plist"
    GSG_UPDATE_AGENT_LOG="$GSG_STATE_DIR/update.log"
}

# ^ invariant the folders gsg_exec_state_dir set out to make (the state dir and its missing parents), innermost first; gsg_exec_prune removes each when empty
GSG_EXEC_MADE=()
# ^ invariant the per-run folders gsg_exec_mktemp made in this shell and gsg_exec_drop has not removed; install_cleanup removes the rest on every exit
GSG_EXEC_DIRS=()
GSG_EXEC_MAX_PARENTS=64
# ^ external System32 tar.exe -C fails on a folder over 258 characters (SetCurrentDirectory; probed with long paths off, LongPathsEnabled never read)
GSG_EXEC_WIN_DIR_MAX=258

# ^ invariant REPLY = $1 resolved (nearest existing folder through cd -P, the missing rest appended; on Windows cygpath -m -l, lower case)
# ^ invariant rc 1 = REPLY ends a sentence saying why (over GSG_EXEC_MAX_PARENTS missing folders, relative, a .., a control character, not enterable)
# ^ invariant an empty or . component of the missing part adds nothing => "a/b/", "a//b" and "a/./b" compare as "a/b"
gsg_exec_where() {
    local d="$1" rest="" n=0 base c
    # ^ why refuse a control character, not compare; $(...) drops a final newline => the two sides could differ unseen, the caller takes TMPDIR with a note
    if [[ $d == *[[:cntrl:]]* ]]; then
        REPLY="holds a control character, so it cannot be compared"
        return 1
    fi
    while [ ! -d "$d" ]; do
        if [ "$n" -ge "$GSG_EXEC_MAX_PARENTS" ] || [ "${d#/}" = "$d" ]; then
            REPLY="has more than $GSG_EXEC_MAX_PARENTS missing folders above it or is not an absolute path"
            return 1
        fi
        c="${d##*/}"
        case "$c" in
            "" | .) ;;
            ..)
                REPLY="has a .. among its missing folders"
                return 1
                ;;
            *) rest="/$c$rest" ;;
        esac
        d="${d%/*}"
        d="${d:-/}"
        n=$((n + 1))
    done
    # ^ invariant the x keeps a final newline of the resolved name; pwd's own newline is cut, a control character left in it is refused
    base="$(cd -P -- "$d" 2>/dev/null && pwd -P && printf x)" || {
        REPLY="cannot be resolved"
        return 1
    }
    base="${base%x}"
    base="${base%$'\n'}"
    if [[ $base == *[[:cntrl:]]* ]]; then
        REPLY="holds a control character, so it cannot be compared"
        return 1
    fi
    REPLY="${base%/}$rest"
    REPLY="${REPLY:-/}"
    if gsg_is_windows; then
        REPLY="$(cygpath -m -l -- "$REPLY")" || {
            REPLY="cannot be resolved"
            return 1
        }
        REPLY="${REPLY,,}"
    fi
}

# ^ invariant rc 0 when resolved path $1 is resolved folder $2 or lies below it
gsg_exec_inside() { [ "$1" = "$2" ] || [ "${1#"${2%/}/"}" != "$1" ]; }

# ^ invariant rc 0 when the state dir, resolved, lies outside TMPDIR and /tmp, both resolved; rc 1 sets REPLY to the reason (an unset state dir too)
# ^ invariant on Windows rc 1 too when the resolved state dir holds a non-ASCII character or is longer than staging's tar.exe -C folder allows
# ^ why refuse inside a temp folder, not use it; #101 moves what install runs out of TMPDIR, and a link to /tmp or TMPDIR is the same folder
gsg_exec_state_usable() {
    local sd state t max out=/out
    if [ -z "${GSG_STATE_DIR:-}" ]; then
        REPLY="the state dir is not set"
        return 1
    fi
    sd="${GSG_STATE_DIR//[[:cntrl:]]/?}"
    gsg_exec_where "$GSG_STATE_DIR" || {
        REPLY="the state dir $sd $REPLY"
        return 1
    }
    state="$REPLY"
    # ^ coupled lib/install/install_tools.sh:install_stage_tools; tar.exe -C <state>/gsg-stage.<12 hex>/out => max = 258 - 27 = 231
    if gsg_is_windows; then
        # ^ external Git for Windows curl and System32 tar.exe get a path through the ANSI code page => outside it a ? (probed; curl exit 23)
        # ^ why any non-ASCII, not a code-page probe; a refused state dir only means the announced TMPDIR fallback, the folder main stages in
        # ^ external cygpath under LC_ALL=C drops a Han character from its output (probed) => the path as given is checked too
        if [[ $GSG_STATE_DIR$state == *[![:ascii:]]* ]]; then
            REPLY="the state dir $sd has characters Windows programs cannot use (any outside ASCII)"
            return 1
        fi
        gsg_exec_name "" gsg-stage
        max=$((GSG_EXEC_WIN_DIR_MAX - ${#REPLY} - ${#out}))
        if [ "${#state}" -gt "$max" ]; then
            REPLY="the state dir $sd is too long for Windows programs to run from (${#state} characters, at most $max)"
            return 1
        fi
    fi
    for t in "${TMPDIR:-/tmp}" /tmp; do
        gsg_exec_where "$t" || {
            REPLY="the temp folder ${t//[[:cntrl:]]/?} $REPLY, so the state dir cannot be checked against it"
            return 1
        }
        if gsg_exec_inside "$state" "$REPLY"; then
            REPLY="the state dir $sd is inside the temp folder ${t//[[:cntrl:]]/?}"
            return 1
        fi
        # ^ why device and inode besides the path, not the path alone; a bind of TMPDIR at the state dir is a second name no path comparison sees
        if [ "$GSG_STATE_DIR" -ef "$t" ]; then
            REPLY="the state dir $sd is inside the temp folder ${t//[[:cntrl:]]/?} (the same folder under another name)"
            return 1
        fi
    done
}

# ^ invariant rc 0 when this bash is an MSYS or Cygwin build (Git for Windows says x86_64-pc-cygwin; probed), whatever GSG_UNAME_S simulates
# ^ why BASH_VERSINFO, not OSTYPE or MACHTYPE; bash sets it read-only, an exported OSTYPE or MACHTYPE replaces bash's own value (probed)
gsg_host_msys() {
    case "${BASH_VERSINFO[5]}" in
        *-msys | *-cygwin) return 0 ;;
    esac
    return 1
}

# ^ invariant folder $1 gets mode 700 (Linux, macOS; NTFS permissions on Windows) by one mkdir in this shell; rc = mkdir's, on MSYS 1 too when umask fails
# ^ why mkdir -m 700 off MSYS, not umask 077; a Linux parent's default ACL replaces the umask => 770; the mode argument masks it
# ^ why umask 077 on MSYS, not mkdir -m 700; Git for Windows mkdir -m makes the folder and fails its chmod => every install refused
gsg_exec_mkdir() {
    local um rc=0
    # ^ why this shell, not a subshell; a signal right after the mkdir must find the folder recorded (see tests/install/test_install_noexec_tmp.sh)
    # ^ why gsg_host_msys, not gsg_is_windows; the route follows the host's mkdir => a macOS or WSL simulated on Windows still runs Git for Windows mkdir
    if ! gsg_host_msys; then
        mkdir -m 700 -- "$1" 2>/dev/null
        return
    fi
    um="$(umask)" || return 1
    umask 077 || return 1
    mkdir -- "$1" 2>/dev/null || rc=$?
    umask "$um" || return 1
    return "$rc"
}

# ^ invariant rc 0 = the state dir, a link followed, is a folder of this user, only recorded folders made (mode 700, one mkdir each); rc 1 = REPLY the reason
# ^ order every missing folder is recorded before the first mkdir => gsg_exec_prune finds them all; > GSG_EXEC_MAX_PARENTS missing = refused
# ^ security -O off Windows only; MSYS -O is true for any owner (lib/platform/winupdate.sh), the state dir is the private folder update-copy runs from
gsg_exec_state_dir() {
    local d="$GSG_STATE_DIR" i n=0
    local -a miss=()
    while [ "${d#/}" != "$d" ] && [ ! -e "$d" ] && [ ! -L "$d" ]; do
        if [ "$n" -ge "$GSG_EXEC_MAX_PARENTS" ]; then
            REPLY="the state dir ${GSG_STATE_DIR//[[:cntrl:]]/?} has more than $GSG_EXEC_MAX_PARENTS missing folders above it"
            return 1
        fi
        # ^ invariant an empty or . component is the folder before it => never recorded, made or pruned; a .. among the missing folders is refused
        case "${d##*/}" in
            "" | .) ;;
            ..)
                REPLY="the state dir ${GSG_STATE_DIR//[[:cntrl:]]/?} has a .. among its missing folders"
                return 1
                ;;
            *) miss+=("$d") ;;
        esac
        n=$((n + 1))
        d="${d%/*}"
    done
    GSG_EXEC_MADE+=("${miss[@]}")
    for ((i = ${#miss[@]} - 1; i >= 0; i--)); do
        gsg_exec_mkdir "${miss[i]}" || {
            REPLY="cannot create the state dir ${GSG_STATE_DIR//[[:cntrl:]]/?}"
            return 1
        }
    done
    gsg_exec_existing_state_dir
}

# ^ invariant gsg_exec_dir with the optional second argument existing uses this check; doctor never creates the state dir or its parents for staging
# ^ why follow a link, not refuse it; update-work and update-copy run from the same linked state dir, gsg_exec_state_usable checked where it leads
gsg_exec_existing_state_dir() {
    if [ ! -d "$GSG_STATE_DIR" ] || { ! gsg_is_windows && [ ! -O "$GSG_STATE_DIR" ]; }; then
        REPLY="the state dir ${GSG_STATE_DIR//[[:cntrl:]]/?} is not a folder or not owned by this user"
        return 1
    fi
}

# ^ invariant writes the check program $1, a #!/bin/sh script, on Windows a copy of System32 whoami.exe; rc 1 = not written
# ^ external an execute deny or AppLocker on Windows stops an .exe and lets a #! script run; staging runs .exe scanners and jq
gsg_exec_probe_write() {
    local sys
    if gsg_is_windows; then
        if [ -z "${SYSTEMROOT:-}" ]; then return 1; fi
        sys="$(cygpath -u -- "$SYSTEMROOT")" || return 1
        cp -- "$sys/System32/whoami.exe" "$1"
        return
    fi
    printf '#!/bin/sh\nexit 0\n' >"$1" && chmod 700 -- "$1"
}

# ^ invariant REPLY = BASE/PREFIX.<12 hex>; %04x of $RANDOM (at most 7fff) is always 4 digits => the length never varies
gsg_exec_name() { printf -v REPLY '%s/%s.%04x%04x%04x' "$1" "$2" "$RANDOM" "$RANDOM" "$RANDOM"; }

# ^ invariant rc 0 = REPLY is a new BASE/PREFIX.<hex> (mode 700, in GSG_EXEC_DIRS) a program just ran from; rc 1 = REPLY is the reason
# ^ invariant rc 2 = as rc 1, and the folder could not be removed (gsg_exec_drop named it; it stays in GSG_EXEC_DIRS)
# ^ order the name is recorded before its mkdir => a signal right after the mkdir still finds the folder; a failed mkdir unrecords it
gsg_exec_mktemp() {
    local d probe rc=0 wrote=0 ext=""
    gsg_exec_name "$1" "$2"
    d="$REPLY"
    if [ -e "$d" ] || [ -L "$d" ]; then
        REPLY="cannot create a folder in ${1//[[:cntrl:]]/?}"
        return 1
    fi
    GSG_EXEC_DIRS+=("$d")
    if ! gsg_exec_mkdir "$d"; then
        unset 'GSG_EXEC_DIRS[-1]'
        REPLY="cannot create a folder in ${1//[[:cntrl:]]/?}"
        return 1
    fi
    if gsg_is_windows; then ext=.exe; fi
    probe="$d/gsg-exec-probe$ext"
    # ^ why run a program, not trust mkdir; a noexec mount or an execute ban lets the folder be made and stops only the first program run from it (#101)
    if gsg_exec_probe_write "$probe"; then
        wrote=1
        "$probe" >/dev/null 2>&1 || rc=$?
    fi
    if [ "$wrote" -eq 0 ]; then
        REPLY="cannot write a file in ${d//[[:cntrl:]]/?}"
    elif [ "$rc" -ne 0 ]; then
        REPLY="programs cannot run from ${d//[[:cntrl:]]/?} (status $rc): it is on a filesystem mounted noexec, or running files there is blocked"
    elif rm -f -- "$probe"; then
        REPLY="$d"
        return 0
    else
        REPLY="cannot remove the check file in ${d//[[:cntrl:]]/?}"
    fi
    gsg_exec_drop "$d" || return 2
    return 1
}

# ^ invariant rc 0 = REPLY is a new private PREFIX.XXXXXX in the state dir, else TMPDIR; the caller drops it with gsg_exec_cleanup on exit
# ^ why the state dir, not TMPDIR or a cache tree; update-work and update-copy already run from this private folder, a noexec /tmp stops programs (#101)
# ^ why fall back to TMPDIR with a note, not refuse; a state dir unusable for programs worked before #101 when TMPDIR could run them
gsg_exec_dir() {
    local rc=1 tmp="${TMPDIR:-/tmp}" prepare=gsg_exec_state_dir
    if [ "${2:-}" = existing ]; then prepare=gsg_exec_existing_state_dir; fi
    if gsg_exec_state_usable && "$prepare"; then
        gsg_exec_mktemp "$GSG_STATE_DIR" "$1" && return 0
        rc=$?
    fi
    # ^ invariant a state dir check folder left behind (gsg_exec_mktemp rc 2) refuses at once => no TMPDIR folder is made beside it
    if [ "$rc" -eq 2 ]; then
        printf '%s: %s; the folder named above is left and no other folder is tried; remove it and run again\n' "$GSG_NAME" "$REPLY" >&2
        return 1
    fi
    printf '%s: note: %s; the files git-secret-guard runs go to %s instead\n' "$GSG_NAME" "$REPLY" "${tmp//[[:cntrl:]]/?}" >&2
    if gsg_exec_mktemp "${TMPDIR:-/tmp}" "$1"; then return 0; fi
    printf '%s: %s; set XDG_STATE_HOME or TMPDIR to a folder where programs can run\n' "$GSG_NAME" "$REPLY" >&2
    return 1
}

# ^ invariant removes DIR only when gsg_exec_mktemp recorded it; forgets it only once rm succeeded, else rc 1 with a message and it stays recorded
gsg_exec_drop() {
    local i
    for i in "${!GSG_EXEC_DIRS[@]}"; do
        if [ "${GSG_EXEC_DIRS[i]}" != "$1" ]; then continue; fi
        if rm -rf -- "$1"; then
            unset 'GSG_EXEC_DIRS[i]'
            return 0
        fi
        printf '%s: could not remove the folder %s\n' "$GSG_NAME" "${1//[[:cntrl:]]/?}" >&2
        return 1
    done
    return 0
}

# ^ invariant drops every recorded folder (install_cleanup, on every exit); rc 1 when one could not be removed, each named by gsg_exec_drop
gsg_exec_cleanup() {
    local d rc=0
    for d in "${GSG_EXEC_DIRS[@]}"; do gsg_exec_drop "$d" || rc=1; done
    return "$rc"
}

# ^ invariant removes the folders gsg_exec_state_dir made, innermost first, up to the first one not empty (a finished install's state)
# ^ order runs after autoupdate_lock_release in the exit trap => the run's own update.lock never keeps its new state dir alive
# ^ why rmdir errors unshown, not printed; a folder not empty is the normal stop, any other failure leaves only an empty folder of ours
gsg_exec_prune() {
    local d
    for d in "${GSG_EXEC_MADE[@]}"; do
        if [ ! -e "$d" ]; then continue; fi
        rmdir -- "$d" 2>/dev/null || break
    done
    GSG_EXEC_MADE=()
}
