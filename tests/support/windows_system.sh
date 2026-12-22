# shellcheck shell=bash
# shellcheck disable=SC2016 # every wsu body and PowerShell text is single-quoted on purpose; the child expands it

# ^ invariant #190 the Windows bodies of --system on real NTFS folders of the sandbox with the real PowerShell; no task, no account, nothing outside SANDBOX
# ^ order tests/support/lib.sh and tests/support/lifecycle.sh before this file
# ^ why Linux and macOS skip a file using it, not a run there; it needs Windows PowerShell 5.1, NTFS descriptors and cygpath
# shellcheck disable=SC2034 # read by run_file_tests of tests/support/lib.sh
if [ "$TEST_IS_WINDOWS" -ne 1 ]; then FILE_SKIP_REASON="the Windows bodies of --system need NTFS and Windows PowerShell"; fi

WSU_PS="${TEST_SYSTEM32:-}/WindowsPowerShell/v1.0/powershell.exe"
WSU_USERS='*S-1-5-32-545'
WSU_ENV=()

# ^ security WIN_PRIVILEGED=0 set after the load => the seam holds although the test machine's session is elevated; bin/git-secret-guard has no such way in
# ^ coupled bin/git-secret-guard; its one "for lib in" line is the list read here
# ^ invariant wsu BODY ARGS... runs BODY with the machine folders below SANDBOX/m; rc 9 = a source failed, 8 = a machine path outside the sandbox
WSU_PRELUDE='set -u; GSG_ROOT="$1" top="$2"; shift 2
list="$(sed -n "s/^for lib in \(.*\); do$/\1/p" "$GSG_ROOT/bin/git-secret-guard")" && [ -n "$list" ] && source "$GSG_ROOT/lib/platform/brew.sh" || exit 9
for lib in $list; do source "$GSG_ROOT/lib/$lib.sh" || exit 9; done
LIBROOT="$GSG_ROOT/lib"
win_identity || exit 8
WIN_PRIVILEGED=0 GSG_SYSTEM_TEST_ROOT="$top/m"
sys_paths_init || exit 8
for p in "$SYS_OPT" "$SYS_VAR"; do [[ $p == "$top/m/"* ]] || exit 8; done
'
wsu() {
    mkdir -p -- "$SANDBOX/m" || return 1
    run_cap env -i PATH="$TEST_BASE_PATH" SYSTEMROOT="$SYSTEMROOT" HOME="$SANDBOX/home" TMPDIR="$SANDBOX/tmp" LC_ALL=C MSYS=winsymlinks:sys "${WSU_ENV[@]}" \
        bash --norc --noprofile -c "$WSU_PRELUDE$1" _ "$GSG_PROJECT" "$TEST_SANDBOX_MIXED" "${@:2}"
}

# ^ invariant wsu_ps TEXT ARGS... runs TEXT as a PowerShell script of the sandbox (fixtures only)
wsu_ps() {
    printf '%s\n' "$1" >"$SANDBOX/fixture.ps1" || return 1
    MSYS2_ARG_CONV_EXCL='*' "$WSU_PS" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(cygpath -w "$SANDBOX/fixture.ps1")" "${@:2}" </dev/null
}

wsu_icacls() { MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/icacls.exe" "$(cygpath -w "$1")" "${@:2}" >/dev/null; }

# ^ invariant wsu_fixtures builds the scanner archives and a jq row (the suite's real jq.exe) with their lock; sets WSU_LIFE = the seam of one install run
# shellcheck disable=SC2034 # LC_* are read by tests/support/lifecycle.sh, WSU_LIFE by the test files
wsu_fixtures() {
    local sha
    LC_FIX="$SANDBOX/fixtures" LC_FAKE_OS="" LC_FAKE_ARCH=""
    LC_BINSHA=1 lc_make_fixtures && cp -- "$TEST_JQ_EXE" "$LC_FIX/jq-windows-amd64.exe" || return 1
    sha="$(sha256sum <"$TEST_JQ_EXE")" || return 1
    printf 'jq 1.8.2 windows_amd64 %s\n' "${sha%% *}" >>"$LC_FIX/fixture.lock" || return 1
    mkdir -p -- "$SANDBOX/m/etc" "$SANDBOX/src" || return 1
    cp -R -- "$GSG_PROJECT/bin" "$GSG_PROJECT/lib" "$GSG_PROJECT/hooks" "$GSG_PROJECT/tools.lock" "$GSG_PROJECT/VERSION" "$SANDBOX/src/" || return 1
    printf '[user]\n\tname = A Person\n[core]\n\tautocrlf = true\n' >"$SANDBOX/m/etc/gitconfig" || return 1
    WSU_LIFE="export GIT_CONFIG_SYSTEM=\"\$GSG_SYSTEM_TEST_ROOT/etc/gitconfig\" GSG_TOOLS_BASE_URL=\"$(lc_fixture_url)\" GSG_TOOLS_LOCK=\"$(cygpath -m "$LC_FIX/fixture.lock")\"
        SYS_BASH=/usr/bin/bash.exe SIGNING_KEY_PIN='' SYS_TOOLS_FROM='' SYS_ENROL=0 SYS_UNENROL=0 SYS_GIT_ASKED='' GSG_SHARE='' GSG_ROOT=\"\$top/src\"
        win_start_tools || exit 7
        "
}

# ^ invariant wsu_account_cli FILE writes an entry for doctor --account-report; the real report, under the seam
# ^ why this entry, not bin/git-secret-guard; the real one refuses the seam on Windows, an elevated test session would judge the real machine
wsu_account_cli() {
    {
        printf 'set -- %q %q "${@:2}"\n' "$GSG_PROJECT" "$TEST_SANDBOX_MIXED"
        printf '%s\n' "$WSU_PRELUDE" 'account_report_cli "$@"'
    } >"$1"
}
