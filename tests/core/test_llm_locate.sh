#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

llm_test_name() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then printf 'claude.exe'; else printf 'claude'; fi
}

llm_test_executable() {
    printf '%s\n' '#!/bin/sh' "printf 'ran\\n' >\"\$0.ran\"" 'exit 97' >"$1" && chmod 700 "$1"
}

llm_test_run() {
    local search="$1"
    shift
    local script=""
    IFS= read -r -d '' script <<'BASH' || [ -n "$script" ] || return 1
set -u
source "$1/lib/core/common.sh" &&
    source "$1/lib/core/llm-cli/registry.sh" || exit 9
case "$3" in
    claude) source "$1/lib/core/llm-cli/claude.sh" || exit 9 ;;
    empty) llm_cli_claude_describe() { LLM_CLI_DISPLAY=claude; LLM_CLI_NAMES=(); } ;;
esac
source "$1/lib/core/llm-locate.sh" || exit 9
PATH="$2"
shift 3
rc=0
llm_locate "$@" || rc=$?
printf "%s\n" "$REPLY"
exit "$rc"
BASH
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" "${TEST_BASH:-$BASH}" -c "$script" _ \
        "$GSG_PROJECT" "$search" "${LLM_TEST_DESCRIPTOR:-claude}" "$@" </dev/null
}

test_an_unknown_adapter_is_refused_before_searching() {
    llm_test_run /usr/bin:/bin $'unknown\ncli' "$SANDBOX/missing-root"
    assert_rc 2 "refuse an unknown adapter"
    assert_eq "$OUT" "adapter 'unknown?cli' is not registered (registered adapters: claude)" \
        "give a printable reason before resolving roots or searching PATH"
}

test_a_registered_adapter_requires_a_descriptor_with_candidate_names() {
    local descriptor
    for descriptor in missing empty; do
        LLM_TEST_DESCRIPTOR="$descriptor" llm_test_run /usr/bin:/bin claude "$SANDBOX/missing-root"
        assert_rc 2 "refuse a registered adapter with a $descriptor descriptor"
        assert_eq "$OUT" "adapter 'claude' has no usable discovery descriptor" "explain the $descriptor descriptor"
        assert_empty "$ERR" "refuse without a shell error"
    done
}

test_claude_describes_only_the_requested_platform() {
    local script="" platform names locations
    local shared_dirs='HOME/.local/bin HOME/.claude/local'
    local unix_dirs="$shared_dirs HOME/.npm-global/bin /usr/local/bin"
    IFS= read -r -d '' script <<'BASH' || [ -n "$script" ] || return 1
set -u
source "$1/lib/core/common.sh" && source "$1/lib/core/llm-cli/claude.sh" || exit 9
PATH=
GSG_UNAME_S="$2"
llm_cli_claude_describe || exit 9
printf '%s\n' "$LLM_CLI_DISPLAY" "${LLM_CLI_NAMES[*]}" "${LLM_CLI_KNOWN_DIRS[*]}"
BASH
    for platform in Linux Darwin MINGW64_NT-test; do
        names=claude
        case "$platform" in
            Linux) locations="$unix_dirs" ;;
            Darwin) locations="$unix_dirs /opt/homebrew/bin" ;;
            MINGW64_NT-test) names='claude.exe claude.cmd'; locations="$shared_dirs APPDATA/npm" ;;
        esac
        run_cap env -i "${GSG_ENV[@]}" "${TEST_BASH:-$BASH}" -c "$script" _ "$GSG_PROJECT" "$platform" </dev/null
        assert_rc 0 "describe $platform with an empty PATH"
        assert_eq "$OUT" "claude"$'\n'"$names"$'\n'"$locations" "set the descriptor fields in lookup order for $platform"
        assert_empty "$ERR" "describe $platform without shell errors"
    done
}

test_the_first_absolute_path_candidate_wins_without_running_it() {
    local name expected tool
    name="$(llm_test_name)" || return 1
    mkdir -p -- "$SANDBOX/first" "$SANDBOX/second" || return 1
    llm_test_executable "$SANDBOX/first/$name" && llm_test_executable "$SANDBOX/second/$name" || return 1
    for tool in uname ls; do llm_test_executable "$SANDBOX/first/$tool" || return 1; done
    expected="$(cd -P -- "$SANDBOX/first" && pwd -P)/$name" || return 1
    llm_test_run "$SANDBOX/first:$SANDBOX/second" claude
    assert_rc 0 "find the first candidate"
    assert_eq "$OUT" "$expected" "return the first candidate's physical path"
    for tool in "$name" uname ls; do
        [ ! -e "$SANDBOX/first/$tool.ran" ] || fail "the locator ran $tool from the candidate directory"
    done
}

test_relative_empty_and_excluded_path_entries_are_skipped() {
    local base name
    name="$(llm_test_name)" || return 1
    base="$SANDBOX/skips"
    mkdir -p -- "$base/"{work/bin,git,common/bin,good} relative || return 1
    base="$(cd -P -- "$base" && pwd -P)" || return 1
    local dir
    for dir in . relative "$base/"{work/bin,git,common/bin,good}; do
        llm_test_executable "$dir/$name" || return 1
    done
    ln -s -- "$base/work/bin" "$base/work-alias" || return 1
    llm_test_run ":relative:$base/work-alias:$base/work/bin::$base/git:$base/common/bin:$base/good:" claude \
        "$base/work" "$base/git" "$base/common"
    assert_rc 0 "find the first eligible directory"
    assert_eq "$OUT" "$base/good/$name" "skip relative, empty and excluded entries"
}

test_the_first_existing_invalid_candidate_decides() {
    local base name kind
    name="$(llm_test_name)" || return 1
    mkdir -p -- "$SANDBOX/invalid/"{first,second} || return 1
    base="$(cd -P -- "$SANDBOX/invalid" && pwd -P)" || return 1
    llm_test_executable "$base/second/$name" || return 1
    for kind in directory non-executable; do
        case "$kind" in
            directory) mkdir -- "$base/first/$name" || return 1 ;;
            non-executable)
                if [ "$TEST_IS_WINDOWS" -eq 1 ]; then continue; fi
                rmdir -- "$base/first/$name" && printf '%s\n' 'plain text' >"$base/first/$name" &&
                    chmod 600 "$base/first/$name" || return 1 ;;
        esac
        llm_test_run "$base/first:$base/second" claude
        assert_rc 2 "the first candidate is a $kind"
        assert_eq "$OUT" "$base/first/$name is not a regular executable file" "explain the invalid candidate"
    done
}

test_an_unenterable_linux_path_directory_refuses_lookup() {
    [ "$TEST_OS" = Linux ] && [ "$EUID" -ne 0 ] || skip_test "requires non-root Linux permissions"
    local base
    mkdir -p -- "$SANDBOX/unenterable/"{locked,good} || return 1
    base="$(cd -P -- "$SANDBOX/unenterable" && pwd -P)" || return 1
    llm_test_executable "$base/good/claude" && chmod 000 "$base/locked" || return 1
    llm_test_run "$base/locked:$base/good" claude
    chmod 700 "$base/locked" || return 1
    assert_rc 2 "an unenterable directory blocks lookup before the good candidate"
    assert_eq "$OUT" "$base/locked cannot be resolved" "explain the unenterable PATH directory"
}

test_links_are_resolved_or_refused_without_using_a_later_candidate() {
    local name base target hop excluded
    name="$(llm_test_name)" || return 1
    mkdir -p -- "$SANDBOX/links/"{first,second,repo} || return 1
    base="$(cd -P -- "$SANDBOX/links" && pwd -P)" || return 1
    target="$base/second/$name"
    llm_test_executable "$target" && llm_test_executable "$base/repo/$name" || return 1
    ln -s -- "../second/$name" "$base/first/hop1" &&
        ln -s -- hop1 "$base/first/$name" || return 1
    [ -L "$base/first/$name" ] || skip_test "the filesystem did not create a readable link"
    llm_test_run "$base/first" claude
    assert_rc 0 "a relative link chain"
    assert_eq "$OUT" "$target" "return the final target"

    ln -sfn -- "../repo/$name" "$base/first/hop1" || return 1
    excluded="$base/repo"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        excluded="$(cygpath -w -- "$excluded")" || return 1
        excluded="${excluded^^}"
    fi
    llm_test_run "$base/first:$base/second" claude "$excluded"
    assert_rc 2 "a link into the excluded tree"
    assert_eq "$OUT" "$base/repo/$name is inside the repository" "explain the exclusion"

    ln -sfn -- "$name" "$base/first/hop1" || return 1
    llm_test_run "$base/first:$base/second" claude
    assert_rc 2 "a link loop"
    assert_contains "$OUT" "longer than 40 links" "the loop hits the bound"

    for ((hop = 1; hop < 39; hop++)); do
        ln -sfn -- "hop$((hop + 1))" "$base/first/hop$hop" || return 1
    done
    ln -s -- "../second/$name" "$base/first/hop39" || return 1
    llm_test_run "$base/first" claude
    assert_rc 0 "exactly 40 links"
    assert_eq "$OUT" "$target" "resolve the fortieth link"
    ln -sfn -- hop40 "$base/first/hop39" && ln -s -- "../second/$name" "$base/first/hop40" || return 1
    llm_test_run "$base/first:$base/second" claude
    assert_rc 2 "41 links"
    assert_contains "$OUT" "longer than 40 links" "the chain hits the bound"

    rm -- "$base/first/hop1" || return 1
    llm_test_run "$base/first:$base/second" claude
    assert_rc 2 "a dangling link"
    assert_contains "$OUT" "is not a regular executable file" "explain the dangling target"
    ln -sfn -- "../missing/$name" "$base/first/$name" || return 1
    llm_test_run "$base/first:$base/second" claude
    assert_rc 2 "a link with a missing parent directory"
    assert_contains "$OUT" "cannot be resolved" "explain the unresolved path"
}

test_the_locator_requires_common_and_resolvable_exclusions() {
    run_cap env -i "${GSG_ENV[@]}" "${TEST_BASH:-$BASH}" -c "source \"\$1/lib/core/llm-locate.sh\"" _ "$GSG_PROJECT" </dev/null
    assert_rc 1 "the locator requires common.sh"
    assert_contains "$ERR" "lib/core/common.sh must be sourced first" "explain the source requirement"
    llm_test_run /usr/bin:/bin claude "" "$SANDBOX/missing-root"
    assert_rc 2 "an exclusion root could not be resolved"
    assert_contains "$OUT" "cannot be resolved as a repository directory" "explain the invalid root"
}

llm_test_private_primary_group() (
    set -o pipefail
    local gid="$1" account
    [ "$TEST_OS" = Linux ] || return 1
    account="$(/usr/bin/getent -s files passwd "$EUID")" || return 1
    /usr/bin/getent -s files group "$gid" | awk -F: -v login="${account%%:*}" -v gid="$gid" '
        $3 == gid && ($4 == "" || $4 == login) { private_group = 1 }
        END { exit !private_group }
    ' || return 1
    /usr/bin/getent -s files passwd | awk -F: -v uid="$EUID" -v gid="$gid" '
        $4 == gid && $3 == uid { owner++ }
        $4 == gid && $3 != uid { shared = 1 }
        END { exit (owner != 1 || shared) }
    '
)

llm_test_group_writable_executable() {
    llm_test_executable "$1" && chgrp -- "$2" "$1" && chmod 775 "$1"
}

test_linux_accepts_a_group_writable_executable_in_a_private_group_directory() {
    [ "$TEST_OS" = Linux ] || skip_test "requires Linux local group lookups"
    local gid dir target
    gid="$(id -g)" || return 1
    llm_test_private_primary_group "$gid" || skip_test "the test user's primary group is not verifiably private"
    dir="$(cd -P -- "$SANDBOX" && pwd -P)/private-group" || return 1
    target="$dir/bin/claude"
    mkdir -p -- "$dir/"{alias,bin} && llm_test_group_writable_executable "$target" "$gid" &&
        chgrp -- "$gid" "$dir/"{alias,bin} && chmod 775 "$dir/"{alias,bin} &&
        ln -s -- ../bin/claude "$dir/alias/claude" || return 1
    llm_test_run "$dir/alias" claude
    assert_rc 0 "accept a private primary group's writable executable and both directories"
    assert_eq "$OUT" "$target" "return the private group's executable"
}

test_linux_refuses_a_group_writable_link_directory_in_a_supplementary_group() {
    [ "$TEST_OS" = Linux ] || skip_test "requires Linux local group lookups"
    local primary gids gid shared_gid="" dir
    primary="$(id -g)" && gids="$(id -G)" || return 1
    local -a groups
    IFS=' ' read -r -a groups < <(printf '%s\n' "$gids") || return 1
    for gid in "${groups[@]}"; do
        if [ "$gid" != "$primary" ] && /usr/bin/getent -s files group "$gid" >/dev/null 2>&1; then
            shared_gid="$gid"
            break
        fi
    done
    [ -n "$shared_gid" ] || skip_test "the test user has no locally resolvable supplementary group"
    dir="$(cd -P -- "$SANDBOX" && pwd -P)/shared-group" || return 1
    mkdir -- "$dir" && llm_test_executable "$SANDBOX/claude" && ln -s -- ../claude "$dir/claude" &&
        chgrp -- "$shared_gid" "$dir" && chmod 775 "$dir" || return 1
    llm_test_run "$dir:$SANDBOX" claude
    assert_rc 2 "refuse the first candidate in a supplementary group"
    assert_eq "$OUT" "$dir is group-writable by a shared or non-primary group" "name the untrusted link directory"
}

test_linux_refuses_group_writable_files_with_unknown_or_foreign_primary_groups() {
    [ "$TEST_OS" = Linux ] && [ "$EUID" -eq 0 ] || skip_test "requires root on Linux to assign arbitrary gids"
    local primary foreign unknown="" gid status target reason
    primary="$(id -g)" || return 1
    foreign="$(set -o pipefail; /usr/bin/getent -s files passwd | awk -F: -v primary="$primary" '
        $3 != 0 && $4 == primary { shared = $4 }
        $3 != 0 && $4 != primary && foreign == "" { foreign = $4 }
        END { print (shared != "" ? shared : foreign) }
    ')" || return 1
    if [ -z "$foreign" ] || ! /usr/bin/getent -s files group "$foreign" >/dev/null; then
        skip_test "no second local account with a resolvable primary group"
    fi
    for ((gid = 60000; gid < 60032; gid++)); do
        status=0
        /usr/bin/getent -s files group "$gid" >/dev/null 2>&1 || status=$?
        if [ "$status" -eq 2 ]; then unknown="$gid"; break; fi
        [ "$status" -eq 0 ] || return 1
    done
    [ -n "$unknown" ] || skip_test "no unassigned gid in the fixture range"
    target="$(cd -P -- "$SANDBOX" && pwd -P)/claude" || return 1
    for gid in "$unknown" "$foreign"; do
        llm_test_group_writable_executable "$target" "$gid" || return 1
        reason="a shared or non-primary group"
        if [ "$gid" = "$unknown" ]; then reason="a group that cannot be checked"; fi
        llm_test_run "${target%/*}" claude
        assert_rc 2 "refuse the group-writable file with $reason"
        assert_eq "$OUT" "$target is group-writable by $reason" "explain the refusal"
    done
}

test_darwin_refuses_group_writable_files_even_in_the_primary_group() {
    [ "$TEST_OS" = Darwin ] || skip_test "requires macOS group ownership"
    local gid target
    gid="$(id -g)" && target="$(cd -P -- "$SANDBOX" && pwd -P)/claude" || return 1
    llm_test_group_writable_executable "$target" "$gid" || return 1
    llm_test_run "${target%/*}" claude
    assert_rc 2 "refuse the group-writable file on macOS"
    assert_eq "$OUT" "$target is group-writable (group privacy cannot be determined on this platform)" "explain the refusal"
}

test_unix_modes_refuse_unsafe_files_and_link_directories() {
    [ "$TEST_IS_WINDOWS" -eq 0 ] || skip_test "Windows skips POSIX metadata checks"
    local base dir target row subject mode reason gid expected private=0
    mkdir -p -- "$SANDBOX/modes/"{start,target} "$SANDBOX/modes/"$'link\n' || return 1
    base="$(cd -P -- "$SANDBOX/modes" && pwd -P)" || return 1
    dir="$base/"$'link\n'
    target="$base/target/claude"
    llm_test_executable "$target" || return 1
    ln -s -- "$target" "$dir/hop" && ln -s -- "$dir/hop" "$base/start/claude" || return 1
    gid="$(id -g)" && chgrp -- "$gid" "$target" "$base/target" || return 1
    if llm_test_private_primary_group "$gid"; then private=1; fi
    for row in 'target/claude 720 group' 'target/claude 702 world' 'target/claude 722 world' 'target 720 group' 'link 702 world'; do
        IFS=' ' read -r subject mode reason <<<"$row" || return 1
        subject="$base/$subject"
        if [ "$subject" = "$base/link" ]; then subject="$dir"; fi
        chmod "$mode" "$subject" || return 1
        llm_test_run "$base/start:$base/target" claude
        if [ "$reason" = group ] && [ "$private" -eq 1 ]; then
            assert_rc 0 "accept mode $mode in the owner's private group"
            assert_eq "$OUT" "$target" "return the private group's executable"
        else
            assert_rc 2 "refuse unsafe mode $mode"
            expected="${subject//[[:cntrl:]]/?} is $reason-writable"
            case "$reason:$TEST_OS" in
                group:Linux)
                    case "$OUT" in
                        "$expected by a shared or non-primary group" | "$expected by a group that cannot be checked") ;;
                        *) fail "expected a group refusal for $subject" ;;
                    esac ;;
                group:*) assert_eq "$OUT" "$expected (group privacy cannot be determined on this platform)" "name the unsafe entry" ;;
                world:*) assert_eq "$OUT" "$expected" "name the unsafe entry" ;;
            esac
        fi
        chmod 700 "$subject" || return 1
    done
}

test_unix_accepts_a_root_owned_binary() {
    [ "$TEST_IS_WINDOWS" -eq 0 ] || skip_test "Windows skips POSIX metadata checks"
    mkdir -p -- "$SANDBOX/root-owner" && ln -s -- "$TEST_TRUE" "$SANDBOX/root-owner/claude" || return 1
    llm_test_run "$SANDBOX/root-owner" claude
    assert_rc 0 "a root-owned executable is trusted"
    assert_eq "$OUT" "$(cd -P -- "${TEST_TRUE%/*}" && pwd -P)/${TEST_TRUE##*/}" "return the system binary"
}

test_unix_refuses_a_file_owned_by_another_non_root_uid() {
    [ "$TEST_IS_WINDOWS" -eq 0 ] || skip_test "Windows skips POSIX metadata checks"
    local foreign
    local -a system_dirs=(/usr/bin /usr/sbin)
    if [ -d /var/lib ]; then system_dirs+=(/var/lib); fi
    foreign="$(find "${system_dirs[@]}" -maxdepth 2 -type f ! -uid 0 ! -uid "$EUID" -print -quit 2>/dev/null)" ||
        [ -n "$foreign" ] || skip_test "the system owner search could not be completed"
    [ -n "$foreign" ] || skip_test "no foreign non-root-owned system file was found"
    mkdir -p -- "$SANDBOX/foreign-owner" && ln -s -- "$foreign" "$SANDBOX/foreign-owner/claude" || return 1
    llm_test_run "$SANDBOX/foreign-owner" claude
    assert_rc 2 "a foreign-owned file is refused"
    assert_contains "$OUT" "is owned by uid " "explain the foreign owner"
}

test_known_locations_and_the_not_found_reason() {
    local name base dir
    name="$(llm_test_name)" || return 1
    base="$(cd -P -- "$SANDBOX" && pwd -P)" || return 1
    local -a system_dirs=()
    for dir in /usr/bin /bin /usr/local/bin /opt/homebrew/bin; do
        if [ -d "$dir" ]; then system_dirs+=("$dir"); fi
    done
    set_env "APPDATA=$base/appdata" || return 1
    set_env "HOME=$base/known-home" || return 1
    mkdir -p -- "$base/known-home/.local/bin" "$base/empty-path" || return 1
    llm_test_executable "$base/known-home/.local/bin/$name" || return 1
    llm_test_run /usr/bin:/bin claude "${system_dirs[@]}"
    assert_rc 0 "native install with minimal PATH"
    assert_eq "$OUT" "$base/known-home/.local/bin/$name" "find the native install"

    set_env HOME=known-home APPDATA=appdata || return 1
    mkdir -p -- "$base/appdata/npm" || return 1
    llm_test_executable "$base/appdata/npm/claude.cmd" || return 1
    llm_test_run ":$base/empty-path:" claude "${system_dirs[@]}"
    assert_rc 1 "relative HOME and APPDATA must be ignored"
    assert_eq "$OUT" "claude not found" "explain the absence"
}

test_windows_compares_repository_forms_and_prefers_exe_to_cmd() {
    [ "$TEST_IS_WINDOWS" -eq 1 ] || skip_test "requires Git for Windows paths"
    local base mixed backslash appdata
    mkdir -p -- "$SANDBOX/WindowsForms/"{Repo,Tools} || return 1
    base="$(cd -P -- "$SANDBOX/WindowsForms" && pwd -P)" || return 1
    mixed="$(cygpath -m -l -- "$base/Repo")" && backslash="$(cygpath -w -- "$base/Repo")" || return 1
    printf 'MZ' >"$base/Repo/claude.exe" && printf 'MZ' >"$base/Tools/claude.exe" &&
        printf '@ECHO off\r\n' >"$base/Tools/claude.cmd" && chmod 777 "$base/Tools/claude.exe" || return 1
    llm_test_run "$mixed:$base/Tools" claude "${backslash^^}"
    assert_rc 0 "exclude the repo by its Windows spelling and ignore Unix mode bits"
    assert_eq "$OUT" "$base/Tools/claude.exe" "prefer exe to cmd"
    rm -- "$base/Tools/claude.exe" || return 1
    appdata="$(cygpath -w -- "$base")" && set_env "APPDATA=$appdata" || return 1
    mkdir -p -- "$base/npm" && mv -- "$base/Tools/claude.cmd" "$base/npm/claude.cmd" || return 1
    llm_test_run "$base/Tools" claude
    assert_rc 0 "look in APPDATA when PATH has no candidate"
    assert_eq "$OUT" "$base/npm/claude.cmd" "find the npm cmd wrapper"
}

run_file_tests
