# shellcheck shell=bash disable=SC2034 # the AUDIT_LLM_* options set here are read by lib/audit/llm.sh

# ^ why loaded by the command, not at CLI start; a missing hook file stopped status and doctor from reporting it (tests/inspect/test_status.sh)
# ^ invariant rc 0 = every library is loaded; rc 3 = the first missing or unreadable one is named on stderr, nothing was scanned
audit_scan_load() {
    local lib
    for lib in core/proc scan/extract scan/scanners/trufflehog scan/scanners/betterleaks audit/mask audit/walk audit/policy audit/engines audit/report audit/sarif \
        scan/llm-allow scan/llm-payload scan/llm-verdict scan/llm-run scan/llm-cli/claude scan/llm-scan \
        audit/llm_payload audit/llm_dispatch audit/llm; do
        # shellcheck source=/dev/null
        if [ ! -f "$GSG_ROOT/lib/$lib.sh" ] || [ ! -r "$GSG_ROOT/lib/$lib.sh" ] || ! source "$GSG_ROOT/lib/$lib.sh"; then
            printf '%s: scan: cannot load lib/%s.sh; nothing was scanned\n' "$GSG_NAME" "$lib" >&2
            return 3
        fi
    done
}

# ^ invariant exit 0 clean, 1 findings (complete), 2 usage, 3 incomplete, 129 130 143 interrupted (nothing on stdout); doc:docs/audit.md
audit_scan_run() {
    local format=text repo="" have_repo=0 problem base work rc dry=0 fresh=0 no_llm=0
    local -a args=("$@")
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1 ;;
            --fresh) fresh=1 ;;
            --no-llm) no_llm=1 ;;
            --format)
                if [ "$#" -lt 2 ]; then
                    usage_error "scan: --format needs text, json or sarif"
                    return
                fi
                format="$2"
                shift
                ;;
            --format=*) format="${1#--format=}" ;;
            -*)
                usage_error "scan: unknown option [${1//[[:cntrl:]]/?}]"
                return
                ;;
            *)
                if [ "$have_repo" -eq 1 ]; then
                    usage_error "scan takes at most one repository"
                    return
                fi
                repo="$1" have_repo=1
                ;;
        esac
        shift
    done
    case "$format" in
        text | json | sarif) ;;
        *)
            usage_error "scan: --format is text, json or sarif, got [${format//[[:cntrl:]]/?}]"
            return
            ;;
    esac
    if [ "$no_llm" -eq 1 ] && [ "$((dry + fresh))" -gt 0 ]; then
        usage_error "scan: --no-llm cannot be combined with --dry-run or --fresh"
        return
    fi
    audit_scan_load || return 3
    AUDIT_LLM_DRY="$dry" AUDIT_LLM_FRESH="$fresh" AUDIT_LLM_MODE=on
    if [ "$no_llm" -eq 1 ]; then AUDIT_LLM_MODE=off; fi
    paths_init || return 3
    if ! load_settings "$GSG_SHARE/settings" 2>/dev/null; then
        printf '%s: scan: no usable settings at %s; install git-secret-guard first (it records the scanners the scan runs)\n' "$GSG_NAME" "$GSG_SHARE/settings" >&2
        return 3
    fi
    if problem="$(tool_unusable jq "${JQ_BIN:-}")"; then
        printf '%s: scan: %s; nothing was scanned\n' "$GSG_NAME" "$problem" >&2
        return 3
    fi
    if ! install_git_is_new_enough git; then
        printf '%s: scan: needs git >= %s.%s; nothing was scanned\n' "$GSG_NAME" "$GSG_MIN_GIT_MAJOR" "$GSG_MIN_GIT_MINOR" >&2
        return 3
    fi
    if [ -n "${GSG_AUDIT_WORK:-}" ]; then
        audit_scan_worker "$repo" "$format"
        return
    fi
    # ^ invariant the stop needs setsid off Windows (the worker's group), as the hook's supervisor does; see lib/core/proc.sh:proc_supervise
    if ! proc_is_windows && problem="$(tool_unusable setsid "${SETSID_BIN:-}")"; then
        printf '%s: scan: %s; nothing was scanned\n' "$GSG_NAME" "$problem" >&2
        return 3
    fi
    # ^ security the work dir holds the added lines and the scanners' raw results => owner-only, removed on exit
    base="$(audit_scan_base)"
    if ! mkdir -p -- "$base" || ! work="$(umask 077 && mktemp -d "$base/gsg-scan.XXXXXX")"; then
        printf '%s: scan: cannot make a private work dir under %s; nothing was scanned\n' "$GSG_NAME" "$base" >&2
        return 3
    fi
    trap 'rm -rf -- "$work"' EXIT
    trap 'rm -rf -- "$work"; exit 130' INT
    trap 'rm -rf -- "$work"; exit 143' TERM
    trap 'rm -rf -- "$work"; exit 129' HUP
    audit_scan_supervise "$work" "${args[@]}"
    rc=$?
    rm -rf -- "$work"
    trap - EXIT INT TERM HUP
    return "$rc"
}

# ^ why a worker unit and a polling supervisor, not the body in a subshell; a scanner surviving Ctrl-C let the body go on to the next step (#179)
# ^ why the supervisor in a subshell, not the caller's shell; proc_supervise owns its traps, the caller keeps the ones removing the work dir
# ^ order the worker's stdout goes to a file, printed only after the worker ended without a signal => never a partial report
audit_scan_supervise() {
    local work="$1" rc
    shift
    (GSG_AUDIT_WORK="$work" proc_supervise "$BASH" "$GSG_ROOT/bin/git-secret-guard" scan "$@" >"$work/report")
    rc=$?
    if [ "$rc" -le 3 ] && ! cat -- "$work/report"; then
        printf '%s: scan: the report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
        rc=3
    fi
    return "$rc"
}

# ^ security under HOME on Windows => the profile ACL guards it, NTFS ignores umask
audit_scan_base() {
    if gsg_is_windows; then printf '%s\n' "$HOME/.tmp"; else printf '%s\n' "${TMPDIR:-/tmp}"; fi
}

# ^ security rc 0 only for a folder the supervisor made => a marker set by hand never scans into a folder of the user's
# ^ external NTFS ignores the mode and MSYS -O is true for any owner => on Windows the name and the contents decide
audit_scan_work_ok() {
    local work="$1" base entry perm
    base="$(audit_scan_base)" || return 1
    [[ "$work" == "$base"/gsg-scan.?????? ]] && [ -d "$work" ] && [ ! -L "$work" ] && [ -O "$work" ] || return 1
    if ! gsg_is_windows; then
        perm="$(ls -ld -- "$work")" || return 1
        [ "${perm:0:10}" = drwx------ ] || return 1
    fi
    for entry in "$work"/* "$work"/.[!.]* "$work"/..?*; do
        if { [ -e "$entry" ] || [ -L "$entry" ]; } && [ "$entry" != "$work/report" ]; then return 1; fi
    done
}

# ^ security the marker names the supervisor's work dir; read once and dropped => the scanners never inherit it
# ^ invariant the traps defer a TERM until the body returns => the Windows taskkill finds the body, git and the scanners (proc_stop_worker)
audit_scan_worker() {
    local work="$GSG_AUDIT_WORK"
    unset GSG_AUDIT_WORK
    if ! audit_scan_work_ok "$work"; then
        printf '%s: scan: GSG_AUDIT_WORK does not name a work dir of the scan; nothing was scanned\n' "$GSG_NAME" >&2
        return 3
    fi
    worker_signal_traps
    (audit_scan_body "$1" "$work" "$2")
}

# ^ invariant runs in a subshell of the worker => the cd, the unset repository variables and the private object dir end with it
# ^ security the repository is only read; no ref, index, config or object of it is written (GIT_OPTIONAL_LOCKS=0, private object dir and index copies)
audit_scan_body() {
    local target="${1:-.}" w="$2" format="$3" rc step
    # ^ see lib/audit/walk.sh:audit_open_repo, it exports GIT_NO_REPLACE_OBJECTS and GIT_NO_LAZY_FETCH after unsetting git's local variables
    export GIT_OPTIONAL_LOCKS=0
    unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
    audit_open_repo "$target"
    rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    if [ "$rc" -ne 0 ]; then
        printf '%s: scan: git could not read the repository; nothing was scanned\n' "$GSG_NAME" >&2
        return 3
    fi
    # ^ order exemptions are read before the private object dir is set => HEAD's blobs come from the repository itself
    for step in audit_policy_load audit_objects_init audit_walk audit_policy_paths audit_policy_trees audit_engines_run; do
        if ! "$step" "$w"; then
            printf '%s: scan: %s failed; the scan did not finish (exit 3)\n' "$GSG_NAME" "$step" >&2
            return 3
        fi
    done
    # ^ order engines before the LLM pass => it knows the flagged rows; a dry run prints its estimate and no report
    audit_llm_run "$w"
    rc=$?
    if [ "$AUDIT_LLM_DRY" -eq 1 ] || [ "$rc" -ne 0 ]; then return "$rc"; fi
    audit_report_build
    audit_report_status
    rc=$?
    if [ "$format" = json ]; then
        if ! audit_report_json; then
            printf '%s: scan: the JSON report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
            return 3
        fi
    elif [ "$format" = sarif ]; then
        if ! audit_report_sarif; then
            printf '%s: scan: the SARIF report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
            return 3
        fi
    elif ! audit_report_text; then
        printf '%s: scan: the text report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
        return 3
    fi
    return "$rc"
}
