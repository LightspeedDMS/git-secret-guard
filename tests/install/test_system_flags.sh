#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"

# ^ invariant plain_cli ARGS... runs the checkout's CLI as this non-root user without the seam => no clean start, the flag matrix alone
plain_cli() { run_cap env -i "${GSG_ENV[@]}" bash "$GSG_PROJECT/bin/git-secret-guard" "$@"; }

# ^ invariant one row = arguments (split on spaces), exit status, the line the error starts with; every row needs no root and changes nothing
SYS_FLAG_ROWS=(
    "install --tools-from /opt/x|2|git-secret-guard: --tools-from needs --system"
    "install --system --auto-update|1|git-secret-guard: install --system must be run as root; nothing changed"
    "install --system --auto-update --no-auto-update|2|git-secret-guard: install: --auto-update and --no-auto-update cannot be used together"
    "install --system --no-auto-update|1|git-secret-guard: install --system must be run as root; nothing changed"
    "update --system|1|git-secret-guard: update --system must be run as root; nothing changed"
    "update --system --x|2|git-secret-guard: update --system takes no other arguments"
    "install --system --with-timer|2|git-secret-guard: --with-timer cannot be used with --system"
    "install --system --upgrade-git|2|git-secret-guard: --upgrade-git cannot be used with --system; prepare Git separately"
    "install --system --take-over-system-git|2|git-secret-guard: --take-over-system-git cannot be used with --system; prepare Git separately"
    "install --system --replace-hooks-path|2|git-secret-guard: --replace-hooks-path cannot be used with --system; the per-user install keeps this choice"
    "install --system --configure-smartgit|2|git-secret-guard: --configure-smartgit cannot be used with --system; use the per-user integration"
    "install --system --allow-smartgit-sandbox-removal|2|git-secret-guard: --allow-smartgit-sandbox-removal cannot be used with --system; use the per-user integration"
    "install --system --link-desktop-git|2|git-secret-guard: --link-desktop-git cannot be used with --system; use the per-user integration"
    "install --system --tools-from|2|git-secret-guard: install: --tools-from needs a directory"
    "install --system --tools-from rel/dir|2|git-secret-guard: install: --tools-from needs an absolute directory, got [rel/dir]"
    "install --system --signing-key-fingerprint|2|git-secret-guard: install: --signing-key-fingerprint needs a value, SHA256:..."
    "install --system --signing-key-fingerprint nope|2|git-secret-guard: install: [nope] is not a SHA256: fingerprint (ssh-keygen -l -E sha256 prints one)"
    "install --system --bogus|2|git-secret-guard: install: unknown option [--bogus]"
    "install --system --user|2|git-secret-guard: install: unknown option [--user]"
    "uninstall --system --bogus|2|git-secret-guard: uninstall: unknown option [--bogus]"
    "status --system --x|2|git-secret-guard: status --system takes no other arguments"
    "doctor --system|1|git-secret-guard: doctor --system must be run as root; nothing changed"
    "doctor --system --with-repos|1|git-secret-guard: doctor --system must be run as root; nothing changed"
    "doctor --system --roots /x|2|git-secret-guard: --roots cannot be used with --system; use --with-repos"
    "doctor --system --recheck|2|git-secret-guard: --recheck cannot be used with --system; run plain doctor --recheck as the committing account"
    "doctor --system --account-report|2|git-secret-guard: --account-report cannot be used with --system"
    "doctor --with-repos|2|git-secret-guard: doctor: --with-repos requires --system"
    "doctor --account-report --recheck|2|git-secret-guard: doctor: --account-report cannot be used with --recheck"
    "doctor --account-report --roots /x|2|git-secret-guard: doctor: --account-report cannot be used with --roots"
    "doctor --account-report --with-repos|2|git-secret-guard: doctor: --account-report cannot be used with --with-repos"
    "install --system|1|git-secret-guard: install --system must be run as root; nothing changed"
    "uninstall --system|1|git-secret-guard: uninstall --system must be run as root; nothing changed"
    "scan --system|2|git-secret-guard: scan: unknown option [--system]"
    "version --system|2|git-secret-guard: version takes no arguments"
    "--system install|2|git-secret-guard: unknown command [--system]"
    "install --user|2|git-secret-guard: install: unknown option [--user]"
)

test_every_flag_matrix_row_gives_its_message_and_exit_status() {
    local row args rc want
    local -a argv
    for row in "${SYS_FLAG_ROWS[@]}"; do
        args="${row%%|*}" rc="${row#*|}" want="${rc#*|}" rc="${rc%%|*}"
        read -r -a argv <<<"$args"
        plain_cli "${argv[@]}"
        assert_rc "$rc" "[$args] exit status"
        assert_eq "${ERR%%$'\n'*}" "$want" "[$args] first stderr line"
        assert_empty "$OUT" "[$args] prints nothing on stdout"
    done
}

test_the_flags_without_effect_are_named_and_the_run_reaches_the_plan() {
    sys_begin || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=planned)
    gsgsys install --system --dont-configure-smartgit --dont-link-desktop-git --dont-change-path
    assert_rc 1 "the injected stop after every check"
    assert_contains "$OUT" "git-secret-guard: --dont-configure-smartgit has no effect with --system"
    assert_contains "$OUT" "git-secret-guard: --dont-link-desktop-git has no effect with --system"
    assert_contains "$OUT" "git-secret-guard: --dont-change-path has no effect with --system"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
}

test_a_usage_error_under_the_clean_start_is_the_same_as_without_it() {
    sys_begin || return 1
    gsgsys install --system --with-timer
    assert_rc 2 "usage error through the clean start"
    assert_eq "${ERR%%$'\n'*}" "git-secret-guard: --with-timer cannot be used with --system"
}

# shellcheck disable=SC2016 # the child shell expands its own "$1"
test_the_platform_verdict_names_the_follow_up_story_of_each_platform() {
    local out
    out="$(bash -c 'source "$1/lib/core/common.sh" && source "$1/lib/install/install_system_paths.sh" && source "$1/lib/install/install_system_start.sh" || exit 9
        for v in x86_64-pc-linux-gnu aarch64-redhat-linux-gnu x86_64-apple-darwin21 x86_64-pc-msys x86_64-pc-cygwin x86_64-unknown-freebsd14; do
            sys_platform_verdict "$v" 2>&1; printf "rc=%s\n" "$?"
        done' _ "$GSG_PROJECT")"
    assert_eq "$out" "rc=0
rc=0
rc=0
rc=0
rc=0
git-secret-guard: --system is not supported on this platform
rc=2" "each platform string"
}

# ^ invariant a second source of install_system_paths.sh reset SYS_LS of sys_paths_init => every macOS install --system refused its git (review D1)
test_a_system_run_sources_each_library_once() {
    local trace="$SANDBOX/load.trace" dup
    sys_begin || return 1
    mkdir -p -- "$SYS_SRC/tests" && cp -- "$GSG_PROJECT/tests/coverage-env.sh" "$SYS_SRC/tests/" && chmod -R go-w -- "$SYS_SRC/tests" || return 1
    : >"$trace" || return 1
    EXTRA_ENV=(GSG_SYSTEM_TEST_FAIL_AT=planned BASH_ENV="$SYS_SRC/tests/coverage-env.sh" GSG_TRACE_FILE="$trace")
    gsgsys install --system --no-auto-update
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
    assert_contains "$(<"$trace")" "lib/install/install_system_paths.sh" "the clean-started CLI was traced"
    dup="$(awk -v cli="$SYS_SRC/bin/git-secret-guard:" 'index($0, cli) && match($0, /source [^ ]*\/lib\/[^ ]*\.sh$/) {
        n[substr($0, RSTART + 7)]++ } END { for (f in n) if (n[f] > 1) print n[f] " " f }' "$trace" | sort)"
    assert_eq "$dup" "" "no library sourced twice by the CLI"
}

# ^ invariant a gsg_loaded word off the main loop and off every case "$gsg_loaded" guard (two names run together) => the library sourced twice
test_every_word_of_gsg_loaded_is_a_library_of_the_main_loop() {
    local out
    out="$(awk '/^for lib in / { sub(/^for lib in /, ""); sub(/; do$/, ""); n = split($0, w, " "); for (i = 1; i <= n; i++) lib[w[i]] = 1; found = 1 }
        /case "\$gsg_loaded" in \*" [^ ]+ "\*/ { g = $0; sub(/.*in \*" /, "", g); sub(/ "\*.*/, "", g); lib[g] = 1 }
        match($0, /gsg_loaded="[^"]*"/) { s[++k] = substr($0, RSTART + 12, RLENGTH - 13); at[k] = NR }
        END { if (!found) { print "no main loop"; exit }
              for (j = 1; j <= k; j++) { n = split(s[j], w, " "); for (i = 1; i <= n; i++) if (w[i] !~ /^\$/ && !(w[i] in lib)) print at[j] ": " w[i] } }' \
        "$GSG_PROJECT/bin/git-secret-guard")"
    assert_eq "$out" "" "every gsg_loaded word names a library of the main loop or of a gsg_loaded guard"
}

run_file_tests
