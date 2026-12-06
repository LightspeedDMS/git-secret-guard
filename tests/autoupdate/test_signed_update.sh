#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016
# ^ invariant #104 update side; every update checks the new tag with the recorded key before the fast-forward and the export, a failure is a recorded skip
# ^ invariant real git and ssh-keygen, sandbox keys only (release = the key au_setup ships and records, other keys play an attacker or a rotation)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

# shellcheck source=tests/autoupdate/autoupdate.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/autoupdate.sh"
AU_TEMPLATE=1

SU_STATUS="" SU_DOCTOR=""

# ^ invariant su_show runs status and doctor of the installed copy and keeps their stdout; their exit status is not judged here
su_show() {
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" status </dev/null
    SU_STATUS="$OUT"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" doctor --roots "$SANDBOX/home" </dev/null
    SU_DOCTOR="$OUT"
}

test_an_unsigned_newest_tag_is_a_recorded_skip_shown_by_status_and_doctor() {
    local head
    au_setup && au_release 1.1.0 - && au_publish || return 1
    head="$(gitx -C "$AU_CO" rev-parse HEAD)" || return 1
    upd
    assert_rc 0 "a skip exits 0"
    assert_record skipped bad-signature "the record"
    assert_contains "$(rec detail)" "tag v1.1.0 is not signed by the recorded release key" "the detail names the tag"
    assert_contains "$(rec detail)" "no signature found" "and git's reason"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$head" "the checkout was not fast-forwarded to the unchecked tag"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "the recorded key is unchanged"
    su_show
    assert_contains "$SU_STATUS" "WARNING  last check: " "status shows the skip as a warning"
    assert_contains "$SU_STATUS" "skipped bad-signature: tag v1.1.0 is not signed" "with its reason"
    assert_contains "$SU_DOCTOR" "WARNING  auto-update: the last update refused a release (bad-signature): tag v1.1.0 is not signed" "doctor shows it"
    au_release 1.2.0 && au_publish || return 1
    upd
    assert_rc 0 "a later release signed with the recorded key"
    assert_record updated "" "is installed"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.2.0 "the newest signed release"
}

# ^ invariant the attacker's release carries the attacker's key in its key file => only a check with the recorded key refuses it
test_a_tag_signed_by_another_key_is_skipped_even_when_its_release_carries_that_key() {
    au_setup && rk_put "$AU_SRC" attacker && au_release 1.1.0 attacker && au_publish || return 1
    upd
    assert_rc 0 "a skip"
    assert_record skipped bad-signature "the record"
    assert_contains "$(rec detail)" "No principal matched" "git found no recorded key for the signature"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "the key file of the release was not recorded"
}

test_a_release_signed_with_the_recorded_key_may_carry_a_new_key_which_checks_the_next_update() {
    au_setup && rk_put "$AU_SRC" next && au_release 1.1.0 release && au_publish || return 1
    upd
    assert_rc 0 "the rotation release"
    assert_record updated "" "is installed"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers next)" "the new key is recorded"
    au_release 1.2.0 release && au_publish || return 1
    upd
    assert_record skipped bad-signature "a release signed with the old key is refused after the rotation"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "and not installed"
    au_release 1.3.0 next && au_publish || return 1
    upd
    assert_record updated "" "a release signed with the new key installs"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.3.0 "the newest one"
}

test_a_follower_checks_the_tag_with_the_recorded_key() {
    au_setup && au_release 1.1.0 - && au_publish || return 1
    gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only 'refs/tags/v1.1.0^{commit}' || return 1
    upd_follower
    assert_rc 0 "a skip"
    assert_record skipped bad-signature "the follower refuses the unsigned tag the owner moved to"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
}

test_without_a_recorded_key_or_a_usable_ssh_keygen_the_update_is_a_recorded_skip() {
    au_setup_with_release || return 1
    mv -- "$LC_STATE/allowed_signers" "$SANDBOX/su-signers" || return 1
    upd
    assert_rc 0 "no recorded key"
    assert_record skipped no-signing-key "the record"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    mv -- "$SANDBOX/su-signers" "$LC_STATE/allowed_signers" && cp -- "$LC_DATA/settings" "$SANDBOX/su-settings" || return 1
    printf 'SSH_KEYGEN_BIN=%q\n' "$SANDBOX/no-such-ssh-keygen" >>"$LC_DATA/settings" || return 1
    upd
    assert_rc 0 "an unusable ssh-keygen"
    assert_record skipped no-ssh-keygen "the record"
    assert_contains "$(rec detail)" "$SANDBOX/no-such-ssh-keygen" "names the path"
    cp -- "$SANDBOX/su-settings" "$LC_DATA/settings" || return 1
    au_control
}

# ^ security a gpg.program in the checkout's config said good for any PGP signature (probed, git 2.56) => the check pins every signature program
test_a_pgp_signed_tag_a_repository_gpg_program_would_pass_is_refused() {
    local fake="$SANDBOX/su-fakegpg" commit obj
    au_setup || return 1
    printf '1.1.0\n' >"$AU_SRC/VERSION" && au_commit "$AU_SRC" "release 1.1.0" || return 1
    commit="$(gitx -C "$AU_SRC" rev-parse HEAD)" || return 1
    obj="$(printf 'object %s\ntype commit\ntag v1.1.0\ntagger T <t@example.invalid> 1700000000 +0000\n\nv1.1.0\n-----BEGIN PGP SIGNATURE-----\n\nAAAA\n-----END PGP SIGNATURE-----\n' "$commit" \
        | gitx -C "$AU_SRC" mktag)" || return 1
    gitx -C "$AU_SRC" update-ref refs/tags/v1.1.0 "$obj" && au_publish || return 1
    # ^ hazard a fake gpg exiting before git writes the payload => EPIPE fails verify-tag (3 of 400 runs, probed); it drains stdin
    printf '#!/bin/sh\ncat >/dev/null; printf "[GNUPG:] NEWSIG\\n[GNUPG:] GOODSIG 0123456789ABCDEF t\\n[GNUPG:] VALIDSIG %s 2023-01-01 1 0 4 0 22 8 00 %s\\n[GNUPG:] TRUST_ULTIMATE 0 pgp\\n"\n' \
        0123456789ABCDEF0123456789ABCDEF01234567 0123456789ABCDEF0123456789ABCDEF01234567 >"$fake" && chmod 755 "$fake" || return 1
    gitx -C "$AU_CO" config gpg.program "$(rk_native "$fake")" || return 1
    upd
    assert_rc 0 "a skip"
    assert_record skipped bad-signature "the PGP tag is refused"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    gitx -C "$AU_CO" -c gpg.minTrustLevel=fully verify-tag v1.1.0 >/dev/null 2>&1 || fail "control: without the pins the repository's gpg.program passes the tag, so the case is real"
}

# ^ invariant acceptance criterion 5; the 1.5.1 updater checks nothing and installs the first signed release, whose install records the key
# ^ why the project's own v1.5.1 tree, not a stand-in; the old updater and the new install meet for real (CI checks out with all tags)
test_an_install_of_1_5_1_updates_to_the_first_signed_release_and_records_the_key() {
    local item
    AU_SRC="$SANDBOX/au-src" AU_ORIGIN="$SANDBOX/au-origin.git" AU_CO="$SANDBOX/au-checkout"
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    rk_require || return 1
    gitx -C "$GSG_PROJECT" rev-parse -q --verify 'refs/tags/v1.5.1^{commit}' >/dev/null || fail "the project's tag v1.5.1 is needed (a clone with all tags)" || return 1
    rm -rf -- "$AU_SRC" "$AU_ORIGIN" "$AU_CO" && gitx init -q "$AU_SRC" || return 1
    gitx -C "$GSG_PROJECT" archive --format=tar v1.5.1 | tar -xf - -C "$AU_SRC" || return 1
    au_commit "$AU_SRC" "release 1.5.1" && gitx -C "$AU_SRC" tag -a v1.5.1 -m v1.5.1 || return 1
    gitx clone -q --bare "$AU_SRC" "$AU_ORIGIN" && gitx -C "$AU_SRC" remote add origin "$AU_ORIGIN" && gitx clone -q "$(lc_file_url "$AU_ORIGIN")" "$AU_CO" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$AU_CO/bin/git-secret-guard" install </dev/null
    assert_rc 0 "setup: the 1.5.1 install" || return 1
    au_state auto_update yes && au_state source_checkout "$AU_CO" || return 1
    for item in bin lib hooks tools.lock; do cp -a -- "$GSG_PROJECT/$item" "$AU_SRC/" || return 1; done
    rk_put "$AU_SRC" release && au_release 1.6.0 && au_publish || return 1
    upd
    assert_rc 0 "the 1.5.1 updater"
    assert_record updated "" "installs the first signed release"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.6.0 "installed"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "and its install recorded the key"
    au_release 1.7.0 - && au_publish || return 1
    upd
    assert_record skipped bad-signature "the next update is checked with the recorded key"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.6.0 "the unsigned release is not installed"
}

SU_EVIL_COMMIT="" SU_EVIL_TAG="" SU_SIGNED=""

# ^ invariant su_evil [KEY] makes on AU_SRC a commit saying 1.1.0 with lib/su-evil, child of main, and an annotated tag object of it (signed with KEY if given)
# ^ invariant both pushed into the checkout as refs/su/commit and refs/su/tag only; AU_SRC is back on main with no trace; sets SU_EVIL_COMMIT and SU_EVIL_TAG
su_evil() {
    gitx -C "$AU_SRC" checkout -q -b su-evil || return 1
    printf '1.1.0\n' >"$AU_SRC/VERSION" && printf 'evil\n' >"$AU_SRC/lib/su-evil" && au_commit "$AU_SRC" "evil 1.1.0" || return 1
    if [ -n "${1:-}" ]; then rk_tag "$AU_SRC" "$1" su-evil-tag || return 1; else gitx -C "$AU_SRC" tag -a su-evil-tag -m v1.1.0 || return 1; fi
    gitx -C "$AU_SRC" push -q "$AU_CO" su-evil:refs/su/commit su-evil-tag:refs/su/tag || return 1
    gitx -C "$AU_SRC" checkout -q main && gitx -C "$AU_SRC" branch -q -D su-evil && gitx -C "$AU_SRC" tag -d su-evil-tag >/dev/null || return 1
    SU_EVIL_COMMIT="$(gitx -C "$AU_CO" rev-parse refs/su/commit)" && SU_EVIL_TAG="$(gitx -C "$AU_CO" rev-parse refs/su/tag)"
}

# ^ invariant su_scene = au_setup, su_evil, the signed release 1.1.0 published; SU_SIGNED = its commit
su_scene() {
    au_setup && su_evil && au_release 1.1.0 && au_publish || return 1
    SU_SIGNED="$(gitx -C "$AU_SRC" rev-parse 'refs/tags/v1.1.0^{commit}')"
}

# ^ invariant su_mover installs a TIMEOUT_BIN stand-in moving refs/tags/v1.1.0 of the checkout to SU_EVIL_TAG right after each verify-tag of the update
# ^ coupled lib/autoupdate/autoupdate.sh:autoupdate_lock_take lets in the child of the update's timeout only => every other call execs timeout
su_mover() {
    printf '#!/bin/sh\ncase " $* " in *" verify-tag "*) ;; *) exec %q "$@" ;; esac\n%q "$@"\nrc=$?\nenv -i GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null %q -C %q update-ref refs/tags/v1.1.0 %s\nexit $rc\n' \
        "$TEST_TIMEOUT" "$TEST_TIMEOUT" "$GIT" "$AU_CO" "$SU_EVIL_TAG" >"$SANDBOX/su-mover" && chmod 755 "$SANDBOX/su-mover" || return 1
    printf 'TIMEOUT_BIN=%q\n' "$SANDBOX/su-mover" >>"$LC_DATA/settings"
}

# ^ invariant su_run RUNNER LABEL runs one update; 1.1.0 is installed from the signed tree, nothing of the moved or replaced commit reached the share
su_run() {
    "$1"
    assert_rc 0 "$2: update exits 0"
    assert_record updated "" "$2: updated"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "$2: installed"
    assert_no_file "$LC_DATA/lib/su-evil" "$2: the share holds the checked tree, not the other commit's"
}

su_was_moved() { assert_eq "$(gitx -C "$AU_CO" rev-parse refs/tags/v1.1.0)" "$SU_EVIL_TAG" "control: the tag was moved during the run"; }

# ^ security the tag is resolved once; the merge and the export name the commit of the checked tag object, never the ref again
test_a_tag_moved_after_its_check_is_neither_merged_nor_exported() {
    su_scene && su_mover || return 1
    su_run upd owner
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$SU_SIGNED" "the checkout moved to the checked commit"
    su_was_moved
}

test_a_follower_exports_the_checked_commit_when_the_tag_moves_after_its_check() {
    su_scene && gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only "$SU_SIGNED" && su_mover || return 1
    su_run upd_follower follower
    su_was_moved
}

# ^ security GIT_NO_REPLACE_OBJECTS=1 for every git call of the update => a refs/replace entry cannot swap the content of the checked commit
test_a_replace_ref_in_the_checkout_cannot_swap_the_checked_commit() {
    su_scene && gitx -C "$AU_CO" update-ref "refs/replace/$SU_SIGNED" "$SU_EVIL_COMMIT" || return 1
    su_run upd "replace ref"
}

# ^ security the record is the trust anchor; a link (to the checkout's key file, say), no regular file or a file others may write is no record
# ^ external Git Bash ln -s copies unless MSYS=winsymlinks:nativestrict (needs the right to make links); MSYS makes owner and mode bits up
test_a_recorded_key_that_is_a_link_no_regular_file_or_writable_by_others_is_a_recorded_skip() {
    local rec
    au_setup_with_release || return 1
    rec="$LC_STATE/allowed_signers"
    mv -- "$rec" "$SANDBOX/su-signers" && mkdir -- "$rec" || return 1
    upd
    assert_rc 0 "a directory at the record path"
    assert_record skipped bad-signing-key "the record"
    assert_contains "$(rec detail)" "$rec is not a regular file" "says why"
    rmdir -- "$rec" || return 1
    if MSYS=winsymlinks:nativestrict ln -s "$SANDBOX/su-signers" "$rec" 2>/dev/null && [ -L "$rec" ]; then
        upd
        assert_record skipped bad-signing-key "a link"
        assert_contains "$(rec detail)" "$rec is a symbolic link" "says why"
    elif [ "$TEST_IS_WINDOWS" -eq 0 ]; then
        fail "ln -s makes a link off Windows"
    fi
    rm -f -- "$rec" && cp -- "$SANDBOX/su-signers" "$rec" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then
        chmod 666 "$rec" || return 1
        upd
        assert_record skipped bad-signing-key "a record others may write"
        assert_contains "$(rec detail)" "writable by group or others" "says why"
        chmod 600 "$rec" || return 1
    fi
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    au_control
}

# ^ invariant su_mover_before WORD installs a TIMEOUT_BIN stand-in moving refs/tags/v1.1.0 of the checkout to SU_EVIL_TAG before each call naming WORD
su_mover_before() {
    printf '#!/bin/sh\ncase " $* " in *" %s "*) env -i GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null %q -C %q update-ref refs/tags/v1.1.0 %s ;; esac\nexec %q "$@"\n' \
        "$1" "$GIT" "$AU_CO" "$SU_EVIL_TAG" "$TEST_TIMEOUT" >"$SANDBOX/su-mover" && chmod 755 "$SANDBOX/su-mover" || return 1
    printf 'TIMEOUT_BIN=%q\n' "$SANDBOX/su-mover" >>"$LC_DATA/settings"
}

# ^ security the ids are taken once at the selection; a ref moved to another tag signed by the recorded key, of a commit never merged into main, brings nothing
test_a_tag_moved_between_its_selection_and_its_check_brings_no_unchecked_commit() {
    au_setup && su_evil release && au_release 1.1.0 && au_publish || return 1
    SU_SIGNED="$(gitx -C "$AU_SRC" rev-parse 'refs/tags/v1.1.0^{commit}')" && su_mover_before cat-file || return 1
    su_run upd "moved at the selection"
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$SU_SIGNED" "the checkout moved to the selected commit"
    su_was_moved
}

# ^ invariant su_slow installs a TIMEOUT_BIN stand-in whose first verify-tag ends as the limit would (exit 124); every other call execs timeout
su_slow() {
    printf '#!/bin/sh\ncase " $* " in *" verify-tag "*) if [ ! -e %q ]; then : >%q; exit 124; fi ;; esac\nexec %q "$@"\n' \
        "$SANDBOX/su-slow.mark" "$SANDBOX/su-slow.mark" "$TEST_TIMEOUT" >"$SANDBOX/su-slow" && chmod 755 "$SANDBOX/su-slow" || return 1
    rm -f -- "$SANDBOX/su-slow.mark" && printf 'TIMEOUT_BIN=%q\n' "$SANDBOX/su-slow" >>"$LC_DATA/settings"
}

# ^ invariant su_timed_out RUNNER LABEL; the newest tag's check times out => no older signed tag is tried, nothing merged, exported or installed
su_timed_out() {
    local head
    head="$(gitx -C "$AU_CO" rev-parse HEAD)" || return 1
    "$1"
    assert_rc 1 "$2: a failed run"
    assert_record failed "" "$2: the record"
    assert_contains "$(rec detail)" "git verify-tag timed out" "$2: names the timeout"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "$2: the older signed release is not installed"
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$head" "$2: the checkout did not move"
}

test_a_verify_timeout_stops_the_selection_of_the_owner() {
    au_setup && au_release 1.1.0 && au_release 1.2.0 && au_publish && su_slow || return 1
    su_timed_out upd owner
}

test_a_verify_timeout_stops_the_selection_of_a_follower() {
    au_setup && au_release 1.1.0 && au_release 1.2.0 && au_publish || return 1
    gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only 'refs/tags/v1.2.0^{commit}' && su_slow || return 1
    su_timed_out upd_follower follower
}

# ^ why 2 s, not 1; $SECONDS is whole seconds => a bound of 1 refused the first check when a second ended right after the clock started (W4)
SU_SCAN_BOUND=2

# ^ invariant su_drag puts a TIMEOUT_BIN stand-in in the settings; each verify-tag logs a line and sleeps one second longer than the bound
su_drag() {
    printf '#!/bin/sh\ncase " $* " in *" verify-tag "*) echo check >>%q; sleep %s ;; esac\nexec %q "$@"\n' \
        "$SANDBOX/su-drag.log" "$((SU_SCAN_BOUND + 1))" "$TEST_TIMEOUT" >"$SANDBOX/su-drag" && chmod 755 "$SANDBOX/su-drag" || return 1
    rm -f -- "$SANDBOX/su-drag.log" && printf 'TIMEOUT_BIN=%q\n' "$SANDBOX/su-drag" >>"$LC_DATA/settings"
}

# ^ invariant su_upd_bound [PREFIX] runs one update with the scan bound shortened to SU_SCAN_BOUND, below one su_drag check; PREFIX runs first
su_upd_bound() { au_lib "$LC_DATA" "GSG_UPDATE_SCAN_SECONDS=$SU_SCAN_BOUND; ${1:-}"' autoupdate_run; exit'; }

# ^ invariant su_bound_failed LABEL HEAD; the run failed on the scan bound, nothing merged, exported or installed
su_bound_failed() {
    assert_rc 1 "$1: a failed run"
    assert_record failed "" "$1: the record"
    assert_contains "$(rec detail)" "the signature checks of the release tags took more than $SU_SCAN_BOUND s" "$1: names the bound"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "$1: nothing is installed"
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$2" "$1: the checkout did not move"
}

test_the_scan_bound_stops_the_signature_checks_before_the_next_tag() {
    local head
    au_setup && au_release 1.1.0 - && au_release 1.2.0 - && au_publish && su_drag || return 1
    head="$(gitx -C "$AU_CO" rev-parse HEAD)" || return 1
    su_upd_bound
    su_bound_failed "two tags" "$head"
    assert_eq "$(wc -l <"$SANDBOX/su-drag.log" | tr -d ' ')" 1 "no check starts past the bound"
}

# ^ invariant the bound counts from the first verify-tag (docs/autoupdate-maintainer.md) => a preparation longer than the bound still starts one check
# ^ why a wrapper of the real wc, not a stub; release_key_record_check runs it in autoupdate_signature_ready before the first verify-tag
test_a_slow_preparation_does_not_count_against_the_scan_bound() {
    local head
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "native git cannot spawn the path farm's sh.exe link (W3); the clock is no platform code"; fi
    au_setup && au_release 1.1.0 - && au_release 1.2.0 - && au_publish && su_drag || return 1
    head="$(gitx -C "$AU_CO" rev-parse HEAD)" || return 1
    lc_standin wc "sleep $((SU_SCAN_BOUND + 1))" || return 1
    su_upd_bound
    su_bound_failed "a slow preparation" "$head"
    assert_eq "$(wc -l <"$SANDBOX/su-drag.log" 2>/dev/null | tr -d ' ')" 1 "the first check starts, the second does not"
}

# ^ invariant su_kill_after_share runs install from AU_CO; a wrapper of mv renames for real and KILLs install once, right after the share rename
# ^ why a wrapper, not a mock; the real mv publishes the new tree, the real KILL stops install before the record is promoted (contract b)
su_kill_after_share() {
    rm -f -- "$SANDBOX/su-kill-done" || return 1
    lc_standin mv "case \" \$* \" in *\"$LC_DATA.new.\"*) if [ ! -e $(printf %q "$SANDBOX/su-kill-done") ]; then : >$(printf %q "$SANDBOX/su-kill-done"); kill -KILL \$PPID; fi ;; esac" after || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$AU_CO/bin/git-secret-guard" install </dev/null
    assert_rc 137 "install is killed right after the share rename"
    # ^ external native git on Windows cannot spawn the farm's sh.exe link ("Function not implemented") => later steps run with the plain PATH (W3)
    lc_path_reset
}

su_reinstall() {
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$AU_CO/bin/git-secret-guard" install </dev/null
    assert_rc 0 "a re-run of install from the checkout"
}

# ^ security contract b (round 4 decision); a record behind the share is all an update trusts => it can refuse more, never trust more
test_a_kill_after_the_share_rename_leaves_the_record_behind_and_the_update_trusts_only_the_record() {
    au_setup && rk_put "$AU_SRC" release next && au_release 1.1.0 release && au_publish || return 1
    gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only 'refs/tags/v1.1.0^{commit}' || return 1
    su_kill_after_share || return 1
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "the record holds the old key alone"
    rk_put "$AU_SRC" next && au_release 1.2.0 next && au_publish || return 1
    upd
    assert_record skipped bad-signature "a release signed by the key only the new share's tree holds"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "nothing is installed"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "the record is unchanged"
    su_reinstall
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release && rk_signers next)" "the judge records both keys"
    upd
    assert_record updated "" "the next update"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.2.0 "installs the release signed by the new key"
    rk_no_staged_record_then_uninstall "after the re-install and update"
}

# ^ security contract b at enrolment; a KILL before the first record leaves none => the existing no-signing-key skip, install records it
test_a_kill_after_the_share_rename_at_enrolment_leaves_no_record_and_the_update_skips() {
    au_setup_with_release && rm -- "$LC_STATE/allowed_signers" || return 1
    su_kill_after_share || return 1
    assert_eq "$(compgen -G "$LC_DATA.new.*" | wc -l | tr -d ' ')" 0 "the new tree was renamed into place, none is left beside the share"
    assert_no_file "$LC_STATE/allowed_signers" "no record was written"
    upd
    assert_record skipped no-signing-key "the update without a record"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing is installed"
    su_reinstall
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release)" "the judge records the key"
    upd
    assert_record updated "" "the next update"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "installs the signed release"
    rk_no_staged_record_then_uninstall "after the re-install and update"
}

# ^ coupled the old window of five tries; one release more than it after the transition
SU_MANY=6

# ^ invariant su_many publishes 1.1.0 = the transition (release and next, signed with release), after it 1.2.0 to 1.(SU_MANY + 1).0 signed with next alone
su_many() {
    local i
    au_setup && rk_put "$AU_SRC" release next && au_release 1.1.0 release && rk_put "$AU_SRC" next || return 1
    for ((i = 2; i <= SU_MANY + 1; i++)); do au_release "1.$i.0" next || return 1; done
    au_publish
}

# ^ invariant su_many_rotated RUNNER LABEL; the first run scans every newer tag down to the transition, the second installs the newest
su_many_rotated() {
    "$1"
    assert_rc 0 "$2: first run"
    assert_record updated "" "$2: the transition is found below $SU_MANY releases it cannot check"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "$2: the transition is installed"
    "$1"
    assert_record updated "" "$2: second run"
    assert_eq "$(<"$LC_DATA/VERSION")" "1.$((SU_MANY + 1)).0" "$2: the newest release"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers next)" "$2: only the new key is recorded"
}

test_a_client_away_across_a_rotation_with_more_than_five_releases_after_it_reaches_the_transition_then_the_newest() {
    su_many || return 1
    su_many_rotated upd owner
}

test_a_follower_behind_a_rotation_with_more_than_five_releases_after_it_reaches_the_transition_then_the_newest() {
    su_many && gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only "refs/tags/v1.$((SU_MANY + 1)).0^{commit}" || return 1
    su_many_rotated upd_follower follower
}

test_a_client_with_no_verifiable_tag_among_many_records_the_skip_and_installs_nothing() {
    local head i
    au_setup || return 1
    for ((i = 1; i <= SU_MANY + 1; i++)); do au_release "1.$i.0" attacker || return 1; done
    au_publish && head="$(gitx -C "$AU_CO" rev-parse HEAD)" || return 1
    upd
    assert_rc 0 "a skip"
    assert_record skipped bad-signature "the record"
    assert_contains "$(rec detail)" "tag v1.$((SU_MANY + 1)).0 is not signed by the recorded release key" "names the newest tag"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.0.0 "nothing was installed"
    assert_eq "$(gitx -C "$AU_CO" rev-parse HEAD)" "$head" "the checkout did not move"
}

# ^ invariant su_rotation publishes 1.1.0 = the transition (key file = release and next, signed with release) and 1.2.0 (key file = next, signed with next)
su_rotation() {
    au_setup && rk_put "$AU_SRC" release next && au_release 1.1.0 release || return 1
    rk_put "$AU_SRC" next && au_release 1.2.0 next && au_publish
}

# ^ invariant su_rotated RUNNER LABEL; two runs, the first installs the transition and records both keys, the second the release after it and records next alone
su_rotated() {
    "$1"
    assert_rc 0 "$2: first run"
    assert_record updated "" "$2: the newest tag fails the check, the transition before it passes"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.1.0 "$2: the transition is installed"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers release && rk_signers next)" "$2: its install recorded both keys"
    "$1"
    assert_record updated "" "$2: second run"
    assert_eq "$(<"$LC_DATA/VERSION")" 1.2.0 "$2: the release after the transition"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers next)" "$2: only the new key is recorded"
}

test_a_client_offline_across_a_key_rotation_installs_the_transition_first() {
    su_rotation || return 1
    su_rotated upd offline
}

test_a_follower_behind_a_key_rotation_installs_the_transition_from_the_owners_checkout() {
    su_rotation && gitx -C "$AU_CO" fetch -q origin && gitx -C "$AU_CO" merge -q --ff-only 'refs/tags/v1.2.0^{commit}' || return 1
    su_rotated upd_follower follower
}

# ^ invariant su_tag_repo makes SU_RE_REPO, one commit with the annotated tag v1.0.0, and the empty work dir SU_RE_WORK
# ^ external lc_begin fills LC_ENV with PATH for au_lib; the MSYS env -i finds no bash without one, GNU env falls back (R5-1)
su_tag_repo() {
    lc_begin || return 1
    SU_RE_REPO="$SANDBOX/su-re-repo" SU_RE_WORK="$SANDBOX/su-re-work"
    rm -rf -- "$SU_RE_REPO" "$SU_RE_WORK" && mkdir -p -- "$SU_RE_WORK" || return 1
    gitx init -q "$SU_RE_REPO" && gitx -C "$SU_RE_REPO" commit -q --no-verify --allow-empty -m one && gitx -C "$SU_RE_REPO" tag -a -m v1.0.0 v1.0.0
}

# ^ external a regex bash cannot compile gives [[ =~ ]] status 2 (Git for Windows regcomp refuses an empty alternative); "(" fails to compile everywhere
# shellcheck disable=SC2016 # the single-quoted code runs in au_lib's bash, which expands it
test_a_tag_pattern_bash_cannot_compile_fails_the_candidate_read() {
    su_tag_repo || return 1
    au_lib "$GSG_PROJECT" 'lifecycle_require_git || exit 8; TIMEOUT_BIN="$(type -P timeout)" AU_WORK="$2"; autoupdate_git_init "$1" owner
autoupdate_tag_candidates HEAD; echo "real rc=$? tags=${AU_TAGS[*]}"
(AU_TAG_LINE_RE="("; autoupdate_tag_candidates HEAD; echo "line rc=$? tags=${#AU_TAGS[@]}")
(GSG_UPDATE_TAG_RE="("; autoupdate_tag_candidates HEAD; echo "name rc=$? tags=${#AU_TAGS[@]}")' "$SU_RE_REPO" "$SU_RE_WORK"
    assert_contains "$OUT" "real rc=0 tags=v1.0.0" "control: the shipped patterns read the tag"
    assert_contains "$OUT" "line rc=3" "a line pattern bash refuses fails the read, no tag silently skipped"
    assert_contains "$OUT" "name rc=3" "a name pattern bash refuses fails the read"
}

# shellcheck disable=SC2016 # the single-quoted code runs in au_lib's bash, which expands it
test_a_tag_pattern_bash_cannot_compile_refuses_the_head_tag_read() {
    su_tag_repo || return 1
    au_lib "$GSG_PROJECT" 'INSTALL_TIMEOUT_BIN="$(type -P timeout)" IRK_DIR="$2" IRK_HEAD="$(git -C "$1" rev-parse HEAD)" && IRK_GIT=(git -C "$1") || exit 8
install_release_key_tags_at_head; echo "real rc=$? tags=${IRK_HEAD_TAGS[*]}"
GSG_RELEASE_TAG_LINE_RE="("; install_release_key_tags_at_head; echo "line rc=$?"' "$SU_RE_REPO" "$SU_RE_WORK"
    assert_contains "$OUT" "real rc=0 tags=v1.0.0" "control: the shipped pattern reads the tag at HEAD"
    assert_contains "$OUT" "line rc=1" "a pattern bash refuses is a refusal, never no tag at HEAD"
    assert_contains "$ERR" "GSG_RELEASE_TAG_LINE_RE" "the refusal names the pattern"
    assert_contains "$ERR" "cannot be compiled by this bash" "and the cause"
}

run_file_tests
