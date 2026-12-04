#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

test_version_prints_the_package_version() {
    lc_begin || return 1
    local want
    want="$(<"$GSG_PROJECT/VERSION")" || return 1
    [[ $want =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION is not x.y.z: [$want]"
    gsg version
    assert_rc 0 version
    assert_eq "$OUT" "git-secret-guard $want" "version output"
    gsg --version
    assert_rc 0 --version
    assert_eq "$OUT" "git-secret-guard $want" "--version output"
}

# ^ why the case labels of bin/git-secret-guard, not a list here; a command or flag missing from the help, or only in the help, fails
# ^ invariant bin_case_labels FUNCTION prints the case labels inside the function FUNCTION, one per line; an arm "a | b)" prints "a | b"
bin_case_labels() {
    sed -n "/^$1() {/,/^}/p" "$GSG_PROJECT/bin/git-secret-guard" |
        sed -n 's/^[[:space:]]*\(-*[a-z][-a-z]*\( | -*[a-z][-a-z]*\)*\))\([[:space:]].*\)\{0,1\}$/\1/p'
}
# ^ invariant help_section COMMAND prints the $OUT lines from its two-space heading to the next heading; doctor --recheck belongs to doctor
help_section() { awk -v c="$1" '/^  [a-z]/ { cur = $1 } cur == c { print }' <<<"$OUT"; }
# ^ invariant help_headings prints the command word of every heading line of $OUT once
help_headings() { awk '/^  [a-z]/ { print $1 }' <<<"$OUT" | sort -u; }

# ^ why a floor, not nothing; a sed reading no labels would pass every loop with nothing checked (10 commands and 12 flags exist)
HELP_MIN_COMMANDS=10 HELP_MIN_FLAGS=12

test_help_lists_every_command_and_flag() {
    lc_begin || return 1
    local arg label cmd alias flag fn section n_cmds n_flags known
    local -a parts=()
    for arg in help --help -h; do
        gsg "$arg"
        assert_rc 0 "$arg"
        assert_empty "$ERR" "$arg prints nothing on stderr"
        n_cmds=0 n_flags=0 known=" "
        while IFS= read -r label; do
            IFS='|' read -r -a parts <<<"${label// /}"
            cmd="${parts[0]}"
            known+="$cmd "
            n_cmds=$((n_cmds + 1))
            section="$(help_section "$cmd")"
            [ -n "$section" ] || fail "$arg: the help has no heading for the command $cmd"
            for alias in "${parts[@]:1}"; do
                assert_contains "$section" "$alias" "$arg: the section of $cmd names its alias $alias"
            done
        done < <(bin_case_labels main)
        for fn in cmd_install cmd_uninstall cmd_doctor; do
            cmd="${fn#cmd_}"
            section="$(help_section "$cmd")"
            while IFS= read -r flag; do
                n_flags=$((n_flags + 1))
                assert_contains "$section" "$flag" "$arg: the section of $cmd lists $flag"
            done < <(bin_case_labels "$fn")
        done
        while IFS= read -r cmd; do
            case "$known" in
                *" $cmd "*) ;;
                *) fail "$arg: the help describes $cmd, which the dispatcher does not know" ;;
            esac
        done < <(help_headings)
        [ "$n_cmds" -ge "$HELP_MIN_COMMANDS" ] || fail "$arg: only $n_cmds commands read from bin/git-secret-guard, expected $HELP_MIN_COMMANDS or more"
        [ "$n_flags" -ge "$HELP_MIN_FLAGS" ] || fail "$arg: only $n_flags flags read from bin/git-secret-guard, expected $HELP_MIN_FLAGS or more"
    done
}

test_bad_usage_exits_2_and_changes_nothing() {
    lc_begin || return 1
    local args
    while IFS= read -r args; do
        # shellcheck disable=SC2086
        gsg $args
        assert_rc 2 "[$args]"
        assert_contains "$ERR" "git-secret-guard:" "[$args] says what is wrong"
        assert_empty "$OUT" "[$args] prints nothing on stdout"
    done <<'EOF'

doctor --bogus
doctor stray
doctor --roots
doctor --recheck --roots x
doctor --recheck stray
uninstall --with-timer
bogus
install --bogus
install --with-timer --bogus
install --remove-tools
uninstall --replace-hooks-path
uninstall extra
status extra
version extra
help extra
EOF
    assert_contains "$ERR" "usage:" "usage follows the error"
    assert_no_file "$LC_STATE" "no state was created"
    assert_no_file "$LC_DATA" "no share dir was created"
    assert_no_file "$LC_BIN" "no bin dir was created"
}

# ^ invariant a flag given with its negative twin, or the sandbox consent given with the SmartGit off switch, is a usage error naming both flags
test_a_flag_with_its_negative_twin_or_the_sandbox_flag_with_the_off_switch_is_a_usage_error_naming_both() {
    lc_begin || return 1
    local row want
    while IFS='|' read -r row want; do
        # shellcheck disable=SC2086
        gsg install $row
        assert_rc 2 "[$row]"
        assert_contains "${ERR%%$'\n'*}" "$want" "[$row] names what contradicts"
        assert_not_contains "${ERR%%$'\n'*}" "unknown option" "[$row] is not an unknown option"
    done <<'EOF'
--configure-smartgit --dont-configure-smartgit|--configure-smartgit and --dont-configure-smartgit
--dont-configure-smartgit --configure-smartgit|--configure-smartgit and --dont-configure-smartgit
--link-desktop-git --dont-link-desktop-git|--link-desktop-git and --dont-link-desktop-git
--dont-link-desktop-git --link-desktop-git|--link-desktop-git and --dont-link-desktop-git
--dont-configure-smartgit --allow-smartgit-sandbox-removal|--allow-smartgit-sandbox-removal and --dont-configure-smartgit
EOF
    assert_no_file "$LC_STATE" "no state was created"
}

test_version_refuses_a_version_file_that_is_not_x_y_z() {
    lc_begin || return 1
    local copy="$SANDBOX/cli-copy"
    mkdir -p -- "$copy" && cp -a -- "$GSG_PROJECT/bin" "$GSG_PROJECT/lib" "$copy/" || return 1
    printf 'banana\n' >"$copy/VERSION" || return 1
    run_cap env -i "${LC_ENV[@]}" "$copy/bin/git-secret-guard" version
    assert_rc 1 "a bad VERSION"
    assert_contains "$ERR" "is not x.y.z: [banana]" "says why"
}

# ^ why a named bound, not a bare 20; it only guards a hang, the code under test must finish long before
CLI_LINK_WALK_TIMEOUT_S=20

# ^ why the caller passes the PATH among the env assignments, not a fixed one; each case picks its own PATH
# ^ why the harness bash by absolute path, not the shebang; on macOS 12 the shebang finds bash 3.2 and the bootstrap refuses, the walk is the subject
cli_prints_version() {
    local label="$1" script="$2" want
    shift 2
    want="$(<"$GSG_PROJECT/VERSION")" || return 1
    run_cap "$TEST_TIMEOUT" "$CLI_LINK_WALK_TIMEOUT_S" env -i "${LC_ENV[@]}" "$@" "${TEST_BASH:-$BASH}" "$script" version
    assert_rc 0 "$label"
    assert_eq "$OUT" "git-secret-guard $want" "$label prints the version"
}

# ^ external macOS 12 has no realpath in /usr/bin or /bin and the CLI resolves itself before the bootstrap; install_link_cli starts it by link
test_the_cli_started_through_links_finds_its_share_with_a_PATH_that_has_no_realpath() {
    realpath_free_path_dir || return 1
    lc_begin || return 1
    mkdir -p -- "$SANDBOX/links/sub" || return 1
    ln -s -- "$GSG_PROJECT/bin/git-secret-guard" "$SANDBOX/links/sub/inner" || return 1
    ln -s -- "sub/inner" "$SANDBOX/links/outer" || return 1
    ln -s -- "links" "$SANDBOX/dirlink" || return 1
    cli_prints_version "the file itself" "$GSG_PROJECT/bin/git-secret-guard" PATH="$NO_REALPATH_DIR"
    cli_prints_version "a relative link to an absolute link" "$SANDBOX/links/outer" PATH="$NO_REALPATH_DIR"
    cli_prints_version "a directory link on the way" "$SANDBOX/dirlink/outer" PATH="$NO_REALPATH_DIR"
    cli_prints_version "an exported CDPATH" "$SANDBOX/links/outer" PATH="$NO_REALPATH_DIR" CDPATH="$SANDBOX/links"
}

# ^ external on macOS 12 the shebang picks /bin/bash 3.2; the walk must succeed there and the bootstrap, not the walk, refuses (the CLI once died before it)
# ^ why one test for both hosts, not a skip; elsewhere the shebang bash is new enough and the version prints
test_the_cli_started_by_its_shebang_through_a_link_without_realpath_reaches_the_bootstrap() {
    realpath_free_path_dir || return 1
    lc_begin || return 1
    ln -s -- "$GSG_PROJECT/bin/git-secret-guard" "$SANDBOX/shebang-link" || return 1
    run_cap "$TEST_TIMEOUT" "$CLI_LINK_WALK_TIMEOUT_S" env -i "${LC_ENV[@]}" PATH="$NO_REALPATH_DIR" "$SANDBOX/shebang-link" version
    if ! old_system_bash; then
        assert_rc 0 "the shebang route"
        assert_eq "$OUT" "git-secret-guard $(<"$GSG_PROJECT/VERSION")" "the shebang route prints the version"
        return 0
    fi
    assert_rc 1 "the shebang route under bash 3.2"
    assert_contains "$ERR" "needs bash 4.4 or newer" "the bootstrap spoke"
    assert_not_contains "$ERR" "cannot resolve the location of this script" "the walk did not fail"
}

# ^ invariant the walk settles only on a regular file => a target missing from the disk is refused, as realpath without -m did
test_the_cli_refuses_a_link_whose_target_is_not_a_file() {
    cli_refuses_with_readlink_stand_in "a target that does not exist" missingbin 'printf "%s\n" "/no-such-file-157"'
}

# ^ why a readlink stand-in first on PATH, not a real loop; the kernel refuses a real loop before bash reads the script
cli_refuses_with_readlink_stand_in() {
    lc_begin || return 1
    mkdir -p -- "$SANDBOX/$2" || return 1
    printf '#!/bin/sh\n%s\n' "$3" >"$SANDBOX/$2/readlink" || return 1
    chmod +x "$SANDBOX/$2/readlink" || return 1
    ln -s -- "$GSG_PROJECT/bin/git-secret-guard" "$SANDBOX/$2-cli-link" || return 1
    run_cap env -i "${LC_ENV[@]}" PATH="$SANDBOX/$2:$TEST_BASE_PATH" \
        "$TEST_TIMEOUT" "$CLI_LINK_WALK_TIMEOUT_S" "${TEST_BASH:-$BASH}" "$SANDBOX/$2-cli-link" version
    assert_rc 1 "$1"
    assert_contains "$ERR" "cannot resolve the location of this script" "$1 says what failed"
    assert_empty "$OUT" "$1 prints nothing on stdout"
}

# ^ invariant the hop bound ends the walk => a link without an end is refused, never followed for ever
# shellcheck disable=SC2016
test_the_cli_refuses_a_link_that_never_settles_instead_of_hanging() {
    cli_refuses_with_readlink_stand_in "a link that never settles" loopbin 'printf "%s\n" "$1"'
}

test_the_cli_refuses_a_link_that_readlink_cannot_read_instead_of_guessing() {
    cli_refuses_with_readlink_stand_in "a link readlink cannot read" failbin 'exit 1'
}

# ^ invariant cli_walk_resolves FILE PATH runs the walk's code lines of FILE with PATH as its own name, from the sandbox; OUT = "<settled> <path>"
# ^ why the walk's code alone, not bash FILE; only MSYS bash opens C:\x, and the walk's handling is what must hold on every host
cli_walk_resolves() {
    local code
    code="$(awk '/^gsg_walk="\$\{BASH_SOURCE\[0\]\}"/ { on = 1 } on && !/^[[:space:]]*#/ { print } on && /^done$/ { exit }' "$1")" || return 1
    # shellcheck disable=SC2016 # the walk's first line as literal text, matched and replaced, never expanded here
    case "$code" in
        'gsg_walk="${BASH_SOURCE[0]}"'*) code='gsg_walk="$1"'"${code#'gsg_walk="${BASH_SOURCE[0]}"'}" ;;
        *) fail "no walk found in $1"; return 1 ;;
    esac
    # shellcheck disable=SC2016 # literal code for bash -c, expanded by that bash
    run_cap "$TEST_TIMEOUT" "$CLI_LINK_WALK_TIMEOUT_S" env -i "${LC_ENV[@]}" "${TEST_BASH:-$BASH}" -c \
        'cd -- "$2" || exit 9; eval "$3"; printf "%s %s\n" "$gsg_settled" "$gsg_walk"' _ "$2" "$SANDBOX" "$code"
}

# ^ external cmd's %~dp0 is C:\...\bin\; bash got the script as a backslash path and the walk, splitting on / only, refused it (#90)
# ^ why a sandbox folder named C:, not a drive; the path stays relative and only a drive-letter path may be rewritten
test_the_walk_resolves_a_drive_letter_path_with_backslashes_in_the_cli_and_the_hook() {
    local file want
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then skip_test "C: is a real drive here; test_the_checkout_cmd_started_from_cmd_exe_prints_version_and_help covers it"; fi
    lc_begin || return 1
    want="$(CDPATH='' cd -P -- "$GSG_PROJECT/bin" && pwd -P)/git-secret-guard" || return 1
    mkdir -p -- "$SANDBOX/C:/tree/bin" "$SANDBOX/odd" || return 1
    ln -s -- "$GSG_PROJECT/bin/git-secret-guard" "$SANDBOX/C:/tree/bin/git-secret-guard" || return 1
    ln -s -- "$GSG_PROJECT/bin/git-secret-guard" "$SANDBOX/odd/a\\b" || return 1
    for file in bin/git-secret-guard hooks/secret-scan; do
        cli_walk_resolves "$GSG_PROJECT/$file" 'C:\tree\bin\git-secret-guard' || return 1
        assert_rc 0 "$file: the walk ran on a drive-letter path"
        assert_eq "$OUT" "1 $want" "$file: a drive-letter path with backslashes resolves"
        cli_walk_resolves "$GSG_PROJECT/$file" "$SANDBOX/odd/a\\b" || return 1
        assert_rc 0 "$file: the walk ran on a name with a backslash"
        assert_eq "$OUT" "1 $want" "$file: a backslash elsewhere is a plain character of the name"
    done
}

# ^ invariant cli_cmd_run VAR=VALUE... -- ARG... runs cmd.exe //c ARG... from bin/ under env -i VAR=VALUE...; the test and its diagnosis both start cmd here
cli_cmd_run() {
    local vars=()
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
    [ "$#" -gt 0 ] || return 2
    shift
    # shellcheck disable=SC2016 # literal code for bash -c, expanded by that bash
    "$TEST_TIMEOUT" "$CLI_LINK_WALK_TIMEOUT_S" env -i "${vars[@]}" "${TEST_BASH:-$BASH}" -c 'cd -- "$1" || exit 9; shift; exec "$@"' _ "$GSG_PROJECT/bin" \
        "$TEST_SYSTEM32/cmd.exe" //c "$@" </dev/null
}

# ^ invariant cli_cmd_diag ROOT VAR=VALUE... prints on one line what cmd.exe saw under those variables; diagnosis only, never asserted
# ^ security only PATH, PATHEXT and ComSpec are printed, never the whole environment
cli_cmd_diag() {
    local root="$1" bat="$SANDBOX/diag.cmd" text rc
    shift
    printf '%s\r\n' '@echo off' 'set PATH' 'set ComSpec' 'echo where stdout:' 'where git.exe 2>"%~dp0where.err"' 'echo where exit %errorlevel%' \
        'echo where stderr:' 'type "%~dp0where.err"' 'if exist "%~1\cmd\git.exe" (echo cmd\git.exe present) else (echo cmd\git.exe missing)' \
        'if exist "%~1\usr\bin\bash.exe" (echo usr\bin\bash.exe present) else (echo usr\bin\bash.exe missing)' >"$bat" ||
        { printf 'diag: cannot write %s' "$bat"; return 1; }
    text="$(cli_cmd_run "$@" -- "$(cygpath -w "$bat")" "$root" 2>&1)"
    rc=$?
    text="${text//$'\r'/}"
    printf '%s | diag exit %s' "${text//$'\n'/ | }" "$rc"
}

# ^ external the real bin\git-secret-guard.cmd of the checkout from cmd.exe, by absolute path and by name from its folder; Git's cmd folder on PATH finds bash
test_the_checkout_cmd_started_from_cmd_exe_prints_version_and_help() {
    local want root w32 cmdf how cmd entry note cenv gitcmd
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then skip_test "bin/git-secret-guard.cmd is a Windows batch file"; fi
    want="$(<"$GSG_PROJECT/VERSION")" || return 1
    root="$(cygpath -w /)" && w32="$(cygpath -w "$TEST_SYSTEM32")" && cmdf="$(cygpath -w "$GSG_PROJECT/bin/git-secret-guard.cmd")" || return 1
    mkdir -p -- "$SANDBOX/home" || return 1
    # ^ hazard a Windows-form PATH given to MSYS bash is split on ':' at the exec of cmd.exe => cmd saw C;C:\Program Files\Git\cmd;C;... on Git 2.56.0
    gitcmd="$(cygpath -u "${root%\\}\\cmd")" || return 1
    # ^ external env -i drops ComSpec and PATHEXT; a real cmd window always has both
    # ^ why no ProgramFiles; the where git.exe lookup on PATH must be what finds bash, not the fallback
    cenv=(SystemRoot="$(cygpath -w "$(dirname "$TEST_SYSTEM32")")" PATH="$gitcmd:$TEST_SYSTEM32" ComSpec="$w32\\cmd.exe" PATHEXT='.COM;.EXE;.BAT;.CMD'
        HOME="$(cygpath -w "$SANDBOX/home")")
    for how in absolute relative; do
        for cmd in version help; do
            entry=git-secret-guard.cmd
            if [ "$how" = absolute ]; then entry="$cmdf"; fi
            run_cap cli_cmd_run "${cenv[@]}" -- "$entry" "$cmd"
            OUT="${OUT//$'\r'/}" ERR="${ERR//$'\r'/}" note=""
            if [ "$RC" -ne 0 ]; then note=" [cmd saw: $(cli_cmd_diag "${root%\\}" "${cenv[@]}")]"; fi
            assert_rc 0 "$how $cmd$note"
            assert_not_contains "$ERR" "cannot resolve the location" "$how $cmd: the walk found the script"
            if [ "$cmd" = version ]; then
                assert_eq "$OUT" "git-secret-guard $want" "$how version prints the version"
            else
                assert_contains "$OUT" "usage: git-secret-guard <command>" "$how help prints the usage"
            fi
        done
    done
}

run_file_tests
