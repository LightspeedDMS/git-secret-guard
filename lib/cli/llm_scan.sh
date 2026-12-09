# shellcheck shell=bash

# ^ coupled usage_error is defined in bin/git-secret-guard (exit 2, usage on stderr); this library runs only inside bin/git-secret-guard
llm_scan_usage() { usage_error "llm-scan: $1"; }

# ^ invariant llm_scan_save OP [ARGS] = llm_settings_apply with its status said in words; rc 0 = saved, 1 = not saved, the reason printed
# ^ order traps set before llm_settings_apply and cleared after it => a Ctrl-C releases the lock and removes the temp file
llm_scan_save() {
    local rc=0
    trap 'llm_settings_cleanup; exit 129' HUP
    trap 'llm_settings_cleanup; exit 130' INT
    trap 'llm_settings_cleanup; exit 143' TERM
    llm_settings_apply "$@" || rc=$?
    trap - HUP INT TERM
    case "$rc" in
        0) return 0 ;;
        1) printf '%s: the llm-scan setting was not saved: %s is held; remove that folder once no %s command or commit is running\n' "$GSG_NAME" "$LLM_LOCK_DIR" "$GSG_NAME" >&2 ;;
        3) printf '%s: the llm-scan setting was not saved: %s %s; run %s llm-scan enable or disable first\n' "$GSG_NAME" "$LLM_SETTINGS_FILE" "$LLM_S_WHY" "$GSG_NAME" >&2 ;;
        *) printf '%s: the llm-scan setting was not saved: cannot write in %s\n' "$GSG_NAME" "${LLM_DIR:-the state directory}" >&2 ;;
    esac
    return 1
}

# ^ invariant args = the words after llm-scan; rc 0 = saved, 1 = not saved or an unregistered adapter (naming the registered ones), 2 = usage error
llm_scan_run() {
    local sub="${1:-}" shown
    paths_init || return 1
    case "$sub" in
        enable | disable)
            if [ "$#" -ne 1 ]; then llm_scan_usage "$sub takes no argument"; return; fi
            llm_scan_save "$sub" || return 1
            printf '%s: llm-scan is %s\n' "$GSG_NAME" "$([ "$sub" = enable ] && printf on || printf off)"
            ;;
        timeout)
            if [ "$#" -ne 2 ] || ! llm_settings_key_ok timeout "$2"; then
                llm_scan_usage "timeout needs a number of seconds from $GSG_LLM_TIMEOUT_MIN to $GSG_LLM_TIMEOUT_MAX"
                return
            fi
            llm_scan_save timeout "$2" || return 1
            printf '%s: llm-scan timeout is %s s\n' "$GSG_NAME" "$2"
            ;;
        cli)
            if [ "$#" -ne 2 ]; then llm_scan_usage "cli needs the name of an adapter"; return; fi
            shown="${2//[[:cntrl:]]/?}"
            if ! llm_cli_registered "$2"; then
                printf '%s: llm-scan cli: [%s] is not a registered adapter (registered: %s)\n' "$GSG_NAME" "$shown" "${GSG_LLM_CLIS[*]}" >&2
                return 1
            fi
            llm_scan_save cli "$2" || return 1
            printf '%s: llm-scan uses %s\n' "$GSG_NAME" "$2"
            ;;
        "") llm_scan_usage "missing subcommand (enable, disable, timeout <seconds>, cli <name>)" ;;
        *) llm_scan_usage "unknown subcommand [${sub//[[:cntrl:]]/?}]" ;;
    esac
}
