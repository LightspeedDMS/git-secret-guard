# shellcheck shell=bash

# ^ invariant rc 0 = the command is install, uninstall, status, doctor or update and an argument is exactly --system
# ^ coupled bin/git-secret-guard --system start; it enters the clean start for the same commands
system_wants() {
    local a
    case "${1:-}" in
        install | uninstall | status | doctor | update) ;;
        *) return 1 ;;
    esac
    for a in "$@"; do if [ "$a" = --system ]; then return 0; fi; done
    return 1
}

# ^ invariant sys_cli_owner_strip CMD ARGS sets SYS_CLI_ARGS = ARGS without --trust-homebrew-owner and its value; rc 2 = the flag off macOS
# ^ see lib/platform/brew_system.sh:brew_system_flag; stage 1 judged the value before this process started; update keeps it and refuses
sys_cli_owner_strip() {
    local cmd="$1" a skip=0 seen=0
    shift
    SYS_CLI_ARGS=()
    for a in "$@"; do if [ "$a" = --trust-homebrew-owner ]; then seen=1; fi; done
    if [ "$seen" -eq 0 ] || { sys_is_darwin && [ "$cmd" = update ]; }; then SYS_CLI_ARGS=("$@") && return 0; fi
    if ! sys_is_darwin; then usage_error "--trust-homebrew-owner is for macOS"; return; fi
    for a in "$@"; do
        if [ "$skip" -eq 1 ]; then skip=0 && continue; fi
        if [ "$a" = --trust-homebrew-owner ]; then skip=1 && continue; fi
        SYS_CLI_ARGS+=("$a")
    done
}

# ^ invariant usage errors (exit 2) come before the privilege check and before any check of the machine (macOS = after the stage-1 owner check)
system_main() {
    local cmd="$1"
    shift
    sys_cli_owner_strip "$cmd" "$@" || return
    set -- "${SYS_CLI_ARGS[@]}"
    case "$cmd" in
        install) sys_cli_install "$@" ;;
        uninstall) sys_cli_uninstall "$@" ;;
        status) sys_cli_status "$@" ;;
        doctor) sys_cli_doctor "$@" ;;
        update) sys_cli_update "$@" ;;
        *) usage_error "$cmd is not available with --system" ;;
    esac
}

# ^ invariant update --system takes no other argument (design §3.3); the privilege check follows the usage check
sys_cli_update() {
    local arg
    for arg in "$@"; do
        if [ "$arg" != --system ]; then usage_error "update --system takes no other arguments"; return; fi
    done
    sys_cli_privileged update || return 1
    system_update_run
}

# ^ coupled pin texts with bin/git-secret-guard:cmd_install; test:test_every_flag_matrix_row_gives_its_message_and_exit_status
sys_cli_install() {
    local arg next="" pin="" tools="" flag on=0 off=0
    local -a noeffect=()
    # ^ see lib/platform/win_system.sh:win_git_rebind_check, the reader; set here on every run => no value of the environment gets in
    SYS_GIT_ASKED=""
    for arg in "$@"; do
        if [ "$next" = git ]; then
            next=""
            if ! win_git_root "$arg"; then usage_error "install: --git needs the folder of a Git for Windows: $REPLY"; return; fi
            # shellcheck disable=SC2034 # read by lib/platform/win_system.sh:win_git_rebind_check
            SYS_GIT_ASKED="$REPLY"
            continue
        fi
        if [ "$arg" = --git ] && [ -z "$next" ] && sys_is_windows; then next=git; continue; fi
        case "$next" in
            pin)
                next="" pin="$arg"
                if ! gsg_re "$pin" "$GSG_RELEASE_FPR_RE" GSG_RELEASE_FPR_RE; then
                    usage_error "install: [$pin] is not a SHA256: fingerprint (ssh-keygen -l -E sha256 prints one)"
                    return
                fi
                continue
                ;;
            tools)
                next="" tools="$arg"
                if sys_is_windows && win_canon "$tools"; then tools="$REPLY"; fi
                if ! sys_abs_path "$tools"; then usage_error "install: --tools-from needs an absolute directory, got [${tools//[[:cntrl:]]/?}]"; return; fi
                continue
                ;;
        esac
        case "$arg" in
            --system) ;;
            --signing-key-fingerprint) next=pin ;;
            --tools-from) next=tools ;;
            --dont-configure-smartgit | --dont-link-desktop-git | --dont-change-path) noeffect+=("$arg") ;;
            --auto-update) on=1 ;;
            --no-auto-update) off=1 ;;
            --with-timer) usage_error "$arg cannot be used with --system"; return ;;
            --upgrade-git | --take-over-system-git) usage_error "$arg cannot be used with --system; prepare Git separately"; return ;;
            --replace-hooks-path) usage_error "$arg cannot be used with --system; the per-user install keeps this choice"; return ;;
            --configure-smartgit | --allow-smartgit-sandbox-removal | --link-desktop-git)
                usage_error "$arg cannot be used with --system; use the per-user integration"
                return
                ;;
            *) usage_error "install: unknown option [$arg]"; return ;;
        esac
    done
    case "$next" in
        pin) usage_error "install: --signing-key-fingerprint needs a value, SHA256:..."; return ;;
        tools) usage_error "install: --tools-from needs a directory"; return ;;
        git) usage_error "install: --git needs the folder of a Git for Windows"; return ;;
    esac
    if [ "$on" -eq 1 ] && [ "$off" -eq 1 ]; then usage_error "install: --auto-update and --no-auto-update cannot be used together"; return; fi
    # ^ security the caller's TMPDIR is judged, never used; the clean start passes it as GSG_SYSTEM_CALLER_TMPDIR
    if [ "${GSG_SYSTEM_MODE:-0}" = 1 ]; then
        TMPDIR="${GSG_SYSTEM_CALLER_TMPDIR:-}" gsg_tmpdir_refused && return 1
    elif gsg_tmpdir_refused; then
        return 1
    fi
    sys_cli_privileged install || return 1
    for flag in "${noeffect[@]}"; do printf '%s: %s has no effect with --system\n' "$GSG_NAME" "$flag"; done
    # shellcheck disable=SC2034 # read by lib/install/install_release_key.sh and lib/install/install_system.sh
    SIGNING_KEY_PIN="$pin" SYS_TOOLS_FROM="$tools" SYS_ENROL="$on" SYS_UNENROL="$off"
    system_install_run
}

# ^ security GSG_SYSTEM_MODE is set only by system_start_verify in this process; the start unsets an inherited one
sys_cli_privileged() {
    if [ "${GSG_SYSTEM_MODE:-0}" = 1 ]; then
        sys_seam_announce
        return 0
    fi
    if sys_is_windows; then
        printf '%s: %s --system needs an administrator: open the terminal with "Run as administrator"; nothing changed\n' "$GSG_NAME" "$1" >&2
        return 1
    fi
    printf '%s: %s --system must be run as root; nothing changed\n' "$GSG_NAME" "$1" >&2
    return 1
}

sys_cli_uninstall() {
    local arg remove=0 keep=0
    for arg in "$@"; do
        case "$arg" in
            --system) ;;
            --keep-system-git) keep=1 ;;
            --remove-tools) remove=1 ;;
            *) usage_error "uninstall: unknown option [$arg]"; return ;;
        esac
    done
    sys_cli_privileged uninstall || return 1
    if [ "$remove" -eq 1 ]; then printf '%s: --remove-tools is implied with --system\n' "$GSG_NAME"; fi
    system_uninstall_run "$keep"
}

sys_cli_status() {
    local arg
    for arg in "$@"; do
        if [ "$arg" != --system ]; then usage_error "status --system takes no other arguments"; return; fi
    done
    if [ "${GSG_SYSTEM_MODE:-0}" = 1 ]; then sys_seam_announce; fi
    system_status_run
}

# ^ invariant doctor --system [--with-repos] as root (or the seam); --roots, --recheck and --account-report stay usage errors (exit 2)
sys_cli_doctor() {
    local arg repos=0
    for arg in "$@"; do
        case "$arg" in
            --system) ;;
            --with-repos) repos=1 ;;
            --roots) usage_error "$arg cannot be used with --system; use --with-repos"; return ;;
            --recheck) usage_error "$arg cannot be used with --system; run plain doctor --recheck as the committing account"; return ;;
            --account-report) usage_error "$arg cannot be used with --system"; return ;;
            -*) usage_error "doctor: unknown option [$arg]"; return ;;
            *) usage_error "doctor: unexpected argument [$arg]"; return ;;
        esac
    done
    sys_cli_privileged doctor || return 1
    sys_seam_announce
    system_audit_run "$repos"
}
