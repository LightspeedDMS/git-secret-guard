#!/usr/bin/env bash
# ^ invariant #188 update --system end to end under the seam; real git and ssh-keygen, sandbox keys, a file:// origin (seam only)
# ^ perf one machine enrolled per file (su_machine), copied for each test as sys-cache copies the tools
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

SU_V="" SU_DEV="" SU_ORIGIN="" SU_ST="" SU_UNITS=""
SU_SERVICE=git-secret-guard-system-update.service SU_TIMER=git-secret-guard-system-update.timer

# ^ invariant su_next V N prints V with its patch part raised by N
su_next() { printf '%s.%s' "${1%.*}" "$((${1##*.} + $2))"; }

# ^ invariant su_enrol makes the source a release signed by key release with a file:// origin, a dev clone, and runs install --system --auto-update
su_enrol() {
    rk_put "$SYS_SRC" release && gitx init -q -b main "$SYS_SRC" && gitx -C "$SYS_SRC" add -A && gitx -C "$SYS_SRC" commit -q --no-verify -m release &&
        rk_tag "$SYS_SRC" release "v$SU_V" || return 1
    gitx clone -q --bare "$SYS_SRC" "$SU_ORIGIN" && gitx -C "$SYS_SRC" remote add origin "$(lc_file_url "$SU_ORIGIN")" && gitx clone -q "$SU_ORIGIN" "$SU_DEV" || return 1
    chmod -R go-w -- "$SYS_SRC" || return 1
    gsgsys install --system --auto-update
    assert_rc 0 "setup: install --system --auto-update" || return 1
    assert_contains "$OUT" "auto-update: $SU_TIMER enabled; root runs code from releases signed by the recorded key $(rk_fpr release) on this machine every hour" \
        "the enrolment says what root runs" || return 1
}

# ^ invariant su_machine restores the enrolled machine of this file; a copied checkout is a new inode => its identity is stamped into the record
# ^ coupled tests/support/system.sh:sys_begin names SYS_SRC and SYS_ROOT SANDBOX/src and SANDBOX/machine; the cache keeps those base names
su_machine() {
    local cache="$SANDBOX/su-cache" id
    sys_begin && rk_require && sys_job_standin || return 1
    SU_ST="$SYS_ROOT/run/systemctl-standin" SU_UNITS="$SYS_ROOT/etc/systemd/system"
    SU_V="$(<"$SYS_SRC/VERSION")" SU_DEV="$SANDBOX/dev" SU_ORIGIN="$SANDBOX/origin.git"
    if [ ! -d "$cache" ]; then
        su_enrol && mkdir -p -- "$cache" && cp -a -- "$SYS_SRC" "$SYS_ROOT" "$SU_DEV" "$SU_ORIGIN" "$cache/" || return 1
        return 0
    fi
    chmod -R u+rwX -- "$SYS_SRC" "$SYS_ROOT" "$SU_DEV" "$SU_ORIGIN" 2>/dev/null
    rm -rf -- "$SYS_SRC" "$SYS_ROOT" "$SU_DEV" "$SU_ORIGIN" && cp -a -- "$cache/src" "$cache/machine" "$cache/dev" "$cache/origin.git" "$SANDBOX/" || return 1
    id="$(stat -c %d:%i -- "$SYS_OPT/checkout")" && sed -i "s/^checkout_identity=.*/checkout_identity=$id/" "$SYS_VAR/autoupdate"
}

# ^ invariant su_release V KEY [KEYFILE...] commits VERSION V in the dev clone (and a key file of KEYFILE keys), tags vV signed by KEY (- = unsigned), pushes
su_release() {
    local v="$1" key="$2"
    shift 2
    printf '%s\n' "$v" >"$SU_DEV/VERSION" || return 1
    if [ "$#" -gt 0 ]; then rk_put "$SU_DEV" "$@" || return 1; fi
    gitx -C "$SU_DEV" add -A && gitx -C "$SU_DEV" commit -q --no-verify -m "$v" || return 1
    if [ "$key" = - ]; then gitx -C "$SU_DEV" tag -a "v$v" -m "v$v" || return 1; else rk_tag "$SU_DEV" "$key" "v$v" || return 1; fi
    gitx -C "$SU_DEV" push -q origin main "v$v"
}

# ^ invariant su_update runs update --system with the CLI of the active generation, as the job's action does (design §3.2)
su_update() {
    local gen
    gen="$(sys_state_value generation)" || return 1
    run_cap env -i "${SYS_ENV[@]}" "${EXTRA_ENV[@]}" /usr/bin/bash "$SYS_OPT/releases/$gen/share/bin/git-secret-guard" update --system
}

# ^ invariant su_outcome prints result, reason, from, to, generation and pending_seen of the update record on one line
su_outcome() {
    local k line=""
    for k in result reason from to generation pending_seen; do line+="$(sys_state_value "$k" update) "; done
    printf '%s' "${line% }"
}

# ^ invariant su_pending PROPOSED PREVIOUS COMMAND writes a pending install record as a killed install --system leaves it
su_pending() {
    printf '%s\n' "git-secret-guard system pending 1" "op=install" "target=$SYS_TARGET" "target_existed=yes" "target_identity=" "previous=$2" \
        "proposed=$1" "command=$3" "previous_command=$3" "phases=planned" >"$SYS_VAR/pending" && chmod 600 -- "$SYS_VAR/pending"
}

# ^ perf no child install here; test 2's transition proves the signed update and its records
test_an_enrolled_machine_is_current_through_a_stale_lock() {
    local gen r
    su_machine || return 1
    gen="$(sys_state_value generation)"
    assert_eq "$(sys_state_value job autoupdate) $(sys_state_value origin autoupdate)" "enabled $(lc_file_url "$SU_ORIGIN")" "the enrolment record"
    assert_eq "$(gitx -C "$SYS_OPT/checkout" rev-parse HEAD)" "$(gitx -C "$SYS_SRC" rev-parse HEAD)" "the checkout is at the commit of the verified tag"
    # ^ invariant design §3.1, §3.2 and probes P2, P6b; the exact unit lines, the recorded hashes, daemon-reload before enable --now
    assert_eq "$(sed -n '1p;/^ExecStart=/p;/^ReadWritePaths=/p;/^NoNewPrivileges=/p;/^ProtectHome=/p;/^TimeoutStartSec=/p' "$SU_UNITS/$SU_SERVICE")" \
        "# generated by git-secret-guard install --system --auto-update; uninstall --system removes this file
ExecStart=$SYS_BIN/bash --norc --noprofile $SYS_OPT/update-action
TimeoutStartSec=5400
ProtectHome=yes
ReadWritePaths=$SYS_OPT $SYS_VAR ${SYS_TARGET%/*}
NoNewPrivileges=yes" "the service"
    assert_eq "$(sed -n '/^On/p;/^Randomized/p;/^Unit=/p' "$SU_UNITS/$SU_TIMER")" "OnActiveSec=5min
OnUnitActiveSec=1h
RandomizedDelaySec=10min
Unit=$SU_SERVICE" "the timer"
    assert_eq "$(stat -c %a "$SYS_OPT/update-action" "$SU_UNITS/$SU_SERVICE" "$SU_UNITS/$SU_TIMER" | tr '\n' ' ')" "755 644 644 " "the modes"
    assert_eq "$(sys_state_value action_sha256 autoupdate) $(sys_state_value service_sha256 autoupdate) $(sys_state_value timer_sha256 autoupdate)" \
        "$(sha256sum "$SYS_OPT/update-action" "$SU_UNITS/$SU_SERVICE" "$SU_UNITS/$SU_TIMER" | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')" "the recorded hashes"
    assert_eq "$(grep -v '^show' "$SU_ST/log")" "daemon-reload
enable --now $SU_TIMER" "the enrolment reloads and enables the timer"
    # ^ see review F4; a dead holder's lock is broken within the 1 s wait; the run starts as the service does, through the action
    ln -s -- 4194303:1 "$SYS_VAR/lock" || return 1
    run_cap env -i "${SYS_ENV[@]}" "$SYS_BIN/bash" --norc --noprofile "$SYS_OPT/update-action"
    assert_rc 0 "a stale lock of a dead pid lets the run in"
    assert_contains "$OUT" "update --system: current, $SU_V is installed (generation $gen)" "nothing newer"
    assert_eq "$(sys_state_value result update) $(sys_state_value generation update)" "current $gen" "the outcome record"
    assert_no_file "$SYS_VAR/lock" "the lock is released"
    assert_eq "$(compgen -G "$SYS_VAR/update-work.*" | wc -l)" 0 "no work folder is left"
    # ^ invariant design §5; root's auto-update section after tools, before the accounts; the release verdict is the record's own (by install here)
    gsgsys status --system
    assert_rc 0 "status --system of an enrolled machine"
    for r in "ok|job: enabled, timer active, next run in about 30 min" "ok|job identity: ours (service, timer and action unchanged, no drop-in)" \
        "ok|last update: current $SU_V at " "info|checkout: $SYS_OPT/checkout at v$SU_V (protected)"; do
        assert_contains "$OUT" "$(printf '  %-8s %s' "${r%%|*}" "${r#*|}")" "status row ${r#*|}"
    done
    assert_contains "$OUT" "(generation $gen; release: verified at install (tag v$SU_V, signed by $(rk_fpr release)))" "the outcome names the release record's verdict"
    assert_contains "${OUT#*tools:}" "auto-update:" "the section follows the tools"
    assert_contains "${OUT#*auto-update:}" "accounts:" "the accounts stay last"
    # ^ invariant #188; the update rows never supply doctor's coverage verdict => a masked job prints a PROBLEM, exit 0 stays
    printf 'root:x:0:0:root:/root:/bin/bash\n' >"$SYS_ROOT/etc/passwd" && printf 'LoadState=masked\n' >"$SU_ST/$SU_TIMER.show" || return 1
    gsgsys doctor --system
    assert_rc 0 "doctor --system: complete coverage, a masked job does not change the exit status"
    assert_contains "$OUT" "$(printf '  %-8s %s' PROBLEM "job: masked ($SU_TIMER); no update runs")" "doctor prints the job row"
    rm -f -- "$SU_ST/$SU_TIMER.show" || return 1
}

# ^ security the recorded key decides; the newest tag unsigned or foreign never installs, a transition signed by the record brings the next key (#104)
test_an_unsigned_newest_tag_skips_and_a_rotation_installs_the_transition_then_the_new_key() {
    local head gen v1 v2 v3 v4
    su_machine || return 1
    v1="$(su_next "$SU_V" 1)" v2="$(su_next "$SU_V" 2)" v3="$(su_next "$SU_V" 3)" v4="$(su_next "$SU_V" 4)"
    head="$(gitx -C "$SYS_OPT/checkout" rev-parse HEAD)" gen="$(sys_state_value generation)"
    su_release "$v1" - || return 1
    su_update
    assert_rc 0 "an unsigned newest tag is a skip"
    assert_contains "$OUT" "update --system: skipped (bad-signature): tag v$v1 is not signed by the recorded release key" "names the tag"
    assert_eq "$(su_outcome)" "skipped bad-signature $SU_V $v1 $gen 0" "the outcome"
    assert_eq "$(gitx -C "$SYS_OPT/checkout" rev-parse HEAD)" "$head" "the checkout was not fast-forwarded to the unchecked tag (F11)"
    assert_eq "$(sys_state_value generation)" "$gen" "nothing was installed"
    su_release "$v2" release next && su_release "$v3" attacker || return 1
    su_update
    assert_rc 0 "the transition"
    gen="$(sys_state_value generation)"
    assert_contains "$OUT" "git-secret-guard: update --system: updated $SU_V -> $v2 (generation $gen)" "the foreign newest is passed over, the transition installs"
    assert_contains "$OUT" "tag v$v2 was checked by update against the recorded key, a verified release" "the child says the update's verdict (review F5)"
    assert_not_contains "$OUT" "not a verified release" "never the export's missing .git"
    assert_eq "$(sys_state_value version)" "$v2" "the machine state names the new version"
    assert_eq "$(su_outcome)" "updated  $SU_V $v2 $gen 0" "the outcome record, codes only"
    assert_eq "$(sed -n '3,5p' "$SYS_VAR/generations/$gen/release")" "verdict=verified
by=update
tag=v$v2" "the child records the release as verified at update"
    assert_no_file "$SYS_VAR/update-auth" "no authorization is left"
    assert_eq "$(compgen -G "$SYS_VAR/update-work.*" | wc -l)" 0 "no work folder is left"
    assert_eq "$(<"$SYS_VAR/allowed_signers")" "$(rk_signers next)" "the transition's key replaces the record"
    # ^ invariant review F2; design §3.6 on the machine just updated; each row breaks one condition in a subshell over scratch copies, nothing written
    # shellcheck disable=SC2016 # expanded by the child bash of sys_lib_bash
    sys_lib_bash 'source "$p/lib/install/tools.sh" && source "$p/lib/autoupdate/autoupdate.sh" && source "$p/lib/autoupdate/sysupdate_checkout.sh" &&
        source "$p/lib/install/install_system_update.sh" && source "$p/lib/install/install_release_record.sh" &&
        source "$p/lib/autoupdate/sysupdate_enrol.sh" && source "$p/lib/autoupdate/sysupdate.sh" || exit 9
        set -u
        SYS_TARGET="$1" w="$2" && sys_state_load || exit 8
        gen="$SYS_ST_GENERATION" old="$SYS_ST_PREVIOUS" to="$SYS_ST_VERSION" recs="$SYS_GENRECS" cfg="$SYS_TARGET"
        mkdir -p -- "$w/recs/$gen" && sed "s/^by=update\$/by=install/" "$recs/$gen/release" >"$w/recs/$gen/release" || exit 8
        sed "s#$SYS_RELEASES/$gen/#$SYS_RELEASES/0.0.0.1/#" "$cfg" >"$w/config" && ! cmp -s -- "$cfg" "$w/config" || exit 8
        rows=("updated|0|$old|$to|$w/none|$recs|$cfg" "status|1|$old|$to|$w/none|$recs|$cfg" "same-gen|0|$gen|$to|$w/none|$recs|$cfg"
            "version|0|$old|9.9.9|$w/none|$recs|$cfg" "pending|0|$old|$to|$SYS_STATE|$recs|$cfg" "record|0|$old|$to|$w/none|$w/recs|$cfg"
            "config|0|$old|$to|$w/none|$recs|$w/config")
        for row in "${rows[@]}"; do
            IFS="|" read -r name rc SU_GEN_BEFORE AU_TO SYS_PENDING SYS_GENRECS SYS_TARGET <<<"$row"
            (AU_RESULT="" && sys_update_verify "$rc" >/dev/null 2>&1; printf "%s|%s %s|%s\n" "$name" "$AU_RESULT" "$AU_REASON" "$AU_DETAIL")
        done' "$SYS_TARGET" "$SANDBOX/su-verify"
    assert_rc 0 "the finish-check rows run"
    assert_eq "$OUT" "updated|updated |
status|failed install-failed|install --system exited with status 1
same-gen|failed install-failed|the machine state does not name a new generation of $v2
version|failed install-failed|the machine state does not name a new generation of 9.9.9
pending|failed install-failed|the machine state does not name a new generation of $v2; an unfinished install is pending, the next run rolls it back
record|failed install-failed|the release record of generation $gen does not say verified at update for v$v2
config|failed install-failed|the system config does not name generation $gen" "updated only with every condition of §3.6 (mutant m1)"
    su_release "$v4" next || return 1
    su_update
    assert_rc 0 "a release signed by the new key"
    assert_contains "$OUT" "updated $v2 -> $v4" "installs"
}

# ^ invariant design §3.3 step 5 and §3.6; the parent finishes forward, the child rolls back, a loop stops at 3, drift is a skip and never a write (Q4 A)
test_a_failed_child_is_rolled_back_by_the_next_run_and_pending_and_drift_are_skips() {
    local v1 gen old cmd sum lines ws
    su_machine || return 1
    v1="$(su_next "$SU_V" 1)" && su_release "$v1" release || return 1
    old="$(sys_state_value generation)"
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=switched)
    su_update
    EXTRA_ENV=()
    assert_rc 1 "a child stopped after the switch"
    assert_contains "$ERR" "update --system: failed (install-failed): install --system exited with status 1; an unfinished install is pending" "the line"
    assert_file "$SYS_VAR/pending" "the child left its pending record"
    assert_eq "$(sys_state_value generation)" "$old" "the state still names the old generation"
    assert_file "$SYS_OPT/releases/$old/share/bin/git-secret-guard" "the generation the state names is kept"
    su_update
    assert_rc 0 "the next run"
    assert_contains "$ERR" "rolling back the unfinished install" "the child rolls back first (no config-drift)"
    gen="$(sys_state_value generation)"
    assert_eq "$(su_outcome)" "updated  $SU_V $v1 $gen 0" "then retries at the advanced tag and installs"
    assert_no_file "$SYS_VAR/pending" "no pending is left"
    cmd="$(sed -n 's/^command=//p' "$SYS_VAR/state")"
    su_pending "$gen" "$old" "$cmd" || return 1
    su_update
    assert_rc 0 "a pending record of a finished install"
    assert_contains "$ERR" "finishing the install of generation $gen" "is finished forward by the parent"
    assert_no_file "$SYS_VAR/pending" "and removed"
    assert_eq "$(sys_state_value result update)" current "nothing newer"
    ws="$(sys_state_value window_start update)"
    assert_eq "$ws" "$(sys_state_value checked_at update)" "a current run starts the 7-day window at its own time"
    ws=2001-01-01T00:00:00Z
    su_pending "$v1.99" "$gen" "$cmd" && sed -i "s/^pending_seen=.*/pending_seen=3/;s/^window_start=.*/window_start=$ws/" "$SYS_VAR/update" || return 1
    su_update
    assert_rc 0 "a third failed run in a row"
    assert_contains "$OUT" "update --system: skipped (pending): 3 runs in a row ended failed with an unfinished install" "stops the loop"
    assert_eq "$(sys_state_value pending_seen update)" 3 "the count is kept until an admin acts"
    assert_eq "$(sys_state_value window_start update)" "$ws" "a pending skip carries the window forward"
    rm -f -- "$SYS_VAR/pending" && sys_cfg --remove-section hook.git-secret-guard && sys_cfg hook.git-secret-guard.command gsg-foreign-live-mark || return 1
    sum="$(cksum <"$SYS_TARGET")"
    su_update
    assert_rc 0 "a removed stanza with a foreign command"
    assert_contains "$OUT" "update --system: skipped (config-drift)" "is drift"
    assert_eq "$(cksum <"$SYS_TARGET")" "$sum" "the system config is not written (Q4 A)"
    assert_eq "$(sys_state_value pending_seen update)" 0 "a run without pending resets the count"
    assert_eq "$(sys_state_value window_start update)" "$ws" "so does a drift skip"
    # ^ invariant design §5 drift rows; the lines doctor --system prints are the state's command, run verbatim; the live value never shows (#87)
    printf 'root:x:0:0:root:/root:/bin/bash\n' >"$SYS_ROOT/etc/passwd" || return 1
    gsgsys doctor --system
    assert_rc 1 "doctor --system: the foreign command is a known gap"
    assert_contains "$OUT" "$(printf '  %-8s %s' PROBLEM "system config: the managed keys differ from the machine state; automatic updates skip (config-drift) until \
they are restored; as root run:")" "the drift row"
    no_leak gsg-foreign-live-mark
    lines="$(printf '%s\n' "$OUT" | sed -n 's/^    //p')"
    assert_eq "$(printf '%s\n' "$lines" | wc -l)" 3 "three restore lines"
    run_cap env -i "${SYS_ENV[@]}" /usr/bin/bash -c "$lines"
    assert_rc 0 "the printed lines run"
    su_update
    assert_rc 0 "after the restore lines doctor --system printed"
    assert_contains "$OUT" "update --system: current" "the next run goes on by itself"
}

# ^ invariant the sources a job body adds to sys_lib_bash's; tools come from the seam's trusted folder (the systemctl stand-in first)
# shellcheck disable=SC2016 # expanded by the child bash of sys_lib_bash
SU_JOB_LIBS='source "$p/lib/install/tools.sh" && source "$p/lib/autoupdate/timer.sh" && source "$p/lib/autoupdate/autoupdate.sh" &&
    source "$p/lib/install/install_system_update.sh" && source "$p/lib/autoupdate/sysupdate_enrol.sh" && source "$p/lib/autoupdate/sysupdate_job.sh" || exit 9
    set -u
'

# ^ invariant design §3.7 3; a failed enable leaves scanning live and job=pending; install --system --auto-update again finishes only the job
test_a_failed_enable_keeps_the_generation_live_and_a_rerun_finishes_only_the_job() {
    local gen ino phase
    su_machine || return 1
    gen="$(sys_state_value generation)" ino="$(stat -c %i "$SU_UNITS/$SU_SERVICE")"
    rm -f -- "$SU_ST/$SU_TIMER.enabled" "$SU_ST/$SU_TIMER.running" "$SU_ST/log" && printf 'enable' >"$SU_ST/fail" || return 1
    # shellcheck disable=SC2016 # expanded by the child bash of sys_lib_bash
    phase='SYS_TARGET="$1" SYS_BASH="$2" && sys_autoupdate_load && sys_job_tools && sys_job_texts "${SYS_TARGET%/*}" || exit 8
        sys_job_phase "$3"'
    sys_lib_bash "$SU_JOB_LIBS$phase" "$SYS_TARGET" "$SYS_BIN/bash" "$gen"
    assert_rc 1 "a failed enable"
    assert_contains "$ERR" "scanning is active (generation $gen); the auto-update job is not set up: systemctl enable --now $SU_TIMER failed; \
run install --system --auto-update again to finish it" "names the step"
    assert_eq "$(sys_state_value job autoupdate) $(sys_state_value generation)" "pending $gen" "job=pending, the generation stays live"
    rm -f -- "$SU_ST/fail" "$SU_ST/log" || return 1
    sys_lib_bash "$SU_JOB_LIBS$phase" "$SYS_TARGET" "$SYS_BIN/bash" "$gen"
    assert_rc 0 "the rerun"
    assert_eq "$(sys_state_value job autoupdate)" enabled "finishes the job"
    assert_eq "$(stat -c %i "$SU_UNITS/$SU_SERVICE")" "$ino" "an unchanged unit is not written again"
    assert_contains "$(<"$SU_ST/log")" "enable --now $SU_TIMER" "enables the timer"
}

# ^ invariant design §7 Q3 A; --no-auto-update removes the job and keeps the generation; uninstall refuses a drop-in or a held lock before removing anything
test_no_auto_update_turns_the_job_off_and_uninstall_removes_it_after_its_refusals() {
    local gen holder f
    local -a fields=()
    su_machine || return 1
    gen="$(sys_state_value generation)"
    rm -f -- "$SU_ST/log" || return 1
    gsgsys install --system --no-auto-update
    assert_rc 0 "--no-auto-update"
    assert_contains "$OUT" "auto-update: turned off; removed the job, the action and the checkout; generation $gen keeps scanning" "says so"
    for f in "$SYS_OPT/update-action" "$SU_UNITS/$SU_SERVICE" "$SU_UNITS/$SU_TIMER" "$SYS_OPT/checkout" "$SYS_VAR/autoupdate"; do
        assert_no_file "$f" "--no-auto-update removes ${f##*/}"
    done
    assert_eq "$(sys_state_value generation)" "$gen" "the generation stays live"
    assert_eq "$(grep -v '^show' "$SU_ST/log")" "disable --now $SU_TIMER
daemon-reload" "the timer stopped first, the units reloaded after their removal"
    su_machine || return 1
    mkdir -p -- "$SU_UNITS/$SU_SERVICE.d" && printf '[Service]\n' >"$SU_UNITS/$SU_SERVICE.d/x.conf" && rm -f -- "$SU_ST/log" || return 1
    gsgsys uninstall --system
    assert_rc 1 "a drop-in"
    assert_contains "$ERR" "$SU_UNITS/$SU_SERVICE.d exists: a drop-in changes the unit; nothing changed" "names it"
    for f in "$SYS_OPT/update-action" "$SU_UNITS/$SU_TIMER" "$SYS_OPT/checkout" "$SYS_VAR/autoupdate" "$SYS_OPT/releases/$gen" "$SU_ST/$SU_TIMER.enabled"; do
        assert_file "$f" "a drop-in keeps ${f##*/}"
    done
    assert_not_contains "$(<"$SU_ST/log")" "disable" "nothing is disabled"
    rm -rf -- "$SU_UNITS/$SU_SERVICE.d" "$SYS_BIN/sleep" && printf '#!/bin/sh\nexit 0\n' >"$SYS_BIN/sleep" && chmod 755 "$SYS_BIN/sleep" || return 1
    sleep 30 &
    holder=$!
    read -r f <"/proc/$holder/stat" && read -ra fields <<<"${f##*) }" && ln -s -- "$holder:${fields[19]}" "$SYS_VAR/lock" || return 1
    gsgsys uninstall --system
    kill "$holder" 2>/dev/null
    assert_rc 1 "a held lock"
    assert_contains "$ERR" "another lifecycle command (pid $holder) holds" "names the holder"
    assert_contains "$ERR" "the auto-update timer is stopped; run uninstall --system again, or turn the timer back on with systemctl enable --now $SU_TIMER" \
        "says the timer is stopped"
    assert_no_file "$SU_ST/$SU_TIMER.enabled" "the timer is disabled"
    assert_file "$SYS_OPT/update-action" "nothing is removed"
    rm -f -- "$SYS_VAR/lock" || return 1
    gsgsys uninstall --system
    assert_rc 0 "the retry"
    for f in "$SU_UNITS/$SU_SERVICE" "$SU_UNITS/$SU_TIMER" "$SYS_OPT" "$SYS_VAR/autoupdate"; do
        assert_no_file "$f" "uninstall removes ${f##*/}"
    done
    assert_contains "$(<"$SU_ST/log")" "daemon-reload" "the units are reloaded after their removal"
}

run_file_tests
