#!/usr/bin/env bash
# shellcheck disable=SC2016 # every brew_bash body is single-quoted on purpose; the child bash expands it
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ invariant #189 helpers of the macOS --system start; the pure ones run on any platform, the BSD judge test on macOS alone

# ^ invariant lib_bash LIBS BODY ARGS... runs BODY in a clean bash after lib/<name>.sh of each LIBS word; $1.. = ARGS; rc 9 = a source failed
# ^ why sys_is_windows answers no, not the real platform; these units test the shared Linux and macOS bodies on Git for Windows too (#190)
lib_bash() {
    local libs="$1" body="$2" script
    shift 2
    script='p="$1" && shift && for l in '"$libs"'; do source "$p/lib/$l.sh" || exit 9; done; sys_is_windows() { return 1; }'
    run_cap env -i PATH="$TEST_BASE_PATH" LC_ALL=C bash -c "$script"$'\n'"$body" lib_bash "$GSG_PROJECT" "$@"
}

# ^ invariant brew_bash loads stage 1 alone (no lib/core), as the SIP /bin/bash does; paths_bash loads what macOS stage 2 has, in bin's order
brew_bash() { lib_bash "platform/brew platform/brew_system" "$@"; }
paths_bash() { lib_bash "platform/brew platform/brew_system core/common install/install_system_paths" "$@"; }
dscl_bash() { lib_bash "core/common platform/dscl" "$@"; }
start_bash() { lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_start platform/dscl" "$@"; }
lock_bash() { lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_lock" "$@"; }

# ^ coupled lib/autoupdate/sysupdate_launchd.sh:SYS_LD_LABEL (#189 Q7)
LD_LABEL=com.lightspeeddms.git-secret-guard.system-update

# ^ invariant ld_setup makes SANDBOX/ldm = machine (the seam root), bin (trusted; a recording launchctl, sha256sum, timeout), ld (its state and log)
# ^ invariant the stand-in answers like launchctl of macOS 12 (§E Q3) => 113 = no such service, 37 = already loaded, 3 = bootout of nothing
ld_setup() {
    local t p d="${SANDBOX:?}/ldm"
    rm -rf -- "$d" && mkdir -p -- "$d/machine/Library/LaunchDaemons" "$d/machine/opt/git-secret-guard" "$d/bin" "$d/ld/loaded" "$d/ld/disabled" \
        "$d/ld/running" || return 1
    for t in sha256sum timeout; do p="$(standin_real_path "$t")" && ln -s -- "$p" "$d/bin/$t" || return 1; done
    cat >"$d/bin/launchctl" <<'EOF' || return 1
#!/bin/sh
s="$(cd "${0%/*}/../ld" && pwd)" || exit 1
printf '%s\n' "$*" >>"$s/log"
l="${2#system/}"
case "$1" in
    print-disabled)
        echo 'disabled services = {'
        for f in "$s/disabled"/*; do if [ -f "$f" ]; then printf '\t"%s" => %s\n' "${f##*/}" "$(cat "$f")"; fi; done
        echo '}'
        ;;
    print)
        if [ ! -f "$s/loaded/$l" ]; then echo "Could not find service \"$l\" in domain for system" >&2; exit 113; fi
        st="not running" n=0
        if [ -f "$s/running/$l" ]; then n="$(cat "$s/running/$l")"; fi
        if [ "$n" -gt 0 ]; then st=running && echo $((n - 1)) >"$s/running/$l"; fi
        printf '%s = {\n\tactive count = 0\n\tpath = %s\n\tstate = %s\n\truns = 2\n\tlast exit code = 0\n}\n' "$2" "$(cat "$s/loaded/$l")" "$st"
        ;;
    bootstrap)
        l="${3##*/}" && l="${l%.plist}"
        if [ -f "$s/loaded/$l" ]; then exit 37; fi
        printf '%s\n' "$3" >"$s/loaded/$l"
        ;;
    bootout) if [ ! -f "$s/loaded/$l" ]; then exit 3; fi; if [ ! -f "$s/stuck" ]; then rm -f "$s/loaded/$l"; fi ;;
    enable) echo false >"$s/disabled/$l" ;;
    disable) echo true >"$s/disabled/$l" ;;
esac
EOF
    chmod 755 "$d/bin/launchctl"
}

# ^ invariant ld_bash BODY runs BODY after sys_paths_init under the seam of ld_setup and sys_ld_tools; the job folders exist
ld_bash() {
    lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_lock platform/launchd autoupdate/timer \
autoupdate/sysupdate_job autoupdate/sysupdate_launchd inspect/system_status" 'GSG_SYSTEM_TEST_ROOT="$1" GSG_SYSTEM_TEST_PATH="$2"; shift 2; sys_paths_init "$@" || exit 2
        SYS_UNIT_DIR="$GSG_SYSTEM_TEST_ROOT/Library/LaunchDaemons" SYS_OPT="$GSG_SYSTEM_TEST_ROOT/opt/git-secret-guard" SYS_AU_SHAS=() SYS_AU_CHECKOUT=""
        sys_ld_tools || exit 3
        '"$1" "$SANDBOX/ldm/machine" "$SANDBOX/ldm/bin" "${SEAM_ARGS[@]}"
}

# ^ invariant one job through its whole life, in the order install, setup, uninstall run it (design §9a table)
test_the_launch_daemon_is_written_loaded_paused_and_removed() {
    local m="$SANDBOX/ldm/machine" plist text
    seam_args && ld_setup || return 1
    plist="$m/Library/LaunchDaemons/$LD_LABEL.plist"
    ld_bash 'sys_ld_texts || exit 4
        [ "${SYS_JOB_TEXTS[1]}" = "${SYS_JOB_TEXTS[2]}" ] && [ "${SYS_JOB_PATHS[1]}" = "${SYS_JOB_PATHS[2]}" ] || exit 5
        printf "%s\n" "${SYS_JOB_TEXTS[0]}" >"$GSG_SYSTEM_TEST_ROOT/action.txt" && printf "%s\n" "${SYS_JOB_TEXTS[1]}" >"$GSG_SYSTEM_TEST_ROOT/plist.txt" &&
            printf "%s" "$SYS_VAR" >"$GSG_SYSTEM_TEST_ROOT/var.txt" || exit 6
        sys_ld_owned write || { echo "owned: $REPLY"; exit 7; }
        sys_job_write && SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}") || exit 8
        sys_ld_enable || { echo "enable: $REPLY"; exit 9; }
        sys_ld_identity || { echo "identity: $REPLY"; exit 10; }
        sys_ld_owned write || { echo "owned while loaded from our plist: $REPLY"; exit 11; }
        sys_ld_pause && echo "paused $SYS_JOB_PAUSED" || exit 12
        if sys_ld_identity; then exit 13; fi
        echo "$REPLY"
        sys_ld_remove 0 || { echo "remove: $REPLY"; exit 14; }
        [ ! -e "${SYS_JOB_PATHS[0]}" ] && [ ! -e "${SYS_JOB_PATHS[1]}" ] && echo removed'
    assert_rc 0 "the whole life of the job"
    assert_eq "$OUT" "paused 1
the identity check: $LD_LABEL is not loaded
removed" "loaded, paused, refused while paused, removed"
    assert_eq "$(grep -E '^(enable|disable|bootstrap|bootout)' "$SANDBOX/ldm/ld/log")" "enable system/$LD_LABEL
bootstrap system $plist
disable system/$LD_LABEL
bootout system/$LD_LABEL
bootout system/$LD_LABEL
enable system/$LD_LABEL" "launchctl steps in order; remove clears the disabled override"
    bash -n "$m/action.txt" || fail "the action does not parse"
    text="$(cat -- "$m/plist.txt")" || return 1
    assert_contains "$text" "<string>$LD_LABEL</string>" "the plist names the label"
    assert_contains "$text" "<string>$m/opt/git-secret-guard/update-action</string>" "it runs the action"
    assert_contains "$text" "<integer>3600</integer>" "every hour"
    assert_contains "$text" "<string>$(cat -- "$m/var.txt")/update.log</string>" "it logs to the machine log"
    if [ "$TEST_OS" = Darwin ]; then
        /bin/bash -n "$m/action.txt" || fail "the action does not parse in /bin/bash 3.2"
        /usr/bin/plutil -lint -s "$m/plist.txt" || fail "plutil refuses the plist"
    fi
}

# ^ invariant ld_pause_case N HAND [STUCK] = a fresh ld_setup, an enabled job, N running prints; HAND=1 disabled by hand; STUCK=1 a bootout without effect
ld_pause_case() {
    local tpl='sys_ld_texts && sys_job_write && SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}") && sys_ld_enable || exit 4
        printf "%s\n" @N@ >"$GSG_SYSTEM_TEST_ROOT/../ld/running/'"$LD_LABEL"'" || exit 5
        if [ @HAND@ = 1 ]; then echo true >"$GSG_SYSTEM_TEST_ROOT/../ld/disabled/'"$LD_LABEL"'" || exit 6; fi
        if [ @STUCK@ = 1 ]; then : >"$GSG_SYSTEM_TEST_ROOT/../ld/stuck" || exit 7; fi
        SYS_LD_RUN_POLLS=3 SYS_LD_RUN_WAIT=0 SYS_LD_QUIESCE_POLLS=1
        sys_ld_pause; printf "rc=%s paused=%s\n" "$?" "$SYS_JOB_PAUSED"'
    tpl="${tpl//@N@/$1}" tpl="${tpl//@STUCK@/${3:-0}}"
    ld_setup && ld_bash "${tpl//@HAND@/$2}"
}

# ^ invariant review F9, R2-4, R2-5; a running update finishes (as systemd's disable --now lets it), one going on past the bound refuses
test_the_pause_waits_for_a_running_update_and_refuses_one_that_goes_on() {
    local log="$SANDBOX/ldm/ld/log"
    seam_args || return 1
    ld_pause_case 0 0
    assert_contains "$OUT" "rc=0 paused=1" "an idle job is paused at once"
    assert_not_contains "$ERR" "waiting for" "an idle job prints no waiting line"
    ld_pause_case 2 0
    assert_contains "$OUT" "rc=0 paused=1" "an update ending within the bound is waited for"
    assert_eq "$(grep -c "waiting for a running update of $LD_LABEL" <<<"$ERR")" 1 "one waiting line"
    assert_eq "$(sed -n '/^disable/,$p' "$log" | grep -E '^(disable|print system|bootout)' | uniq)" "disable system/$LD_LABEL
print system/$LD_LABEL
bootout system/$LD_LABEL
print system/$LD_LABEL" "polled after disable, booted out only once it was idle"
    assert_eq "$(cat "$SANDBOX/ldm/ld/running/$LD_LABEL")" 0 "both running prints were read"
    ld_pause_case 50 0
    assert_contains "$OUT" "rc=1 paused=0" "an update going on past the bound refuses"
    assert_contains "$ERR" "an update run of $LD_LABEL is still running; run the command again when it has finished; nothing changed" "said, with nothing changed"
    assert_eq "$(grep -cE '^bootout' "$log")" 0 "nothing booted out"
    assert_eq "$(grep -E '^(enable|disable)' "$log" | tail -n 2)" "disable system/$LD_LABEL
enable system/$LD_LABEL" "the job is enabled again"
    ld_pause_case 50 1
    assert_contains "$OUT" "rc=1 paused=0" "a job disabled by hand with an update going on refuses too"
    assert_eq "$(sed -n '/^disable/,$p' "$log" | grep -c '^enable')" 0 "a job disabled by hand is not enabled"
    assert_eq "$(cat "$SANDBOX/ldm/ld/disabled/$LD_LABEL")" true "it stays disabled"
    ld_pause_case 0 0 1
    assert_contains "$OUT" "rc=1 paused=0" "a bootout without effect refuses"
    assert_contains "$ERR" "$LD_LABEL is still loaded after launchctl bootout; nothing changed" "said, with nothing changed"
    assert_eq "$(grep -E '^(enable|disable)' "$log" | tail -n 2)" "disable system/$LD_LABEL
enable system/$LD_LABEL" "the job the pause disabled is enabled again (review R3-1)"
}

test_a_foreign_plist_or_a_job_loaded_elsewhere_is_refused() {
    seam_args && ld_setup || return 1
    printf '<plist/>\n' >"$SANDBOX/ldm/machine/Library/LaunchDaemons/$LD_LABEL.plist" || return 1
    ld_bash 'sys_ld_texts && sys_ld_owned write; echo "$REPLY"'
    assert_contains "$OUT" "$LD_LABEL.plist exists and was not written by git-secret-guard" "a plist without our marker refuses"
    rm -f -- "$SANDBOX/ldm/machine/Library/LaunchDaemons/$LD_LABEL.plist" && printf '/elsewhere.plist\n' >"$SANDBOX/ldm/ld/loaded/$LD_LABEL" || return 1
    ld_bash 'sys_ld_texts && sys_ld_owned write; echo "$REPLY"'
    assert_contains "$OUT" "the job $LD_LABEL is loaded from /elsewhere.plist" "a job of our label loaded from another file refuses"
}

test_the_macos_job_row_reads_launchctl_print_and_the_disabled_override() {
    local rows ld
    seam_args && ld_setup || return 1
    ld="$SANDBOX/ldm/ld"
    rows='status_line() { printf "%s|%s|%s\n" "$@"; }; SYS_AU_JOB=done; sys_status_ld_row 1 1; sys_status_ld_row 0 1'
    ld_bash "$rows"
    assert_eq "$OUT" "PROBLEM|job|missing ($LD_LABEL is not loaded); run install --system --auto-update
info|job|none ($LD_LABEL is not loaded)" "a job not loaded is missing for root, none for another account"
    printf '%s\n' "$SANDBOX/ldm/machine/Library/LaunchDaemons/$LD_LABEL.plist" >"$ld/loaded/$LD_LABEL" || return 1
    ld_bash "$rows"
    assert_eq "$OUT" "ok|job|LaunchDaemon $LD_LABEL, every hour; last exit 0 (2 runs)
ok|job|LaunchDaemon $LD_LABEL, every hour; last exit 0 (2 runs)" "our loaded job gives its last exit and runs"
    echo true >"$ld/disabled/$LD_LABEL" || return 1
    ld_bash "$rows"
    assert_contains "$OUT" "PROBLEM|job|disabled ($LD_LABEL in launchctl print-disabled system); no update runs" "the disabled override is a problem"
    rm -f -- "$ld/disabled/$LD_LABEL" && printf '/elsewhere.plist\n' >"$ld/loaded/$LD_LABEL" || return 1
    ld_bash "$rows"
    assert_contains "$OUT" "PROBLEM|job|loaded from another file (launchctl print system/$LD_LABEL names it)" "a job loaded elsewhere is a problem"
    assert_not_contains "$OUT" "/elsewhere.plist" "the other file's path is not printed"
}

test_the_system_view_reads_the_system_scope_on_linux_and_macos_only() {
    # shellcheck disable=SC2016 # expanded by the child bash
    lib_bash "core/common inspect/system_view" 'for s in Linux Darwin MINGW64_NT-10.0-17763; do
        GSG_UNAME_S="$s"; if sv_platform_off; then echo "$s off"; else echo "$s on"; fi; done'
    assert_eq "$OUT" "Linux on
Darwin on
MINGW64_NT-10.0-17763 off" "status and doctor see a system install on Linux and macOS"
}

# ^ invariant any platform; the child is a stub CLI started the way the update-action starts it (env -i /bin/bash); design §9a log row
test_the_daemon_log_is_rotated_and_the_run_stamped_line_by_line() {
    local share="$SANDBOX/share" log="$SANDBOX/var/update.log" ts='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
    mkdir -p -- "$share/bin" "$SANDBOX/var" && printf '1.2.3\n' >"$share/VERSION" && printf 'old run\n' >"$log" || return 1
    printf '%s\n' 'printf "child %s %s\n" "$1" "$2"' 'printf "child error\n" >&2' 'exit 3' >"$share/bin/git-secret-guard" || return 1
    lib_bash "core/common autoupdate/autoupdate autoupdate/sysupdate_launchd" 'GSG_ROOT="$1" GSG_UPDATE_LOG="$2" GSG_UPDATE_LOG_MAX=4
        exec 9>&1; sys_ld_update_logged >>"$GSG_UPDATE_LOG" 2>&1; printf "rc=%s" "$?" >&9' "$share" "$log"
    assert_eq "$OUT" "rc=3" "the run's status is the child's"
    assert_eq "$(cat "$log.1")" "old run" "the log over the limit moved to update.log.1"
    assert_eq "$(sed -E "s/^$ts //" "$log")" "git-secret-guard: update: run started, 1.2.3 is installed
child update --system
child error" "the start line, then the child's stdout and stderr"
    assert_eq "$(grep -cE "^$ts " "$log")" 3 "every line stamped"
}

test_the_job_words_of_status_name_the_platform_log_and_parts() {
    local want="journalctl -u git-secret-guard-system-update.service|ours (service, timer and action unchanged, no drop-in)"
    want+="|the first run is 5 to 15 minutes after the timer starts; the job row gives the next run"
    if [ "$(uname -s)" = Darwin ]; then
        want="update.log|ours (plist and action unchanged, loaded from the plist)|the first run is within an hour after the job loads"
    fi
    seam_args && ld_setup || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    ld_bash 'sys_status_job_words; echo "${SYSST_LOG_HINT#"$SYS_VAR"/}|$SYSST_OURS|$SYSST_FIRST_RUN"'
    assert_eq "$OUT" "$want" "the job rows name the platform's log and parts"
}

test_the_account_worker_skips_network_homes_and_privacy_folders_on_macos_only() {
    local h="$SANDBOX/acct" tab=$'\t'
    mkdir -p -- "$h/Desktop" "$h/Music" "$h/src" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    lib_bash "platform/brew core/common inspect/doctor_repos inspect/system_account" 'for os in Darwin Linux; do
        GSG_UNAME_S="$os" ACCT_ROWS=() HOME=/Network/Users/x
        acct_home_scope; echo "$os home [$ACCT_HOME_SKIP]"
        ACCT_ROWS=() HOME="$1" DR_DEFAULT_ROOTS=1
        acct_tcc_scope; doctor_prune_args "$1"; printf "%s\n" "${ACCT_ROWS[@]}"; echo "$os prune [${DR_PRUNE[*]}]"
    done' "$h"
    assert_eq "$OUT" "Darwin home [a network home]
scope-skipped$tab-$tab-$tab$h/Desktop (macOS privacy protection)$tab-
scope-skipped$tab-$tab-$tab$h/Music (macOS privacy protection)$tab-
Darwin prune [-samefile $h/Desktop -prune -o -samefile $h/Music -prune -o]
Linux home []

Linux prune []" "macOS skips a network home and the privacy folders; Linux is unchanged"
}

# ^ invariant brew_facts SKIP-TEXT sets BREW_PREFIX, BREW_OWNER and BREW_OWNER_UID of the real Homebrew; skips off macOS or without Homebrew Git
brew_facts() {
    [ "$TEST_OS" = Darwin ] || skip_test "$1"
    BREW_PREFIX=/usr/local
    if [ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then BREW_PREFIX=/opt/homebrew; fi
    [ -e "$BREW_PREFIX/bin/git" ] || skip_test "no Homebrew Git at $BREW_PREFIX"
    BREW_OWNER="$(/usr/bin/stat -f %Su "$BREW_PREFIX/bin")" && BREW_OWNER_UID="$(/usr/bin/stat -f %u "$BREW_PREFIX/bin")"
}

# ^ invariant seam_args sets SEAM_ARGS = the CLI words sys_paths_init reads (the owner flag on macOS) and makes the seam root SANDBOX/machine
seam_args() {
    SEAM_ARGS=(status --system)
    mkdir -p -- "$SANDBOX/machine" || return 1
    if [ "$TEST_OS" != Darwin ]; then return 0; fi
    brew_facts "" || return 1
    SEAM_ARGS+=(--trust-homebrew-owner "$BREW_OWNER")
}

# ^ invariant both platforms, non-root; nothing runs, only the argv prefix is compared; design §7.2 puts the inner bound inside sudo
test_the_privilege_drop_prefix_of_each_platform() {
    local want
    seam_args || return 1
    paths_bash 'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" || exit 7; j() { local IFS="|"; printf "%s\n" "${SYS_DROP[*]}"; }
        sys_drop_cmd S T 60 4242 4343 7,8 && j; unset GSG_SYSTEM_TEST_ROOT
        sys_drop_cmd S T 60 4242 4343 7,8 && j; sys_drop_cmd S T 60 4242 4343 "" && j
        sys_find_tool setpriv >/dev/null 2>&1; printf "%s\n" "$REPLY"' "$SANDBOX/machine" "${SEAM_ARGS[@]}"
    assert_rc 0 "the prefix is built"
    if [ "$TEST_OS" = Darwin ]; then
        want="S|T|-k|5|60
T|-k|5|70|/usr/bin/sudo|-n|-u|#4242|-g|#4343|--|S|T|-k|5|60
T|-k|5|70|/usr/bin/sudo|-n|-u|#4242|-g|#4343|--|S|T|-k|5|60"
    else
        local sp="${OUT##*$'\n'}"
        want="S|T|-k|5|60
S|T|-k|5|60|$sp|--reuid=4242|--regid=4343|--groups=7,8|--inh-caps=-all|--bounding-set=-all|--no-new-privs|--
S|T|-k|5|60|$sp|--reuid=4242|--regid=4343|--clear-groups|--inh-caps=-all|--bounding-set=-all|--no-new-privs|--"
    fi
    assert_eq "${OUT%$'\n'*}" "$want" "the seam drops nothing; a real run drops to the account"
}

# ^ invariant expected epochs from GNU date -u -d (2026-12-19); 2028 is a leap year
test_the_start_time_of_ps_becomes_utc_epoch_seconds() {
    lock_bash 'for t in "Thu Jan  1 00:00:00 1970" "Sat Feb 29 12:34:56 2028" "Fri Dec 18 10:00:00 2026" \
        "Fri Foo 18 10:00:00 2026" "Fri Dec 32 10:00:00 2026" "Fri Dec 18 25:00:00 2026" ""; do
        if sys_lstart_epoch "$t"; then printf "%s\n" "$REPLY"; else printf "rc%s\n" "$?"; fi; done'
    assert_eq "$OUT" "0
1835440496
1797588000
rc1
rc1
rc1
rc1" "lstart words to epoch seconds, anything else refused"
}

# ^ invariant an existing target keeps its own owner; a new one gets the Homebrew owner and its folder's group (design §6); Linux plans none
test_the_config_owner_is_planned_on_macos_and_kept_in_the_pending_record() {
    local want="|||0|1|1" cfg="$SANDBOX/machine/cfg"
    seam_args || return 1
    mkdir -p -- "$cfg" && : >"$cfg/old" || return 1
    lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_lock install/install_system_config" \
        'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" || exit 2
        SYS_PENDING="$GSG_SYSTEM_TEST_ROOT/pending" SYS_TARGET="$GSG_SYSTEM_TEST_ROOT/cfg/old"
        sys_cfg_owner_plan || exit 3
        a="$SYS_CFG_OWNER" SYS_TARGET="$GSG_SYSTEM_TEST_ROOT/cfg/new"
        sys_cfg_owner_plan || exit 4
        b="$SYS_CFG_OWNER" SYS_PEND_OP=install SYS_PEND_EXISTED=no SYS_PEND_IDENTITY="" SYS_PEND_PREVIOUS="" SYS_PEND_PROPOSED=""
        SYS_PEND_COMMAND="" SYS_PEND_PREVIOUS_COMMAND="" SYS_PEND_PHASES=""
        sys_pending_save || exit 5
        SYS_CFG_OWNER=x
        sys_pending_load || exit 6
        n=0; while IFS= read -r l; do case "$l" in cfg_owner=*) n=$((n + 1)) ;; esac; done <"$SYS_PENDING"
        sys_record_value_ok cfg_owner 501; r1=$?; sys_record_value_ok cfg_owner a:b; r2=$?
        printf "%s|%s|%s|%s|%s|%s" "$a" "$b" "$SYS_CFG_OWNER" "$n" "$r1" "$r2"' "$SANDBOX/machine" "${SEAM_ARGS[@]}"
    assert_rc 0 "planned, saved and read back"
    if [ "$TEST_OS" = Darwin ]; then
        want="$(/usr/bin/stat -f %u:%g "$cfg/old")|$BREW_OWNER_UID:$(/usr/bin/stat -f %g "$cfg")"
        want="$want|${want#*|}|1|1|1"
    fi
    assert_eq "$OUT" "$want" "existing|new|loaded|cfg_owner lines|bad values refused"
}

test_the_identity_of_a_live_process_is_stable_and_a_dead_one_has_none() {
    seam_args || return 1
    lock_bash 'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" || exit 2
        sys_proc_stat "$$" 1 && [ "$REPLY" = "$PPID" ] || exit 3
        sys_proc_identity "$$" && a="$REPLY" && sys_proc_identity "$$" && [ "$a" = "$REPLY" ] && [[ $a == "$$:"* ]] || exit 4
        sys_proc_alive "$$" || exit 5
        true & dead=$!; wait "$dead"
        if sys_proc_identity "$dead" || sys_proc_alive "$dead"; then exit 6; fi
        if sys_is_darwin && sys_proc_stat "$$" 7; then exit 7; fi
        printf ok' "$SANDBOX/machine" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" ok "ppid, a stable identity, a dead pid has none"
}

git_bash() { lib_bash "platform/brew platform/brew_system core/common install/install install/install_system_paths install/install_system_git" "$@"; }

# ^ invariant apple_git DIR VERSION SYSCFG writes DIR/usr/bin/git, a stand-in printing VERSION and SYSCFG for var GIT_CONFIG_SYSTEM
apple_git() {
    mkdir -p -- "$1/usr/bin" || return 1
    printf '#!/bin/sh\ncase "$*" in *--version*) echo "git version %s (Apple Git-1)" ;; *GIT_CONFIG_SYSTEM*) echo "%s" ;; *) exit 1 ;; esac\n' "$2" "$3" >"$1/usr/bin/git" &&
        chmod 755 "$1/usr/bin/git" "$1/usr/bin" "$1/usr" "$1"
}

# ^ invariant both platforms, non-root under a seam root; only stand-ins run, never /usr/bin/git (design §4, the shim can prompt for the CLT)
test_the_apple_git_row_names_an_old_or_foreign_apple_git() {
    local root="$SANDBOX/apple" body
    mkdir -p -- "$root/var/db" && chmod 755 "$root" "$root/var" "$root/var/db" || return 1
    seam_args || return 1
    body='GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" || exit 7; SYS_BREW_PREFIX=/opt/hb SYS_TARGET=/opt/hb/etc/gitconfig
        sys_apple_git_row; printf "%s|%s" "$SYS_APPLE_LEVEL" "$REPLY"'
    git_bash "$body" "$root" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" "info|not installed (only the /usr/bin/git shim)" "no developer dir"
    apple_git "$root/Library/Developer/CommandLineTools" 2.37.1 x && chmod 755 "$root/Library" "$root/Library/Developer" || return 1
    git_bash "$body" "$root" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" "WARNING|2.37.1 (/usr/bin/git, Xcode and tools that call it) ignores config hooks: its commits are not scanned; use /opt/hb/bin/git" \
        "the CommandLineTools fallback, too old"
    apple_git "$SANDBOX/dev" 2.54.0 /opt/hb/etc/gitconfig && ln -s -- "$SANDBOX/dev" "$root/var/db/xcode_select_link" || return 1
    git_bash "$body" "$root" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" "ok|2.54.0: scanned through the same system config" "the selected developer dir reads the target"
    apple_git "$SANDBOX/dev" 2.54.0 /etc/gitconfig || return 1
    git_bash "$body" "$root" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" "WARNING|2.54.0 reads /etc/gitconfig, which this install does not manage" "another system config"
}

status_bash() {
    lib_bash "platform/brew platform/brew_system core/common install/install install/install_system_paths install/install_system_git inspect/status inspect/system_status" "$@"
}

# ^ invariant both platforms, seam root; the values a macOS stage 2 sets are given, the admin gid = the folder's own group (gid 80 cannot be made)
test_the_macos_status_rows_name_the_owner_the_admin_group_and_apple_git() {
    local hb="$SANDBOX/hb" body
    seam_args && mkdir -p -- "$hb" && chmod 775 "$hb" || return 1
    body='GSG_SYSTEM_TEST_ROOT="$1" HB="$2"; shift 2; sys_paths_init "$@" || exit 7
        read -r _ _ _ BREW_SYS_ADMIN_GID _ < <("$SYS_LS" -ldn -- "$HB")
        SYS_BREW_PREFIX="$HB" SYS_BREW_NAME=alice SYS_BREW_UID=501 SYS_BREW_ACK=record STATUS_SECTION="" STATUS_PROBLEMS=0 STATUS_WARNINGS=0
        sys_status_mac_rows'
    status_bash "$body" "$SANDBOX/machine" "$hb" "${SEAM_ARGS[@]}"
    assert_eq "$OUT" "  info     Homebrew owner: alice (uid 501), acknowledged by record; it can act as root through $hb
  info     admin group: $hb is writable by the admin group (accepted: admins can already use sudo)
  info     Apple Git: not installed (only the /usr/bin/git shim)" "the three macOS rows"
    chmod 755 "$hb" || return 1
    status_bash "$body" "$SANDBOX/machine" "$hb" "${SEAM_ARGS[@]}"
    assert_not_contains "$OUT" "admin group" "no group write, no row"
    local own='GSG_SYSTEM_TEST_ROOT="$1" HB="$2" TGT="$3" OWN="$4"; shift 4; sys_paths_init "$@" || exit 7
        SYS_BREW_PREFIX="$HB" SYS_BREW_NAME=alice SYS_BREW_UID="$OWN" SYS_BREW_ACK=record SYS_TARGET="$TGT" STATUS_SECTION="" STATUS_PROBLEMS=0 STATUS_WARNINGS=0
        sys_status_mac_rows' cfg="$SANDBOX/cfg-owned" other=501
    # ^ hazard a CI Mac runner is uid 501 => the file owner = the Homebrew owner and no row (#189 round 9 E3)
    if [ "$(id -u)" = 501 ]; then other=502; fi
    : >"$cfg" || return 1
    status_bash "$own" "$SANDBOX/machine" "$hb" "$cfg" "$other" "${SEAM_ARGS[@]}"
    assert_contains "$OUT" "  WARNING  config owner: $cfg is owned by uid $(id -u), not the Homebrew owner (uid $other); Homebrew cannot update it: sudo chown $other $cfg" \
        "a config the Homebrew owner does not own is named with the fix"
    status_bash "$own" "$SANDBOX/machine" "$hb" "$cfg" "$(id -u)" "${SEAM_ARGS[@]}"
    assert_not_contains "$OUT" "config owner" "the Homebrew owner's config, no row"
}

# ^ invariant both platforms, seam root; Linux reads the seam's etc/passwd, macOS the local directory node (its /etc/passwd lists no person)
test_the_unknown_account_rows_read_the_local_accounts_of_each_platform() {
    local m="$SANDBOX/machine" b="$SANDBOX/acctbin" t p me
    seam_args && mkdir -p -- "$m/etc" "$b" || return 1
    for t in timeout jq; do p="$(standin_real_path "$t")" && ln -sf -- "$p" "$b/$t" || return 1; done
    printf 'alfa:x:4501:4501::/home/alfa:/bin/sh\n' >"$m/etc/passwd" || return 1
    lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_start platform/dscl inspect/status \
inspect/system_audit" 'GSG_SYSTEM_TEST_ROOT="$1" GSG_SYSTEM_TEST_PATH="$2"; shift 2; sys_paths_init "$@" || exit 7
        STATUS_SECTION="" STATUS_PROBLEMS=0 STATUS_WARNINGS=0
        sys_snapshot_unknown "2026-01-01 00:00 UTC" " "' "$m" "$b" "${SEAM_ARGS[@]}"
    assert_rc 0 "the rows print"
    if [ "$TEST_OS" != Darwin ]; then
        assert_contains "$OUT" "WARNING  account alfa (uid 4501): unknown (not in the audit of 2026-01-01 00:00 UTC)" "the seam's passwd file"
        return 0
    fi
    me="$(id -un)" && assert_contains "$OUT" "WARNING  account $me (uid $(id -u)): unknown" "the caller's account from dscl"
    assert_not_contains "$OUT" "account alfa" "not the passwd file"
}

# ^ invariant non-root without the seam => no clean start; the CLI reaches system_main directly on both platforms
test_the_owner_flag_is_refused_on_linux_and_taken_by_four_commands_on_macos() {
    local row args rc want
    local -a argv rows=(
        "status --system --trust-homebrew-owner alice|2|git-secret-guard: --trust-homebrew-owner is for macOS"
        "install --system --trust-homebrew-owner alice|2|git-secret-guard: --trust-homebrew-owner is for macOS"
    )
    if [ "$TEST_OS" = Darwin ]; then
        rows=(
            "install --system --trust-homebrew-owner alice|1|git-secret-guard: install --system must be run as root; nothing changed"
            "uninstall --system --trust-homebrew-owner alice|1|git-secret-guard: uninstall --system must be run as root; nothing changed"
            "doctor --system --trust-homebrew-owner alice|1|git-secret-guard: doctor --system must be run as root; nothing changed"
            "update --system --trust-homebrew-owner alice|2|git-secret-guard: update --system takes no other arguments"
        )
    fi
    for row in "${rows[@]}"; do
        args="${row%%|*}" rc="${row#*|}" want="${rc#*|}" rc="${rc%%|*}"
        read -r -a argv <<<"$args"
        run_cap env -i "${GSG_ENV[@]}" bash "$GSG_PROJECT/bin/git-secret-guard" "${argv[@]}"
        assert_rc "$rc" "[$args] exit status"
        assert_eq "${ERR%%$'\n'*}" "$want" "[$args] first stderr line"
    done
}

test_the_descriptor_sweep_closes_every_descriptor_above_two() {
    paths_bash 'exec 7>/dev/null 9>/dev/null; sys_close_fds; rc=$?; s=""
        for n in 7 9 2; do if [ -e "/dev/fd/$n" ]; then s="$s open"; else s="$s closed"; fi; done; printf "%s%s" "$rc" "$s"'
    assert_eq "$OUT" "0 closed closed open" "fd 7 and 9 closed, stderr kept"
}

# ^ invariant both platforms, non-root under a seam root, read-only; the account list is getent passwd on Linux, the local node on macOS
test_the_account_source_of_each_platform_lists_root() {
    seam_args || return 1
    start_bash 'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" && sys_passwd_text && printf "%s" "$REPLY"' "$SANDBOX/machine" "${SEAM_ARGS[@]}"
    assert_rc 0 "the account source reads"
    [[ $'\n'$OUT == *$'\n'root:*:0:0:* ]] || fail "no root line with uid and gid 0"
}

# ^ invariant the fixture has plutil's JSON shape of dscl -plist . -readall /Users (probe 2026-12-19, macOS 12); every name is invented
test_the_directory_records_become_passwd_lines_with_nobody_mapped() {
    local json="$SANDBOX/users.json"
    printf '%s\n' "alfa|501|20|/Users/alfa|/bin/zsh" "bravo bravo2|502|20|/Users/bravo|/bin/bash" "nobody|-2|-2|/var/empty|/usr/bin/false" \
        "c:d|503|20|/Users/cd|/bin/zsh" "echo|504|20||/bin/zsh" |
        jq -R -n '[inputs | split("|") | {"dsAttrTypeStandard:RecordName": (.[0] | split(" ")), "dsAttrTypeStandard:UniqueID": [.[1]],
            "dsAttrTypeStandard:PrimaryGroupID": [.[2]], "dsAttrTypeStandard:NFSHomeDirectory": (if .[3] == "" then null else [.[3]] end),
            "dsAttrTypeStandard:UserShell": [.[4]]} | with_entries(select(.value != null))]' >"$json" || return 1
    dscl_bash 'sys_dscl_passwd jq <"$1"' "$json"
    assert_rc 0 "the conversion runs"
    assert_eq "$OUT" "alfa:*:501:20::/Users/alfa:/bin/zsh
bravo:*:502:20::/Users/bravo:/bin/bash
nobody:*:4294967294:4294967294::/var/empty:/usr/bin/false
?:*:bad:bad::?:?
?:*:bad:bad::?:?" "one passwd line per record"
}

# ^ invariant one row = GNU ls line | path | want | SYS_BREW_PREFIX | SYS_BREW_UID | rc and REPLY; an empty prefix = Linux, behaviour as before #189
test_the_line_judge_trusts_the_homebrew_owner_and_admin_group_only_below_the_prefix() {
    local row line p want pre uid exp
    local -a rows=(
        "drwxr-xr-x 3 501 80 96 T bin|/usr/local/bin|d|/usr/local|501|0 "
        "drwxr-xr-x 3 501 80 96 T x|/opt/x|d|/usr/local|501|1 /opt/x is owned by uid 501"
        "drwxr-xr-x 3 501 80 96 T x|/usr/localx/bin|d|/usr/local|501|1 /usr/localx/bin is owned by uid 501"
        "drwxrwxr-x 3 501 80 96 T bin|/usr/local/bin|d|/usr/local|501|0 "
        "drwxrwxr-x 3 501 20 96 T bin|/usr/local/bin|d|/usr/local|501|1 /usr/local/bin is writable by group or other"
        "drwxrwxr-x 3 0 80 96 T x|/opt/x|d|/usr/local|501|1 /opt/x is writable by group or other"
        "drwxr-xrwx 3 501 80 96 T bin|/usr/local/bin|d|/usr/local|501|1 /usr/local/bin is writable by group or other"
        "drwxr-xr-x+ 3 501 80 96 T bin|/usr/local/bin|d|/usr/local|501|1 /usr/local/bin has an ACL"
        "drwxr-xr-x 3 501 80 96 T bin|/usr/local/bin|d|||1 /usr/local/bin is owned by uid 501"
        "drwxrwxr-x 3 0 80 96 T bin|/usr/local/bin|d|||1 /usr/local/bin is writable by group or other"
        "-rw-r--r-- 1 0 0 10 T f|/etc/f|f|||0 "
    )
    for row in "${rows[@]}"; do
        IFS='|' read -r line p want pre uid exp <<<"$row"
        paths_bash 'SYS_TRUSTED_UIDS=(0) SYS_BREW_PREFIX="$4" SYS_BREW_UID="$5" REPLY=""; sys_ls_line_ok "$1" "$2" "$3"; printf "%s %s" "$?" "$REPLY"' \
            "$line" "$p" "$want" "$pre" "$uid"
        assert_eq "$OUT" "$exp" "[$row]"
    done
}

test_the_owner_flag_is_read_as_data_from_the_arguments() {
    local row args want
    local -a rows=(
        "install --system|0|"
        "install --system --trust-homebrew-owner alice|0|alice"
        "status --trust-homebrew-owner bob --system|0|bob"
        "install --system --trust-homebrew-owner|2|"
        "install --system --trust-homebrew-owner -x|2|"
        "install --system --trust-homebrew-owner a/b|2|"
        "install --system --trust-homebrew-owner alice --trust-homebrew-owner bob|2|"
    )
    for row in "${rows[@]}"; do
        args="${row%%|*}" want="${row#*|}"
        # shellcheck disable=SC2086 # the row's words are the arguments
        brew_bash 'brew_system_flag "$@"; printf "%s|%s" "$?" "$BREW_SYS_FLAG"' $args
        assert_eq "$OUT" "$want" "[$args]"
    done
}

test_an_ls_line_of_either_ls_gives_its_mode_owner_and_group() {
    local row line want
    local -a rows=(
        "drwxr-xr-x  5 0  0  160 Dec 18 20:45 /x|drwxr-xr-x 0 0"
        "drwxrwxr-x@ 12 501  80  384 Dec 18 20:45 /usr/local/bin|drwxrwxr-x@ 501 80"
        "-rw-r--r-- 1 501 80 12 T /usr/local/etc/gitconfig|-rw-r--r-- 501 80"
        "lrwxr-xr-x+  1 501  80  33 Dec 18 20:45 /usr/local/bin/git -> ../Cellar/git|lrwxr-xr-x+ 501 80"
    )
    for row in "${rows[@]}"; do
        line="${row%%|*}" want="${row#*|}"
        brew_bash 'brew_system_ls_fields "$1" && printf "%s %s %s" "$BREW_SYS_LS_MODE" "$BREW_SYS_LS_UID" "$BREW_SYS_LS_GID"' "$line"
        assert_eq "$OUT" "$want" "[$line]"
    done
    brew_bash 'brew_system_ls_fields "$1"' "garbage"
    assert_rc 1 "a line of no ls shape"
}

# ^ invariant one row = the record body after the magic line ("" = magic alone), the rc and "uid name prefix" read
test_the_owner_record_is_read_bounded_with_known_keys_only() {
    local row body want rec="$SANDBOX/brew-owner"
    local -a rows=(
        'uid=501\nname=alice\nprefix=/usr/local\nacknowledged=2026-12-18T20:00:00Z|0|501 alice /usr/local'
        'name=alice\nuid=501\nprefix=/opt/homebrew\nacknowledged=2026-12-18T20:00:00Z|0|501 alice /opt/homebrew'
        'uid=501\nname=alice\nprefix=/usr/local|1|'
        'uid=501\nuid=502\nname=alice\nprefix=/usr/local\nacknowledged=2026-12-18T20:00:00Z|1|'
        'uid=501\nname=alice\nprefix=/usr/local\nacknowledged=2026-12-18T20:00:00Z\nextra=1|1|'
        'uid=x\nname=alice\nprefix=/usr/local\nacknowledged=2026-12-18T20:00:00Z|1|'
        'uid=501\nname=a b\nprefix=/usr/local\nacknowledged=2026-12-18T20:00:00Z|1|'
        'uid=501\nname=alice\nprefix=usr\nacknowledged=2026-12-18T20:00:00Z|1|'
        'uid=1\nuid=1\nuid=1\nuid=1\nuid=1\nuid=1\nuid=1\nuid=1\nuid=1|1|'
    )
    for row in "${rows[@]}"; do
        body="${row%%|*}" want="${row#*|}"
        printf 'git-secret-guard system brew-owner 1\n%b\n' "$body" >"$rec" || return 1
        brew_bash 'brew_system_record_read "$1"; rc=$?; printf "%s|" "$rc"; if [ "$rc" -eq 0 ]; then printf "%s %s %s" "$BREW_SYS_REC_UID" "$BREW_SYS_REC_NAME" "$BREW_SYS_REC_PREFIX"; fi' "$rec"
        assert_eq "$OUT" "$want" "[$body]"
    done
    printf 'another magic\nuid=501\n' >"$rec" || return 1
    brew_bash 'brew_system_record_read "$1"' "$rec"
    assert_rc 1 "a foreign magic line"
}

test_the_owner_record_written_is_the_one_read_back_mode_600() {
    local rec="$SANDBOX/owner-rec" row u n p s before
    brew_bash 'brew_system_record_write "$1" 501 alice /usr/local 2026-12-19T10:00:00Z && brew_system_record_read "$1"
        printf "%s|%s %s %s" "$?" "$BREW_SYS_REC_UID" "$BREW_SYS_REC_NAME" "$BREW_SYS_REC_PREFIX"' "$rec"
    assert_eq "$OUT" "0|501 alice /usr/local" "written, then read back"
    assert_empty "$(find "$rec" ! -perm 600)" "mode 600"
    before="$(cat -- "$rec")" || return 1
    for row in "x|alice|/usr/local|2026-12-19T10:00:00Z" "501|a b|/usr/local|2026-12-19T10:00:00Z" "501|alice|rel|2026-12-19T10:00:00Z" \
        "501|alice|/usr/local|yesterday"; do
        IFS='|' read -r u n p s <<<"$row"
        brew_bash 'brew_system_record_write "$@"' "$rec" "$u" "$n" "$p" "$s"
        assert_rc 1 "[$row] refused"
    done
    assert_eq "$(cat -- "$rec")" "$before" "a refused value leaves the record as it was"
}

# ^ invariant one row = actual uid, flag name, flag uid, record uid, record prefix, prefix => rc and the acknowledgement source
test_the_owner_verdict_needs_the_flag_or_an_equal_record() {
    local row a want
    local -a rows=(
        "501|alice|501|||/usr/local|0 flag"
        "501|bob|502|||/usr/local|2 "
        "501||||||2 "
        "501|||501|/usr/local|/usr/local|0 record"
        "502|||501|/usr/local|/usr/local|2 "
        "501|||501|/opt/homebrew|/usr/local|2 "
        "502|carol|502|501|/usr/local|/usr/local|0 flag"
    )
    for row in "${rows[@]}"; do
        a="${row%|*}" want="${row##*|}"
        brew_bash 'IFS="|" read -r au fn fu ru rp p <<<"$1"; brew_system_decide "$au" "$fn" "$fu" "$ru" "$rp" "$p"; printf "%s %s" "$?" "$BREW_SYS_ACK"' "$a"
        assert_eq "$OUT" "$want" "[$a]"
    done
}

test_the_trusted_path_of_a_prefix_lists_gnu_tools_before_the_system_folders() {
    brew_bash 'brew_system_dirs /opt/homebrew && printf "%s" "$BREW_SYS_PATH"'
    assert_eq "$OUT" "/opt/homebrew/opt/coreutils/libexec/gnubin:/opt/homebrew/opt/findutils/libexec/gnubin:/opt/homebrew/opt/util-linux/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
}

test_a_missing_formula_is_named_in_install_order() {
    local p="$SANDBOX/brew" f
    mkdir -p -- "$p/bin" "$p/opt/coreutils/libexec/gnubin" "$p/opt/util-linux/bin" "$p/opt/findutils/libexec/gnubin" || return 1
    for f in bin/bash opt/util-linux/bin/setsid; do
        printf '#!/bin/sh\n' >"$p/$f" && chmod 755 "$p/$f" || return 1
    done
    brew_bash 'BREW_SYS_PREFIX="$1"; brew_system_missing; printf "%s" "$REPLY"' "$p"
    assert_eq "$OUT" "coreutils jq findutils git" "the absent formulae in install order"
    for f in opt/coreutils/libexec/gnubin/timeout bin/jq opt/findutils/libexec/gnubin/find bin/git; do
        printf '#!/bin/sh\n' >"$p/$f" && chmod 755 "$p/$f" || return 1
    done
    brew_bash 'BREW_SYS_PREFIX="$1"; brew_system_missing; printf "[%s]" "$REPLY"' "$p"
    assert_eq "$OUT" "[]" "nothing is missing"
}

# ^ invariant judge_entry FILE PREFIX OWNER-UID sets OUT = "rc|REPLY" of brew_system_entry_ok FILE x with the given prefix and owner uid
judge_entry() {
    local file="$1" prefix="$2" owner_uid="$3"
    brew_bash 'BREW_SYS_PREFIX="$2" BREW_SYS_UID="$3"; brew_system_entry_ok "$1" x; printf "%s|%s" "$?" "$REPLY"' "$file" "$prefix" "$owner_uid"
}

# ^ invariant macOS only; BSD ls -e and the SIP readlink exist there alone; the sandbox belongs to the test account, never to root
test_the_bsd_judge_accepts_the_owner_only_below_the_prefix() {
    local d="$SANDBOX/prefix" tool
    [ "$TEST_OS" = Darwin ] || skip_test "BSD ls -e is macOS only"
    tool="$d/bin/tool"
    mkdir -p -- "$d/bin" && printf '#!/bin/sh\n' >"$tool" && chmod 755 "$tool" "$d" "$d/bin" || return 1
    judge_entry "$tool" "$d" ""
    assert_eq "${OUT%%|*}" 1 "the owner is refused without an acknowledged uid"
    judge_entry "$tool" "$d" "$EUID"
    assert_eq "$OUT" "0|" "the acknowledged owner is accepted below the prefix"
    judge_entry "$tool" "$SANDBOX/elsewhere" "$EUID"
    assert_eq "${OUT%%|*}" 1 "the acknowledged owner is refused when the prefix does not hold the file"
    chmod g+w "$tool" || return 1
    judge_entry "$tool" "$d" "$EUID"
    if [ "$(/usr/bin/stat -f %g "$tool")" = 80 ]; then
        assert_eq "$OUT" "0|" "admin group write below the prefix"
    else
        assert_contains "$OUT" "writable by group" "another group's write"
    fi
    chmod g-w "$tool" && /bin/chmod +a "everyone deny writeextattr" "$tool" || return 1
    judge_entry "$tool" "$d" "$EUID"
    assert_eq "$OUT" "1|$tool has an ACL" "an ACL entry is refused"
    brew_bash 'brew_system_path_ok /usr/bin/true x && printf "%s" "$REPLY"'
    assert_eq "$OUT" /usr/bin/true "a SIP program passes the walk from /"
}

# ^ invariant macOS only, read-only; the real Homebrew prefix is judged, the record lives below a seam root of the test account
test_the_owner_check_takes_the_flag_of_the_owner_or_a_protected_record() {
    local root="$SANDBOX/root" rec
    brew_facts "dscl and BSD stat are macOS only"
    rec="$root/private/var/db/git-secret-guard/brew-owner"
    mkdir -p -- "${rec%/*}" && chmod 755 "$root" "$root/private" "$root/private/var" "$root/private/var/db" "${rec%/*}" || return 1
    local body='GSG_SYSTEM_TEST_ROOT="$1" BREW_SYS_PREFIX="$2"; shift 2; brew_system_owner_check "$GSG_SYSTEM_TEST_ROOT" "$@"; printf "%s|%s|%s|%s" "$?" "$BREW_SYS_ACK" "$BREW_SYS_NAME" "$REPLY"'
    brew_bash "$body" "$root" "$BREW_PREFIX"
    assert_eq "${OUT%%|*}" 2 "no record and no flag refuses"
    assert_contains "$OUT" "needs --trust-homebrew-owner <account>" "the refusal names the flag"
    brew_bash "$body" "$root" "$BREW_PREFIX" --trust-homebrew-owner "$BREW_OWNER"
    assert_eq "${OUT%|*}" "0|flag|$BREW_OWNER" "the flag of the real owner"
    brew_bash "$body" "$root" "$BREW_PREFIX" --trust-homebrew-owner daemon
    assert_eq "${OUT%%|*}" 2 "the flag of another account refuses"
    assert_contains "$OUT" "needs --trust-homebrew-owner <account>" "the refusal of another account names the flag"
    brew_bash "$body" "$root" "$BREW_PREFIX" --trust-homebrew-owner nobody
    assert_eq "${OUT%%|*}" 2 "nobody (UniqueID -2) refuses"
    assert_contains "$OUT" "needs --trust-homebrew-owner <account>" "the refusal of nobody names the flag"
    assert_not_contains "$OUT" "no local account" "nobody is a local account of another uid, not an unknown one"
    printf 'git-secret-guard system brew-owner 1\nuid=%s\nname=%s\nprefix=%s\nacknowledged=2026-12-18T20:00:00Z\n' \
        "$BREW_OWNER_UID" "$BREW_OWNER" "$BREW_PREFIX" >"$rec" && chmod 644 "$rec" || return 1
    brew_bash "$body" "$root" "$BREW_PREFIX"
    assert_eq "${OUT%%|*}" 1 "a readable record is a machine problem"
    assert_contains "$OUT" "is not mode 600" "a readable record is named"
    chmod 600 "$rec" || return 1
    brew_bash "$body" "$root" "$BREW_PREFIX"
    assert_eq "${OUT%|*}" "0|record|$BREW_OWNER" "a protected record of the real owner"
}

# ^ invariant macOS only, non-root under a seam root; the probe prints named values only, never the environment
test_the_stage_one_exec_starts_the_homebrew_bash_clean_or_refuses_before_it() {
    local root="$SANDBOX/root-stage1" probe="$SANDBOX/probe.sh" prefix
    brew_facts "the stage-1 start is macOS only"
    prefix="$BREW_PREFIX"
    mkdir -p -- "$root" || return 1
    printf '%s\n' 'printf "%s|%s|%s|%s|%s|%s" "$GSG_SYSTEM_CLEAN" "$PATH" "$HOME" "${BASH_VERSINFO[0]}" "$PWD" "$*"' >"$probe" || return 1
    local body='GSG_NAME=git-secret-guard GSG_SYSTEM_TEST_ROOT="$1"; export GSG_SYSTEM_TEST_ROOT; shift; brew_system_reexec "$@"' missing
    brew_bash 'brew_system_prefix && brew_system_missing && printf "%s" "$REPLY"'
    missing="$OUT"
    brew_bash "$body" "$root" "$probe" install --system --trust-homebrew-owner "$BREW_OWNER"
    if [ -n "$missing" ]; then
        assert_rc 1 "a missing formula refuses"
        assert_contains "$ERR" "as $BREW_OWNER: brew install $missing; nothing changed" "the missing formulae are named for the owner"
        assert_empty "$OUT" "the probe never ran"
        return 0
    fi
    assert_rc 0 "the probe ran"
    local want_path="$prefix/opt/coreutils/libexec/gnubin:$prefix/opt/findutils/libexec/gnubin:$prefix/opt/util-linux/bin:$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    assert_eq "${OUT%|*}" "1|$want_path|$root/private/var/db/git-secret-guard/home|5|/" "the clean start of the Homebrew bash"
    assert_eq "${OUT##*|}" "install --system --trust-homebrew-owner $BREW_OWNER" "the arguments are kept"
    brew_bash "$body" "$root" "$probe" install --system
    assert_rc 2 "no acknowledgement refuses"
    assert_contains "$ERR" "needs --trust-homebrew-owner <account>" "the refusal names the flag"
    assert_empty "$OUT" "the probe never ran"
}

# ^ invariant macOS only, non-root; the tree is a go-w copy in the sandbox, the home above it is skipped by the seam (its default ACL)
test_the_cli_reaches_the_stage_one_verdict_through_the_system_bash() {
    local src="$SANDBOX/src" missing
    [ "$TEST_OS" = Darwin ] || skip_test "the stage-1 start is macOS only"
    brew_bash 'brew_system_prefix || exit 3; brew_system_missing; printf "%s" "$REPLY"'
    if [ "$RC" -eq 3 ]; then skip_test "no Homebrew Git prefix"; fi
    missing="$OUT"
    mkdir -p -- "$src" "$SANDBOX/machine" && cp -R -- "$GSG_PROJECT/hooks" "$GSG_PROJECT/lib" "$GSG_PROJECT/bin" "$GSG_PROJECT/tools.lock" "$GSG_PROJECT/VERSION" "$src/" &&
        chmod -R go-w -- "$src" "$SANDBOX/machine" || return 1
    run_cap env -i HOME="$SANDBOX/home" PATH="$TEST_BASE_PATH" GSG_SYSTEM_TEST_ROOT="$SANDBOX/machine" bash "$src/bin/git-secret-guard" status --system
    if [ -n "$missing" ]; then
        assert_rc 1 "a missing formula refuses at stage 1"
        assert_contains "$ERR" "brew install $missing; nothing changed" "the missing formulae are named"
    else
        assert_rc 2 "no acknowledgement refuses at stage 1"
        assert_contains "$ERR" "needs --trust-homebrew-owner <account>" "the refusal names the flag"
    fi
    assert_empty "$OUT" "nothing on stdout"
}

# ^ invariant macOS only, non-root under a seam root; sys_paths_init reads the real prefix; the judged bash is the one program it runs there
test_the_macos_paths_come_from_the_acknowledged_prefix() {
    local root="$SANDBOX/machine" prefix g
    brew_facts "the macOS paths are macOS only"
    prefix="$BREW_PREFIX" g="$BREW_PREFIX/opt/coreutils/libexec/gnubin"
    mkdir -p -- "$root" || return 1
    local body='GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@"; rc=$?; sys_paths_init; printf "%s|" "$rc" "$SYS_VAR" "$SYS_OPT" "$SYS_UNIT_DIR" "$SYS_LS" "$SYS_READLINK" "${SYS_BASH_CANDS[*]}" "$SYS_BREW_PREFIX" "$SYS_BREW_UID" "$SYS_BREW_ACK" "$SYS_HOME" "$SYS_START_PATH" "$SYS_FAPOLICYD_FIFO"'
    paths_bash "$body" "$root" install --system --trust-homebrew-owner "$BREW_OWNER"
    assert_eq "$OUT" "0|$root/private/var/db/git-secret-guard|$root/opt/git-secret-guard|$root/Library/LaunchDaemons|$g/ls|$g/readlink|$prefix/bin/bash|$prefix|$BREW_OWNER_UID|flag|$root/private/var/db/git-secret-guard/home|$g:$prefix/opt/findutils/libexec/gnubin:$prefix/opt/util-linux/bin:$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin||" \
        "the macOS paths, reused by a second call"
    paths_bash 'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" 2>/dev/null; printf "%s" "$?"' "$root" status --system
    assert_eq "$OUT" 2 "no acknowledgement refuses"
}

# ^ invariant macOS only, non-root without the seam (an ordinary account's status --system); the 0700 record is out of its reach (review F1)
test_an_ordinary_account_reads_the_prefix_owner_unacknowledged() {
    brew_facts "the owner view of an ordinary account is macOS only"
    [ "$EUID" -ne 0 ] || skip_test "an ordinary account's view needs a non-root run"
    paths_bash 'sys_paths_init "$@"; printf "%s|" "$?" "$SYS_BREW_UID" "$SYS_BREW_ACK" "$SYS_VAR"' status --system
    assert_eq "$OUT" "0|$BREW_OWNER_UID||/private/var/db/git-secret-guard|" "the prefix owner, unacknowledged, and the machine paths"
    status_bash 'sys_paths_init "$@" || exit 7; SYS_TARGET="" STATUS_SECTION="" STATUS_PROBLEMS=0 STATUS_WARNINGS=0; sys_status_mac_rows' status --system
    assert_contains "$OUT" "  info     Homebrew owner: $BREW_OWNER (uid $BREW_OWNER_UID), not acknowledged by this account (a read-only view); it can act as root through $BREW_PREFIX" \
        "the owner row says the view is not an acknowledgement"
}

# ^ invariant macOS only, read-only; the real local node through the prefix's timeout and jq
test_the_local_directory_node_lists_root_and_nobody() {
    local t j
    brew_facts "dscl is macOS only"
    t="$BREW_PREFIX/opt/coreutils/libexec/gnubin/timeout" j="$BREW_PREFIX/bin/jq"
    [ -x "$t" ] && [ -x "$j" ] || skip_test "no Homebrew timeout and jq at $BREW_PREFIX"
    dscl_bash 'sys_accounts_read "$1" "$2"' "$t" "$j"
    assert_rc 0 "the local node reads"
    assert_contains "$OUT" $'\n''root:*:0:0::/var/root:' "root is listed"
    assert_contains "$OUT" "nobody:*:4294967294:4294967294::/var/empty:/usr/bin/false" "nobody is mapped"
    dscl_bash 'sys_dscl_ids "$1" nobody && printf "%s|" "$REPLY"; sys_dscl_ids "$1" gsg-no-such-account-189; printf "%s" "$?"' "$t"
    assert_eq "$OUT" "4294967294 4294967294|1" "nobody's ids mapped, an unknown account refused"
    dscl_bash 'sys_dscl_extra_nodes "$1"; rc=$?; printf "%s|%s" "$rc" "$REPLY"' "$t"
    case "$OUT" in
        "1|") ;;
        0\|?*) ;;
        *) fail "the search policy is read: [$OUT]" ;;
    esac
}

# ^ external Homebrew git init on an APFS volume adds core.ignorecase and core.precomposeunicode = true (manual test r3, D2); Linux git adds neither
test_the_checkout_config_takes_the_two_macos_git_init_keys_on_macos_only() {
    local co="$SANDBOX/co" url=https://example.invalid/g.git body
    mkdir -p -- "$co/.git" "$co-false/.git" || return 1
    printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = false\n\tlogallrefupdates = true\n\tignorecase = %s\n\tprecomposeunicode = true
[remote "origin"]\n\turl = %s\n\tfetch = +refs/heads/main:refs/remotes/origin/main\n[branch "main"]\n\tremote = origin\n\tmerge = refs/heads/main\n' \
        true "$url" >"$co/.git/config" || return 1
    sed 's/ignorecase = true/ignorecase = false/' "$co/.git/config" >"$co-false/.git/config" || return 1
    body='for c in "$1" "$1-false"; do if sys_checkout_config_ok "$c" "$2"; then echo ok; else echo "no ${REPLY#"$c/"}"; fi; done'
    lib_bash "core/common install/install_system_paths autoupdate/sysupdate_checkout" "$body" "$co" "$url"
    if [ "$TEST_OS" = Darwin ]; then
        assert_eq "$OUT" "ok
no .git/config line 6 is outside the allowlist" "macOS: the two keys with git's own value pass; any other value refuses"
    else
        assert_eq "$OUT" "no .git/config line 6 is outside the allowlist
no .git/config line 6 is outside the allowlist" "Linux: git never writes them, so both refuse"
    fi
}

# ^ invariant the check runs as sys_gen_exec_check runs it (env -i PATH=/usr/bin:/bin) with GNUBIN_DIR of the settings first, as the hook (D3)
test_the_generation_check_puts_gnubin_dir_first_as_the_hook_does() {
    local s="$SANDBOX/gencheck" t sum
    rm -rf -- "$s" && mkdir -p -- "$s/lib/core" "$s/lib/install" "$s/lib/scan" "$s/bin" "$s/gnu" || return 1
    cp -- "$GSG_PROJECT/lib/core/common.sh" "$s/lib/core/" && cp -- "$GSG_PROJECT/lib/install/install_system_check.sh" "$s/lib/install/" || return 1
    printf 'rule\n' >"$s/lib/scan/betterleaks-rule.toml" && sum="$(printf 'rule\n' | sha256sum)" || return 1
    for t in jq trufflehog betterleaks setsid taskkill timeout; do printf '#!/bin/sh\nexit 0\n' >"$s/bin/$t" && chmod 755 "$s/bin/$t" || return 1; done
    printf '#!/bin/sh\n: >"%s/used"\necho "%s  -"\n' "$s" "${sum%% *}" >"$s/gnu/sha256sum" && chmod 755 "$s/gnu/sha256sum" || return 1
    for t in gnu "$s/gnu"; do
        rm -f -- "$s/used"
        printf 'JQ_BIN=%q\nTRUFFLEHOG_BIN=%q\nBETTERLEAKS_BIN=%q\nSETSID_BIN=%q\nTASKKILL_BIN=%q\nTIMEOUT_BIN=%q\nBETTERLEAKS_RULE_SHA256=%q\nGNUBIN_DIR=%q\n' "$s/bin/jq" \
            "$s/bin/trufflehog" "$s/bin/betterleaks" "$s/bin/setsid" "$s/bin/taskkill" "$s/bin/timeout" "${sum%% *}" "$t" >"$s/settings" || return 1
        run_cap env -i PATH=/usr/bin:/bin HOME=/ LC_ALL=C "$BASH" --norc --noprofile "$s/lib/install/install_system_check.sh" "$s"
        if [ "$t" = gnu ]; then
            assert_rc 1 "a relative GNUBIN_DIR fails the check"
            assert_eq "$OUT" "fail"$'\t'"$s/settings"$'\t'"2" "named by the settings file, as the hook blocks it"
        else
            assert_rc 0 "the check passes"
            assert_eq "$OUT" ok "with GNUBIN_DIR first"
            assert_file "$s/used" "the sha256sum of GNUBIN_DIR hashed the rule file, not one from /usr/bin"
        fi
    done
}

# ^ invariant the generation's GNUBIN_DIR = the protected coreutils gnubin of the Homebrew prefix on macOS, none on Linux (manual test r3 item R)
test_the_generation_gnubin_dir_is_the_coreutils_gnubin_on_macos_only() {
    seam_args || return 1
    paths_bash 'GSG_SYSTEM_TEST_ROOT="$1"; shift; sys_paths_init "$@" || exit 7; sys_gnubin_dir || exit 8; printf "[%s]\n" "$REPLY"' "$SANDBOX/machine" "${SEAM_ARGS[@]}"
    assert_rc 0 "found"
    if [ "$TEST_OS" = Darwin ]; then
        assert_eq "$OUT" "[$BREW_PREFIX/opt/coreutils/libexec/gnubin]" "macOS: the coreutils gnubin"
    else
        assert_eq "$OUT" "[]" "Linux: none (GNU tools are the system's own)"
    fi
}

# ^ invariant a rule file the check cannot hash names GNUBIN_DIR, never a noexec or allowlist cause (manual test r3, D3 printed a wrong cause)
test_a_rule_file_the_generation_cannot_hash_is_named_as_such_not_as_an_exec_block() {
    local ss=/usr/bin/setsid to=/usr/bin/timeout c="$SANDBOX/rel/g/share/lib/install"
    if [ "$TEST_OS" = Darwin ]; then brew_facts "no Homebrew" && ss="$BREW_PREFIX/opt/util-linux/bin/setsid" to="$BREW_PREFIX/opt/coreutils/libexec/gnubin/timeout"; fi
    [ -x "$ss" ] && [ -x "$to" ] || skip_test "no setsid or timeout"
    mkdir -p -- "$c" "$SANDBOX/machine" || return 1
    # shellcheck disable=SC2016 # expanded by the check script
    printf '%s\n' 'printf "fail\t%s\t1\n" "$1/lib/scan/betterleaks-rule.toml"; exit 1' >"$c/install_system_check.sh" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    lib_bash "core/common install/install_system_paths install/install_system_gen" 'GSG_SYSTEM_TEST_ROOT="$1/machine" SYS_RELEASES="$1/rel" GSG_STAGE="$1"
        SYS_EXEC_SETSID="$2" INSTALL_TIMEOUT_BIN="$3" SYS_EXEC_ENV=/usr/bin/env SYS_BASH="$BASH"; sys_gen_exec_check g' "$SANDBOX" "$ss" "$to"
    assert_rc 1 "the check fails"
    assert_contains "$ERR" "an ordinary account cannot hash its rule file $SANDBOX/rel/g/share/lib/scan/betterleaks-rule.toml" "names the rule file"
    assert_contains "$ERR" "GNUBIN_DIR" "names the sha256sum folder of the settings"
    assert_not_contains "$ERR" "blocked:" "no exec-block cause"
}

# ^ invariant #190 r7; a dying check prints its own error (stderr joins stdout) => the refusal shows it; only silence gets the exec-block hint
test_an_unnamed_check_failure_shows_its_own_line_and_only_silence_gets_the_exec_block_hint() {
    local ss=/usr/bin/setsid to=/usr/bin/timeout c="$SANDBOX/rel/g/share/lib"
    if [ "$TEST_OS" = Darwin ]; then brew_facts "no Homebrew" && ss="$BREW_PREFIX/opt/util-linux/bin/setsid" to="$BREW_PREFIX/opt/coreutils/libexec/gnubin/timeout"; fi
    [ -x "$ss" ] && [ -x "$to" ] || skip_test "no setsid or timeout"
    mkdir -p -- "$c/install" "$c/core" "$SANDBOX/machine" && cp -- "$GSG_PROJECT/lib/install/install_system_check.sh" "$c/install/" || return 1
    # shellcheck disable=SC2016 # expanded by the check script under set -u
    printf '%s\n' ': "$GSG_R7_UNSET"' >"$c/core/common.sh" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    local body='GSG_SYSTEM_TEST_ROOT="$1/machine" SYS_RELEASES="$1/rel" GSG_STAGE="$1"
        SYS_EXEC_SETSID="$2" INSTALL_TIMEOUT_BIN="$3" SYS_EXEC_ENV=/usr/bin/env SYS_BASH="$BASH"; sys_gen_exec_check g'
    lib_bash "core/common install/install_system_paths install/install_system_gen" "$body" "$SANDBOX" "$ss" "$to"
    assert_rc 1 "a check that dies fails"
    assert_contains "$ERR" "the execution check of generation g failed (status 1)" "names the status"
    assert_contains "$ERR" "GSG_R7_UNSET: unbound variable" "shows the check's own error"
    assert_not_contains "$ERR" "blocked:" "no exec-block cause for an error the check printed"
    printf 'exit 1\n' >"$c/install/install_system_check.sh" || return 1
    lib_bash "core/common install/install_system_paths install/install_system_gen" "$body" "$SANDBOX" "$ss" "$to"
    assert_rc 1 "a silent check fails"
    assert_contains "$ERR" "the execution check of generation g failed (status 1) and printed nothing" "says it printed nothing"
    assert_contains "$ERR" "blocked:" "silence keeps the exec-block cause"
    printf '%s\n' "printf 'fail\\tsetsid\\t127\\n'; printf 'a\\aB\\n'; exit 1" >"$c/install/install_system_check.sh" || return 1
    lib_bash "core/common install/install_system_paths install/install_system_gen" "$body" "$SANDBOX" "$ss" "$to"
    assert_contains "$ERR" "failed (status 1): fail setsid 127; a?B" "a TAB reads as a space, another control character as ?"
}

# ^ invariant #189 D5; the test PATH puts the platform's own chown first (BSD /usr/sbin/chown on macOS, the one a root install runs)
test_the_config_give_back_runs_the_platform_chown_and_refuses_a_relative_file() {
    local f="$SANDBOX/machine/cfg-give"
    seam_args && : >"$f" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    lib_bash "platform/brew platform/brew_system core/common install/install_system_paths install/install_system_lock install/install_system_config" \
        'GSG_SYSTEM_TEST_ROOT="$1" GSG_SYSTEM_TEST_PATH=/usr/sbin:/usr/bin:/bin F="$2"; shift 2; sys_paths_init "$@" || exit 7
        sys_find_tool chown && printf "%s\n" "$REPLY"
        SYS_TARGET="$F" SYS_CFG_OWNER="$(id -u):$(id -g)"
        sys_cfg_chown "$F"; printf "rc%s\n" "$?"
        cd -- "${F%/*}" && SYS_TARGET="${F##*/}" && sys_cfg_chown "$SYS_TARGET"; printf "rc%s\n" "$?"' "$SANDBOX/machine" "$f" "${SEAM_ARGS[@]}"
    if [ "$TEST_OS" = Darwin ]; then assert_eq "${OUT%%$'\n'*}" /usr/sbin/chown "macOS: BSD chown, as a root install runs it"; fi
    assert_eq "${OUT#*$'\n'}" "rc0
rc1" "the absolute target is given back; a relative one is refused"
    assert_not_contains "$ERR" "chown: --" "no -- read as a file name"
}

# ^ invariant #189 D7; status --system reads no per-user state => the LaunchAgent row is never asked there; Linux takes the macOS branch by override
test_the_system_tools_rows_read_no_per_user_state() {
    local to
    to="$(standin_real_path timeout)" && mkdir -p -- "$SANDBOX/rel/g/share" && printf 'TIMEOUT_BIN=%s\n' "$to" >"$SANDBOX/rel/g/share/settings" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    lib_bash "platform/brew platform/brew_system core/common install/tools install/install install/install_system_paths inspect/status inspect/system_status" \
        'set -u; GSG_ROOT="$p" SYS_RELEASES="$1" STATUS_SECTION="" STATUS_PROBLEMS=0 STATUS_WARNINGS=0
        if ! brew_is_macos; then brew_is_macos() { return 0; }; fi
        sys_status_tools g' "$SANDBOX/rel"
    assert_rc 0 "the tools rows end"
    assert_not_contains "$ERR" "unbound variable" "no per-user state variable is read"
    assert_not_contains "$OUT" "launchctl" "no LaunchAgent row in the system view"
    assert_contains "$OUT" "timeout: $to" "the rows of the generation's settings"
}

run_file_tests
