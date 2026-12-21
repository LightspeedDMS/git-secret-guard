#!/usr/bin/env bash
# shellcheck shell=bash
# ^ order sourced after tests/support/lib.sh; the release key fixtures of #104 for tests/install, tests/autoupdate and tests/bootstrap
# ^ security throwaway ed25519 keys made in the sandbox with an empty passphrase; the project key and its private file are never used
# ^ coupled lib/install/install_release_key.sh:GSG_RELEASE_PRINCIPAL; the tree's key file and the recorded one name this principal

RK_PRINCIPAL=git-secret-guard-release
# ^ coupled tests/platform/macos-system-e2e.sh sources it without lib.sh (SANDBOX, TEST_IS_WINDOWS, RK_KEYGEN, gitx its own); rk_key to rk_tag only
RK_KEYGEN=""
# ^ coupled lib/install/install_release_key.sh:GSG_RELEASE_KEY_REL, the key file of a tree
RK_REL=lib/install/allowed_signers

# ^ invariant sets RK_KEYGEN = the ssh-keygen of the test PATH; without one the test is skipped, saying why
rk_require() {
    RK_KEYGEN="$(env -i PATH="$TEST_BASE_PATH" bash -c 'type -P ssh-keygen' </dev/null)" || RK_KEYGEN=""
    if [ -z "$RK_KEYGEN" ]; then skip_test "no ssh-keygen on PATH; signed release tags need OpenSSH 8.2 or newer"; fi
}

# ^ invariant prints PATH as native git reads it; the MSYS form on Windows is not a path git.exe can open
rk_native() { if [ "$TEST_IS_WINDOWS" -eq 1 ]; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

# ^ invariant rk_key NAME makes $SANDBOX/rk-keys/NAME and NAME.pub once; later calls of the same file reuse them
rk_key() {
    local k="$SANDBOX/rk-keys/$1"
    if [ -f "$k" ] && [ -f "$k.pub" ]; then return 0; fi
    mkdir -p -- "$SANDBOX/rk-keys" && rm -f -- "$k" "$k.pub" || return 1
    "$RK_KEYGEN" -q -t ed25519 -N '' -C "$1" -f "$k" </dev/null
}

# ^ invariant prints the one allowed_signers line of key NAME, as the tree's key file and the recorded file hold it
rk_signers() {
    local -a pub=()
    rk_key "$1" || return 1
    read -r -a pub <"$SANDBOX/rk-keys/$1.pub" || return 1
    printf '%s namespaces="git" %s %s\n' "$RK_PRINCIPAL" "${pub[0]}" "${pub[1]}"
}

# ^ invariant prints the SHA256 fingerprint of key NAME as ssh-keygen -l shows it
rk_fpr() {
    local out
    rk_key "$1" || return 1
    out="$("$RK_KEYGEN" -l -E sha256 -f "$SANDBOX/rk-keys/$1.pub")" || return 1
    out="${out#* }"
    printf '%s' "${out%% *}"
}

# ^ invariant rk_put TREE NAME... writes the key file of TREE with one comment line and the line of each key NAME, in the order given
rk_put() {
    local tree="$1" name
    shift
    mkdir -p -- "$tree/${RK_REL%/*}" || return 1
    {
        printf '# test release key\n' || return 1
        for name in "$@"; do rk_signers "$name" || return 1; done
    } >"$tree/$RK_REL"
}

# ^ invariant rk_tag REPO NAME TAG makes the annotated tag TAG at HEAD of REPO, signed with key NAME through ssh-keygen
rk_tag() {
    rk_key "$2" || return 1
    gitx -C "$1" -c gpg.format=ssh -c gpg.ssh.program="$(rk_native "$RK_KEYGEN")" -c user.signingkey="$(rk_native "$SANDBOX/rk-keys/$2")" \
        tag -s "$3" -m "$3"
}

# ^ invariant rk_no_staged_record_then_uninstall LABEL; no allowed_signers.* beside the record; the installed uninstall leaves no state dir (r6 N1)
rk_no_staged_record_then_uninstall() {
    assert_eq "$(compgen -G "$LC_STATE/allowed_signers.*" | wc -l | tr -d ' ')" 0 "$1: no staged record file is left beside the record"
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$LC_DATA/bin/git-secret-guard" uninstall </dev/null
    assert_rc 0 "$1: uninstall"
    assert_no_file "$LC_STATE" "$1: uninstall removes the state dir"
}
