# shellcheck shell=bash
# ^ security the seam works only for a non-root uid; root refuses every GSG_SYSTEM_TEST_* variable (bin/git-secret-guard, the --system start)
# ^ invariant every run starts from a copy of the source tree in the sandbox; the checkout itself may carry ACLs or group write and is refused
# ^ order sourced after tests/support/lib.sh; lifecycle.sh makes configure_hook a no-op => no per-user hook runs beside the system stanza

# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lifecycle.sh"

# ^ why a farm of links to the real tools, not the host's /usr/bin; a test decides the git the system run can find
SYS_TEST_TOOLS=(bash env ls readlink realpath uname cat mktemp rm rmdir mkdir chmod chown mv cp ln install sed grep awk gawk head tail tr sort
    cut wc date id stat sha256sum tar gzip xz curl jq setsid timeout setpriv ssh-keygen dirname basename touch sleep kill ps find xargs
    printf true false cmp)
# ^ coupled lib/install/install_system.sh:sys_summary; the first line a finished install --system prints
# shellcheck disable=SC2034 # SYS_DONE is read by tests/install/test_system_*.sh
SYS_DONE="git-secret-guard: installed generation "
# ^ coupled lib/install/install_system_lock.sh:sys_test_stop; a row stopped with GSG_SYSTEM_TEST_FAIL_AT=planned passed every check before it
# shellcheck disable=SC2034 # SYS_STOP_PLANNED is read by tests/install/test_system_*.sh
SYS_STOP_PLANNED="git-secret-guard: TEST OVERRIDE: stopped after phase planned"

# ^ invariant skips the test off Linux; called first by a test driving a Linux-only primitive (GNU ls at /usr/bin/ls) without sys_begin
sys_require_linux() { [ "$TEST_OS" = Linux ] || skip_test "the --system sandbox needs Linux paths and GNU ls (macOS: test_system_macos_units)"; }

# ^ invariant sys_begin [BASE] sets SYS_SRC, SYS_ROOT, SYS_TARGET, SYS_BIN, SYS_GITBIN, SYS_OPT, SYS_VAR and SYS_ENV below BASE (SANDBOX); skips off Linux
# ^ security the tool fixtures of lifecycle.sh (binary column on) come with every run => no system run downloads from the network
# ^ perf the link farm and the fixtures are built once per test file into SANDBOX/sys-cache; each call copies them
sys_begin() {
    local t p cache="$SANDBOX/sys-cache" base="${1:-$SANDBOX}"
    sys_require_linux
    # ^ why umask 022, not the caller's; a 002 umask (Ubuntu private groups) => each folder or file a test makes is refused as group-writable
    umask 022 || return 1
    SYS_SRC="$base/src" SYS_ROOT="$base/machine" SYS_BIN="$base/sysbin" SYS_GITBIN="$base/gitbin"
    # shellcheck disable=SC2034 # SYS_OPT is read by tests/install/test_system_*.sh
    SYS_TARGET="$SYS_ROOT/etc/gitconfig" SYS_OPT="$SYS_ROOT/opt/git-secret-guard" SYS_VAR="$SYS_ROOT/var/lib/git-secret-guard"
    LC_FIX="$base/fixtures" LC_FAKE_OS="" LC_FAKE_ARCH=""
    chmod -R u+rwX -- "$SYS_SRC" "$SYS_ROOT" 2>/dev/null
    rm -rf -- "$SYS_SRC" "$SYS_ROOT" "$SYS_BIN" "$SYS_GITBIN" "$SANDBOX/marker" "$LC_FIX" || return 1
    mkdir -p -- "$SYS_SRC" "$SYS_ROOT/etc" || return 1
    cp -R -- "$GSG_PROJECT/hooks" "$GSG_PROJECT/lib" "$GSG_PROJECT/bin" "$GSG_PROJECT/tools.lock" "$GSG_PROJECT/VERSION" "$SYS_SRC/" || return 1
    chmod -R go-w -- "$SYS_SRC" "$SYS_ROOT" || return 1
    if [ ! -d "$cache" ]; then
        rm -rf -- "$cache.tmp" && mkdir -p -- "$cache.tmp/sysbin" "$cache.tmp/gitbin" || return 1
        for t in "${SYS_TEST_TOOLS[@]}"; do
            if p="$(standin_real_path "$t")"; then ln -s -- "$p" "$cache.tmp/sysbin/$t" || return 1; fi
        done
        ln -s -- "$GIT" "$cache.tmp/gitbin/git" || return 1
        LC_FIX="$cache.tmp/fixtures" LC_BINSHA=1 lc_make_fixtures && mv -- "$cache.tmp" "$cache" || return 1
    fi
    cp -a -- "$cache/sysbin" "$SYS_BIN" && cp -a -- "$cache/gitbin" "$SYS_GITBIN" && cp -a -- "$cache/fixtures" "$LC_FIX" || return 1
    SYS_ENV=(HOME="$SANDBOX/home" PATH="$TEST_BASE_PATH" TMPDIR="$SANDBOX/tmp" LC_ALL=C
        GSG_SYSTEM_TEST_ROOT="$SYS_ROOT" GSG_SYSTEM_TEST_PATH="$SYS_GITBIN:$SYS_BIN" GIT_CONFIG_SYSTEM="$SYS_TARGET"
        GSG_TOOLS_BASE_URL="$(lc_fixture_url)" GSG_TOOLS_LOCK="$LC_FIX/fixture.lock")
}

# ^ security a recording systemctl first in the seam's trusted folder => no test of the #188 job reaches the real system manager (design §10)
# ^ invariant state and log in SYS_ROOT/run/systemctl-standin (copied with the machine); a file fail holding TEXT fails every call whose arguments hold TEXT
# ^ invariant show answers from SYS_ROOT/etc/systemd/system; UNIT.enabled = UnitFileState; UNIT.running = ActiveState; UNIT.show = the whole answer
sys_job_standin() {
    mkdir -p -- "$SYS_ROOT/etc/systemd/system" || return 1
    # ^ external a running unit's NextElapseUSecMonotonic = /proc/uptime + 1800 s as a timespan (probe P6); LoadState loaded = the unit file exists
    cat >"$SYS_BIN/systemctl" <<'EOF' || return 1
#!/bin/sh
m="$(cd "${0%/*}/.." && pwd)" || exit 1
m="$m/machine"
s="$m/run/systemctl-standin" u="$m/etc/systemd/system" n=""
mkdir -p "$s" || exit 1
printf '%s\n' "$*" >>"$s/log"
if [ -f "$s/fail" ]; then
    case " $* " in *"$(cat "$s/fail")"*) echo "Failed: injected systemctl failure" >&2; exit 1 ;; esac
fi
for a in "$@"; do n="$a"; done
now=0
case " $* " in *" --now "*) now=1 ;; esac
case "$1" in
    show)
        case "$*" in *Version*) echo Version=252; exit 0 ;; esac
        if [ -f "$s/$n.show" ]; then cat "$s/$n.show"; exit 0; fi
        f="" st="" ac=inactive di="" ld=not-found nx=infinity
        if [ -f "$u/$n" ]; then f="$u/$n" st=disabled ld=loaded; fi
        if [ -f "$s/$n.enabled" ]; then st=enabled; fi
        if [ -f "$s/$n.running" ]; then
            ac=active
            read -r up _ </proc/uptime || exit 1
            up=$((${up%%.*} + 1800))
            nx="$((up / 86400))d $((up % 86400 / 3600))h $((up % 3600 / 60))min $((up % 60)).5s"
        fi
        for x in "$u/$n.d"/*.conf; do if [ -e "$x" ]; then di="$di${di:+ }$x"; fi; done
        printf 'FragmentPath=%s\nDropInPaths=%s\nUnitFileState=%s\nActiveState=%s\nLoadState=%s\nNextElapseUSecMonotonic=%s\n' "$f" "$di" "$st" "$ac" "$ld" "$nx"
        ;;
    enable)
        : >"$s/$n.enabled"
        if [ "$now" -eq 1 ]; then : >"$s/$n.running"; fi
        ;;
    disable)
        rm -f "$s/$n.enabled"
        if [ "$now" -eq 1 ]; then rm -f "$s/$n.running"; fi
        ;;
    stop) rm -f "$s/$n.running" ;;
esac
exit 0
EOF
    chmod 755 "$SYS_BIN/systemctl"
}

# ^ invariant sys_lib_bash BODY ARGS... runs BODY with the install --system checks loaded, sys_paths_init done and SYS_GIT set, under SYS_ENV
# ^ why one shell, not a CLI run; a row proving only a check's verdict needs no clean start and no install
sys_lib_bash() {
    # shellcheck disable=SC2016 # expanded by the child bash
    local prefix='p="$1" && SYS_GIT="$2" && shift 2 && source "$p/lib/core/common.sh" && source "$p/lib/core/state.sh" &&
        source "$p/lib/install/hookspath.sh" && source "$p/lib/install/install.sh" && source "$p/lib/install/install_release_key.sh" &&
        source "$p/lib/install/install_system_paths.sh" && source "$p/lib/install/install_system_git.sh" &&
        source "$p/lib/install/install_system_lock.sh" && source "$p/lib/install/install_system_config.sh" &&
        source "$p/lib/install/install_system_gen.sh" && source "$p/lib/install/install_system.sh" &&
        source "$p/lib/install/install_system_uninstall.sh" && sys_paths_init || exit 9
        '
    run_cap env -i "${SYS_ENV[@]}" /usr/bin/bash -c "$prefix$1" _ "$GSG_PROJECT" "$SYS_GITBIN/git" "${@:2}"
}

# ^ invariant gsgsys ARGS... runs the sandbox copy of the CLI by its absolute path with SYS_ENV plus EXTRA_ENV, through run_cap
gsgsys() { run_cap env -i "${SYS_ENV[@]}" "${EXTRA_ENV[@]}" /usr/bin/bash "$SYS_SRC/bin/git-secret-guard" "$@"; }

# ^ invariant gsgsys_umask MASK ARGS... is gsgsys started under umask MASK; the clean start's exec keeps it
# shellcheck disable=SC2016 # the child shell expands its own arguments
gsgsys_umask() { run_cap env -i "${SYS_ENV[@]}" "${EXTRA_ENV[@]}" /usr/bin/bash -c 'umask "$1" && shift && exec /usr/bin/bash "$@"' _ "$1" "$SYS_SRC/bin/git-secret-guard" "${@:2}"; }

# ^ invariant a refusal before the lock leaves below the machine root only the scratch target's folder
sys_machine_untouched() {
    assert_no_file "$SYS_ROOT/opt" "${1:-refused} leaves no generation root"
    assert_no_file "$SYS_ROOT/var" "${1:-refused} leaves no private state"
}

# ^ invariant removes the generation root, the private state and the target => the next install is a fresh one on the same source
sys_reset_machine() {
    chmod -R u+rwX -- "$SYS_ROOT" 2>/dev/null
    rm -rf -- "${SYS_ROOT:?}/opt" "${SYS_ROOT:?}/var" "$SYS_TARGET" || return 1
}

# ^ invariant sys_cfg ARGS... runs git config on the scratch target with the suite's git
sys_cfg() { gitx config --file "$SYS_TARGET" "$@"; }

# ^ invariant sys_state_value KEY [RECORD] prints KEY of the machine record RECORD (state, or pending); rc 1 without the record or the key
sys_state_value() {
    local rec="$SYS_VAR/${2:-state}"
    [ -f "$rec" ] || return 1
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit } END { if (!found) exit 1 }' "$rec"
}