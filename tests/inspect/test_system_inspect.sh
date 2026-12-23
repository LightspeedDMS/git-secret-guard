#!/usr/bin/env bash
# ^ invariant status --system and the plain status, doctor and install views of an account the system install of #87 covers
# ^ perf one install --system per file; one CLI run per view proves the wiring, every other row runs the view functions in one shell
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"

# ^ invariant sys_inspect_bash BODY ARGS... runs BODY with every CLI library loaded, GSG_GIT set, no main; the child shifts its 2 => BODY's $1 = ARGS[0]
# ^ coupled bin/git-secret-guard; its one "for lib in" line is the list read here
sys_inspect_bash() {
    # shellcheck disable=SC2016 # expanded by the child bash
    local prefix='p="$1" && GSG_GIT="$2" && shift 2 && list="$(sed -n "s/^for lib in \(.*\); do$/\1/p" "$p/bin/git-secret-guard")" &&
        [ -n "$list" ] && source "$p/lib/platform/brew.sh" || exit 9
        for lib in $list; do source "$p/lib/$lib.sh" || exit 9; done
        LIBROOT="$p/lib" GSG_ROOT="$p"; paths_init || exit 9
        '
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" /usr/bin/bash -c "$prefix$1" _ "$GSG_PROJECT" "$GIT" "${@:2}"
}

row() { printf '  %-8s %s' "$1" "$2"; }

# ^ invariant writes a pending uninstall stopped after planned, as sys_pending_save of lib/install/install_system_lock.sh writes it
sys_plant_pending() {
    (umask 077 && printf '%s\n' "git-secret-guard system pending 1" op=uninstall "target=$SYS_TARGET" target_existed=no target_identity= previous= \
        proposed= command= previous_command= phases=planned >"$SYS_VAR/pending")
}

# ^ invariant D1; sys_view_status_system ID VER; the seam's root view healthy, broken (pending, foreign command, missing event) and restored
sys_view_status_system() {
    local id="$1" share="$SYS_OPT/releases/$1/share" r
    gsgsys status --system
    assert_rc 0 "D1: a healthy system install"
    for r in "ok|git: $SYS_GITBIN/git" "ok|system config: $SYS_TARGET" "ok|event pre-commit: effective" "ok|event commit-msg: effective" \
        "ok|command: ours, generation $id" "ok|generation: $id ($share, protected)" "info|CLI: $share/bin/git-secret-guard" \
        "info|installed: version $2, generation $id" "info|auto-update: off (install --system --auto-update turns it on)"; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "D1 row ${r#*|}"
    done
    assert_contains "$OUT" "summary: 0 problems" "D1: no problem"
    # ^ invariant E3 rides on D1; the run above lists a gap and an unknown account => its asserted rc 0 = account rows never change the exit status
    for r in "info|accounts: last audit " "ok|account carol (uid 1003): complete, no gap (audit " "WARNING|account bob (uid 1002): known gap (audit " \
        "WARNING|account eve (uid 1005): unknown (not in the audit of "; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "E3 row ${r#*|}"
    done
    assert_contains "${OUT%%tools:*}" "$(row info "installed: version $2, generation $id")" "MD4: the machine records come before the tools section"
    cp -- "$SYS_TARGET" "$SANDBOX/target.keep" && sys_plant_pending && chmod o+w -- "${share%/share}/libexec/betterleaks" || return 1
    sys_cfg --replace-all hook.git-secret-guard.command /bin/true && sys_cfg --unset hook.git-secret-guard.event commit-msg || return 1
    sys_inspect_bash 'GSG_SYSTEM_MODE=1 && system_status_run'
    assert_rc 1 "D1: a broken system install"
    for r in "event commit-msg: MISSING (" "command: MISMATCH (foreign" \
        "pending: pending recovery: uninstall stopped after planned; the live command names no generation; run install --system or uninstall --system"; do
        assert_contains "$OUT" "$(row PROBLEM "$r")" "D1 PROBLEM $r"
    done
    assert_contains "$OUT" "$(row PROBLEM "generation: $id (not protected: ")" "MD2: a writable scanner is a PROBLEM"
    assert_contains "$OUT" "libexec/betterleaks" "MD2: the row names the scanner"
    no_leak /bin/true
    cp -- "$SANDBOX/target.keep" "$SYS_TARGET" && rm -f -- "$SYS_VAR/pending" && chmod 755 -- "${share%/share}/libexec/betterleaks"
}

# ^ invariant D2; sys_view_ordinary ID; the ordinary view (GSG_SYSTEM_MODE unset) in one shell
sys_view_ordinary() {
    local share="$SYS_OPT/releases/$1/share"
    local -a keep=("${EXTRA_ENV[@]}")
    # ^ security the seam's trusted folders => the account's job row never runs the host's systemctl
    EXTRA_ENV+=(GSG_SYSTEM_TEST_PATH="$SYS_GITBIN:$SYS_BIN")
    sys_inspect_bash 'system_status_run'
    assert_rc 0 "D2: the ordinary view of a healthy install"
    assert_contains "$OUT" "$(row info "machine records: unavailable (needs root): state, pending, release key, account audit, auto-update")" \
        "D2/MT-F7: the private rows need root, the account audit and the auto-update records too"
    assert_contains "$OUT" "$(row info "job: not checked (systemctl, sha256sum or timeout is not a protected program in the trusted folders)")" \
        "D2: an account sees the unit row, at most info"
    assert_not_contains "$OUT" "installed: version" "D2: the machine state is not read"
    chmod 000 -- "$SYS_TARGET" || return 1
    sys_inspect_bash 'system_status_run'
    assert_rc 2 "D2: an unreadable system config"
    assert_contains "$ERR" "cannot be read or judged by this account; run status --system as root" "D2: says so"
    chmod 644 -- "$SYS_TARGET" && chmod 000 -- "$share/settings" || return 1
    sys_inspect_bash 'system_status_run'
    assert_rc 2 "D-N1: a generation this account cannot read leaves the machine baseline unjudged"
    assert_contains "$OUT" "$(row info "generation: $1 ($share cannot be read by this account)")" "D-N1: says so"
    EXTRA_ENV=("${keep[@]}")
    chmod 644 -- "$share/settings"
}

# ^ invariant D3 and D6; sys_view_plain ID; plain status and doctor of an account without a per-user install, through the generation's CLI
sys_view_plain() {
    local id="$1" cli="$SYS_OPT/releases/$1/share/bin/git-secret-guard" r
    local -a keep=()
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" "$cli" status
    assert_rc 0 "D3: plain status of an account the system install alone covers"
    for r in "ok|installed: system generation $id (no per-user install)" "info|CLI: $cli" "ok|command: the system command wins (generation $id)"; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "D3 row ${r#*|}"
    done
    mkdir -p -- "$SANDBOX/gu/usr/lib/github-desktop/resources/app/git/bin" || return 1
    printf '#!/bin/sh\necho "git version 2.45.3"\n' >"$SANDBOX/gu/usr/lib/github-desktop/resources/app/git/bin/git" &&
        chmod 755 -- "$SANDBOX/gu/usr/lib/github-desktop/resources/app/git/bin/git" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'GSG_GITUP_ROOT="$1" doctor_run' "$SANDBOX/gu"
    assert_rc 0 "D3: plain doctor of that account"
    assert_contains "$OUT" "installed: system generation $id (no per-user install)" "D3: doctor names the generation"
    assert_contains "$OUT" "GitHub Desktop: git 2.45.3 is not linked, so commits made in Desktop are not scanned" "MD1: the Desktop row"
    assert_not_contains "$OUT" "run: git-secret-guard install" "MD1: no per-user install advice"
    gitx config --global hook.commit-msg.enabled false || return 1
    sys_inspect_bash 'status_run'
    assert_rc 1 "D3: a switched-off commit-msg is a gap"
    assert_contains "$OUT" "commit-msg" "D3: the message coverage gap is named"
    gitx config --global --unset hook.commit-msg.enabled && gitx config --global hook.git-secret-guard.command /bin/true || return 1
    sys_inspect_bash 'doctor_run'
    assert_rc 1 "D-N3: a second command is a PROBLEM"
    assert_contains "$OUT" "the installed hook [" "D-N3: the existing check runs"
    assert_contains "$OUT" "; remove the other value, then check with $cli doctor" "D-N3: names the fix for a system-only account"
    assert_not_contains "$OUT" "the installed hook [$(sys_cfg --get hook.git-secret-guard.command)]; run git-secret-guard install" "D-N3: no per-user install advice"
    no_leak /bin/true
    gitx config --global --unset hook.git-secret-guard.command || return 1
    keep=("${EXTRA_ENV[@]}")
    EXTRA_ENV+=(GIT_CONFIG_NOSYSTEM=1)
    sys_inspect_bash 'status_run'
    EXTRA_ENV=("${keep[@]}")
    assert_rc 1 "D6: no system scope read"
    assert_contains "$OUT" "$(row PROBLEM "installed: not installed (no state file at $SANDBOX/home/.local/state/git-secret-guard/state); run git-secret-guard install")" \
        "D6: the existing text"
    assert_not_contains "$OUT$ERR" "system" "D6: no new line"
}

# ^ invariant D4; sys_view_coexist ID; a per-user share copy wins through the global config; without it the system command wins
sys_view_coexist() {
    local id="$1"
    cp -a -- "$SYS_OPT/releases/$id/share" "$SANDBOX/usershare" || return 1
    # shellcheck disable=SC2016 # $* belongs to the wrapper
    printf '#!/bin/sh\ncase "$*" in *--get-regexp*) echo x >>"%s" ;; esac\nexec "%s" "$@"\n' "$SANDBOX/gitcount.log" "$GIT" >"$SANDBOX/gitcount" &&
        chmod +x "$SANDBOX/gitcount" || return 1
    # ^ invariant W1; the caller's sv_detect feeds sv_coexist_lines (doctor = sv_adopt_share) => no second listing; none off Linux and macOS (#190)
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'GSG_SHARE="$1"; want="$(hook_command_text "$1" "$(share_recorded_bash "$1")")" || exit 8
        "$GSG_GIT" config --global hook.git-secret-guard.command "$want" || exit 8
        sv_detect; real="$GSG_GIT"; GSG_GIT="$2"; sv_coexist_lines status_line; GSG_GIT="$real"; system_coexist_note
        "$GSG_GIT" config --global --unset hook.git-secret-guard.command || exit 8
        GSG_GIT="$2"; sv_coexist_lines status_line
        GSG_UNAME_S=MINGW64_NT-10.0-17763; sv_detect; echo "off-linux found=$SV_FOUND ok=$SV_OK"
        GSG_GIT=""; sv_adopt_share; echo "off-linux adopt rc=$? git=[$GSG_GIT]"' "$SANDBOX/usershare" "$SANDBOX/gitcount"
    assert_rc 0 "D4: the coexistence lines"
    assert_no_file "$SANDBOX/gitcount.log" "W1: sv_coexist_lines reuses the caller's listing; off Linux sv_detect runs no git"
    assert_contains "$OUT" "off-linux found=0 ok=0" "W1: off Linux no system install is seen"
    assert_contains "$OUT" "off-linux adopt rc=0 git=[]" "W1b: off Linux sv_adopt_share looks up no git"
    assert_contains "$OUT" "system generation $id also installed; the per-user command wins" "D4: the per-user command wins"
    assert_contains "$OUT" "system generation $id; the system command wins" "D4: after a plain uninstall the system command wins"
    assert_contains "$OUT" "git-secret-guard: a system install (generation $id) also covers this account; the per-user command wins; to hand over:" \
        "D4: the plain install note"
    assert_contains "$OUT" "then check with $SYS_OPT/releases/$id/share/bin/git-secret-guard status" "D4: the note names the generation CLI"
}

# ^ invariant sys_audit_fixture_accounts ID DIR; alice = repo, wt overrides, skip list; bob = include clears events; carol = own copy; dave = relative home
sys_audit_fixture_accounts() {
    local a="$2" share="$SYS_OPT/releases/$1/share" cmd
    mkdir -p -- "$a/alice" "$a/bob" "$a/carol/.local/share" && cp -a -- "$share" "$a/carol/.local/share/git-secret-guard" || return 1
    printf '%s\n' "root:x:0:0:root:/root:/bin/bash" "alice:x:1001:1001::$a/alice:/bin/sh" "bob:x:1002:1002::$a/bob:/bin/sh" \
        "carol:x:1003:1003::$a/carol:/bin/sh" "dave:x:1004:1004::relative/dave:/bin/sh" >"$SYS_ROOT/etc/passwd" || return 1
    gitx init -q "$a/alice/proj" && gitx -C "$a/alice/proj" worktree add -q --orphan "$a/alice/wt" && gitx -C "$a/alice/proj" config extensions.worktreeConfig true &&
        gitx -C "$a/alice/proj" config hook.git-secret-guard.command "gsg-audit-mark-cmd" && gitx -C "$a/alice/proj" config remote.origin.url "https://gsg-audit-mark.example/r" &&
        gitx -C "$a/alice/wt" config --worktree hook.commit-msg.enabled false || return 1
    # ^ security alice's skip list names her repository; the audit applies no skip => an account cannot hide a repository from root (#215)
    mkdir -p -- "$a/alice/.config/git-secret-guard" && printf '%s\n' "$a/alice/proj" >"$a/alice/.config/git-secret-guard/doctor-skip" || return 1
    printf '[hook "git-secret-guard"]\n\tevent =\n\tevent = pre-commit\n' >"$a/bob/inc.gitconfig" && gitx config --file "$a/bob/.gitconfig" include.path "$a/bob/inc.gitconfig" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'hook_command_text "$1" "$(share_recorded_bash "$1")"' "$a/carol/.local/share/git-secret-guard"
    cmd="$OUT"
    gitx config --file "$a/carol/.gitconfig" hook.git-secret-guard.command "$cmd" && gitx config --file "$a/carol/.gitconfig" --add hook.git-secret-guard.event pre-commit &&
        gitx config --file "$a/carol/.gitconfig" --add hook.git-secret-guard.event commit-msg && ln -s -- "$GIT" "$SYS_BIN/git"
}

# ^ invariant E1 and E2; sys_view_audit ID; doctor --system --with-repos over the accounts of sys_audit_fixture_accounts; the frame checks in one shell
sys_view_audit() {
    local id="$1" a="$SANDBOX/acct" g="$SYS_GITBIN/git" r
    sys_audit_fixture_accounts "$id" "$a" || return 1
    gsgsys doctor --system --with-repos
    assert_rc 2 "E2: an incomplete account => exit 2, never an all-clear"
    for r in "account root (uid 0): privileged, machine baseline only" "account alice (uid 1001): known gap" "account bob (uid 1002): known gap" \
        "account carol (uid 1003): complete, no gap" "account dave (uid 1004): incomplete" \
        "summary: 5 accounts: 1 complete without a gap, 2 with a known gap, 1 incomplete, 1 privileged; snapshot saved"; do
        assert_contains "$OUT" "$r" "E1 $r"
    done
    for r in "ok|git $g: pre-commit effective, commit-msg effective, command ours (generation $id)" "info|git: $SYS_BIN/git" \
        "ok|pre-commit: effective ($g)" "PROBLEM|commit-msg: absent ($g)" \
        "info|hook.git-secret-guard.event in global config ($a/bob/inc.gitconfig): empty, clears the earlier values" \
        "ok|command: the system generation wins (system config, $SYS_TARGET)" "ok|command: a per-user copy wins (global config, $a/carol/.gitconfig)" \
        "info|repository $a/alice/proj" "PROBLEM|command: an unrecognised command wins (local config, .git/config)" \
        "PROBLEM|commit-msg: event-disabled ($a/alice/wt)" "info|hook.commit-msg.enabled in worktree config (" \
        "PROBLEM|incomplete: the home in the passwd database is not an absolute path" "info|auto-update: off (install --system --auto-update turns it on)"; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "E1 row ${r#*|}"
    done
    no_leak gsg-audit-mark
    assert_eq "$(stat -c %a -- "$SYS_VAR/accounts")" 600 "E3: the snapshot is private"
    assert_not_contains "$(<"$SYS_VAR/accounts")" gsg-audit-mark "E1: no value or remote URL in the snapshot"
    # ^ security F1 of review E; a descriptor > 2 of the root parent never reaches a worker; 255 = the worker bash's own script
    # ^ security F2 of review E; uid or gid 4294967295 = (uid_t)-1 => setpriv keeps root; a bad line, 10-digit uids below it stay
    # ^ security G1 of review E2; a worker in root's session => TIOCSTI on root's terminal; sid = field 6 of /proc/PID/stat
    mkdir -p -- "$SANDBOX/frames" || return 1
    # ^ hazard a pipeline or $(...) in the descriptor probe of worker.sh => its own pipe ends 3 and 4 listed as leaked; #194
    # ^ security #196; the nobody check of sys_gen_exec_check gets the same descriptors as a worker; probe = a generation's check script
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'w="$1" t=$'"'"'\t'"'"'
        r="row${t}git${t}-${t}-${t}/usr/bin/git${t}-"
        printf "gsg-account-report 1\n%s\nend${t}1\n" "$r" >"$w/good"
        printf "gsg-account-report 1\n%s\nend${t}2\n" "$r" >"$w/count"
        printf "gsg-account-report 1\n%s\n" "$r" >"$w/trailer"
        printf "%s\nend${t}1\n" "$r" >"$w/header"
        printf "gsg-account-report 1\nrow${t}bogus${t}-${t}-${t}x${t}-\nend${t}1\n" >"$w/class"
        printf "gsg-account-report 1\nrow${t}git${t}-${t}home${t}x${t}-\nend${t}1\n" >"$w/scope"
        printf "gsg-account-report 1\nrow${t}git${t}-${t}-${t}a\001b${t}-\nend${t}1\n" >"$w/control"
        printf "gsg-account-report 1\nrow${t}git${t}-${t}-${t}a\000b${t}-\nend${t}1\n" >"$w/nul"
        { printf "gsg-account-report 1\n"; for ((i = 0; i < 2500; i++)); do printf "%s\n" "$r"; done; printf "end${t}2500\n"; } >"$w/cap"
        for f in good count trailer header class scope control nul cap; do sys_frame_validate "$w/$f"; printf "%s=%s\n" "$f" "$?"; done
        sys_audit_worker_ok 124 "$w/good"; printf "timeout=%s %s\n" "$?" "$REPLY"
        sys_audit_worker_ok 0 "$w/good"; printf "done=%s\n" "$?"
        : >"$w/empty"; sys_audit_worker_ok 2 "$w/empty"; printf "empty=%s %s\n" "$?" "$REPLY"
        printf "%s\n" "for f in /proc/\$\$/fd/*; do if [ -L \"\$f\" ]; then printf \"%s \" \"\${f##*/}\"; fi; done; echo" "cut -d \" \" -f 6 /proc/\$\$/stat" >"$w/worker.sh"
        SYS_AUDIT_TIMEOUT=/usr/bin/timeout SYS_EXEC_ENV=/usr/bin/env SYS_EXEC_SETSID=/usr/bin/setsid SYS_BASH="$BASH" SYS_AUDIT_CLI="$w/worker.sh"
        SYS_AUDIT_WORK="$w" SYS_AUDIT_REPOS=0 SYS_ACCT_HOME=("$w")
        exec 3>"$w/leak" 4>&3 9>&3 63>&3 200>&3 && sys_audit_launch 0 && wait "${SYS_AUDIT_PIDS[0]}"; { read -r l1; read -r l2; } <"$w/acct.0"; printf "fds=%s\n" "$l1"
        s="$(cut -d " " -f 6 /proc/$$/stat)"; if [ -n "$l2" ] && [ "$l2" != "$s" ]; then echo sid=new; else echo sid=same; fi
        c="$w/rel/g/share" && mkdir -p -- "$c/lib/install" || exit 8
        printf "%s\n" "s=; for f in /proc/\$\$/fd/*; do if [ -L \"\$f\" ]; then s+=\"\${f##*/} \"; fi; done; echo \"\${s% }\" >\"\$1/fds\"; echo ok" >"$c/lib/install/install_system_check.sh"
        SYS_RELEASES="$w/rel" GSG_STAGE="$w" INSTALL_TIMEOUT_BIN=/usr/bin/timeout; sys_gen_exec_check g; printf "check=%s fds=%s\n" "$?" "$(<"$c/fds")"
        printf "%s\n" "big:x:4294967295:1::/h:/bin/sh" "bigg:x:1:4294967295::/h:/bin/sh" "huge:x:9999999999:1::/h:/bin/sh" \
            "sssd:x:1234567890:1234567890::/h:/bin/sh" "max:x:4294967294:1::/h:/bin/sh" >"$w/passwd"
        sys_passwd_read "$w/passwd"; printf "passwd=%s bad=%s\n" "${SYS_ACCT_NAME[*]}" "$SYS_ACCT_BAD"' "$SANDBOX/frames"
    assert_eq "$OUT" "good=0
count=1
trailer=1
header=1
class=1
scope=1
control=1
nul=1
cap=1
timeout=1 the worker did not finish within 120 seconds
done=0
empty=1 the worker gave no report (for example git cannot read this account's config)
fds=0 1 2 255
sid=new
check=0 fds=0 1 2 255
passwd=sssd max bad=3" "E2: every frame fault is refused; a timeout is incomplete; F1: only 0-2 reach a worker or the nobody check; G1: a new session; F2: uid or gid -1 is a bad line"
}

# ^ invariant E3 and E4; sys_view_snapshot; status --system account rows stale by age and by generation; the account's own report
# ^ why the identity pinned first, not kept; D1's broken run rewrote the system config => a new inode = stale by another generation
sys_view_snapshot() {
    local a="$SANDBOX/acct" r TAB=$'\t'
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'GSG_SYSTEM_MODE=1; sys_paths_init && sys_git_select >/dev/null 2>&1 && sys_target_resolve >/dev/null 2>&1 && sys_state_load 2>/dev/null || exit 8
        sed -i "s/^target_identity=.*/target_identity=$(stat -c %d:%i -- "$SYS_TARGET")/" "$1" || exit 8
        sed -i "s/^time=.*/time=1000/" "$1" && sys_snapshot_rows
        sed -i "s/^generation=.*/generation=0.0.0.9/" "$1" && sys_snapshot_rows' "$SYS_VAR/accounts"
    assert_rc 0 "E3: the root view of the snapshot"
    for r in "WARNING|account carol (uid 1003): stale (older than 24 hours; complete, no gap at 1970-01-01 00:16 UTC" \
        "WARNING|account carol (uid 1003): stale (another generation or system config; complete, no gap at"; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "E3 row ${r#*|}"
    done
    run_cap env -i HOME="$a/bob" PATH="$SYS_GITBIN:$TEST_BASE_PATH" LC_ALL=C TMPDIR="$SANDBOX/tmp" GIT_CONFIG_SYSTEM="$SYS_TARGET" \
        GSG_SYSTEM_TEST_ROOT="$SYS_ROOT" /usr/bin/bash "$GSG_PROJECT/bin/git-secret-guard" doctor --account-report
    assert_rc 1 "E4: the account's own report has the known gap"
    assert_contains "$OUT" "$(row PROBLEM "commit-msg: absent ($SYS_GITBIN/git)")" "E4: the same fact as the central audit"
    assert_contains "$OUT" "summary: complete with a known gap" "E4: the summary"
    # ^ invariant MT-F1 of manual test E; an old git after the new one => repositories still probed with the first git >= 2.54
    mkdir -p -- "$SANDBOX/oldgit" && ln -sf -- /usr/bin/git "$SANDBOX/oldgit/git" || return 1
    run_cap env -i HOME="$a/alice" PATH="$SYS_GITBIN:$SANDBOX/oldgit:$TEST_BASE_PATH" LC_ALL=C TMPDIR="$SANDBOX/tmp" GIT_CONFIG_SYSTEM="$SYS_TARGET" \
        GSG_SYSTEM_TEST_ROOT="$SYS_ROOT" /usr/bin/bash "$GSG_PROJECT/bin/git-secret-guard" doctor --account-report --frame --with-repos
    assert_contains "$OUT" "row${TAB}event-disabled${TAB}-${TAB}-${TAB}$a/alice/wt${TAB}commit-msg" "MT-F1: a worktree override is still a gap"
    assert_not_contains "$OUT" "row${TAB}probe-failed" "MT-F1: no repository probed with the old git"
    # ^ invariant MT-F2 of manual test E; a home of / or one the account does not own => no repository or own-folder search, one row says why
    for r in "/|the home is /" "/usr|the home is not owned by the account"; do
        run_cap env -i HOME="${r%%|*}" PATH="$SYS_GITBIN:$TEST_BASE_PATH" LC_ALL=C TMPDIR="$SANDBOX/tmp" GIT_CONFIG_SYSTEM="$SYS_TARGET" \
            GSG_SYSTEM_TEST_ROOT="$SYS_ROOT" /usr/bin/bash "$GSG_PROJECT/bin/git-secret-guard" doctor --account-report --frame --with-repos
        # ^ why exit <= 1, not 0; the base PATH may hold an old /usr/bin/git => its git-old row is a gap by design (MT-F3)
        if [ "$RC" -gt 1 ]; then fail "MT-F2 ${r%%|*}: a skipped search made the account incomplete (exit $RC)"; fi
        assert_not_contains "$OUT" "row${TAB}incomplete" "MT-F2 ${r%%|*}: a skipped search is not incomplete"
        assert_contains "$OUT" "row${TAB}scope-skipped${TAB}-${TAB}-${TAB}the account's own folders and repositories: ${r#*|}${TAB}-" "MT-F2 ${r%%|*}: the reason"
        assert_not_contains "$OUT" "row${TAB}candidate" "MT-F2 ${r%%|*}: no own-folder git"
        assert_not_contains "$OUT" "row${TAB}repo${TAB}" "MT-F2 ${r%%|*}: no repository search"
    done
}

# ^ invariant H1 of manual test E3; two HUPs or two INTs to doctor --system => every worker ends, the work dir goes (CLAUDE.md signals rule)
# ^ why a FIFO include, not a stand-in; git blocks on it => a real worker still runs when the signals arrive
sys_view_hangup() {
    local h="$SANDBOX/acct/frank" sig pid n left
    mkdir -p -- "$h" && mkfifo -- "$h/hang" && printf '[include]\n\tpath = %s\n' "$h/hang" >"$h/.gitconfig" || return 1
    printf '%s\n' "frank:x:1006:1006::$h:/bin/sh" >"$SYS_ROOT/etc/passwd" || return 1
    for sig in HUP INT; do
        env -i "${SYS_ENV[@]}" "${EXTRA_ENV[@]}" /usr/bin/env --default-signal=INT /usr/bin/bash "$SYS_SRC/bin/git-secret-guard" doctor --system \
            </dev/null >"$SANDBOX/hang.out" 2>&1 &
        pid=$!
        for ((n = 0; n < 100; n++)); do if compgen -G "$SYS_VAR/audit.*/acct.0" >/dev/null; then break; fi; sleep 0.1; done
        # ^ why repeated until gone, not two kills; two back to back merge into one pending signal => none lands inside the EXIT trap
        for ((n = 0; n < 2000; n++)); do kill -"$sig" "$pid" 2>/dev/null || break; done
        for ((n = 0; n < 100; n++)); do if ! kill -0 "$pid" 2>/dev/null; then break; fi; sleep 0.1; done
        wait "$pid"
        left="$(pgrep -f "HOME=$h" || :)"
        assert_eq "$left" "" "H1 $sig twice: no worker left"
        assert_eq "$(compgen -G "$SYS_VAR/audit.*" || :)" "" "H1 $sig twice: the work dir is gone"
        if [ -n "$left" ]; then pkill -f "HOME=$h" || :; fi
        rm -rf -- "$SYS_VAR"/audit.* || return 1
    done
}

test_status_system_and_the_plain_views_of_a_system_install() {
    local id ver
    sys_begin || return 1
    gsgsys install --system
    assert_rc 0 "install --system" || return 1
    id="$(sys_state_value generation)" && ver="$(sys_state_value version)" || return 1
    set_env GIT_CONFIG_NOSYSTEM=0 GIT_CONFIG_SYSTEM="$SYS_TARGET" GSG_SYSTEM_TEST_ROOT="$SYS_ROOT"
    sys_view_audit "$id" || return 1
    printf '%s\n' "eve:x:1005:1005::$SANDBOX/acct/eve:/bin/sh" >>"$SYS_ROOT/etc/passwd" || return 1
    sys_view_status_system "$id" "$ver" || return 1
    sys_view_ordinary "$id" || return 1
    sys_view_plain "$id" || return 1
    sys_view_coexist "$id" || return 1
    sys_view_snapshot || return 1
    sys_view_hangup
}

# ^ invariant the match of acct_verdict (*" class "*) finds every gap and incomplete class; a line break in ACCT_CLASSES hid wins-none (#208)
test_every_gap_and_incomplete_class_is_a_class_of_the_account_report() {
    local out rc=0 c
    # shellcheck source=lib/inspect/system_account.sh
    out="$(source "$GSG_PROJECT/lib/inspect/system_account.sh" || exit 9
        for c in $ACCT_GAP_CLASSES $ACCT_INCOMPLETE_CLASSES; do [[ $ACCT_CLASSES == *" $c "* ]] || echo "$c"; done)" || rc=$?
    assert_eq "$rc" 0 "the library loads"
    assert_eq "$out" "" "no gap or incomplete class is missing from ACCT_CLASSES"
}

run_file_tests "$@"
