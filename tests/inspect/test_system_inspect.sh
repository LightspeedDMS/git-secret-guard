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
        "info|installed: version $2, generation $id"; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "D1 row ${r#*|}"
    done
    assert_contains "$OUT" "summary: 0 problems" "D1: no problem"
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
    sys_inspect_bash 'system_status_run'
    assert_rc 0 "D2: the ordinary view of a healthy install"
    assert_contains "$OUT" "$(row info "machine records: unavailable (needs root)")" "D2: the private rows need root"
    assert_not_contains "$OUT" "installed: version" "D2: the machine state is not read"
    chmod 000 -- "$SYS_TARGET" || return 1
    sys_inspect_bash 'system_status_run'
    assert_rc 2 "D2: an unreadable system config"
    assert_contains "$ERR" "cannot be read or judged by this account; run status --system as root" "D2: says so"
    chmod 644 -- "$SYS_TARGET" && chmod 000 -- "$share/settings" || return 1
    sys_inspect_bash 'system_status_run'
    assert_rc 2 "D-N1: a generation this account cannot read leaves the machine baseline unjudged"
    assert_contains "$OUT" "$(row info "generation: $1 ($share cannot be read by this account)")" "D-N1: says so"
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
    # ^ invariant W1; the caller's sv_detect feeds sv_coexist_lines (doctor = sv_adopt_share) => no second listing; none off Linux (#189, #190)
    # shellcheck disable=SC2016 # expanded by the child bash
    sys_inspect_bash 'GSG_SHARE="$1"; want="$(hook_command_text "$1" "$(share_recorded_bash "$1")")" || exit 8
        "$GSG_GIT" config --global hook.git-secret-guard.command "$want" || exit 8
        sv_detect; real="$GSG_GIT"; GSG_GIT="$2"; sv_coexist_lines status_line; GSG_GIT="$real"; system_coexist_note
        "$GSG_GIT" config --global --unset hook.git-secret-guard.command || exit 8
        GSG_GIT="$2"; sv_coexist_lines status_line
        GSG_UNAME_S=Darwin; sv_detect; echo "off-linux found=$SV_FOUND ok=$SV_OK"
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

test_status_system_and_the_plain_views_of_a_system_install() {
    local id ver
    sys_begin || return 1
    gsgsys install --system
    assert_rc 0 "install --system" || return 1
    id="$(sys_state_value generation)" && ver="$(sys_state_value version)" || return 1
    set_env GIT_CONFIG_NOSYSTEM=0 GIT_CONFIG_SYSTEM="$SYS_TARGET" GSG_SYSTEM_TEST_ROOT="$SYS_ROOT"
    sys_view_status_system "$id" "$ver" || return 1
    sys_view_ordinary "$id" || return 1
    sys_view_plain "$id" || return 1
    sys_view_coexist "$id"
}

run_file_tests "$@"
