# shellcheck shell=bash

# ^ why loaded by the command, not at CLI start; a missing hook file stopped status and doctor from reporting it (tests/inspect/test_status.sh)
# ^ invariant rc 0 = every library is loaded; rc 3 = the first missing or unreadable one is named on stderr, nothing was scanned
audit_scan_load() {
    local lib
    for lib in scan/extract scan/scanners/trufflehog scan/scanners/betterleaks audit/mask audit/walk audit/policy audit/engines audit/report; do
        # shellcheck source=/dev/null
        if [ ! -f "$GSG_ROOT/lib/$lib.sh" ] || [ ! -r "$GSG_ROOT/lib/$lib.sh" ] || ! source "$GSG_ROOT/lib/$lib.sh"; then
            printf '%s: scan: cannot load lib/%s.sh; nothing was scanned\n' "$GSG_NAME" "$lib" >&2
            return 3
        fi
    done
}

# ^ invariant exit 0 clean, 1 findings (complete), 2 usage, 3 incomplete; doc:docs/audit.md
audit_scan_run() {
    local format=text repo="" have_repo=0 problem base work rc
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --format)
                if [ "$#" -lt 2 ]; then
                    usage_error "scan: --format needs text or json"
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
        text | json) ;;
        *)
            usage_error "scan: --format is text or json, got [${format//[[:cntrl:]]/?}]"
            return
            ;;
    esac
    audit_scan_load || return 3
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
    # ^ security the work dir holds the added lines and the scanners' raw results => owner-only, under HOME on Windows (NTFS ignores umask), removed on exit
    base="${TMPDIR:-/tmp}"
    if gsg_is_windows; then base="$HOME/.tmp"; fi
    if ! mkdir -p -- "$base" || ! work="$(umask 077 && mktemp -d "$base/gsg-scan.XXXXXX")"; then
        printf '%s: scan: cannot make a private work dir under %s; nothing was scanned\n' "$GSG_NAME" "$base" >&2
        return 3
    fi
    trap 'rm -rf -- "$work"' EXIT
    trap 'rm -rf -- "$work"; exit 130' INT
    trap 'rm -rf -- "$work"; exit 143' TERM
    trap 'rm -rf -- "$work"; exit 129' HUP
    (audit_scan_body "$repo" "$work" "$format")
    rc=$?
    rm -rf -- "$work"
    trap - EXIT INT TERM HUP
    return "$rc"
}

# ^ invariant runs in a subshell of audit_scan_run => the cd, the unset repository variables and the private object dir end with it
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
    audit_report_build
    audit_report_status
    rc=$?
    if [ "$format" = json ]; then
        if ! audit_report_json; then
            printf '%s: scan: the JSON report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
            return 3
        fi
    elif ! audit_report_text; then
        printf '%s: scan: the text report could not be written; the scan did not finish (exit 3)\n' "$GSG_NAME" >&2
        return 3
    fi
    return "$rc"
}
