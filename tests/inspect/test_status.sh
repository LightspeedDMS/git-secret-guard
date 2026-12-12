#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

lc_which() {
    # shellcheck disable=SC2016
    env -i HOME="$SANDBOX/home" PATH="$SANDBOX/pathbin:$TEST_BASE_PATH" bash -c 'type -P "$1"' _ "$1" </dev/null
}

# ^ coupled issue #72 lc_begin keeps the CLI folder off PATH; status reports it as information only, never as a PROBLEM or a WARNING
test_status_shows_the_installation() {
    fresh_install
    gsg llm-scan disable
    gsg status
    assert_rc 0 "status after install"
    assert_contains "$OUT" "  info     CLI folder: $LC_BIN is not on the PATH this shell runs with" "the CLI folder information line"
    # shellcheck disable=SC2016 # the line to add is expected literally, $HOME and $PATH stay unexpanded
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then assert_contains "$OUT" 'add this line to your shell startup file: export PATH="$HOME/.local/bin:$PATH"' "with the line to add"; fi
    assert_contains "$OUT" "summary: 0 problems, 0 warnings" "no problem and no warning is counted"
    assert_contains "$OUT" "git in use: " "the git line exists on every run"
    assert_contains "$OUT" "(git $("$GIT" --version | sed -e 's/^git version //' -e 's/ (Apple Git-[0-9]*)//' -e 's/.windows.*//' -e 's/.vfs.*//'))" "with the version"
    assert_eq "$(st_tmp_listing)" "" "the throwaway repository is gone"
    assert_contains "$OUT" "installed version: $(<"$GSG_PROJECT/VERSION")" "version"
    assert_contains "$OUT" "hook command: $LC_DATA/hooks/secret-scan" "hook command path"
    assert_contains "$OUT" "global config: matches" "config matches"
    assert_contains "$OUT" "previous core.hooksPath: unset" "recorded hooksPath"
    assert_contains "$OUT" "tools installed by us: trufflehog betterleaks" "which tools install downloaded"
    assert_contains "$OUT" "  ok       trufflehog: $LC_BIN/trufflehog$LC_EXE 3.99.2 (pinned 3.99.2)"$'\n' "trufflehog path and version, the level says ok"
    assert_contains "$OUT" "  ok       betterleaks: $LC_BIN/betterleaks$LC_EXE 1.9.0 (pinned 1.9.0)"$'\n' "betterleaks path and version"
    assert_contains "$OUT" "jq: $(lc_expected_jq)" "jq path"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then assert_contains "$OUT" "taskkill: " "process tool"; else assert_contains "$OUT" "setsid: $(lc_which setsid)" "setsid path"; fi
    assert_contains "$OUT" "timeout: $(lc_which timeout)" "timeout path"
    assert_eq "$ERR" "git-secret-guard: note: GIT_CONFIG_GLOBAL is set; the global git config used is $SANDBOX/gitconfig" "stderr is only the one-line note"
}

# ^ invariant st_release LINE... writes the release record by hand with the installed version; tests/install and tests/autoupdate check what install writes
st_release() { printf '%s\n' 'git-secret-guard release record 1' "version=$(<"$GSG_PROJECT/VERSION")" "$@" >"$LC_STATE/release"; }

# ^ invariant #128; one install, every case of the key line and the verdict line in status; doctor once with a broken key and a verified update
# ^ invariant an invalid reenabled record (#148) rides on the first status run and the doctor run; one WARNING, never a PROBLEM, its lines not shown
test_status_and_doctor_show_the_release_key_and_whether_the_installed_release_was_verified() {
    local v rec fpr two case_name
    fresh_install && rk_require || return 1
    v="$(<"$GSG_PROJECT/VERSION")" rec="$LC_STATE/allowed_signers" fpr="$(rk_fpr alpha)" two="$(rk_fpr alpha), $(rk_fpr beta)"
    rk_signers alpha >"$rec" && cp -p -- "$LC_DATA/settings" "$SANDBOX/settings.keep" || return 1
    st_release verdict=verified by=install "tag=v$v" "signers=${two/, / }" || return 1
    printf 're-enabled\tno header above this line\n' >"$LC_STATE/reenabled" || return 1
    gsg status
    assert_rc 0 "a verified release with a usable record; a WARNING never changes the status of status"
    assert_contains "$OUT" "  ok       release key: $fpr ($rec)"$'\n' "the recorded key by its fingerprint"
    assert_contains "$OUT" "  ok       installed release v$v: verified at install (tag v$v, signed by one of $two)"$'\n' "two keys: one of them signed"
    assert_contains "$OUT" "  WARNING  last install: the record of the last install ($LC_STATE/reenabled) is not valid (line 1 is not its header); the next install replaces it" "one WARNING"
    assert_contains "$OUT" "summary: 0 problems, 1 warning" "counted as a warning"
    assert_not_contains "$OUT" "no header above this line" "its lines are not shown"
    rm -f -- "$LC_STATE/reenabled" || return 1
    rm -f -- "$LC_STATE/release" && printf 'SSH_KEYGEN_BIN=%s\n' "$SANDBOX/no-keygen" >>"$LC_DATA/settings" || return 1
    gsg status
    assert_contains "$OUT" "  info     installed release v$v: unknown (no record of it; installs by 1.9.0 and older keep none)"$'\n' "an older install"
    assert_contains "$OUT" "  info     release key: ssh-ed25519 ($rec; fingerprint not shown: ssh-keygen is missing or not executable ($SANDBOX/no-keygen))"$'\n' "the raw key type"
    cp -p -- "$SANDBOX/settings.keep" "$LC_DATA/settings" && rm -f -- "$rec" || return 1
    st_release verdict=not-verified by=install "reason=HEAD is not at a release tag" || return 1
    gsg status
    assert_contains "$OUT" "  info     installed release v$v: not a verified release (HEAD is not at a release tag)"$'\n' "an unverified install"
    assert_contains "$OUT" "  info     release key: none recorded ($rec)"$'\n' "no record without auto-update"
    assert_contains "$OUT" "summary: 0 problems, 0 warnings" "neither is a warning"
    cp -p -- "$LC_STATE/state" "$SANDBOX/state.keep" || return 1
    awk '/^auto_update=/ { next } 1; END { print "auto_update=yes" }' "$SANDBOX/state.keep" >"$LC_STATE/state" || return 1
    gsg status
    assert_contains "$OUT" "  WARNING  release key: none recorded ($rec); auto-update skips every release (no-signing-key); run install from a release"$'\n' "with auto-update"
    cp -p -- "$SANDBOX/state.keep" "$LC_STATE/state" || return 1
    # ^ external MSYS reports every file as the user's with made-up mode bits => no owner or mode check on Windows; a directory there
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then case_name=directory; mkdir -- "$rec"; else case_name=group-writable; rk_signers alpha >"$rec" && chmod 664 -- "$rec"; fi || return 1
    gsg status
    assert_rc 1 "a record that cannot be used is a problem [$case_name]"
    assert_contains "$OUT" "  PROBLEM  release key: the recorded release key cannot be used, $rec is " "names the record [$case_name]"
    assert_contains "$OUT" "; auto-update skips every release (bad-signing-key) and install refuses; remove it and run install from a release"$'\n' "and what follows [$case_name]"
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then assert_contains "$OUT" "$rec is writable by group or others" "the reason of the record check"; fi
    st_release verdict=verified by=update "tag=v$v" "signers=$fpr" && printf 're-enabled\tno header above this line\n' >"$LC_STATE/reenabled" || return 1
    gsg doctor --roots "$SANDBOX/repos"
    assert_rc 1 "doctor exits 1 for it"
    assert_contains "$OUT" "  PROBLEM  release key: the recorded release key cannot be used, $rec is " "with the same words"
    assert_contains "$OUT" "  ok       installed release v$v: verified at update (tag v$v, signed by $fpr)"$'\n' "one key: signed by it"
    assert_contains "$OUT" "  WARNING  last install: the record of the last install ($LC_STATE/reenabled) is not valid" "the invalid record is a WARNING in doctor too"
    assert_eq "$(printf '%s\n' "$OUT" | grep -c '^  PROBLEM')" 1 "the release key is the only problem; the reenabled record adds none"
}

test_status_is_silent_about_the_cli_folder_when_it_is_on_path() {
    fresh_install
    set_env PATH="$LC_BIN/:$SANDBOX/pathbin:$TEST_BASE_PATH"
    gsg status
    assert_rc 0 "status after install"
    assert_not_contains "$OUT" "CLI folder" "the folder is on PATH, spelled with a trailing slash"
}

test_status_shows_the_recorded_hooks_path_and_backup() {
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    mkdir -p -- "$LC_HOME/.config/git/hooks" && printf 'x\n' >"$LC_HOME/.config/git/hooks/pre-commit" || return 1
    # shellcheck disable=SC2088
    git_literal_config --global core.hooksPath '~/.config/git/hooks' || return 1
    gsg install --replace-hooks-path
    assert_rc 0 "takeover"
    gsg status
    assert_rc 0 "status"
    assert_contains "$OUT" "previous core.hooksPath: ~/.config/git/hooks" "verbatim, not expanded"
    assert_contains "$OUT" "hooks backup: $(state_value backup_path)" "backup location"
}

# ^ invariant st_keep saves the files the drift cases change, st_restore puts them back => one install serves every case
st_keep() {
    rm -rf -- "$SANDBOX/keep" && mkdir -p -- "$SANDBOX/keep" || return 1
    cp -p -- "$SANDBOX/gitconfig" "$LC_DATA/settings" "$LC_DATA/hooks/secret-scan" "$LC_BIN/trufflehog$LC_EXE" "$LC_BIN/betterleaks$LC_EXE" "$SANDBOX/keep/"
}

st_restore() {
    cp -p -- "$SANDBOX/keep/gitconfig" "$SANDBOX/gitconfig" && cp -p -- "$SANDBOX/keep/settings" "$LC_DATA/settings" &&
        cp -p -- "$SANDBOX/keep/secret-scan" "$LC_DATA/hooks/secret-scan" &&
        cp -p -- "$SANDBOX/keep/trufflehog$LC_EXE" "$SANDBOX/keep/betterleaks$LC_EXE" "$LC_BIN/"
}

# ^ why three runs of several drifts each, not one install per drift; status prints a line per check, no drift here hides another
test_status_flags_every_kind_of_drift_and_exits_1() {
    fresh_install && st_keep || return 1
    git_literal_config --global --replace-all hook.git-secret-guard.command /elsewhere/secret-scan || return 1
    rm -f -- "$LC_DATA/hooks/secret-scan" || return 1
    printf '#!/bin/sh\necho "trufflehog 3.0.0"\n' >"$LC_BIN/trufflehog$LC_EXE" || return 1
    gsg status
    assert_rc 1 "a changed command, a missing hook script and a tool at another version"
    assert_contains "$OUT" "global config: MISMATCH" "a changed command: flagged"
    assert_contains "$OUT" "command=[/elsewhere/secret-scan]" "shows what is configured"
    assert_contains "$OUT" "want [$(lc_hook_command "$LC_DATA")]" "and what is expected"
    assert_contains "$OUT" "hook command: $LC_DATA/hooks/secret-scan (MISSING or not executable)" "a missing hook script: flagged"
    assert_contains "$OUT" "trufflehog: $LC_BIN/trufflehog$LC_EXE 3.0.0 (pinned 3.99.2) MISMATCH" "a tool at another version: flagged with both versions"
    assert_contains "$OUT" "  ok       betterleaks: $LC_BIN/betterleaks$LC_EXE 1.9.0 (pinned 1.9.0)"$'\n' "the other tool is still ok"

    st_restore || return 1
    gitx config --global --add hook.git-secret-guard.event pre-push || return 1
    rm -f -- "$LC_BIN/betterleaks$LC_EXE" || return 1
    gsg status
    assert_rc 1 "a third event and a missing tool"
    assert_contains "$OUT" "global config: MISMATCH" "a third event: flagged"
    assert_contains "$OUT" "betterleaks: $LC_BIN/betterleaks$LC_EXE (MISSING or not executable)" "a missing tool: flagged"

    st_restore || return 1
    rm -f -- "$LC_DATA/settings" || return 1
    gsg status
    assert_rc 1 "missing settings"
    assert_contains "$OUT" "settings: $LC_DATA/settings (MISSING or unreadable)" "flagged"

    fresh_install
    gsg status
    assert_rc 0 "a fresh install after the mutations is whole again: the saved copy never carries a mutation"
}

test_status_lists_the_originals_install_moved_aside() {
    fresh_install
    gsg status
    assert_contains "$OUT" "originals moved aside: none" "a clean install moved nothing"
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    mkdir -p -- "$LC_BIN" && printf '#!/bin/sh\necho "betterleaks version 8.18.4"\n' >"$LC_BIN/betterleaks$LC_EXE" && chmod 755 "$LC_BIN/betterleaks$LC_EXE" || return 1
    gsg install
    assert_rc 0 "install over the user's betterleaks"
    gsg status
    assert_rc 0 "status"
    assert_contains "$OUT" "originals moved aside: betterleaks.gsg-replaced-" "the aside file is named"
}

test_status_judges_versions_exactly_like_install_does() {
    fresh_install
    printf '#!/bin/sh\necho "betterleaks version 1.9.0-rc1"\n' >"$LC_BIN/betterleaks$LC_EXE" || return 1
    printf '#!/bin/sh\necho "trufflehog 3.99.2.1"\n' >"$LC_BIN/trufflehog$LC_EXE" || return 1
    gsg status
    assert_rc 1 "a pre-release and a four-part version are not the pin"
    assert_contains "$OUT" "betterleaks: $LC_BIN/betterleaks$LC_EXE 1.9.0-rc1 (pinned 1.9.0) MISMATCH" "betterleaks 1.9.0-rc1"
    assert_contains "$OUT" "trufflehog: $LC_BIN/trufflehog$LC_EXE 3.99.2.1 (pinned 3.99.2) MISMATCH" "trufflehog 3.99.2.1"
    printf '#!/bin/sh\necho "betterleaks version v1.9.0"\n' >"$LC_BIN/betterleaks$LC_EXE" || return 1
    printf '#!/bin/sh\necho "trufflehog 3.99.2"\n' >"$LC_BIN/trufflehog$LC_EXE" || return 1
    gsg status
    assert_rc 0 "install's own accepted spellings (v-prefix) are ok"
    assert_contains "$OUT" "  ok       betterleaks: $LC_BIN/betterleaks$LC_EXE " "the v-prefixed betterleaks is ok"
    assert_not_contains "$OUT" "MISMATCH" "and nothing is flagged"
}

# ^ coupled lc_begin puts $SANDBOX/pathbin first on the CLI PATH => a git written there is the one status measures
# ^ invariant st_git_stub [VERSION [WORD [MESSAGE [stall]]]] answers --version with VERSION (default the real answer)
# ^ invariant a call with the argument WORD prints MESSAGE and exits 3, or sleeps after writing its pid to git.stalled; every other call runs the real git
st_git_stub() {
    local ver="${1:-}" word="${2:-}" msg="${3:-}" stall="${4:-}"
    rm -f -- "$SANDBOX/git.version" "$SANDBOX/git.fail.word" "$SANDBOX/git.fail.msg" "$SANDBOX/git.stall" "$SANDBOX/git.stalled"
    if [ -n "$ver" ]; then printf '%s\n' "$ver" >"$SANDBOX/git.version" || return 1; fi
    if [ -n "$word" ]; then printf '%s' "$word" >"$SANDBOX/git.fail.word" && printf '%s\n' "$msg" >"$SANDBOX/git.fail.msg" || return 1; fi
    if [ -n "$stall" ]; then : >"$SANDBOX/git.stall" || return 1; fi
    cat >"$SANDBOX/pathbin/git" <<'EOF' || return 1
#!/bin/sh
d="${0%/*}/.."
if [ "$1" = --version ] && [ -f "$d/git.version" ]; then cat "$d/git.version"; exit 0; fi
if [ -f "$d/git.fail.word" ]; then
    w="$(cat "$d/git.fail.word")"
    for a in "$@"; do
        if [ "$a" = "$w" ]; then
            if [ -f "$d/git.stall" ]; then echo $$ >"$d/git.stalled"; exec sleep 30; fi
            cat "$d/git.fail.msg" >&2
            exit 3
        fi
    done
fi
exec "$(cat "$d/real-git")" "$@"
EOF
    chmod 755 "$SANDBOX/pathbin/git"
}

# ^ invariant the old git is first on PATH => it is the git in use; the real one stays behind it as the wrapper's target
test_status_skips_the_hook_check_when_the_git_is_too_old_or_unreadable() {
    fresh_install
    st_git_stub "git version 2.20.1" hook "git: 'hook' is not a git command" || return 1
    gsg status
    assert_rc 1 "an old git"
    assert_contains "$OUT" "git in use: $SANDBOX/pathbin/git (git 2.20.1) MISMATCH" "one clear line"
    assert_not_contains "$OUT" "hook list" "no second line from a command the old git lacks"
    assert_not_contains "$OUT" "hook enabled" "and no third"
    st_git_stub "none of your business" hook "git: 'hook' is not a git command" || return 1
    gsg status
    assert_rc 1 "an unreadable version"
    assert_contains "$OUT" "version unreadable" "says so"
    assert_not_contains "$OUT" "hook list" "the check is skipped as well"
}

test_status_ignores_an_old_git_that_is_not_first_on_path() {
    fresh_install
    mkdir -p -- "$SANDBOX/lastbin" || return 1
    printf '#!/bin/sh\necho "git version 2.52.0"\n' >"$SANDBOX/lastbin/git" && chmod 755 "$SANDBOX/lastbin/git" || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH:$SANDBOX/lastbin"
    gsg status
    assert_rc 0 "an old git behind the first one is the doctor's business"
    assert_not_contains "$OUT" "2.52.0" "and not named"
}

test_status_exits_1_with_a_message_when_there_is_no_git_on_path() {
    fresh_install
    lc_path_without git || return 1
    gsg status
    assert_rc 1 "no git at all"
    assert_contains "$ERR" "git is not on PATH" "says why"
}

test_status_counts_a_missing_jq_setsid_taskkill_or_timeout_as_a_problem() {
    local key name
    fresh_install && cp -p -- "$LC_DATA/settings" "$SANDBOX/settings.kept" || return 1
    # ^ why one run per key, not all keys broken at once; status ends its tools section at the first missing tool
    for key in JQ_BIN SETSID_BIN TASKKILL_BIN TIMEOUT_BIN; do
        cp -p -- "$SANDBOX/settings.kept" "$LC_DATA/settings" || return 1
        if ! grep -q "^$key=" "$LC_DATA/settings"; then continue; fi
        sed -i "s#^$key=.*#$key=/nonexistent/tool#" "$LC_DATA/settings" || return 1
        gsg status
        name="${key%_BIN}"
        name="${name,,}"
        assert_rc 1 "[$key] a missing tool stops every commit"
        assert_contains "$OUT" "$name: /nonexistent/tool (MISSING or not executable)" "[$key] flagged"
    done
}

# ^ external a git older than 2.26 has no --show-scope => the lines needing it say so; status still ends with the tools and exits 1
# shellcheck disable=SC2016
test_status_with_a_git_older_than_2_26_reads_cleanly_and_never_says_yes() {
    fresh_install
    printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = --show-scope ]; then echo "error: unknown option \\`show-scope'"'"'" >&2; exit 129; fi; done\nif [ "$1" = --version ]; then echo "git version 2.20.0"; exit 0; fi\nexec %s "$@"\n' "$GIT" >"$SANDBOX/pathbin/git" || return 1
    chmod 755 "$SANDBOX/pathbin/git"
    gsg status
    assert_rc 1 "an old git"
    assert_not_contains "$OUT$ERR" "unknown option" "no stray git error"
    assert_not_contains "$OUT" "hook enabled" "no verdict from a git that cannot give one"
    assert_contains "$OUT" "core.hooksPath (effective): not read" "said plainly"
    assert_contains "$OUT" "trufflehog" "the tool lines still follow"
}

# shellcheck disable=SC2016
test_status_names_usr_bin_git_when_bin_is_a_link_and_comes_first() {
    local r="$SANDBOX/rootfs"
    fresh_install
    mkdir -p -- "$r/usr/bin" || return 1
    printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version 2.52.0"; exit 0; fi\nexec %s "$@"\n' "$GIT" >"$r/usr/bin/git" || return 1
    chmod 755 "$r/usr/bin/git"
    ln -s usr/bin "$r/bin" || return 1
    set_env GSG_GITUP_ROOT="$r" PATH="$r/bin:$SANDBOX/pathbin:$TEST_BASE_PATH"
    gsg status
    assert_rc 1 "an old git first"
    assert_contains "$OUT" "git in use: $r/usr/bin/git (git 2.52.0)" "the real spelling, not the link"
    assert_contains "$OUT" "commits are not scanned" "says what it means"
    assert_contains "$OUT" "install --upgrade-git" "and what to run"
    assert_not_contains "$OUT" "$r/bin/git" "the link spelling appears nowhere"
}

# ^ invariant gitconfig.installed = the global config right after install; a case appends one raw [hook SECTION] block => repeated and value-less keys work
st_hook_case() {
    local section="$1" want="$2" line
    shift 2
    cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
    { printf '[hook "%s"]\n' "$section"; for line in "$@"; do printf '\t%s\n' "$line"; done; } >>"$SANDBOX/gitconfig" || return 1
    gsg status
    assert_rc "$want" "hook.$section.enabled [$*]"
}

st_install_for_hook_cases() {
    fresh_install
    cp -- "$SANDBOX/gitconfig" "$SANDBOX/gitconfig.installed"
}

st_tmp_listing() { ls -A -- "$SANDBOX/tmp"; }

# ^ external native git reads GIT_CONFIG_SYSTEM and GIT_DIR itself; on Windows they must be C:/ paths
st_native_sandbox() { if [ "$TEST_IS_WINDOWS" -eq 1 ]; then printf '%s' "$TEST_SANDBOX_MIXED"; else printf '%s' "$SANDBOX"; fi; }

test_status_exits_1_for_every_enabled_value_git_reads_as_off() {
    local section v line
    st_install_for_hook_cases || return 1
    # ^ why four values, not every spelling; git's parser judges each (hp_bool_value); more spellings in test_doctor.sh
    for section in $(git_enabled_sections); do
        for v in false 0 '' '""'; do
            st_hook_case "$section" 1 "enabled = $v"
            assert_contains "$OUT" "hook enabled: MISMATCH (git hook list pre-commit shows git-secret-guard as" "reported by what git says [$v]"
            assert_contains "$OUT" "hook.$section.enabled" "names the key [$v]"
            assert_contains "$OUT" "commits are not scanned" "says what it means [$v]"
            if [ "$v" = false ]; then
                assert_eq "$(grep -c 'hook enabled: MISMATCH' <<<"$OUT")" 1 "one MISMATCH line for the key that disables [$section]"
                line="$(printf '%s\n' "$OUT" | grep ' hook enabled: ')"
                assert_contains "$line" "hook.$section.enabled=false in the global config" "key, value and scope [$section]"
                assert_contains "$line" "remove the line from" "and the way back [$section]"
                assert_not_contains "$line" "$LC_DATA/hooks" "not the hook command that is configured [$section]"
            fi
        done
        st_hook_case "$section" 1 "enabled = false" "enabled = garbage"
        assert_contains "$OUT" "hook.$section.enabled=false in the global config" "an unreadable value after false does not switch it back on, and the deciding value is named"
    done
}

test_status_stays_quiet_for_every_enabled_value_git_reads_as_on() {
    local v
    st_install_for_hook_cases || return 1
    # ^ invariant git hook list says enabled => status never runs its scan; true and an unparsable value are the two shapes
    # ^ perf the two keys share a run; a wrong alarm from either shows => the absence checks still cover every case
    for v in "true|garbage" "garbage|true" $'false\n\tenabled = true|false\n\tenabled = true'; do
        cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
        printf '[hook "git-secret-guard"]\n\tenabled = %s\n[hook "pre-commit"]\n\tenabled = %s\n' "${v%%|*}" "${v#*|}" >>"$SANDBOX/gitconfig" || return 1
        gsg status
        assert_rc 0 "hook.git-secret-guard.enabled and hook.pre-commit.enabled [$v]"
        assert_not_contains "$OUT" "MISMATCH (git hook list" "no false alarm [$v]"
        assert_not_contains "$OUT" "hook list: MISMATCH" "no false alarm [$v]"
    done
}

test_status_says_why_a_value_less_enabled_key_blocks_every_commit() {
    local section
    st_install_for_hook_cases || return 1
    for section in git-secret-guard pre-commit; do
        st_hook_case "$section" 1 "enabled"
        assert_contains "$OUT" "hook list: MISMATCH (git hook list pre-commit failed with exit" "git itself refuses the listing"
        assert_contains "$OUT" "hook.$section.enabled" "git's own message names the key"
        assert_contains "$OUT" "hook enabled: hook.$section.enabled has no value in the global config" "and the scan names scope and file"
    done
}

test_status_exits_1_when_the_hook_is_missing_from_the_listing() {
    st_install_for_hook_cases || return 1
    gitx config --global --unset-all hook.git-secret-guard.event || return 1
    gsg status
    assert_rc 1 "no event reaches the hook"
    assert_contains "$OUT" "hook list: MISMATCH (git-secret-guard is not in git hook list pre-commit" "says which"

    cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
    gitx config --global --unset hook.git-secret-guard.command || return 1
    gsg status
    assert_rc 1 "an event without its command"
    assert_contains "$OUT" "hook list: MISMATCH (git hook list pre-commit failed with exit 128" "git itself refuses the half-configured hook"
    assert_contains "$OUT" "'hook.git-secret-guard.command' must be configured" "and its words name the key"
}

test_status_flags_an_old_install_that_has_only_the_pre_commit_event() {
    fresh_install
    gitx config --global --replace-all hook.git-secret-guard.event pre-commit || return 1
    gsg status
    assert_rc 1 "a 0.3.x config: the message is not scanned"
    assert_contains "$OUT" "global config: MISMATCH (event=[pre-commit] want [pre-commit commit-msg])" "the config line names both events and only the event part"
    assert_not_contains "$OUT" "command=[" "the matching command is not repeated"
    assert_contains "$OUT" "hook list: MISMATCH (git-secret-guard is not in git hook list commit-msg, so commit messages are not scanned; run git-secret-guard install)" "git's own verdict for the second event"
    gsg install
    assert_rc 0 "install repairs it"
    gsg status
    assert_rc 0 "status is clean again"
}

test_status_flags_commit_msg_switched_off_by_its_event_key() {
    st_install_for_hook_cases || return 1
    case "$(git_enabled_sections)" in *pre-commit*) ;; *) return 0 ;; esac
    st_hook_case commit-msg 1 "enabled = false"
    assert_contains "$OUT" "hook enabled: MISMATCH (git hook list commit-msg shows git-secret-guard as event-disabled by hook.commit-msg.enabled, so commit messages are not scanned)" "reported by what git says"
    assert_contains "$OUT" "hook.commit-msg.enabled=false in the global config" "the setting is located"
    assert_not_contains "$OUT" "git hook list pre-commit shows" "the lines run is still listed"
    assert_contains "$OUT" "disables the commit-msg event: commit messages are not scanned (lines still are)" "per-event wording"
    assert_not_contains "$OUT" "switches the hook off, commits are not scanned" "the lines scan still runs"
}

test_status_names_the_version_difference_when_the_installed_share_lacks_a_library() {
    fresh_install
    rm -f -- "$LC_DATA/lib/core/message.sh" || return 1
    printf '0.3.7\n' >"$LC_DATA/VERSION" || return 1
    gsg status
    assert_rc 1 "an older share is a MISMATCH"
    assert_contains "$OUT" "hook libraries: MISMATCH (the installed hook is git-secret-guard 0.3.7, this CLI is $(<"$GSG_PROJECT/VERSION"); run git-secret-guard install)" "the line names both versions and the way out"
    assert_not_contains "$OUT" "blocks every commit" "the installed hook never loads the library, so it does not block"
    assert_not_contains "$OUT" "cannot read" "no per-file complaint about a file the older hook does not use"
}

test_status_reads_a_disable_in_the_system_config() {
    local section sys
    st_install_for_hook_cases || return 1
    sys="$(st_native_sandbox)/sysconfig"
    set_env GIT_CONFIG_NOSYSTEM=0 "GIT_CONFIG_SYSTEM=$sys"
    for section in $(git_enabled_sections); do
        printf '[hook "%s"]\n\tenabled = false\n' "$section" >"$SANDBOX/sysconfig" || return 1
        gsg status
        assert_rc 1 "a system-wide disable of hook.$section.enabled"
        assert_contains "$OUT" "hook.$section.enabled=false in the system config" "names key and scope"
    done
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >"$SANDBOX/sysconfig" || return 1
    printf '[hook "git-secret-guard"]\n\tenabled = garbage\n' >>"$SANDBOX/gitconfig" || return 1
    gsg status
    assert_rc 1 "system false stays off under a global value git cannot read"
    assert_contains "$OUT" "hook.git-secret-guard.enabled=false in the system config" "and the system value is the one named"
    : >"$SANDBOX/sysconfig"
    cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
    gsg status
    assert_rc 0 "an empty system config changes nothing"
}

test_status_sees_a_disable_given_through_the_environment() {
    fresh_install
    set_env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=hook.git-secret-guard.enabled GIT_CONFIG_VALUE_0=false
    gsg status
    assert_rc 1 "a command-scope disable"
    assert_contains "$OUT" "hook.git-secret-guard.enabled=false in the command config" "names key and scope"
    assert_contains "$OUT" "unset the setting in the environment" "and says where to remove it"

    case "$(git_enabled_sections)" in *pre-commit*) ;; *) return 0 ;; esac
    EXTRA_ENV=()
    set_env "GIT_CONFIG_PARAMETERS='hook.pre-commit.enabled'='false'"
    gsg status
    assert_rc 1 "a disable passed down by git -c"
    assert_contains "$OUT" "hook.pre-commit.enabled" "names the key"
}

test_status_ignores_the_repository_a_caller_points_git_at() {
    local repo
    fresh_install
    repo="$(st_native_sandbox)/localrepo"
    gitx init -q --bare "$repo" || return 1
    printf '[hook "git-secret-guard"]\n\tenabled = true\n' >>"$SANDBOX/localrepo/config" || return 1
    gitx config --global hook.git-secret-guard.enabled false || return 1
    set_env "GIT_DIR=$repo" "GIT_COMMON_DIR=$repo"
    gsg status
    assert_rc 1 "status run from a hook still sees the global disable"
    assert_contains "$OUT" "hook.git-secret-guard.enabled" "names the key"
}

# ^ invariant git reports the hook off and the scan finds no setting => the line reports it plainly; git keeps the verdict
test_status_says_plainly_when_git_reports_the_hook_disabled_but_the_setting_cannot_be_located() {
    st_install_for_hook_cases || return 1
    cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >>"$SANDBOX/gitconfig" || return 1
    st_git_stub "" --show-scope "fatal: simulated" || return 1
    gsg status
    assert_rc 1 "git still decides"
    assert_contains "$OUT" "hook enabled: MISMATCH (git hook list pre-commit shows git-secret-guard as disabled" "the verdict line"
    assert_contains "$OUT" "git reports the hook disabled; the setting could not be located" "and the plain admission"
    st_git_stub "" gsg.probe=false "fatal: simulated" || return 1
    gsg status
    assert_rc 1 "a failing boolean probe leaves the verdict alone"
    assert_contains "$OUT" "the setting could not be located" "and is only a location failure"
    cp -- "$SANDBOX/gitconfig.installed" "$SANDBOX/gitconfig" || return 1
    gsg status
    assert_rc 0 "git says on, the broken scan is never asked"
    assert_not_contains "$OUT" "could not be located" "and nothing is said"
}

test_status_cleans_non_printing_characters_out_of_the_origin_file_name() {
    local inc
    case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) skip_test "Windows cannot create a file name with a control character" ;; esac
    fresh_install
    inc="$SANDBOX/inc"$'\001'"x.cfg"
    gitx config -f "$inc" hook.git-secret-guard.enabled false || return 1
    gitx config --global include.path "$inc" || return 1
    gsg status
    assert_rc 1 "an included file switches the hook off"
    assert_contains "$OUT" "hook.git-secret-guard.enabled=false in the global config" "named"
    assert_not_contains "$OUT" $'\001' "and the control character is gone from the file name"
}

test_status_reports_each_failing_git_step_and_prints_no_control_character() {
    local word esc=$'\033'
    fresh_install
    for word in rev-parse hook; do
        st_git_stub "" "$word" "${esc}[31mboom ${esc}[0m" || return 1
        gsg status
        assert_rc 1 "git $word fails"
        assert_contains "$OUT" "hook list: MISMATCH (git " "a line says which step [$word]"
        assert_contains "$OUT" "failed with exit 3" "and the exit status [$word]"
        assert_not_contains "$OUT" "$esc" "no escape sequence reaches the terminal [$word]"
        assert_eq "$(st_tmp_listing)" "" "no temp directory left behind [$word]"
    done
}

test_status_exits_1_when_only_its_own_mktemp_fails() {
    local real
    fresh_install
    real="$(lc_which mktemp)" || return 1
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$1" = -d ]; then echo "mktemp: injected failure" >&2; exit 1; fi\nexec "%s" "$@"\n' "$real" >"$SANDBOX/pathbin/mktemp" || return 1
    chmod 755 "$SANDBOX/pathbin/mktemp" || return 1
    gsg status
    assert_rc 1 "no place for the throwaway repository"
    assert_contains "$OUT" "hook list: MISMATCH (cannot create a temp directory" "says so"
    assert_contains "$OUT" "core.hooksPath (effective)" "the rest of status still ran, so the exit comes from this check alone"
}

# ^ security only the group this function started is signalled; setsid makes the sh its own group leader and kill -SIG -- -PID stays inside it
# ^ invariant st_signal_status SIGNAL stalls git hook list, signals the group, waits; sets ST_RC = the exit status of status and OUT = its output
st_signal_status() {
    local sig="$1" pid n gpid
    rm -f -- "$SANDBOX/int.rc" "$SANDBOX/int.pid"
    st_git_stub "" hook "" stall || return 1
    # shellcheck disable=SC2016
    ("$TEST_SETSID" sh -c 'echo $$ >"$1"; shift; exec "$@"' sh "$SANDBOX/int.pid" env --default-signal=INT env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$GSG_PROJECT/bin/git-secret-guard" status >"$SANDBOX/int.out" 2>&1 </dev/null
        echo $? >"$SANDBOX/int.rc") &
    for ((n = 0; n < 100; n++)); do
        if [ -e "$SANDBOX/git.stalled" ]; then break; fi
        sleep 0.1
    done
    pid="$(<"$SANDBOX/int.pid")"
    if [ ! -e "$SANDBOX/git.stalled" ]; then
        kill -KILL -- "-$pid" 2>/dev/null
        fail "status never reached the hook listing"
        return 1
    fi
    [ -n "$(st_tmp_listing)" ] || fail "the throwaway repository should exist while git is busy"
    kill "-$sig" -- "-$pid" 2>/dev/null
    for ((n = 0; n < 100; n++)); do
        if [ -e "$SANDBOX/int.rc" ]; then break; fi
        sleep 0.1
    done
    if [ ! -e "$SANDBOX/int.rc" ]; then
        kill -KILL -- "-$pid" 2>/dev/null
        fail "status did not end after SIG$sig"
        return 1
    fi
    ST_RC="$(<"$SANDBOX/int.rc")"
    OUT="$(<"$SANDBOX/int.out")"
    for ((n = 0; n < 100; n++)); do
        if [ -z "$(st_tmp_listing)" ]; then break; fi
        sleep 0.1
    done
    # ^ invariant git must not outlive the signal => timeout without --foreground would move it into its own group, out of reach of Ctrl-C
    gpid="$(<"$SANDBOX/git.stalled")"
    for ((n = 0; n < 50; n++)); do
        if ! kill -0 "$gpid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$gpid" 2>/dev/null; then
        kill -KILL "$gpid" 2>/dev/null
        fail "git (pid $gpid) was still running after SIG$sig ended status"
    fi
}

test_an_interrupted_status_leaves_no_temp_directory() {
    fresh_install
    st_signal_status TERM || return 1
    assert_eq "$ST_RC" 143 "killed by SIGTERM"
    assert_eq "$(st_tmp_listing)" "" "SIGTERM removed the throwaway repository"
}

test_an_interrupt_during_the_hook_check_stops_status_with_130() {
    fresh_install
    st_signal_status INT || return 1
    assert_eq "$ST_RC" 130 "Ctrl-C ends status"
    assert_not_contains "$OUT" "core.hooksPath (effective)" "none of the later lines is printed"
    assert_not_contains "$OUT" "tools:" "status does not carry on"
    assert_eq "$(st_tmp_listing)" "" "SIGINT removed the throwaway repository"
}

# ^ external bash 5.3 (macOS) starts a procsub child with SIGINT ignored => git outlived Ctrl-C; Linux bashes hide it => the code shape is pinned
# ^ invariant behaviour = test:test_an_interrupt_during_the_hook_check_stops_status_with_130; here git stays a foreground command of hooklist_read on every bash
test_the_hook_list_call_runs_in_the_foreground_not_in_a_process_substitution() {
    local body
    body="$(awk '/^hooklist_read\(\) \{/ { on = 1 } on && !/^[[:space:]]*#/ { print } on && /^\}/ { exit }' "$GSG_PROJECT/lib/install/hookspath.sh")" || return 1
    # shellcheck disable=SC2016
    assert_contains "$body" 'hook list "$event" 2>"$errfile" >"$outfile"' "git writes to a file as a foreground command"
    assert_not_contains "$body" '<(' "no process substitution in hooklist_read"
}

# ^ invariant a failed redirect of git's output lands in the error file => first_message reports it and no raw bash line reaches the user's stderr
test_an_unwritable_hook_list_output_file_gives_a_clean_message_not_a_raw_bash_error() {
    mkdir -p -- "$SANDBOX/hl/err.txt.out" || return 1
    # shellcheck disable=SC2016
    run_cap env -i PATH="$TEST_BASE_PATH" bash -c 'GSG_ROOT=$1; source "$1/lib/core/common.sh" && source "$1/lib/install/tools.sh" && source "$1/lib/install/hookspath.sh" || exit 9
        GSG_GIT=$2; HL_BOUND=()
        hooklist_read "$3/err.txt" pre-commit --git-dir="$3/none"; rc=$?
        printf "rc=%s HL_RC=%s REPLY=[%s]\n" "$rc" "$HL_RC" "$REPLY"' _ "$GSG_PROJECT" "$GIT" "$SANDBOX/hl"
    assert_rc 0 "the probe shell itself ran"
    assert_contains "$OUT" "rc=1 HL_RC=1" "fails closed"
    assert_not_contains "$OUT" "REPLY=[]" "and says why"
    assert_not_contains "$ERR" "hookspath.sh: line" "no raw bash error on stderr"
}

# ^ security the probe runs no hook of the user's; git init fires reference-transaction => the repository is built by hand, nothing is initialised
# ^ invariant a reference-transaction script in core.hooksPath and a config hook for the event both write a marker; neither may exist after status or doctor
st_rt_traps() {
    mkdir -p -- "$SANDBOX/rthooks" || return 1
    printf '#!/bin/sh\necho ran >>"%s/rt.marker"\ncat >/dev/null\nexit 0\n' "$SANDBOX" >"$SANDBOX/rthooks/reference-transaction" || return 1
    chmod 755 "$SANDBOX/rthooks/reference-transaction" || return 1
    printf '#!/bin/sh\necho ran >>"%s/rt.config.marker"\ncat >/dev/null\nexit 0\n' "$SANDBOX" >"$SANDBOX/rtconfig.sh" || return 1
    chmod 755 "$SANDBOX/rtconfig.sh" || return 1
    gitx config --global core.hooksPath "$(st_native_sandbox)/rthooks" || return 1
    gitx config --global hook.rt.event reference-transaction || return 1
    gitx config --global hook.rt.command "$(st_native_sandbox)/rtconfig.sh" || return 1
}

test_status_runs_no_hook_of_the_users_while_it_asks_git() {
    fresh_install
    st_rt_traps || return 1
    gsg status
    assert_rc 0 "a healthy install"
    assert_no_file "$SANDBOX/rt.marker" "no core.hooksPath hook ran during the probe"
    assert_no_file "$SANDBOX/rt.config.marker" "and no config hook for reference-transaction ran"
}

# ^ invariant the settings' timeout binary bounds git hook list; a wrapper records the call and can fail it with 124
test_status_bounds_the_hook_listing_with_the_settings_timeout() {
    local real
    fresh_install
    real="$(sed -n 's#^TIMEOUT_BIN=##p' "$LC_DATA/settings" | head -n 1)"
    real="$(eval "printf '%s' $real")"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nprintf "%%s\n" "$*" >>"%s/timeout.log"\ncase " $* " in *" hook list "*) if [ -f "%s/timeout.fail" ]; then exit 124; fi ;; esac\nexec "%s" "$@"\n' "$SANDBOX" "$SANDBOX" "$real" >"$SANDBOX/mytimeout" || return 1
    chmod 755 "$SANDBOX/mytimeout" || return 1
    sed -i "s#^TIMEOUT_BIN=.*#TIMEOUT_BIN=$SANDBOX/mytimeout#" "$LC_DATA/settings" || return 1
    gsg status
    assert_rc 0 "a bounded listing still works"
    assert_contains "$(cat "$SANDBOX/timeout.log")" "hook list pre-commit" "git hook list ran under the timeout binary"
    : >"$SANDBOX/timeout.fail"
    gsg status
    assert_rc 1 "a listing that times out"
    assert_contains "$OUT" "hook list: MISMATCH (git hook list pre-commit failed with exit 124" "is a MISMATCH naming the exit status"
}

# ^ external a conditional include (gitdir, onbranch, hasconfig) never matches the throwaway repository => doctor sees what it switches off, status cannot
test_status_says_once_that_conditional_includes_are_only_seen_by_doctor() {
    local inc
    fresh_install
    gsg status
    assert_not_contains "$OUT" "conditional include" "nothing to say without one"
    inc="$SANDBOX/cond.cfg"
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >"$inc" || return 1
    gitx config --global "includeIf.gitdir:$(st_native_sandbox)/work/.path" "$(st_native_sandbox)/cond.cfg" || return 1
    gsg status
    assert_rc 0 "informational, not a problem"
    assert_contains "$OUT" "conditional includes: " "one plain line"
    assert_contains "$OUT" "doctor" "that points at doctor"
    assert_contains "$OUT" "gitconfig" "and names the file that holds the include"
    assert_not_contains "$OUT" "cond.cfg" "never the include path"
    assert_not_contains "$OUT" "/work/" "nor its condition"
}

test_status_accepts_a_git_found_through_a_relative_path_entry() {
    local here="$PWD"
    fresh_install
    mkdir -p -- "$SANDBOX/rb" || return 1
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$(<"$SANDBOX/real-git")" >"$SANDBOX/rb/git" || return 1
    chmod 755 "$SANDBOX/rb/git" || return 1
    set_env "PATH=rb:$SANDBOX/pathbin:$TEST_BASE_PATH"
    cd -- "$SANDBOX" || return 1
    gsg status
    cd -- "$here" || return 1
    assert_rc 0 "a healthy install with git found as rb/git"
    assert_contains "$OUT" "git in use: rb/git " "the relative path is what status reports"
    assert_not_contains "$OUT" "hook list: MISMATCH" "and the throwaway repository check uses it from any directory"
}

# ^ external status reads a relative GIT_CONFIG_GLOBAL from its own directory, git in a repository from the repo top => only an absolute value is reliable
test_status_reads_a_relative_global_config_from_the_directory_it_runs_in() {
    local here="$PWD"
    st_install_for_hook_cases || return 1
    set_env GIT_CONFIG_GLOBAL=gitconfig
    cd -- "$SANDBOX" || return 1
    gsg status
    assert_rc 0 "a healthy install with a relative GIT_CONFIG_GLOBAL"
    assert_not_contains "$OUT" "hook list: MISMATCH" "no false alarm"
    printf '[hook "git-secret-guard"]\n\tenabled = false\n' >>"$SANDBOX/gitconfig" || return 1
    gsg status
    cd -- "$here" || return 1
    assert_rc 1 "a disable in that file is still seen"
    assert_contains "$OUT" "hook.git-secret-guard.enabled" "names the key"
}

test_status_ignores_a_template_config_that_only_a_new_repository_would_copy() {
    local section tmpl
    fresh_install
    mkdir -p -- "$SANDBOX/tmpl" || return 1
    tmpl="$(st_native_sandbox)/tmpl"
    gitx config --global init.templateDir "$tmpl" || return 1
    for section in git-secret-guard pre-commit; do
        printf '[hook "%s"]\n\tenabled = false\n' "$section" >"$SANDBOX/tmpl/config" || return 1
        gsg status
        assert_rc 0 "a template that disables hook.$section.enabled copies into new repositories only"
        assert_not_contains "$OUT" "hook enabled" "no false alarm [$section]"
        assert_not_contains "$OUT" "hook list: MISMATCH" "no init failure either [$section]"
    done
}

# ^ invariant GIT_DEFAULT_HASH and GIT_DEFAULT_REF_FORMAT break only a new repository, the others name local state => none may stop a commit
# ^ why all variables in one run, not one run each; a run per variable follows only when the joint run fails, to name the culprit
test_status_ignores_bad_values_of_the_variables_git_names_as_local() {
    local v
    local -a vars=(GIT_DEFAULT_HASH=bad GIT_DEFAULT_REF_FORMAT=bad)
    fresh_install
    for v in GIT_IMPLICIT_WORK_TREE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
        GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_SHALLOW_FILE GIT_GRAFT_FILE; do
        vars+=("$v=/nonexistent/bad")
    done
    EXTRA_ENV=("${vars[@]}")
    gsg status
    if [ "$RC" -eq 0 ] && [[ $OUT != *"hook list: MISMATCH"* ]]; then return 0; fi
    fail "status trips over the bad values set together (rc $RC)"
    for v in "${vars[@]}"; do
        EXTRA_ENV=("$v")
        gsg status
        assert_rc 0 "${v%%=*} with a bad value"
        assert_not_contains "$OUT" "hook list: MISMATCH" "no false alarm [${v%%=*}]"
    done
}

# ^ invariant the lists come out of lib/core/common.sh, the file the hook reads them from => this test and status hold no copy to drift
st_share_list() {
    # shellcheck disable=SC2016
    bash -c 'source "$1/lib/core/common.sh" && if [ "$2" = libs ]; then printf "%s\n" "${GSG_HOOK_LIBS[@]}"; else printf "%s\n" "${GSG_HOOK_FILES[@]}"; fi' _ "$GSG_PROJECT" "$1"
}

st_commit_probe() {
    fresh_repo probe && stage_file src/ok.txt hello "nothing secret" || return 1
    commit_cap probe
}

test_status_exits_1_when_the_hook_library_list_is_empty_or_unset() {
    local variant file
    fresh_install || return 1
    file="$LC_DATA/lib/core/common.sh"
    cp -p -- "$file" "$SANDBOX/common.kept" || return 1
    for variant in '()' '("")' unset; do
        if [ "$variant" = unset ]; then
            sed 's/^GSG_HOOK_LIBS=.*/unset GSG_HOOK_LIBS/' "$SANDBOX/common.kept" >"$SANDBOX/common.edit" || return 1
        else
            sed "s/^GSG_HOOK_LIBS=.*/GSG_HOOK_LIBS=$variant/" "$SANDBOX/common.kept" >"$SANDBOX/common.edit" || return 1
        fi
        cat -- "$SANDBOX/common.edit" >"$file" || return 1
        run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "${TEST_BASH:-bash}" "$LC_DATA/bin/git-secret-guard" status </dev/null
        assert_rc 1 "the installed CLI, list $variant"
        assert_contains "$OUT" "hook libraries: MISMATCH (GSG_HOOK_LIBS in $file is unset or empty; the hook blocks every commit: nothing is scanned)" "list $variant: named"
        assert_not_contains "$OUT" "files present and readable" "list $variant: no healthy line"
    done
    gsg status
    assert_rc 0 "the checkout CLI reads its own common.sh, not the share's, list $variant"
}

# ^ invariant st_damage MODE PATH makes PATH missing (moved to PATH.aside) or unreadable; st_undamage MODE PATH puts it back
st_damage() { if [ "$1" = missing ]; then mv -- "$2" "$2.aside"; else chmod 000 "$2"; fi; }
st_undamage() { if [ "$1" = missing ]; then mv -- "$2.aside" "$2"; else chmod 644 "$2"; fi; }

# ^ why every file damaged in one run, not one run per file; status_hook_files prints one line per damaged file
test_status_exits_1_and_names_each_file_the_hook_reads_when_it_is_missing() {
    local rel
    local -a libs=() files=() rels=()
    fresh_install
    mapfile -t libs < <(st_share_list libs)
    mapfile -t files < <(st_share_list files)
    rels=(core/common.sh "${libs[@]}" "${files[@]}")
    gsg status
    assert_rc 0 "an intact share"
    assert_contains "$OUT" "hook libraries: ${#rels[@]} files present and readable" "the healthy line counts the files"
    for rel in "${rels[@]}"; do st_damage missing "$LC_DATA/lib/$rel" || return 1; done
    gsg status
    for rel in "${rels[@]}"; do st_undamage missing "$LC_DATA/lib/$rel" || return 1; done
    assert_rc 1 "every file missing"
    for rel in "${rels[@]}"; do
        assert_contains "$OUT" "hook libraries: MISMATCH (cannot read $LC_DATA/lib/$rel: missing; the hook blocks every commit: nothing is scanned)" "names $rel"
    done
    assert_eq "$(printf '%s\n' "$OUT" | grep -c ' hook libraries: MISMATCH')" "${#rels[@]}" "one line per damaged file"
    assert_not_contains "$OUT" "files present and readable" "no healthy line next to a damaged one"
}

# ^ invariant arg 1 is missing or unreadable; runs the INSTALLED CLI (the share's copy) on damaged files the hook reads
# ^ coupled the CLI sources the six startup files itself => bash stops at startup with its own error, no status line exists; one run each
st_installed_damage_loop() {
    local mode="$1" rel path want_reason startup_error
    local -a libs=() files=() rest=()
    fresh_install
    mapfile -t libs < <(st_share_list libs)
    mapfile -t files < <(st_share_list files)
    if [ "$mode" = missing ]; then
        want_reason="missing"
        startup_error="No such file or directory"
    else
        want_reason="not a readable file"
        startup_error="Permission denied"
    fi
    for rel in core/common.sh "${libs[@]}" "${files[@]}"; do
        case "$rel" in
            core/common.sh | scan/exempt.sh | core/llm-cli/registry.sh | core/llm-cli/claude.sh | core/llm-locate.sh | core/llm-settings.sh) ;;
            *)
                rest+=("$rel")
                continue
                ;;
        esac
        path="$LC_DATA/lib/$rel"
        st_damage "$mode" "$path" || return 1
        run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "${TEST_BASH:-bash}" "$LC_DATA/bin/git-secret-guard" status </dev/null
        st_undamage "$mode" "$path" || return 1
        assert_rc 1 "$rel $mode, installed CLI"
        assert_not_contains "$OUT" "files present and readable" "$rel $mode: no healthy line"
        assert_contains "$ERR" "$path: $startup_error" "$rel $mode: bash's startup error names it"
        assert_not_contains "$OUT" "hook libraries" "$rel $mode: the CLI never got as far as the status line"
    done
    [ "${#rest[@]}" -gt 0 ] || fail "no file the installed CLI reaches status with"
    # ^ why the other files damaged in one run, not one run each; status prints one line per damaged file
    for rel in "${rest[@]}"; do st_damage "$mode" "$LC_DATA/lib/$rel" || return 1; done
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "${TEST_BASH:-bash}" "$LC_DATA/bin/git-secret-guard" status </dev/null
    for rel in "${rest[@]}"; do st_undamage "$mode" "$LC_DATA/lib/$rel" || return 1; done
    assert_rc 1 "every other file $mode, installed CLI"
    assert_not_contains "$OUT" "files present and readable" "$mode: no healthy line"
    for rel in "${rest[@]}"; do
        assert_contains "$OUT" "hook libraries: MISMATCH (cannot read $LC_DATA/lib/$rel: $want_reason; the hook blocks every commit: nothing is scanned)" "$rel $mode: the status line"
    done
}

test_the_installed_cli_reports_every_missing_file_the_hook_reads() {
    st_installed_damage_loop missing
}

test_the_installed_cli_reports_every_unreadable_file_the_hook_reads() {
    if [ "$(id -u)" -eq 0 ]; then skip_test "root reads any file, so no file is unreadable"; fi
    st_installed_damage_loop unreadable
}

test_status_flags_an_unreadable_file_a_directory_and_a_dangling_link_in_place_of_a_library() {
    local lib want
    if [ "$(id -u)" -eq 0 ]; then skip_test "root reads any file, so no file is unreadable"; fi
    fresh_install
    lib="$LC_DATA/lib/scan/report.sh"
    want="hook libraries: MISMATCH (cannot read $lib: not a readable file; the hook blocks every commit: nothing is scanned)"
    chmod 000 "$lib" || return 1
    gsg status
    assert_rc 1 "a file with no read permission"
    assert_contains "$OUT" "$want" "named as not readable"
    st_commit_probe
    chmod 644 "$lib" || return 1
    assert_contains "$ERR" "cannot load $lib; nothing was scanned" "the hook blocks on it too (it cannot source the file)"
    mv -- "$lib" "$lib.aside" && mkdir -- "$lib" || return 1
    gsg status
    rmdir -- "$lib" && mv -- "$lib.aside" "$lib" || return 1
    assert_rc 1 "a directory in place of the file"
    assert_contains "$OUT" "$want" "named as not readable"
    mv -- "$lib" "$lib.aside" && ln -s /nonexistent/report.sh "$lib" || return 1
    gsg status
    rm -f -- "$lib" && mv -- "$lib.aside" "$lib" || return 1
    assert_rc 1 "a dangling link in place of the file"
    assert_contains "$OUT" "$want" "named as not readable"
    gsg status
    assert_rc 0 "the share is whole again"
}

# ^ coupled a plain install of the host, no fake uname and no timer => the same test runs on Linux, macOS and Windows; the timer half is the next test
test_status_checks_gnubin_dir_on_every_platform() {
    local before
    fresh_install
    gsg status
    assert_rc 0 "status"
    assert_not_contains "$OUT" "GNUBIN_DIR" "unset prints nothing"
    before="$OUT"
    printf 'LAUNCHCTL_BIN=/nonexistent/launchctl\n' >>"$LC_DATA/settings" || return 1
    gsg status
    assert_rc 0 "a key only macOS reads, with a bad value and no timer"
    assert_eq "$OUT" "$before" "the output is the same, byte for byte"
    printf 'GNUBIN_DIR=%s\n' "$SANDBOX" >>"$LC_DATA/settings" || return 1
    gsg status
    assert_rc 0 "an absolute existing directory"
    assert_contains "$OUT" "GNUBIN_DIR: $SANDBOX" "listed"
    printf 'GNUBIN_DIR=relative/dir\n' >>"$LC_DATA/settings" || return 1
    gsg status
    assert_rc 1 "a relative GNUBIN_DIR, which the hook blocks on every platform"
    assert_contains "$OUT" "GNUBIN_DIR: MISMATCH (GNUBIN_DIR in the settings file is not an absolute directory (relative/dir); the hook blocks every commit: nothing is scanned" "flagged"
    assert_not_contains "$OUT" "launchctl" "still no launchctl line"
    assert_contains "$OUT" "  ok       bash: " "the recorded bash is listed on every platform (#28, #31)"
    st_commit_probe
    assert_rc 1 "the commit itself"
    assert_contains "$ERR" "GNUBIN_DIR in the settings file is not an absolute directory (relative/dir); nothing was scanned" "the hook says the same"
}

test_status_ignores_launchctl_bin_on_linux_even_with_a_timer() {
    local before
    lc_begin && lc_fake_uname Linux x86_64 && lc_make_fixtures && lc_use_fixtures || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH:${TEST_SETSID%/*}"
    gsg install --with-timer
    assert_rc 0 "a Linux install with a timer"
    gsg status
    assert_rc 0 "status"
    before="$OUT"
    printf 'LAUNCHCTL_BIN=/nonexistent/launchctl\n' >>"$LC_DATA/settings" || return 1
    gsg status
    assert_rc 0 "a key only macOS reads, with a bad value and a recorded timer"
    assert_eq "$OUT" "$before" "the output is the same, byte for byte"
    assert_not_contains "$OUT" "launchctl" "no launchctl line"
}

run_file_tests
