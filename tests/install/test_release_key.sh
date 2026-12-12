#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016
# ^ invariant #104 install side; install reads the release key of its tree, checks a release tag at HEAD against it, records it and prints its fingerprint
# ^ invariant real git and ssh-keygen, throwaway sandbox keys, fixture scanners; a refusal changes nothing (no share, no state, the global config as it was)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

RI_CO="" RI_CONFIG_SUM="" RI_MAIN=""
# ^ invariant what install and the checkout setup change; a restored copy needs GSG_TOOLS_* back (lc_use_fixtures)
RI_ITEMS=(home xdg gitconfig fixtures ri-co)

# ^ invariant ri_restore NAME = a fresh lifecycle sandbox with template NAME copied back over RI_ITEMS
ri_restore() {
    RI_CO="$SANDBOX/ri-co"
    rk_require
    lc_begin && lc_template_restore "$1" "${RI_ITEMS[@]}" && lc_use_fixtures
}

# ^ invariant ri_checkout KEY makes a fresh lifecycle sandbox and a checkout of the project's files with key KEY in its key file, one commit, no tag
# ^ why built once per file and restored, not made per test; each test runs in its own subshell and only the sandbox files outlast it
ri_checkout() {
    local item
    if [ -d "$SANDBOX/ri-co-$1" ]; then
        ri_restore "ri-co-$1" || return 1
    else
        RI_CO="$SANDBOX/ri-co"
        lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
        rk_require
        rm -rf -- "$RI_CO" && gitx init -q "$RI_CO" || return 1
        for item in bin lib hooks tools.lock VERSION; do cp -a -- "$GSG_PROJECT/$item" "$RI_CO/" || return 1; done
        rk_put "$RI_CO" "$1" && gitx -C "$RI_CO" add -A && gitx -C "$RI_CO" commit -q --no-verify -m release || return 1
        lc_template_save "ri-co-$1" "${RI_ITEMS[@]}" || return 1
    fi
    RI_CONFIG_SUM="$(cksum <"$SANDBOX/gitconfig")"
}

ri_install() { run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$RI_CO/bin/git-secret-guard" install "$@" </dev/null; }

# ^ invariant ri_installed = ri_checkout alpha plus its first install, built once per file; its stdout is kept in $SANDBOX/ri-first.out
# ^ invariant RI_CONFIG_SUM = "" on both paths; ri_unchanged judges a refusal from a fresh checkout, never after an install
ri_installed() {
    if [ -d "$SANDBOX/ri-installed" ]; then
        ri_restore ri-installed || return 1
    else
        ri_checkout alpha || return 1
        ri_install
        assert_rc 0 "setup: alpha is recorded" || return 1
        printf '%s\n' "$OUT" >"$SANDBOX/ri-first.out" && lc_template_save ri-installed "${RI_ITEMS[@]}" || return 1
    fi
    RI_CONFIG_SUM=""
}

# ^ invariant ri_unchanged LABEL; no share, no state file, no recorded key and the global git config byte for byte as ri_checkout left it
ri_unchanged() {
    assert_no_file "$LC_DATA" "$1: no share copy"
    assert_no_file "$LC_STATE/state" "$1: no state file"
    assert_no_file "$LC_STATE/allowed_signers" "$1: no recorded key"
    assert_eq "$(cksum <"$SANDBOX/gitconfig")" "$RI_CONFIG_SUM" "$1: the global git config is unchanged"
}

test_an_install_not_at_a_release_tag_records_the_trees_key_and_says_it_is_no_verified_release() {
    ri_installed || return 1
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key line of the tree is recorded, alone"
    assert_contains "$(<"$SANDBOX/ri-first.out")" "release signing key $(rk_fpr alpha) recorded in $LC_STATE/allowed_signers" "the fingerprint is printed"
    assert_contains "$(<"$SANDBOX/ri-first.out")" "not a verified release (HEAD is not at a release tag)" "and why the release is not verified"
    assert_eq "$(<"$LC_STATE/release")" "$(printf '%s\n' 'git-secret-guard release record 1' "version=$(<"$RI_CO/VERSION")" 'verdict=not-verified' 'by=install' \
        'reason=HEAD is not at a release tag')" "the verdict is recorded for status and doctor, one line per value"
    assert_contains "$(<"$LC_DATA/settings")" "SSH_KEYGEN_BIN=$RK_KEYGEN" "the settings name the ssh-keygen install found"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" uninstall </dev/null
    assert_rc 0 "uninstall"
    assert_no_file "$LC_STATE/allowed_signers" "the recorded key is removed"
    assert_no_file "$LC_STATE" "and the state dir with it"
}

# ^ invariant #128; the update's child is verified by the checked tag, else only by an updater of 1.6.0 to 1.9.0 (they check every tag and name none)
test_the_update_childs_verdict_follows_the_checked_tag_or_a_checking_updater() {
    local dir="$SANDBOX/relrec" kg="$SANDBOX/relrec-keygen"
    rk_require
    mkdir -p -- "$dir" && printf '1.10.0\n' >"$dir/VERSION" && { rk_signers alpha && rk_signers beta; } >"$dir/allowed_signers" || return 1
    # ^ invariant the stand-in prints one fingerprint for any input => two recorded keys never read as ok (one ssh-keygen -l for all keys)
    printf '#!/bin/sh\ncat >/dev/null\necho "256 %s x (ED25519)"\n' "$(rk_fpr alpha)" >"$kg" && chmod 755 "$kg" || return 1
    run_cap env -i PATH="$TEST_BASE_PATH" bash -c 'set -u
        for l in core/common gitup/gitup install/tools install/install_path install/install_release_key install/install_release_record; do
            source "$1/lib/$l.sh" || exit 99
        done
        GSG_ROOT="$2" GSG_STATE_DIR="$2" AU_LET_IN=1 IRK_TAG="" IRK_WHY="" IRK_FPRS=() IRK_REC_FPRS=(SHA256:rec)
        for c in 1.6.0: 1.9.0: 1.10.0: 1.10.0:v1.10.0 1.10.0:v1.9.9 1.5.1: 1.5.1:v1.10.0; do
            ST_VERSION="${c%%:*}" GSG_UPDATE_SIGNED_TAG="${c#*:}" install_release_record_write && mapfile -t r <"$2/release" || exit 98
            printf "%s|%s|%s\n" "$c" "${r[2]}" "${r[4]}"
        done
        cap() { printf "%s|%s|%s\n" "$@"; }
        GSG_RELEASE_KEY_RECORD="$2/allowed_signers" ST_VERSION=1.10.0 ST_AUTO_UPDATE=no SSH_KEYGEN_BIN="$3" TIMEOUT_BIN="$(command -v timeout)"
        printf "%s\n" "git-secret-guard release record 1" version=1.10.0 verdict=bogus by=install reason=r >"$2/release" && release_record_lines cap
        printf "%s\n" "git-secret-guard release record 1" version=1.0.0 verdict=not-verified by=install reason=r >"$2/release" && release_record_lines cap
    ' _ "$GSG_PROJECT" "$dir" "$kg" </dev/null
    assert_rc 0 "the writer runs for every case"
    assert_eq "$OUT" "1.6.0:|verdict=verified|tag=v1.10.0
1.9.0:|verdict=verified|tag=v1.10.0
1.10.0:|verdict=not-verified|reason=the update from 1.10.0 named no checked tag for v1.10.0
1.10.0:v1.10.0|verdict=verified|tag=v1.10.0
1.10.0:v1.9.9|verdict=not-verified|reason=the update from 1.10.0 named no checked tag for v1.10.0
1.5.1:|verdict=not-verified|reason=the update from 1.5.1 checks no release signature
1.5.1:v1.10.0|verdict=verified|tag=v1.10.0
info|release key|ssh-ed25519, ssh-ed25519 ($dir/allowed_signers; fingerprint not shown: $kg -l printed 1 fingerprints for 2 keys)
WARNING|installed release v1.10.0|unknown (the record $dir/release is not valid, its values do not fit together; the next install replaces it)
info|release key|ssh-ed25519, ssh-ed25519 ($dir/allowed_signers; fingerprint not shown: $kg -l printed 1 fingerprints for 2 keys)
info|installed release v1.10.0|unknown (the record $dir/release is of v1.0.0; the next install replaces it)" "verified only by the checked tag or a 1.6.0 to 1.9.0 updater; an invalid or other record is unknown"
}

test_an_install_at_a_tag_signed_by_the_trees_key_is_a_verified_release() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    ri_install
    assert_rc 0 "install from a checkout at a signed release tag"
    assert_eq "$(<"$LC_STATE/release")" "$(printf '%s\n' 'git-secret-guard release record 1' "version=$(<"$RI_CO/VERSION")" verdict=verified by=install \
        tag=v1.0.0 "signers=$(rk_fpr alpha)")" "the verdict and the signing key are recorded"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key is recorded"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "the verification is said"
    assert_not_contains "$OUT" "not a verified release" "and nothing else"
}

test_an_install_at_a_tag_unsigned_or_signed_by_another_key_refuses_before_any_change() {
    ri_checkout alpha && gitx -C "$RI_CO" tag -a v1.0.0 -m v1.0.0 || return 1
    ri_install
    assert_rc 1 "an unsigned release tag at HEAD"
    assert_contains "$ERR" "tag v1.0.0 at HEAD of $RI_CO is not signed by the release key $(rk_fpr alpha)" "names the tag and the key"
    assert_contains "$ERR" "no signature found" "with git's reason"
    assert_contains "$ERR" "nothing was changed" "and the claim"
    ri_unchanged unsigned
    gitx -C "$RI_CO" tag -d v1.0.0 >/dev/null && rk_tag "$RI_CO" beta v1.0.0 || return 1
    ri_install
    assert_rc 1 "a release tag signed by another key"
    assert_contains "$ERR" "is not signed by the release key $(rk_fpr alpha)" "says so"
    ri_unchanged "another key"
}

# ^ why no refusal, not a check of the tag; the work tree install copies is not the tag's tree; the tag says nothing of it
test_a_checkout_at_a_release_tag_with_changes_is_no_verified_release_and_installs() {
    ri_checkout alpha && gitx -C "$RI_CO" tag -a v1.0.0 -m v1.0.0 || return 1
    printf '\n' >>"$RI_CO/tools.lock" || return 1
    ri_install
    assert_rc 0 "install from a changed work tree at an unsigned tag"
    assert_contains "$OUT" "not a verified release (the work tree has changes)" "says why the tag was not checked"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key is recorded"
}

# ^ see test_a_pinned_key_must_sign_the_tag_itself_and_is_the_only_key_recorded; a pin naming the tree's key installs
test_a_pinned_fingerprint_that_differs_refuses_before_any_change() {
    ri_checkout alpha || return 1
    ri_install --signing-key-fingerprint "$(rk_fpr beta)"
    assert_rc 1 "a pin naming another key"
    assert_contains "$ERR" "the release key of $RI_CO is $(rk_fpr alpha), not the $(rk_fpr beta) given with --signing-key-fingerprint" "names both"
    assert_contains "$ERR" "nothing was changed" "and the claim"
    ri_unchanged "pin of another key"
}

test_a_signing_key_fingerprint_without_a_valid_value_is_a_usage_error() {
    local bad
    ri_checkout alpha || return 1
    ri_install --signing-key-fingerprint
    assert_rc 2 "no value"
    assert_contains "$ERR" "install: --signing-key-fingerprint needs a value" "says so"
    for bad in "MD5:$(rk_fpr alpha)" "SHA256:short" "$(rk_fpr alpha)x"; do
        ri_install --signing-key-fingerprint "$bad"
        assert_rc 2 "[$bad]"
        assert_contains "$ERR" "is not a SHA256: fingerprint" "[$bad] is refused"
    done
    ri_unchanged "usage errors"
}

# ^ why a line besides release keys, not two keys; a rotation's transition release lists the old and the new key (test_a_transition_tree_*)
test_a_key_file_that_is_missing_or_not_release_keys_refuses_before_any_change() {
    local f
    ri_checkout alpha || return 1
    f="$RI_CO/$RK_REL"
    printf 'not a key\n' >>"$f" || return 1
    ri_install
    assert_rc 1 "a line that is no release key"
    assert_contains "$ERR" "$f holds a line that is not a release key" "names the file"
    ri_unchanged "a line that is no key"
    printf 'someone namespaces="git" %s\n' "$(rk_signers alpha | cut -d' ' -f3-)" >"$f" || return 1
    ri_install
    assert_rc 1 "another principal"
    ri_unchanged "another principal"
    rm -f -- "$f" || return 1
    ri_install
    assert_rc 1 "no key file"
    assert_contains "$ERR" "$f is missing" "says so"
    ri_unchanged "no key file"
}

# ^ why a tagged plain install carries on, not a refusal; maintainer decision B (2026-12-04), only an install with auto-update needs ssh-keygen
test_without_ssh_keygen_a_pin_refuses_and_a_plain_install_at_a_release_tag_is_no_verified_release() {
    ri_checkout alpha || return 1
    lc_path_without ssh-keygen || return 1
    ri_install --signing-key-fingerprint "$(rk_fpr alpha)"
    assert_rc 1 "a pin cannot be compared without ssh-keygen"
    assert_contains "$ERR" "ssh-keygen was not found on PATH" "says what is missing"
    ri_unchanged "pin without ssh-keygen"
    rk_tag "$RI_CO" alpha v1.0.0 || return 1
    ri_install
    assert_rc 0 "a plain install at a release tag carries on without ssh-keygen"
    assert_contains "$OUT" "not a verified release (tag v1.0.0 at HEAD cannot be checked: ssh-keygen was not found on PATH)" "says why"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key is recorded"
    assert_contains "$ERR" "warning: release signing key recorded in $LC_STATE/allowed_signers;" "with a warning"
    assert_contains "$ERR" "its fingerprint cannot be shown: ssh-keygen was not found on PATH; auto-update skips every release until install runs again with ssh-keygen" "saying what it means"
}

# ^ invariant ri_transition makes the next release of RI_CO; keys alpha and beta, lib/ri-marker, VERSION 1.9.9, tag v1.9.9 signed by alpha
ri_transition() {
    rk_put "$RI_CO" alpha beta && printf 'x\n' >"$RI_CO/lib/ri-marker" && printf '1.9.9\n' >"$RI_CO/VERSION" || return 1
    ri_commit transition && rk_tag "$RI_CO" alpha v1.9.9
}

# ^ invariant ri_state_set KEY VALUE rewrites line KEY= of the state file
ri_state_set() {
    local out
    out="$(awk -F= -v k="$1" -v v="$2" '$1 == k { print k "=" v; next } { print }' "$LC_STATE/state")" && printf '%s\n' "$out" >"$LC_STATE/state"
}

# ^ invariant maintainer decision B; an install setting up or keeping auto-update needs an ssh-keygen able to verify, before any change
test_an_auto_update_install_without_a_usable_ssh_keygen_refuses_before_any_change() {
    ri_checkout alpha || return 1
    lc_path_without ssh-keygen || return 1
    set_env GSG_OS_RELEASE="$SANDBOX/ri-os-release"
    printf '%s\n' 'NAME="Ubuntu"' 'ID=ubuntu' 'ID_LIKE=debian' >"$SANDBOX/ri-os-release" || return 1
    ri_install --auto-update
    assert_rc 1 "auto-update without ssh-keygen"
    assert_contains "$ERR" "auto-update needs ssh-keygen (OpenSSH 8.2 or newer) to check every release: ssh-keygen was not found on PATH" "says why"
    if [ "$(uname -s)" = Linux ]; then assert_contains "$ERR" "sudo apt install openssh-client" "names the package"; fi
    ri_unchanged "auto-update without ssh-keygen"
    lc_standin ssh-keygen 'case " $* " in *" -Y "*) echo "ssh-keygen: illegal option -- Y" >&2; exit 1 ;; esac' || return 1
    ri_install --auto-update
    assert_rc 1 "auto-update with an ssh-keygen too old for -Y"
    assert_contains "$ERR" "cannot sign and verify a test message (OpenSSH 8.2 or newer is needed)" "says why"
    ri_unchanged "auto-update with an old ssh-keygen"
    rk_tag "$RI_CO" alpha v1.0.0 || return 1
    ri_install
    assert_rc 0 "a plain install carries on with the old ssh-keygen"
    assert_contains "$OUT" "not a verified release (tag v1.0.0 at HEAD cannot be checked: $SANDBOX/pathfarm-ssh-keygen/ssh-keygen cannot sign and verify" "says why"
}

test_a_plain_install_keeping_a_recorded_auto_update_refuses_without_ssh_keygen() {
    local before
    ri_installed || return 1
    ri_state_set auto_update yes || return 1
    before="$(cksum <"$LC_STATE/state")$(cksum <"$LC_DATA/VERSION")"
    lc_path_without ssh-keygen || return 1
    ri_install
    assert_rc 1 "a plain install over a recorded auto-update"
    assert_contains "$ERR" "auto-update needs ssh-keygen" "says why"
    assert_eq "$(cksum <"$LC_STATE/state")$(cksum <"$LC_DATA/VERSION")" "$before" "the state and the share are as they were"
}

# ^ invariant maintainer decision via the fix-2 brief, item 1; a pin names the one key a tagged install trusts and the one key enrolment records
test_a_pinned_key_must_sign_the_tag_itself_and_is_the_only_key_recorded() {
    ri_checkout alpha && rk_put "$RI_CO" alpha beta && ri_commit transition || return 1
    ri_install --signing-key-fingerprint "$(rk_fpr beta)"
    assert_rc 0 "an untagged tree with two keys, the second pinned"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers beta)" "only the pinned key is recorded"
    assert_contains "$OUT" "release signing key $(rk_fpr beta) recorded in" "and named"
    ri_checkout alpha && rk_put "$RI_CO" alpha beta && ri_commit transition && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    ri_install --signing-key-fingerprint "$(rk_fpr beta)"
    assert_rc 1 "a tag signed by a listed key that is not the pinned one"
    assert_contains "$ERR" "tag v1.0.0 at HEAD of $RI_CO is not signed by the release key $(rk_fpr beta)" "names the pinned key"
    ri_unchanged "pin of the unused key"
    ri_install --signing-key-fingerprint "$(rk_fpr alpha)"
    assert_rc 0 "a tag signed by the pinned key"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "is verified"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "only the pinned key is recorded"
}

# ^ security refs or objects in a .git without HEAD may be a release whose HEAD was removed; only an empty .git is the placeholder of no repository
test_a_populated_git_dir_without_head_refuses_before_any_change() {
    local tree="$SANDBOX/ri-headless"
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    rm -rf -- "$tree" && mkdir -p -- "$tree" || return 1
    gitx -C "$RI_CO" archive --format=tar refs/tags/v1.0.0 | tar -xf - -C "$tree" || return 1
    cp -a -- "$RI_CO/.git" "$tree/.git" && rm -f -- "$tree/.git/HEAD" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$tree/bin/git-secret-guard" install </dev/null
    assert_rc 1 "a .git with refs and objects and no HEAD"
    assert_contains "$ERR" "$tree/.git has no HEAD" "says so"
    ri_unchanged "headless repository"
}

# ^ security the copied bytes are compared with the signed commit through a fresh index => index flags of the checkout cannot hide a change
test_an_assume_unchanged_file_cannot_pass_for_the_signed_one() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    printf '\n# changed\n' >>"$RI_CO/lib/install/install.sh" && gitx -C "$RI_CO" update-index --assume-unchanged lib/install/install.sh || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status hides the change" || return 1
    ri_install
    assert_rc 0 "install"
    assert_contains "$OUT" "not a verified release (the work tree has changes" "the change is seen"
    assert_not_contains "$OUT" "is signed by this key, a verified release" "and no verified release is claimed"
}

# ^ invariant a first install takes the update lock before its record and share are written (lib/autoupdate/install_timer.sh:install_update_lock)
test_a_first_install_holds_the_update_lock_while_it_copies_the_share() {
    ri_checkout alpha || return 1
    lc_standin cp "case \" \$* \" in *\"$LC_DATA.new.\"*) if [ -L $(printf %q "$LC_STATE/update.lock") ]; then echo yes; else echo no; fi >>$(printf %q "$SANDBOX/ri-lock") ;; esac" || return 1
    ri_install
    assert_rc 0 "a first install"
    assert_contains "$(<"$SANDBOX/ri-lock")" yes "the lock is held during the share copy"
    assert_not_contains "$(<"$SANDBOX/ri-lock")" no "at every copy"
}

# ^ security a TERM between the record and the share is acted on after both => the old record goes with the old share, or the new with the new
test_a_term_during_the_share_copy_leaves_the_record_and_the_share_matching() {
    local mark="$SANDBOX/ri-term"
    ri_installed || return 1
    rk_put "$RI_CO" alpha beta && printf 'x\n' >"$RI_CO/lib/ri-marker" && ri_commit transition && rk_tag "$RI_CO" alpha v1.1.0 || return 1
    rm -f -- "$mark" || return 1
    lc_standin cp "case \" \$* \" in *\"$LC_DATA.new.\"*) if [ ! -e $(printf %q "$mark") ]; then : >$(printf %q "$mark"); kill -TERM \$PPID; fi ;; esac" || return 1
    ri_install
    assert_rc 143 "the install ends on the signal"
    if [ -e "$LC_DATA/lib/ri-marker" ]; then
        assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha && rk_signers beta)" "the new share goes with the new record"
    else
        assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the old share goes with the old record"
    fi
}

# ^ invariant ri_record_race; the first realpath of the checkout (after the precheck, before the lock) writes gamma into the record, once per call
# ^ hazard the marker outlives a test (one sandbox per file) => removed on every call (W2)
ri_record_race() {
    rm -f -- "$SANDBOX/ri-moved" || return 1
    lc_standin realpath "if [ \"\$2\" = $(printf %q "$RI_CO") ] && [ ! -e $(printf %q "$SANDBOX/ri-moved") ]; then : >$(printf %q "$SANDBOX/ri-moved"); printf '%s\\n' $(printf %q "$(rk_signers gamma)") >$(printf %q "$LC_STATE/allowed_signers"); fi"
}

# ^ security the record is read, judged and written under the update lock; a record another run wrote since the precheck is never overwritten
# ^ invariant the refusal comes before any publication => state, tools and share stay as they were, also with another VERSION (round 3)
# ^ invariant a refusal at the record compare leaves the state dir as it was, a hooks path backup included (Codex r4 finding 3)
test_a_record_changed_between_the_precheck_and_the_lock_is_not_overwritten() {
    local before entries
    ri_installed || return 1
    mkdir -p -- "$SANDBOX/ri-hooks" && printf '#!/bin/sh\nexit 0\n' >"$SANDBOX/ri-hooks/pre-commit" || return 1
    gitx config --global core.hooksPath "$SANDBOX/ri-hooks" || return 1
    ri_transition && before="$(au_share_state)" && entries="$(ls -A -- "$LC_STATE")" || return 1
    ri_record_race || return 1
    ri_install --replace-hooks-path
    assert_rc 1 "the record changed under the install"
    assert_eq "$(ls -A -- "$LC_STATE")" "$entries" "the state dir holds the same entries, no hooks path backup"
    assert_contains "$ERR" "the recorded release key changed during this install" "says so"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers gamma)" "the other run's record stays"
    assert_eq "$(au_share_state)" "$before" "state, tools, share and the global config are as they were"
}


# ^ security a verified release = the copied bytes are the signed blobs; git's conversions (autocrlf, a clean filter) must not make them look equal
test_a_crlf_or_smudged_work_tree_file_is_no_verified_release() {
    local f=lib/scan/report.sh
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    gitx -C "$RI_CO" config core.autocrlf true && rm -- "$RI_CO/$f" && gitx -C "$RI_CO" checkout -- "$f" || return 1
    [ "$(tail -c 2 "$RI_CO/$f" | od -An -tx1 | tr -d ' \n')" = 0d0a ] || fail "control: git wrote CRLF" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status shows the CRLF copy as unchanged" || return 1
    ri_install
    assert_rc 0 "install of a CRLF checkout"
    assert_contains "$OUT" "not a verified release (the work tree has changes" "CRLF bytes are no signed blob"
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    printf '%s filter=ri\n' "$f" >>"$RI_CO/.git/info/attributes" || return 1
    gitx -C "$RI_CO" config filter.ri.smudge "awk '1; END { print \"# smudged\" }'" && gitx -C "$RI_CO" config filter.ri.clean "sed '\$d'" || return 1
    rm -- "$RI_CO/$f" && gitx -C "$RI_CO" checkout -- "$f" || return 1
    [ "$(tail -n 1 "$RI_CO/$f")" = "# smudged" ] || fail "control: git ran the smudge filter" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status shows the smudged copy as unchanged" || return 1
    ri_install
    assert_rc 0 "install of a checkout with a smudge filter"
    assert_contains "$OUT" "not a verified release (the work tree has changes" "smudged bytes are no signed blob"
}

# ^ invariant the signed tree's own eol=crlf (.gitattributes, *.cmd) makes git write CRLF; a clean release checkout stays verified
test_a_cmd_file_the_signed_tree_marks_eol_crlf_is_still_a_verified_release() {
    local f=bin/git-secret-guard.cmd
    ri_checkout alpha && cp -- "$GSG_PROJECT/.gitattributes" "$RI_CO/" || return 1
    gitx -C "$RI_CO" add .gitattributes && gitx -C "$RI_CO" add --renormalize . || return 1
    gitx -C "$RI_CO" commit -q --no-verify -m attributes && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    rm -- "$RI_CO"/bin/*.cmd && gitx -C "$RI_CO" checkout -- bin || return 1
    [ "$(tail -c 2 "$RI_CO/$f" | od -An -tx1 | tr -d ' \n')" = 0d0a ] || fail "control: git wrote $f with CRLF" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status is clean" || return 1
    ri_install
    assert_rc 0 "install of a clean checkout whose .cmd files git wrote with CRLF"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "the conversion the signed tree asks for is no change"
}

# ^ invariant without a timeout binary the poll ends the whole call, ssh-keygen under git included (round 3); the stand-in sleeps 30 s at most
test_without_a_timeout_binary_the_poll_ends_the_verifier_under_git_too() {
    local pid
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 && rk_signers alpha >"$SANDBOX/ri-signers" || return 1
    printf '#!/bin/sh\necho $$ >%q\nexec sleep 30\n' "$SANDBOX/ri-verifier.pid" >"$SANDBOX/ri-verifier" && chmod 755 "$SANDBOX/ri-verifier" || return 1
    # ^ invariant proc.sh is not sourced here => the poll loads it on demand from GSG_ROOT, as the CLI does (install_release_key_run)
    # ^ why rk_native, not the MSYS path; native git gets -c name=PATH unconverted when MSYS argument conversion is off
    env -i PATH="$TEST_BASE_PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null bash -c 'set -u
        source "$1/lib/core/common.sh" && source "$1/lib/install/install_release_key.sh" || exit 99
        GSG_ROOT="$1" INSTALL_TIMEOUT_BIN="" GSG_RELEASE_GIT_SECONDS=1
        install_release_key_run /dev/null /dev/null /dev/null "$2" -C "$3" -c gpg.format=ssh -c "gpg.ssh.program=$4" -c "gpg.ssh.allowedSignersFile=$5" verify-tag v1.0.0
        echo "rc=$?"' _ "$GSG_PROJECT" "$GIT" "$RI_CO" "$(rk_native "$SANDBOX/ri-verifier")" "$(rk_native "$SANDBOX/ri-signers")" </dev/null >"$SANDBOX/ri-poll.out" 2>&1
    assert_contains "$(<"$SANDBOX/ri-poll.out")" "rc=124" "the call ends with the timeout status"
    pid="$(cat -- "$SANDBOX/ri-verifier.pid" 2>/dev/null)"
    [ -n "$pid" ] || fail "control: git started the verifier" || return 1
    if ! lc_wait_until 5 lc_gone "$pid"; then
        kill -KILL "$pid" 2>/dev/null
        fail "the verifier under git outlived the limit"
    fi
}

# ^ invariant the key check's temp dir must go; a failed removal is a refusal before any change (Codex r2 probe kept as a test)
test_a_temp_dir_that_cannot_be_removed_refuses_with_nothing_changed() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    lc_standin rm 'for a in "$@"; do if [ -f "$a/fpr.pub" ]; then echo "rm: refused by the test" >&2; exit 1; fi; done' || return 1
    ri_install
    assert_rc 1 "the temp dir cannot be removed"
    assert_contains "$ERR" "cannot remove" "says so"
    ri_unchanged "temp dir not removed"
}

# ^ invariant the poll ends a call 1 s past its limit within ticks; far below this many seconds even on a loaded machine
RI_POLL_MAX_S=10

# ^ invariant a first macOS install has no timeout binary yet (INSTALL_TIMEOUT_BIN empty); install_release_key_run bounds the call by its own poll
test_without_a_timeout_binary_a_key_check_call_is_ended_by_the_poll() {
    local out
    out="$(env -i PATH="$TEST_BASE_PATH" bash -c 'set -u
        source "$1/lib/core/common.sh" && source "$1/lib/core/proc.sh" && source "$1/lib/install/install_release_key.sh" || exit 99
        INSTALL_TIMEOUT_BIN="" GSG_RELEASE_GIT_SECONDS=1
        start=$SECONDS; rc=0; install_release_key_run /dev/null /dev/null /dev/null sleep 30 || rc=$?
        printf "%s %s " "$rc" "$((SECONDS - start))"
        rc=0; install_release_key_run /dev/null /dev/null /dev/null sh -c "exit 3" || rc=$?; printf "%s" "$rc"' _ "$GSG_PROJECT" </dev/null)"
    local -a got=()
    read -r -a got <<<"$out"
    assert_eq "${got[0]:-}" 124 "a call past its limit ends with the timeout status"
    [ "${got[1]:-99}" -lt "$RI_POLL_MAX_S" ] || fail "ended within $RI_POLL_MAX_S s, took ${got[1]:-?}"
    assert_eq "${got[2]:-}" 3 "a quick call keeps its own status"
}

# ^ why a look at the source, not a hanging ssh-keygen; a hang costs the whole limit, the rule = no call bypasses install_release_key_run
test_every_ssh_keygen_and_git_call_of_the_key_check_runs_bounded() {
    local bad
    bad="$(grep -nE '"\$IRK_KEYGEN" -|"\$\{IRK_GIT[A-Z_]*\[@\]\}"' "$GSG_PROJECT/lib/install/install_release_key.sh" | grep -v 'install_release_key_run')"
    assert_eq "$bad" "" "every call goes through install_release_key_run"
    grep -q 'install_release_key_run.*"\$IRK_KEYGEN" -' "$GSG_PROJECT/lib/install/install_release_key.sh" || fail "control: ssh-keygen is called through it"
}

# ^ invariant the child install of an update (a 1.5.1 updater's too) runs from a git archive export => no .git, never a refusal
test_an_install_from_a_tag_export_records_the_key_of_its_tree() {
    local tree="$SANDBOX/ri-export"
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    rm -rf -- "$tree" && mkdir -p -- "$tree" || return 1
    gitx -C "$RI_CO" archive --format=tar refs/tags/v1.0.0 | tar -xf - -C "$tree" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$tree/bin/git-secret-guard" install </dev/null
    assert_rc 0 "install from an export"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key of the export is recorded"
    assert_contains "$OUT" "not a verified release (no .git" "says why"
}

# ^ why not a verified release, not a refusal; an empty .git is no repository (git says so), there is no tag to check
test_an_install_from_a_tree_with_an_empty_git_dir_records_the_key_and_installs() {
    local tree="$SANDBOX/ri-emptygit"
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    rm -rf -- "$tree" && mkdir -p -- "$tree/.git" || return 1
    gitx -C "$RI_CO" archive --format=tar refs/tags/v1.0.0 | tar -xf - -C "$tree" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$tree/bin/git-secret-guard" install </dev/null
    assert_rc 0 "install from a tree with an empty .git"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the key of the tree is recorded"
    assert_contains "$OUT" "not a verified release ($tree/.git is no git repository" "says why"
    assert_not_contains "$ERR" "fatal:" "git's own error is not passed through"
}

# ^ security a repository is present (HEAD in .git) => git failing to read it is no reason to skip the tag check
test_a_repository_git_cannot_read_refuses_before_any_change() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    printf 'garbage[\n' >>"$RI_CO/.git/config" || return 1
    ri_install
    assert_rc 1 "a repository with a broken config"
    assert_contains "$ERR" "git cannot read the repository in $RI_CO" "says so"
    assert_contains "$ERR" "bad config line" "with git's reason"
    ri_unchanged "broken repository"
}

ri_commit() { gitx -C "$RI_CO" add -A && gitx -C "$RI_CO" commit -q --no-verify -m "$1"; }

# ^ why no pin, not the new key pinned; a pin trusts the pinned key alone (test_a_pinned_key_must_sign_the_tag_itself_and_is_the_only_key_recorded)
test_an_unpinned_transition_tree_signed_by_the_old_key_is_a_verified_release_and_records_both() {
    ri_checkout alpha && rk_put "$RI_CO" alpha beta && ri_commit transition && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    ri_install
    assert_rc 0 "a fresh unpinned install of the transition"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "is verified with the old key of its file"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha && rk_signers beta)" "both keys are recorded"
    assert_contains "$OUT" "release signing key $(rk_fpr alpha), $(rk_fpr beta) recorded in" "both fingerprints are printed"
}

# ^ security trust on first use only; a recorded key is replaced only from a tag signed by a recorded key, never from a tree's own word
test_a_reinstall_keeps_the_recorded_key_unless_a_tag_signed_by_it_brings_the_new_one() {
    ri_installed || return 1
    rk_put "$RI_CO" beta && ri_commit beta || return 1
    ri_install
    assert_rc 0 "an unverified tree with another key installs"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the recorded key stays"
    assert_contains "$ERR" "kept the recorded release signing key $(rk_fpr alpha)" "and says so"
    rk_tag "$RI_CO" beta v1.0.0 || return 1
    ri_install
    assert_rc 0 "a tag signed by the tree's new key alone"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the recorded key still stays"
    assert_contains "$ERR" "kept the recorded release signing key" "and says so"
    rk_put "$RI_CO" alpha beta && ri_commit transition && rk_tag "$RI_CO" alpha v1.1.0 || return 1
    ri_install
    assert_rc 0 "a transition signed by the recorded key"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha && rk_signers beta)" "replaces the record"
    assert_not_contains "$ERR" "kept the recorded" "without a warning"
}

# ^ why a wrapper of the real cp, not chmod 000; MSYS lets the owner read a mode-000 file (W5) => the copy into the new share tree fails everywhere
test_a_failed_share_copy_leaves_no_new_key_recorded() {
    ri_checkout alpha || return 1
    lc_standin cp "case \" \$* \" in *$(printf %q "$LC_DATA.new.")*) echo 'cp: refused by the test' >&2; exit 1 ;; esac" || return 1
    ri_install
    assert_rc 1 "the share copy fails"
    assert_no_file "$LC_STATE/allowed_signers" "the key recorded for this install is taken back"
}

# ^ invariant a verified release is the exact bytes install copies => any file of the copied folders git does not track makes it unverified
test_an_untracked_or_ignored_file_in_a_copied_folder_is_no_verified_release() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    printf 'x\n' >"$RI_CO/lib/ri-untracked" || return 1
    ri_install
    assert_rc 0 "an untracked file"
    assert_contains "$OUT" "not a verified release (the work tree has changes" "is no verified release"
    rm -f -- "$RI_CO/lib/ri-untracked" && printf 'lib/ri-ignored\n' >>"$RI_CO/.git/info/exclude" && printf 'x\n' >"$RI_CO/lib/ri-ignored" || return 1
    ri_install
    assert_rc 0 "an ignored file"
    assert_contains "$OUT" "not a verified release (the work tree has changes" "is no verified release either"
}

# ^ security the check reads the source install copies; a GIT_DIR of the caller naming another repository at a signed tag changes nothing
test_a_callers_git_dir_cannot_point_the_check_at_another_repository() {
    local other="$SANDBOX/ri-other"
    ri_checkout alpha || return 1
    rm -rf -- "$other" && cp -a -- "$RI_CO" "$other" && rk_tag "$other" alpha v1.0.0 || return 1
    set_env GIT_DIR="$other/.git" GIT_WORK_TREE="$other"
    ri_install
    assert_rc 0 "install"
    assert_contains "$OUT" "not a verified release (HEAD is not at a release tag)" "the checkout install copies is judged"
}

# ^ coupled lib/autoupdate/autoupdate.sh:GSG_UPDATE_MAX_TAGS, the most tags at HEAD install reads
RI_TAG_BOUND=1000

test_more_release_tags_at_head_than_the_bound_refuse_before_any_change() {
    local head i
    ri_checkout alpha || return 1
    head="$(gitx -C "$RI_CO" rev-parse HEAD)" || return 1
    for ((i = 1; i <= RI_TAG_BOUND + 1; i++)); do printf 'create refs/tags/v0.0.%s %s\n' "$i" "$head"; done >"$SANDBOX/ri-tags" || return 1
    gitx -C "$RI_CO" update-ref --stdin <"$SANDBOX/ri-tags" || return 1
    ri_install
    assert_rc 1 "one tag more than the bound at HEAD"
    assert_contains "$ERR" "more than $RI_TAG_BOUND tags at HEAD of $RI_CO" "says so"
    ri_unchanged "too many tags"
}

# ^ why a look at the source, not a run; the git upgrade needs an old git and a package manager, the order is what must hold
test_the_tag_check_runs_before_the_git_offers_and_every_lasting_change() {
    local body at
    body="$(sed -n '/^install_run() {/,/^}/p' "$GSG_PROJECT/lib/install/install.sh")" || return 1
    at="$(grep -n -m1 'install_release_key_tag_check' <<<"$body" | cut -d: -f1)" || fail "install_run checks the tag" || return 1
    [ "$at" -lt "$(grep -n -m1 'gitup_offers' <<<"$body" | cut -d: -f1)" ] || fail "the tag check comes before gitup_offers"
    [ "$at" -lt "$(grep -n -m1 'install_prepare_update' <<<"$body" | cut -d: -f1)" ] || fail "and before the update lock is taken"
}

# ^ invariant contract a (round 4 decision); a KILL between the two renames leaves no share, the timer's command changes nothing, install restores
# ^ why a stand-in mv, not a mock; the real mv renames, a real KILL to install follows => the only way to stop one process between two renames
test_a_kill_between_the_two_renames_leaves_no_share_until_install_runs_again() {
    local before done="$SANDBOX/ri-mv-done"
    ri_installed || return 1
    ri_transition && rm -f -- "$done" || return 1
    lc_standin mv "case \" \$* \" in *\"$LC_DATA.old.\"*) if [ ! -e $(printf %q "$done") ]; then : >$(printf %q "$done"); kill -KILL \$PPID; fi ;; esac" after || return 1
    ri_install
    assert_rc 137 "install is killed right after the share is set aside"
    assert_no_file "$LC_DATA" "the share is missing"
    before="$(cksum <"$LC_STATE/state")$(cksum <"$LC_STATE/allowed_signers")"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" update </dev/null
    assert_rc 127 "the timer's command cannot start"
    assert_eq "$(cksum <"$LC_STATE/state")$(cksum <"$LC_STATE/allowed_signers")" "$before" "state and record are unchanged"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the record still holds the old key"
    ri_install
    assert_rc 0 "a re-run of install from the checkout"
    assert_file "$LC_DATA/lib/ri-marker" "restores a share of the checkout's release"
    assert_eq "$(compgen -G "$LC_DATA.old.*" | wc -l | tr -d ' ')" 0 "the tree the killed run set aside is removed"
    rk_no_staged_record_then_uninstall "after the re-run"
}

# ^ security contract c; a leftover goes only when provably ours (this user's directory, the mktemp name beside the share); nothing is restored from it
test_a_leftover_beside_the_share_is_removed_only_when_provably_ours() {
    ri_installed || return 1
    mkdir -p -- "$LC_DATA.old.Ab12Cd/previous" "$SANDBOX/ri-elsewhere" "$LC_DATA.old.my-copy" || return 1
    printf '9.9.9\n' >"$LC_DATA.old.Ab12Cd/previous/VERSION" && ln -s -- "$SANDBOX/ri-elsewhere" "$LC_DATA.new.Zz99Yy" || return 1
    ri_install
    assert_rc 0 "an install over the leftovers"
    assert_no_file "$LC_DATA.old.Ab12Cd" "a tree of ours set aside is removed"
    assert_eq "$(<"$LC_DATA/VERSION")" "$(<"$RI_CO/VERSION")" "nothing is restored from it"
    [ -L "$LC_DATA.new.Zz99Yy" ] || fail "a link is not ours and stays"
    assert_contains "$ERR" "left $LC_DATA.new.Zz99Yy in place: a symbolic link" "and install says so"
    [ -d "$LC_DATA.old.my-copy" ] || fail "a name install never makes is not touched"
}


# ^ security an attribute source outside the signed tree (.git/info/attributes) can change checkout bytes => no verified release (Codex r4 finding 4a)
test_an_attribute_outside_the_signed_tree_is_no_verified_release() {
    local f=lib/scan/report.sh
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    printf '%s text eol=crlf\n' "$f" >"$RI_CO/.git/info/attributes" && rm -- "$RI_CO/$f" && gitx -C "$RI_CO" checkout -- "$f" || return 1
    [ "$(tail -c 2 "$RI_CO/$f" | od -An -tx1 | tr -d ' \n')" = 0d0a ] || fail "control: git wrote CRLF" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status is clean" || return 1
    ri_install
    assert_rc 0 "install of a checkout with a repository attribute"
    assert_contains "$OUT" "not a verified release" "an attribute outside the signed tree"
}

# ^ invariant ri_worktree makes a signed v1.0.0 checkout and a git worktree of it; RI_CO becomes the worktree (its .git is a file), RI_MAIN the checkout
ri_worktree() {
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    RI_MAIN="$RI_CO"
    rm -rf -- "$SANDBOX/ri-wt" && gitx -C "$RI_MAIN" worktree add -q --detach "$SANDBOX/ri-wt" v1.0.0 || return 1
    RI_CO="$SANDBOX/ri-wt"
    [ -f "$RI_CO/.git" ] || fail "control: the worktree's .git is a file"
}

test_a_worktree_checkout_without_an_attribute_is_a_verified_release() {
    ri_worktree || return 1
    ri_install
    assert_rc 0 "install of a clean worktree checkout"
    assert_contains "$OUT" "tag v1.0.0 at HEAD is signed by this key, a verified release" "a gitfile checkout verifies"
}

# ^ security git reads info/attributes from the common dir of a worktree, not from <worktree>/.git (review r5 finding 1)
test_an_attribute_in_the_common_dir_of_a_worktree_is_no_verified_release() {
    local f=lib/scan/report.sh
    ri_worktree || return 1
    printf '%s text eol=crlf\n' "$f" >"$RI_MAIN/.git/info/attributes" && rm -- "$RI_CO/$f" && gitx -C "$RI_CO" checkout -- "$f" || return 1
    [ "$(tail -c 2 "$RI_CO/$f" | od -An -tx1 | tr -d ' \n')" = 0d0a ] || fail "control: git wrote CRLF in the worktree" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status is clean" || return 1
    ri_install
    assert_rc 0 "install of a worktree whose common dir carries an attribute"
    assert_contains "$OUT" "not a verified release" "an attribute in the common dir is outside the signed tree"
}

# ^ security the executable bit is part of the signed tree (100755 or 100644); same bytes with another mode = no verified release (finding 4b)
test_a_copied_file_whose_executable_bit_differs_from_the_signed_mode_is_no_verified_release() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "NTFS has no executable bit; docs/auto-update.md says it is not compared there"; fi
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 || return 1
    gitx -C "$RI_CO" config core.fileMode false && chmod a-x "$RI_CO/hooks/secret-scan" || return 1
    [ -z "$(gitx -C "$RI_CO" status --porcelain)" ] || fail "control: git status is clean" || return 1
    ri_install
    assert_rc 0 "install of a checkout with the hook not executable"
    assert_contains "$OUT" "not a verified release" "the mode differs from the signed tree"
}

# ^ invariant a signal during a polled key check ends the verifier tree (bounded) and removes the check dir (finding 5)
test_a_signal_during_a_polled_key_check_ends_the_verifier_and_removes_the_check_dir() {
    local bg pid rc i
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "the Windows tree walk is run natively by the orchestrator"; fi
    ri_checkout alpha && rk_tag "$RI_CO" alpha v1.0.0 && rk_signers alpha >"$SANDBOX/ri-signers" || return 1
    printf '#!/bin/sh\necho $$ >%q\nexec sleep 30\n' "$SANDBOX/ri-verifier.pid" >"$SANDBOX/ri-verifier" && chmod 755 "$SANDBOX/ri-verifier" || return 1
    rm -f -- "$SANDBOX/ri-verifier.pid" "$SANDBOX/ri-check.path" || return 1
    env -i PATH="$TEST_BASE_PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null bash -c 'set -u
        source "$1/lib/core/common.sh" && source "$1/lib/core/proc.sh" && source "$1/lib/install/install_release_key.sh" || exit 99
        IRK_DIR="$(mktemp -d "$6/ri-check.XXXXXX")" && printf "%s\n" "$IRK_DIR" >"$6/ri-check.path" || exit 98
        trap "install_release_key_abort; exit 143" TERM
        INSTALL_TIMEOUT_BIN="" GSG_RELEASE_GIT_SECONDS=20
        install_release_key_run /dev/null /dev/null /dev/null "$2" -C "$3" -c gpg.format=ssh -c "gpg.ssh.program=$4" -c "gpg.ssh.allowedSignersFile=$5" verify-tag v1.0.0
        echo "rc=$?"' _ "$GSG_PROJECT" "$GIT" "$RI_CO" "$SANDBOX/ri-verifier" "$SANDBOX/ri-signers" "$SANDBOX" </dev/null >"$SANDBOX/ri-abort.out" 2>&1 &
    bg=$!
    for ((i = 0; i < 100; i++)); do
        if [ -s "$SANDBOX/ri-verifier.pid" ]; then break; fi
        sleep 0.1
    done
    pid="$(cat -- "$SANDBOX/ri-verifier.pid" 2>/dev/null)"
    if [ -z "$pid" ]; then
        kill -KILL "$bg" 2>/dev/null
        fail "control: git started the verifier"
        return 1
    fi
    kill -TERM "$bg" && wait "$bg"
    rc=$?
    assert_eq "$rc" 143 "the script ends on the signal"
    if ! lc_wait_until 5 lc_gone "$pid"; then
        kill -KILL "$pid" 2>/dev/null
        fail "the verifier outlived the signal"
    fi
    assert_no_file "$(cat -- "$SANDBOX/ri-check.path")" "the release-check dir is removed"
}

# ^ invariant ssh-keygen exiting 0 with an empty or malformed public key line is unusable, never an unbound expansion (finding 6)
# ^ why a wrapper, not a mock; the real ssh-keygen makes the probe key, the wrapper rewrites its .pub line after it
# ^ see test_an_auto_update_install_without_a_usable_ssh_keygen_refuses_before_any_change for the plain install after a failed probe
test_an_ssh_keygen_printing_an_empty_or_malformed_key_line_is_unusable() {
    local body
    ri_checkout alpha || return 1
    set_env GSG_OS_RELEASE="$SANDBOX/ri-os-release"
    printf '%s\n' 'NAME="Ubuntu"' 'ID=ubuntu' 'ID_LIKE=debian' >"$SANDBOX/ri-os-release" || return 1
    for body in ': >"$k.pub"' 'printf "ssh-ed25519\n" >"$k.pub"'; do
        lc_standin ssh-keygen "case \" \$* \" in *\" -t ed25519 \"*) for k; do :; done; $body ;; esac" after || return 1
        ri_install --auto-update
        assert_rc 1 "[$body] auto-update with an ssh-keygen printing a bad key line"
        assert_contains "$ERR" "cannot sign and verify a test message (OpenSSH 8.2 or newer is needed)" "[$body] says why"
        if [ "$(uname -s)" = Linux ]; then assert_contains "$ERR" "sudo apt install openssh-client" "[$body] names the package"; fi
        assert_not_contains "$ERR" "unbound variable" "[$body] no shell error"
        ri_unchanged "[$body] auto-update refused"
    done
}

# ^ invariant an INT to the whole group during the shielded share rename is acted on after it => exit 130, the new share with the new record (finding 7)
# ^ why a wrapper, not a mock; it sends INT to its group and sleeps 2 before the real mv renames
test_an_int_to_the_whole_group_during_the_shielded_rename_exits_130_consistent() {
    local done="$SANDBOX/ri-int-done"
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || ! command -v setsid >/dev/null; then skip_test "needs setsid for a process group of its own"; fi
    ri_installed || return 1
    ri_transition && rm -f -- "$done" || return 1
    lc_standin mv "case \" \$* \" in *\"$LC_DATA.new.\"*) if [ ! -e $(printf %q "$done") ]; then : >$(printf %q "$done"); kill -INT 0; sleep 2; fi ;; esac" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" setsid -w "$RI_CO/bin/git-secret-guard" install </dev/null
    assert_rc 130 "install ends on the INT after the rename"
    assert_file "$done" "control: the INT came during the rename"
    assert_file "$LC_DATA/lib/ri-marker" "the new share is in place"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha && rk_signers beta)" "with the new record"
}

# ^ invariant an INT to the group during the record's mktemp changes neither share nor record (review r5 finding 2 = contract b before)
# ^ why a wrapper of the real mktemp, not a mock; the real one makes the file first, the INT to the group follows once, for the record only
test_an_int_to_the_whole_group_while_the_record_temp_file_is_made_changes_neither_share_nor_record() {
    local done="$SANDBOX/ri-int-tmp-done" left
    if [ "$TEST_IS_WINDOWS" -eq 1 ] || ! command -v setsid >/dev/null; then skip_test "needs setsid for a process group of its own"; fi
    ri_installed || return 1
    ri_transition && rm -f -- "$done" || return 1
    lc_standin mktemp "case \" \$* \" in *allowed_signers.*) if [ ! -e $(printf %q "$done") ]; then : >$(printf %q "$done"); kill -INT 0; fi ;; esac" after || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" setsid -w "$RI_CO/bin/git-secret-guard" install </dev/null
    assert_rc 130 "install ends on the INT"
    assert_file "$done" "control: the INT came while the record's temp file was made"
    assert_no_file "$LC_DATA/lib/ri-marker" "the share is the old one"
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the record is the old one"
    left="$(cd -- "$LC_STATE" && printf '%s ' allowed_signers.*)"
    assert_eq "$left" "allowed_signers.* " "no temp file of the record is left"
}

# ^ invariant a KILL after the share rename leaves the staged record file; uninstall's sweep removes it => the state dir goes (review r6 N1)
# ^ why a wrapper of the real mv, not a mock; the real rename runs first, the KILL to install follows once
test_uninstall_right_after_a_killed_install_removes_the_staged_record_file() {
    local done="$SANDBOX/ri-kill-b-done"
    ri_installed || return 1
    ri_transition && rm -f -- "$done" || return 1
    lc_standin mv "case \" \$* \" in *\"$LC_DATA.new.\"*) if [ ! -e $(printf %q "$done") ]; then : >$(printf %q "$done"); kill -KILL \$PPID; fi ;; esac" after || return 1
    ri_install
    assert_rc 137 "install is killed right after the share rename"
    lc_path_reset
    assert_eq "$(compgen -G "$LC_STATE/allowed_signers.*" | wc -l | tr -d ' ')" 1 "control: the KILL left the staged record file" || return 1
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" uninstall </dev/null
    assert_rc 0 "uninstall"
    assert_no_file "$LC_STATE" "uninstall removes the state dir, the staged record file with it"
}

# ^ security only a regular file of this user with a mktemp name is removed; a link or another type is named and left (as install_share_tidy)
test_the_next_install_removes_only_a_staged_record_file_provably_its_own() {
    ri_installed || return 1
    (umask 077 && rk_signers alpha >"$LC_STATE/allowed_signers.staged.Ab12Cd") && mkdir -- "$LC_STATE/allowed_signers.staged.Dir000" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then ln -s -- "$LC_STATE/allowed_signers" "$LC_STATE/allowed_signers.staged.Lnk000" || return 1; fi
    ri_install
    assert_rc 0 "install again"
    assert_no_file "$LC_STATE/allowed_signers.staged.Ab12Cd" "a stale staged record file of ours is removed"
    assert_file "$LC_STATE/allowed_signers.staged.Dir000" "a directory is left"
    assert_contains "$ERR" "left $LC_STATE/allowed_signers.staged.Dir000 in place: not a regular file" "and named"
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then
        [ -L "$LC_STATE/allowed_signers.staged.Lnk000" ] || fail "a symbolic link is left"
        assert_contains "$ERR" "left $LC_STATE/allowed_signers.staged.Lnk000 in place: a symbolic link" "and named"
    fi
    assert_eq "$(<"$LC_STATE/allowed_signers")" "$(rk_signers alpha)" "the record is unchanged"
}

# ^ security a copy the user names allowed_signers.backup is never a staged file; neither sweep takes it (review r7 N3, maintainer decision to close it)
test_a_record_copy_named_allowed_signers_backup_survives_install_and_uninstall() {
    local backup
    ri_installed || return 1
    backup="$LC_STATE/allowed_signers.backup"
    cp -p -- "$LC_STATE/allowed_signers" "$backup" || return 1
    ri_install
    assert_rc 0 "install again"
    assert_eq "$(<"$backup")" "$(rk_signers alpha)" "install keeps the user's allowed_signers.backup"
    assert_not_contains "$ERR" "allowed_signers.backup" "and does not name it"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" uninstall </dev/null
    assert_rc 0 "uninstall"
    assert_file "$backup" "uninstall's sweep leaves the user's allowed_signers.backup"
    assert_eq "$(<"$backup")" "$(rk_signers alpha)" "with its content"
}

run_file_tests
