# shellcheck shell=bash

# shellcheck disable=SC2034
GSG_NAME=git-secret-guard

# ^ external betterleaks 1.9.0 exits 1 on fatal errors => leaks need their own exit code; default 1 would hide errors as leaks
# ^ coupled lib/scan/scanners/betterleaks.sh:scan_betterleaks and lib/scan/exempt.sh:betterleaks_config_preflight both pass it as --exit-code
# shellcheck disable=SC2034
GSG_BETTERLEAKS_LEAK_RC=42

# ^ coupled these names with lib/scan/exempt.sh:exempt_load and lib/scan/scanners/betterleaks.sh:scan_betterleaks; writer and reader of HEAD's betterleaks files
# shellcheck disable=SC2034
GSG_REPO_GITLEAKS_TOML=repo-gitleaks.toml
# shellcheck disable=SC2034
GSG_REPO_GITLEAKS_IGNORE=repo-gitleaksignore

# ^ coupled the hook, message library, scanner adapters and report share these scope paths; the identity name is also a literal in a regex
# ^ coupled lib/scan/exempt.sh:exempt_extract_paths suffixes the path input name with .<n>; lib/scan/report.sh:_report_path_rows aliases it
# shellcheck disable=SC2034 # used by the hook and lib/scan through common.sh
GSG_SCAN_DIR_NAME=scan
# shellcheck disable=SC2034 # used by the hook and lib/scan through common.sh
GSG_STAGED_SCOPE=staged
# shellcheck disable=SC2034 # used by the hook and lib/scan through common.sh
GSG_IDENTITY_SCOPE=identity
# shellcheck disable=SC2034 # used by the hook and lib/scan through common.sh
GSG_MESSAGE_SCAN_NAME=COMMIT_EDITMSG
# shellcheck disable=SC2034 # used by the hook and lib/scan through common.sh
GSG_PATHS_SCAN_NAME=gsg-commit-paths

# ^ coupled inspect/doctor_findings.sh (writer and reader of the record) and scan/report.sh:report_reminder_due (the hook); line 1 of every findings record
# shellcheck disable=SC2034
GSG_FINDINGS_MAGIC="git-secret-guard findings 1"

# ^ security clean maps control characters in tool-provided text to "?" => a detector or file name cannot forge terminal output
# shellcheck disable=SC2034
GSG_JQ_CLEAN='def clean: tostring | gsub("[\u0000-\u001f\u007f]"; "?"); '

# ^ coupled hooks/secret-scan sources common.sh first and GSG_HOOK_LIBS after it; status_hook_files reads both lists => one list, no copy
# ^ see test:test_the_hook_loads_exactly_the_libraries_in_the_shared_list; a library the hook newly sources must be added here
# shellcheck disable=SC2034
GSG_HOOK_LIBS=(scan/extract.sh scan/exempt.sh scan/report.sh core/proc.sh core/message.sh)
# ^ invariant rc 0 = the list holds a name, [*] also sees a list of empty names; the hook calls it as "|| block" => a missing function blocks too
hook_libs_listed() {
    [ -n "${GSG_HOOK_LIBS[*]:-}" ]
}
# ^ coupled lib/ files the hook reads or runs without sourcing; extract.sh needs extract.awk, proc.sh starts run-scanner.sh, the adapters read the rule file
# shellcheck disable=SC2034
GSG_HOOK_FILES=(scan/extract.awk scan/run-scanner.sh scan/scanners/trufflehog.sh scan/scanners/betterleaks.sh scan/betterleaks-rule.toml)

# ^ security a scan never reaches a vendor => both scanners get a dead proxy and no NO_PROXY exemption, whatever the user's environment holds
# ^ invariant exports into the CURRENT shell => callers run it inside the scanner's own subshell, never in the hook itself
# ^ see test:test_the_scanner_runs_with_a_dead_proxy_and_no_proxy_exemption, docs/scan.md#maintainer-notes
GSG_SCANNER_DEAD_PROXY=http://127.0.0.1:9
scanner_dead_proxy_env() {
    local name
    for name in HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy; do
        export "$name=$GSG_SCANNER_DEAD_PROXY" || return 1
    done
    export NO_PROXY="" no_proxy="" || return 1
}

# ^ security unset before source => an inherited tool path, version, BASH_BIN or GNUBIN_DIR cannot fill a gap (silent bypass)
load_settings() {
    local file="$1"
    unset TRUFFLEHOG_BIN BETTERLEAKS_BIN JQ_BIN SETSID_BIN TASKKILL_BIN TIMEOUT_BIN SYSTEMCTL_BIN SCHTASKS_BIN LAUNCHCTL_BIN BASH_BIN GNUBIN_DIR SCAN_TIMEOUT_SECONDS \
        DOCTOR_TIMEOUT_SECONDS TRUFFLEHOG_VERSION BETTERLEAKS_VERSION BETTERLEAKS_RULE_SHA256
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        printf 'settings file is missing or unreadable: %s\n' "$file" >&2
        return 1
    fi
    # shellcheck source=/dev/null
    source "$file" || return 1
    : "${SCAN_TIMEOUT_SECONDS=300}"
    # ^ security no leading zero and at most 6 digits => GNU timeout reads 00 as no limit and fails open on a huge value, as DOCTOR_TIMEOUT_SECONDS
    if [[ ! $SCAN_TIMEOUT_SECONDS =~ ^[1-9][0-9]{0,5}$ ]]; then
        printf 'SCAN_TIMEOUT_SECONDS must be a positive integer, got [%s]\n' "$SCAN_TIMEOUT_SECONDS" >&2
        return 1
    fi
    return 0
}

# ^ security rc 0 = GNUBIN_DIR is set and not an absolute directory => the hook blocks and status flags it on every platform, one rule shared
# ^ coupled hooks/secret-scan (the block) and status_gnubin (every platform); the hook loads common.sh already, no install-time library is pulled in
gnubin_dir_unusable() {
    [ -n "${GNUBIN_DIR:-}" ] || return 1
    [ "${GNUBIN_DIR#/}" = "$GNUBIN_DIR" ] || [ ! -d "$GNUBIN_DIR" ]
}

# ^ security rc 0 = the SHA-256 of the user-writable rule file equals BETTERLEAKS_RULE_SHA256 of the settings file => one edit of either file is noticed
# ^ invariant rc 1 = differs, cannot be hashed or the record is not 64 lowercase hex, reason on stdout; rc 2 = nothing recorded (an install from before #26)
# ^ coupled hook (scan_betterleaks blocks on rc 1), status and doctor; sha256sum reads stdin => no file name to escape (Windows prints "<hash> *-")
rule_file_hash_check() {
    local want="${BETTERLEAKS_RULE_SHA256:-}" got
    if [ -z "$want" ]; then return 2; fi
    if [[ ! $want =~ ^[0-9a-f]{64}$ ]]; then
        printf 'cannot be checked: the value recorded in the settings file is not a SHA-256'
        return 1
    fi
    if ! got="$(sha256sum <"$1" 2>/dev/null)"; then
        printf 'cannot be hashed'
        return 1
    fi
    got="${got%% *}"
    if [[ ! $got =~ ^[0-9a-f]{64}$ ]]; then
        printf 'cannot be hashed'
        return 1
    fi
    if [ "$got" != "$want" ]; then
        printf 'does not match the SHA-256 install recorded'
        return 1
    fi
    return 0
}

# ^ invariant the one place holding escape sequences and icons; text printed through it is already cleaned of control characters
# ^ invariant GSG_UI_OUT and GSG_UI_ERR hold the decision for stdout and stderr, "" = not decided yet, t = terminal mode, p = plain mode
GSG_UI_OUT=""
GSG_UI_ERR=""

# ^ invariant rc 0 = terminal mode for stream $1; needs a terminal or CLICOLOR_FORCE, NO_COLOR unset or empty, TERM set and not dumb, UTF-8 charset
# ^ external the charset is the first non-empty of LC_ALL, LC_CTYPE, LANG; the locale is never asked to exist, the name is enough
ui_decide() {
    local loc="${LC_ALL:-}"
    if [ -n "${NO_COLOR:-}" ]; then return 1; fi
    if [ -z "${TERM:-}" ] || [ "$TERM" = dumb ]; then return 1; fi
    if [ -z "${CLICOLOR_FORCE:-}" ] && [ ! -t "$1" ]; then return 1; fi
    if [ -z "$loc" ]; then loc="${LC_CTYPE:-}"; fi
    if [ -z "$loc" ]; then loc="${LANG:-}"; fi
    loc="${loc,,}"
    [[ $loc == *utf-8* || $loc == *utf8* ]]
}

# ^ invariant rc 0 = terminal mode for stream $1 (1 or 2), rc 1 = plain, rc 2 = another stream; decided on the first call of the process and kept after it
ui_terminal() {
    local mode
    case "$1" in
        1) mode="$GSG_UI_OUT" ;;
        2) mode="$GSG_UI_ERR" ;;
        *) return 2 ;;
    esac
    if [ -z "$mode" ]; then
        mode=p
        if ui_decide "$1"; then mode=t; fi
        if [ "$1" -eq 1 ]; then GSG_UI_OUT="$mode"; else GSG_UI_ERR="$mode"; fi
    fi
    [ "$mode" = t ]
}

# ^ invariant sets REPLY = the coloured icon of tag $1 (PROBLEM, WARNING, ok, info); rc 1 = no such tag; only the icon carries colour
ui_icon() {
    local esc=$'\e'
    case "$1" in
        PROBLEM) REPLY="${esc}[31m✗${esc}[0m" ;;
        WARNING) REPLY="${esc}[33m▲${esc}[0m" ;;
        ok) REPLY="${esc}[32m✓${esc}[0m" ;;
        info) REPLY="${esc}[2m•${esc}[0m" ;;
        *) return 1 ;;
    esac
}

# ^ invariant args = stream, tag; sets REPLY = the tag as doctor prints it (padded to 8) in plain mode, its icon in terminal mode
ui_mark() {
    if ui_terminal "$1" && ui_icon "$2"; then return 0; fi
    printf -v REPLY '%-8s' "$2"
}

# ^ invariant args = stream, tag; sets REPLY = "" in plain mode, "<icon> " in terminal mode => a line starts with it and plain output stays as it was
ui_prefix() {
    REPLY=""
    if ui_terminal "$1" && ui_icon "$2"; then REPLY+=" "; else REPLY=""; fi
}

# ^ invariant args = problems, warnings; sets REPLY = the tag of the worst level present
ui_worst() {
    REPLY=ok
    if [ "$2" -gt 0 ]; then REPLY=WARNING; fi
    if [ "$1" -gt 0 ]; then REPLY=PROBLEM; fi
}

# ^ invariant sets REPLY = first $2 characters of $1 plus "…" when cut, $1 whole otherwise => a cut value never reads as complete
trunc_text() {
    if [ "${#1}" -gt "$2" ]; then
        REPLY="${1:0:$2}…"
    else
        REPLY="$1"
    fi
}

# ^ external git puts detail on tab-indented lines after its "fatal:" line (extension names); first_message keeps at most 5 of them
# ^ invariant sets REPLY = first line of $1 without the hook prefix plus the indented lines after it, one space apart; control characters "?", cut at 200
first_message() {
    local -a lines=()
    local text i rest
    { mapfile -t -n 6 lines <"$1"; } 2>/dev/null || lines=()
    text="${lines[0]:-}"
    text="${text#"$GSG_NAME: "}"
    for ((i = 1; i < ${#lines[@]}; i++)); do
        if [[ ${lines[i]} != [[:blank:]]* ]]; then break; fi
        rest="${lines[i]#"${lines[i]%%[![:blank:]]*}"}"
        if [ -n "$rest" ]; then text+=" $rest"; fi
    done
    text="${text//[[:cntrl:]]/?}"
    trunc_text "$text" 200
}

# ^ external betterleaks 1.9.0 colours its FTL lines even with --no-color; the codes must go before any log line is matched
strip_ansi() {
    if [[ $1 != *$'\e'* ]]; then
        printf '%s' "$1"
        return 0
    fi
    printf '%s' "$1" | LC_ALL=C sed 's/\x1b\[[0-9;]*m//g'
}

GSG_MSG_WORDS_MAX=4096

# ^ hazard Git for Windows bash 5.3 does not return on a here-string of 65,537 to 65,664 bytes => an unbounded value never goes through one
# ^ invariant sets SPLIT_LINES = the lines of $1 exactly as mapfile -t <<<"$1" gives them; each pass drops one line => at most ${#1} + 1 passes
split_lines() {
    local rest="$1"
    SPLIT_LINES=()
    while [[ $rest == *$'\n'* ]]; do
        SPLIT_LINES+=("${rest%%$'\n'*}")
        rest="${rest#*$'\n'}"
    done
    SPLIT_LINES+=("$rest")
}

# ^ security fields (key=value) can carry the candidate or a URL holding it => only msg words are printed
# ^ why the first line cut to GSG_MSG_WORDS_MAX characters, not all of $1; read takes one line anyway, and a log line has no length bound
msg_words() {
    local w out="" i line="${1%%$'\n'*}"
    local -a words=()
    read -ra words <<<"${line:0:GSG_MSG_WORDS_MAX}"
    for ((i = 0; i < ${#words[@]}; i++)); do
        w="${words[$i]}"
        if [[ $w =~ ^[A-Za-z_][A-Za-z0-9_.-]*= ]]; then break; fi
        out+="${out:+ }$w"
    done
    printf '%s' "$out"
}

# ^ invariant prints the path the loaded settings hold for a tool, "" when unset; callers load_settings first
settings_tool_bin() {
    case "$1" in
        trufflehog) printf '%s' "${TRUFFLEHOG_BIN:-}" ;;
        betterleaks) printf '%s' "${BETTERLEAKS_BIN:-}" ;;
        jq) printf '%s' "${JQ_BIN:-}" ;;
        setsid) printf '%s' "${SETSID_BIN:-}" ;;
        taskkill) printf '%s' "${TASKKILL_BIN:-}" ;;
        timeout) printf '%s' "${TIMEOUT_BIN:-}" ;;
        systemctl) printf '%s' "${SYSTEMCTL_BIN:-}" ;;
        schtasks) printf '%s' "${SCHTASKS_BIN:-}" ;;
        launchctl) printf '%s' "${LAUNCHCTL_BIN:-}" ;;
        *) return 1 ;;
    esac
}

# ^ invariant GSG_UNAME_S and GSG_UNAME_M hold the answers of uname -s and uname -m for this process only; never exported, never read from the environment
# ^ invariant a fill runs in the shell of its caller, not inside $(...) (the copy dies there); a failing uname leaves it empty with rc 1, never cached
# ^ coupled the CLI bootstrap library keeps a copy of both fills (it sources nothing); the entry points unset both variables first
gsg_os_fill() {
    if [ -n "${GSG_UNAME_S:-}" ]; then return 0; fi
    GSG_UNAME_S="$(uname -s)" || { GSG_UNAME_S=""; return 1; }
}

gsg_arch_fill() {
    if [ -n "${GSG_UNAME_M:-}" ]; then return 0; fi
    GSG_UNAME_M="$(uname -m)" || { GSG_UNAME_M=""; return 1; }
}

# ^ external Windows means Git for Windows bash (uname -s MINGW64_NT-*) running native .exe scanners; every other platform keeps the Linux code paths
# ^ invariant a failing uname is not Windows, rc 1 as before
gsg_is_windows() {
    gsg_os_fill || return 1
    case "$GSG_UNAME_S" in
        MINGW64_NT-*) return 0 ;;
    esac
    return 1
}

# ^ invariant prints the process-control tool of this platform, taskkill on Windows and setsid elsewhere; status and doctor judge it like jq and timeout
gsg_proc_tool_name() {
    if gsg_is_windows; then printf 'taskkill\n'; else printf 'setsid\n'; fi
}

# ^ external either variable, inherited, stops the path conversion native programs need; curl exit 23 (#91), git finds no repository, scanners block (#96)
# ^ invariant the one rule; main of bin/git-secret-guard, winupdate_run after its re-exec, hooks/secret-scan in supervisor and worker
# ^ why every OS, not only Windows; the two mean nothing outside MSYS, and one rule for every host is testable on every host
gsg_native_path_conv() { unset MSYS_NO_PATHCONV MSYS2_ARG_CONV_EXCL; }

# ^ invariant shebang_path PATH prints PATH as a shebang can hold it, the POSIX form on Git for Windows (cygpath -u), unchanged elsewhere; rc 1 = cygpath failed
# ^ external after the hook's exec of a mixed path, $BASH on Windows is C:/Program Files/Git/usr/bin/bash.exe; its POSIX form is /usr/bin/bash.exe, no space
shebang_path() {
    local p="$1"
    if gsg_is_windows; then p="$(cygpath -u -- "$1")" || return 1; fi
    printf '%s' "$p"
}

# ^ invariant shebang_unusable PATH prints why a shebang line cannot name PATH (whitespace, longer than 100 characters) and returns 0; returns 1 when it can
shebang_unusable() {
    if [[ $1 == *[[:space:]]* ]]; then
        printf 'whitespace'
    elif [ "${#1}" -gt 100 ]; then
        printf 'longer than 100 characters'
    else
        return 1
    fi
}

tool_unusable() {
    local label="$1" path="${2:-}"
    if [ -z "$path" ]; then
        printf '%s is not configured in the settings file' "$label"
    elif [ "${path#/}" = "$path" ]; then
        printf '%s must be an absolute path, got [%s]' "$label" "$path"
    elif [ ! -f "$path" ] || [ ! -x "$path" ]; then
        printf '%s is missing or not executable (%s)' "$label" "$path"
    else
        return 1
    fi
    return 0
}

# ^ why the recorded bash is named, not left to env bash; env bash takes the first bash on PATH (an old one, a stand-in, the WSL launcher; #28, #31)
# ^ why a check before the exec, not the exec alone; sh prints "not found" without our name, our message names this tool and the commit blocks
# ^ external git appends ` "$@"` to a shell command; the exec ends ours, commit-msg still gets the message file
hook_command_text() {
    local hook="$1/hooks/secret-scan" bash_bin="${2:-}" q="'" esc="'\\''" msg
    # ^ security a relative bash is refused, not written; the check would look in the repository and exec would search PATH
    local absolute=0
    case "$bash_bin" in
        "" | /*) absolute=1 ;;
        [A-Za-z]:[\\/]*) if gsg_is_windows; then absolute=1; fi ;;
    esac
    if [ "$absolute" -eq 0 ]; then
        printf '%s: the recorded bash must be an absolute path, got [%s]\n' "$GSG_NAME" "${bash_bin//[^[:print:]]/?}" >&2
        return 1
    fi
    # ^ external native Windows git rewrites a POSIX path argument to C:/dir/file (probed) => on Windows the hook and the bash are in the mixed form
    if gsg_is_windows; then
        hook="$(cygpath -m "$hook")" || return 1
        if [ -n "$bash_bin" ]; then bash_bin="$(cygpath -m "$bash_bin")" || return 1; fi
    fi
    if [ -z "$bash_bin" ]; then
        printf '%s' "$hook"
        return 0
    fi
    msg="$GSG_NAME: cannot start the bash the install recorded ($bash_bin); nothing was scanned; run $GSG_NAME install"
    printf "[ -f '%s' ] && [ -x '%s' ] || { printf '%%s\\\\n' '%s' >&2; exit 1; }; exec '%s' '%s'" \
        "${bash_bin//$q/$esc}" "${bash_bin//$q/$esc}" "${msg//$q/$esc}" "${bash_bin//$q/$esc}" "${hook//$q/$esc}"
}

# ^ invariant prints BASH_BIN from the settings of the installed share, "" when there is none (not installed, or an install from before it)
share_recorded_bash() {
    (
        load_settings "$1/settings" >/dev/null 2>&1 || exit 0
        printf '%s' "${BASH_BIN:-}"
    )
}

# ^ external native git hands the hook XDG_* as C:/dir and only HOME, PATH and TMP are turned back; a Windows user also writes C:\dir => one POSIX form
gsg_posix_path() {
    case "$1" in
        [A-Za-z]:[\\/]*)
            if gsg_is_windows; then
                cygpath -u "$1"
                return
            fi
            ;;
    esac
    printf '%s' "$1"
}

# ^ invariant prints the state directory (XDG_STATE_HOME or ~/.local/state, plus git-secret-guard); rc 1 = neither is set; paths_init and the hook both use it
# ^ why one function in common.sh, not a copy in the hook; the hook finds the findings record without loading the CLI-only state library
state_dir_path() {
    if [ -n "${XDG_STATE_HOME:-}" ]; then
        printf '%s/git-secret-guard' "$(gsg_posix_path "$XDG_STATE_HOME")"
    elif [ -n "${HOME:-}" ]; then
        printf '%s/.local/state/git-secret-guard' "$HOME"
    else
        return 1
    fi
}

# ^ invariant the folders gsg_exec_scratch_base made in this process, outermost first; gsg_exec_scratch_prune removes each one left empty
GSG_EXEC_MADE=()

# ^ invariant sets REPLY to the folder for files install runs (XDG_CACHE_HOME or ~/.cache, plus git-secret-guard/tmp), mode 700; rc 1 sets REPLY to the reason
# ^ why the user's cache folder, not TMPDIR; a hardened host mounts /tmp noexec and a program staged there cannot run (#101)
# ^ security a relative XDG_CACHE_HOME is ignored as the XDG spec says; a link or a folder of another owner is refused => no other user can swap a staged file
gsg_exec_scratch_base() {
    local cache="" d
    REPLY=""
    if [ -n "${XDG_CACHE_HOME:-}" ]; then cache="$(gsg_posix_path "$XDG_CACHE_HOME")"; fi
    if [ "${cache#/}" = "$cache" ]; then
        if [ -z "${HOME:-}" ] || [ "${HOME#/}" = "$HOME" ]; then
            REPLY="HOME is not an absolute path"
            return 1
        fi
        cache="$HOME/.cache"
    fi
    for d in "$cache" "$cache/git-secret-guard" "$cache/git-secret-guard/tmp"; do
        if [ ! -e "$d" ] && [ ! -L "$d" ]; then
            mkdir -p -- "$d" 2>/dev/null || {
                REPLY="cannot create ${d//[[:cntrl:]]/?}"
                return 1
            }
            GSG_EXEC_MADE+=("$d")
        fi
    done
    for d in "$cache/git-secret-guard" "$cache/git-secret-guard/tmp"; do
        if [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then
            REPLY="${d//[[:cntrl:]]/?} is a link, not a folder, or not owned by this user"
            return 1
        fi
    done
    chmod 700 -- "$d" 2>/dev/null || {
        REPLY="cannot make ${d//[[:cntrl:]]/?} private"
        return 1
    }
    REPLY="$d"
}

# ^ invariant sets REPLY to a new private folder PREFIX.XXXXXX for files install runs; the caller removes it and calls gsg_exec_scratch_prune after
# ^ why fall back to TMPDIR with a note, not refuse; a root-owned ~/.cache or a read-only HOME worked before #101 and a writable /tmp may run programs
# ^ why REPLY, not stdout; a command substitution would lose GSG_EXEC_MADE and the prune would leave the folders install made
gsg_exec_scratch_dir() {
    if gsg_exec_scratch_base; then
        REPLY="$(mktemp -d "$REPLY/$1.XXXXXX")" && return 0
        REPLY="mktemp failed in the cache folder"
    fi
    printf '%s: note: %s; the files git-secret-guard runs go to %s instead\n' "$GSG_NAME" "$REPLY" "${TMPDIR:-/tmp}" >&2
    REPLY="$(mktemp -d "${TMPDIR:-/tmp}/$1.XXXXXX")" || {
        REPLY=""
        return 1
    }
}

# ^ invariant removes the folders of GSG_EXEC_MADE innermost first up to the first one not empty; the folder not empty and those above it stay recorded
# ^ why keep the rest recorded, not clear the list; a stage folder still in use stops the prune of the takeover check, install_cleanup prunes again
gsg_exec_scratch_prune() {
    local i
    for ((i = ${#GSG_EXEC_MADE[@]} - 1; i >= 0; i--)); do
        rmdir -- "${GSG_EXEC_MADE[i]}" 2>/dev/null || break
    done
    GSG_EXEC_MADE=("${GSG_EXEC_MADE[@]:0:i+1}")
}
