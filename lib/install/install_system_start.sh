# shellcheck shell=bash

# ^ coupled bin/git-secret-guard --system start; the names it passes, plus the three bash itself exports
SYS_ENV_ALLOWED=" GSG_SYSTEM_CLEAN LC_ALL PATH HOME GSG_SYSTEM_CALLER_TMPDIR TERM NO_COLOR PWD SHLVL OLDPWD "
# ^ external env -i of Git for Windows still leaves SYSTEMROOT and WINDIR, and its bash sets MSYSTEM (measured) => allowed there only
SYS_ENV_WINDOWS=" SYSTEMROOT WINDIR MSYSTEM "
SYS_ENV_SEAM=" GSG_SYSTEM_TEST_ROOT GSG_SYSTEM_TEST_PATH GIT_CONFIG_SYSTEM GSG_SYSTEM_TEST_FAIL_AT GSG_TOOLS_BASE_URL GSG_TOOLS_LOCK BASH_ENV GSG_TRACE_FILE "
SYS_MIN_BASH_MAJOR=4
SYS_MIN_BASH_MINOR=4

# ^ invariant sys_platform_verdict HOSTTYPE-STRING; rc 0 = Linux, macOS or Windows, rc 2 = the refusal printed; a pure function (BASH_VERSINFO is read-only)
# ^ see lib/platform/win_system.sh:win_paths; a Cygwin or plain MSYS2 bash has the same string and is refused there, it has no cmd/git.exe
sys_platform_verdict() {
    case "$1" in
        *-linux* | *-apple-darwin* | *-msys* | *-cygwin*) return 0 ;;
    esac
    sys_say "--system is not supported on this platform"
    return 2
}

# ^ security a caller's GSG_SYSTEM_CLEAN skips only the re-exec => the environment must be exactly what the start passes; names printed, never values
sys_env_verdict() {
    local name allowed="$SYS_ENV_ALLOWED" bad=""
    if sys_test_mode; then allowed+="${SYS_ENV_SEAM# }"; fi
    if sys_is_windows; then allowed+="${SYS_ENV_WINDOWS# }"; fi
    for name in $(compgen -e); do
        if [[ $allowed != *" $name "* ]]; then bad+=" ${name//[^A-Za-z0-9_]/?}"; fi
    done
    if [ -n "$bad" ]; then
        sys_say "unexpected variables in the clean start:$bad; start it with the documented env -i line (GSG_SYSTEM_CLEAN grants nothing)"
        return 1
    fi
    if [ -n "$(declare -Fx)" ]; then sys_say "an exported shell function reached the clean start"; return 1; fi
    if [ "$PWD" != / ] || [ "$HOME" != "$SYS_HOME" ] || [ "$PATH" != "$SYS_START_PATH" ]; then
        sys_say "the clean start did not set the folder, HOME or PATH it sets; start it with the documented env -i line"
        return 1
    fi
}

# ^ invariant sets SYS_BASH = BASH after it is a trusted candidate, protected and >= 4.4; rc 1 = refused
sys_bash_verdict() {
    local c ok=0
    for c in "${SYS_BASH_CANDS[@]}"; do if [ "$c" = "$BASH" ]; then ok=1; fi; done
    if [ "$ok" -ne 1 ]; then sys_say "the running bash $BASH is not one of ${SYS_BASH_CANDS[*]}"; return 1; fi
    if ! sys_path_protected "$BASH" exec; then sys_say "the running bash is not protected: $REPLY"; return 1; fi
    if [ "${BASH_VERSINFO[0]}" -lt "$SYS_MIN_BASH_MAJOR" ] ||
        { [ "${BASH_VERSINFO[0]}" -eq "$SYS_MIN_BASH_MAJOR" ] && [ "${BASH_VERSINFO[1]}" -lt "$SYS_MIN_BASH_MINOR" ]; }; then
        sys_say "the running bash is $BASH_VERSION; --system needs bash 4.4 or newer"
        return 1
    fi
    c="$BASH"
    if sys_is_windows; then c="${BASH%.exe}.exe"; fi
    # shellcheck disable=SC2034 # read by lib/install/install_system.sh:sys_install_tools_check
    SYS_BASH="$c"
}

SYS_MAX_ACCOUNTS=500
SYS_GETENT_SECONDS=30

# ^ invariant sys_home_holding ROOT PASSWD-TEXT; rc 0 = ROOT in a home, REPLY = it; a home of / holds nothing; rc 2 = over SYS_MAX_ACCOUNTS
# ^ why uid 0 skipped, not judged; root's home belongs to the account install --system runs as, the tree is still judged protected (review F1)
sys_home_holding() {
    local root="$1" rest="$2" line home uid n=0
    while [ -n "$rest" ]; do
        n=$((n + 1))
        if [ "$n" -gt "$SYS_MAX_ACCOUNTS" ]; then return 2; fi
        line="${rest%%$'\n'*}"
        if [ "$line" = "$rest" ]; then rest=""; else rest="${rest#*$'\n'}"; fi
        uid="${line#*:*:}"
        uid="${uid%%:*}"
        if [ "$uid" = 0 ]; then continue; fi
        home="${line#*:*:*:*:*:}"
        home="${home%%:*}"
        home="${home%/}"
        case "$home" in "" | /*) ;; *) continue ;; esac
        if [ -z "$home" ]; then continue; fi
        if [ "$root" = "$home" ] || [[ $root == "$home"/* ]]; then REPLY="$home"; return 0; fi
    done
    return 1
}

# ^ invariant sys_passwd_text sets REPLY = passwd lines; getent passwd on Linux, the local directory node on macOS (lib/platform/dscl.sh); rc 1 printed
sys_passwd_text() {
    local getent timeout
    if sys_is_darwin; then
        sys_find_tool timeout || { sys_say "timeout: $REPLY"; return 1; }
        timeout="$REPLY"
        sys_find_tool jq || { sys_say "jq: $REPLY"; return 1; }
        REPLY="$(sys_accounts_read "$timeout" "$REPLY")" || { sys_say "the local accounts (dscl) cannot be read or took longer than $DSCL_SECONDS s"; return 1; }
        return 0
    fi
    sys_find_tool getent || { sys_say "getent: $REPLY"; return 1; }
    getent="$REPLY"
    sys_find_tool timeout || { sys_say "timeout: $REPLY"; return 1; }
    # ^ invariant a hanging passwd source (an unreachable directory server) ends after SYS_GETENT_SECONDS => refused (review R4)
    REPLY="$("$REPLY" "$SYS_GETENT_SECONDS" "$getent" passwd)" || { sys_say "getent passwd failed or took longer than $SYS_GETENT_SECONDS s"; return 1; }
}

# ^ security production only; under the seam the sandbox lies in the tester's home by design
sys_outside_homes() {
    local out rc=0
    sys_passwd_text || return 1
    out="$REPLY"
    sys_home_holding "$1" "$out" || rc=$?
    case "$rc" in
        0) sys_say "the source $1 lies in the home $REPLY; copy it to a root-owned folder outside account homes"; return 1 ;;
        2) sys_say "the passwd database lists more than $SYS_MAX_ACCOUNTS accounts"; return 1 ;;
    esac
}

# ^ order platform before any tool runs; paths before the env check (HOME, PATH); trusted dirs before the tree check; the tree before any library
system_start_verify() {
    local src="$1"
    sys_platform_verdict "${BASH_VERSINFO[5]}" || return 2
    sys_paths_init "${@:2}" || return "$?"
    sys_env_verdict || return 1
    if sys_is_windows; then
        # ^ order after the env check (it refuses any TMPDIR and compares HOME); before the first program needing a temporary file
        trap win_tmp_drop EXIT
        win_private_tmp || { sys_say "no private folder for temporary files: $REPLY; nothing changed"; return 1; }
        win_start_tools || return 1
    fi
    sys_bash_verdict || return 1
    sys_trusted_dirs_filter
    # ^ security bin/git-secret-guard judged the whole source tree and each folder above it in this process, before the first library
    # ^ security an account can write every folder of its home => the tree check refused such a source, no home check needed
    if sys_is_windows; then GSG_SYSTEM_MODE=1; return 0; fi
    if ! sys_tree_protected "$src"; then
        sys_say "the source tree is not protected: $REPLY; start it from a root-owned copy outside account homes by its physical path"
        return 1
    fi
    if ! sys_test_mode; then sys_outside_homes "$src" || return 1; fi
    # shellcheck disable=SC2034 # read by lib/cli/system_cli.sh; never exported
    GSG_SYSTEM_MODE=1
}

# ^ order printed where the seam grants root (lib/cli/system_cli.sh:sys_cli_privileged), after the usage errors => those stay byte-identical
sys_seam_announce() {
    sys_test_mode || return 0
    printf '%s: TEST OVERRIDE active (GSG_SYSTEM_TEST_ROOT=[%s] GSG_SYSTEM_TEST_PATH=[%s] GIT_CONFIG_SYSTEM=[%s] GSG_SYSTEM_TEST_FAIL_AT=[%s]);' \
        "$GSG_NAME" "$GSG_SYSTEM_TEST_ROOT" "${GSG_SYSTEM_TEST_PATH:-}" "${GIT_CONFIG_SYSTEM:-}" "${GSG_SYSTEM_TEST_FAIL_AT:-}" >&2
    printf ' machine paths move below the root, the current user counts as root and the execution check runs as the current user\n' >&2
}
