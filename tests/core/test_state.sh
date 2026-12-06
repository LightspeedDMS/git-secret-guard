#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# shellcheck disable=SC2016
st() {
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c \
        'set -u; source "$1/lib/core/common.sh" && source "$1/lib/core/state.sh" && paths_init && shift && "$@"' _ "$GSG_PROJECT" "$@"
}

state_dir_env() {
    rm -rf -- "$SANDBOX/st-state" && mkdir -p -- "$SANDBOX/st-home" || return 1
    set_env HOME="$SANDBOX/st-home" XDG_STATE_HOME="$SANDBOX/st-state" XDG_DATA_HOME="$SANDBOX/st-data"
}

show_state() { printf '[%s][%s][%s][%s][%s][%s][%s][%s][%s][%s][%s]' "$ST_EXISTS" "$ST_VERSION" "$ST_PREV_SET" "$ST_PREV" "$ST_TOOLS" "$ST_BACKUP" "$ST_REPLACED" "$ST_PLACED" "$ST_TIMER" "$ST_AUTO_UPDATE" "$ST_SOURCE_CHECKOUT"; }

test_state_round_trips_verbatim_values() {
    local rep sha placed
    sha="$(printf '%064d' 7)" || return 1
    rep="betterleaks.gsg-replaced-20261031T101500Z:$sha"
    placed="betterleaks:$sha trufflehog:$sha"
    state_dir_env || return 1
    st eval "$(declare -f show_state); state_write 0.1.0 yes '~/.config/git/hooks \$x \"q\" = tail' 'trufflehog betterleaks' '/a b/backup.tar.gz' '$rep' '$placed' yes yes '/a b/check=out' '' '' && state_read && show_state"
    assert_rc 0 "write then read"
    # shellcheck disable=SC2016
    assert_eq "$OUT" "[1][0.1.0][yes][~/.config/git/hooks \$x \"q\" = tail][trufflehog betterleaks][/a b/backup.tar.gz][$rep][$placed][yes][yes][/a b/check=out]" "values come back exactly, including = and quotes"
    assert_eq "$(stat -c %a "$SANDBOX/st-state/git-secret-guard")" 700 "dir mode"
    assert_eq "$(stat -c %a "$SANDBOX/st-state/git-secret-guard/state")" 600 "file mode"
    st eval "$(declare -f show_state); rm -f \"\$GSG_STATE_FILE\"; state_read && show_state"
    assert_eq "$OUT" '[0][][no][][][][][][no][no][]' "an absent file means not installed, with empty values, no timer and no auto-update"
    st eval "$(declare -f show_state); state_write 0.1.0 no '' '' '' '' '' no no '' '' '' && state_read && show_state"
    assert_rc 0 "twelve-argument write then read"
    assert_eq "$OUT" '[1][0.1.0][no][][][][][][no][no][]' "auto_update=no and an empty source_checkout round trip"
    assert_contains "$(<"$SANDBOX/st-state/git-secret-guard/state")" $'timer_installed=no\nauto_update=no\nsource_checkout=' "both keys are written, after timer_installed"
}

test_paths_init_names_the_update_record_and_lock() {
    state_dir_env || return 1
    # shellcheck disable=SC2016
    st eval 'printf "[%s][%s]" "$GSG_UPDATE_RECORD" "$GSG_UPDATE_LOCK"'
    assert_rc 0 "paths_init"
    assert_eq "$OUT" "[$SANDBOX/st-state/git-secret-guard/update][$SANDBOX/st-state/git-secret-guard/update.lock]" "the update record and its lock live in the state dir"
}

test_state_read_accepts_a_legacy_five_key_file_with_nothing_replaced() {
    state_dir_env || return 1
    mkdir -p -- "$SANDBOX/st-state/git-secret-guard" || return 1
    printf 'version=0.1.0\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=betterleaks\nbackup_path=\n' \
        >"$SANDBOX/st-state/git-secret-guard/state" || return 1
    st eval "$(declare -f show_state); state_read && show_state"
    assert_rc 0 "a state written before tools_replaced and tools_placed existed"
    assert_eq "$OUT" '[1][0.1.0][no][][betterleaks][][][][no][no][]' "reads with nothing replaced, nothing placed, no timer, no auto-update and no checkout"
}

test_state_read_refuses_files_that_are_not_ours() {
    state_dir_env || return 1
    mkdir -p -- "$SANDBOX/st-state/git-secret-guard" || return 1
    local f="$SANDBOX/st-state/git-secret-guard/state" body
    while IFS='|' read -r body; do
        printf '%b' "$body" >"$f" || return 1
        st state_read
        assert_rc 1 "[$body]"
        assert_contains "$ERR" "git-secret-guard: the state file" "[$body] is refused with a message"
    done <<'EOF'
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\n
version=1\nprevious_hooks_path_set=maybe\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\n
version=1\nversion=2\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nextra=1\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nnot a key value line\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\ntools_replaced=\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\ntools_replaced=\ntools_replaced=\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\ntimer_installed=maybe\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\ntimer_installed=yes\ntimer_installed=yes\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nauto_update=maybe\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nauto_update=\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nauto_update=yes\nauto_update=yes\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nsource_checkout=relative/checkout\n
version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\nsource_checkout=/a\nsource_checkout=/a\n
EOF
    local i
    : >"$f"
    for ((i = 0; i < 101; i++)); do printf 'version=1\n' >>"$f"; done
    st state_read
    assert_rc 1 "101 lines"
    assert_contains "$ERR" "too long to be ours" "says why"
}

# ^ why a cap per line, not only per file; the tools_* values go through here-strings, and Git for Windows bash hangs at 64 KiB + 1 to 128 bytes
test_state_read_refuses_a_line_longer_than_8192_characters() {
    local f="$SANDBOX/st-state/git-secret-guard/state" head words
    state_dir_env || return 1
    mkdir -p -- "${f%/*}" || return 1
    head='version=1\nprevious_hooks_path_set=no\nprevious_hooks_path=\ntools_installed_by_us=\nbackup_path=\n'
    printf -v words '%8179s' ''
    printf '%btools_placed=%s\n' "$head" "${words// /w}" >"$f" || return 1
    st state_read
    assert_rc 0 "a line of exactly 8192 characters loads"
    printf '%btools_placed=%s\n' "$head" "${words// /w}w" >"$f" || return 1
    st state_read
    assert_rc 1 "8193 characters"
    assert_contains "$ERR" "has a line longer than 8192 characters to be ours" "says why"
}

test_state_write_refuses_a_newline_and_paths_init_refuses_relative_dirs() {
    state_dir_env || return 1
    st state_write 0.1.0 yes $'a\nb' '' '' '' '' no no '' '' ''
    assert_rc 1 "a newline in a value"
    assert_contains "$ERR" "contains a newline" "says why"
    assert_no_file "$SANDBOX/st-state/git-secret-guard/state" "and writes nothing"
    st state_write 0.1.0 yes '' '' '' '' '' no yes $'/a\n/b' '' ''
    assert_rc 1 "a newline in source_checkout"
    assert_contains "$ERR" "contains a newline" "says why"
    st state_write 0.1.0 yes '' '' '' '' '' no
    assert_rc 1 "a caller that does not pass auto_update and source_checkout"
    assert_contains "$ERR" "state_write needs 12 values, got 8" "says why"
    assert_no_file "$SANDBOX/st-state/git-secret-guard/state" "and writes nothing either"
    set_env HOME=relative
    st true
    assert_rc 1 "relative HOME"
    assert_contains "$ERR" "HOME must be an absolute path" "says why"
}

# ^ coupled issue #72 makes cli_path the optional key for what install added to PATH; an older file reads as nothing of ours
test_state_records_the_cli_path_entry() {
    local f="$SANDBOX/st-state/git-secret-guard/state" rec='macos-block 1 0 /a b/.zprofile' bad
    state_dir_env || return 1
    st eval "state_write 0.1.0 no '' '' '' '' '' no no '' '$rec' '' && state_read && printf '[%s]' \"\$ST_CLI_PATH\""
    assert_rc 0 "write then read a macOS record"
    assert_eq "$OUT" "[$rec]" "the record comes back exactly, spaces in the path included"
    assert_contains "$(<"$f")" $'source_checkout=\ncli_path='"$rec" "written after source_checkout"
    st eval "state_write 0.1.0 no '' '' '' '' '' no no '' 'windows-user-path ;C:\\Users\\a b\\.local\\bin' '' && state_read && printf '[%s]' \"\$ST_CLI_PATH\""
    assert_rc 0 "a Windows record is a valid shape too"
    assert_eq "$OUT" '[windows-user-path ;C:\Users\a b\.local\bin]' "and comes back exactly"
    grep -v '^cli_path=' "$f" >"$f.old" && mv -f -- "$f.old" "$f" || return 1
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'state_read && printf "[%s][%s]" "$ST_EXISTS" "$ST_CLI_PATH"'
    assert_rc 0 "a file written before cli_path existed"
    assert_eq "$OUT" "[1][]" "reads as nothing of ours"
    printf 'cli_path=somewhere else\n' >>"$f" || return 1
    st state_read
    assert_rc 1 "a record of an unknown shape"
    assert_contains "$ERR" "bad cli_path" "says why"
    for bad in 'windows-user-path relative\dir' 'windows-user-path ;C:\a;b' 'windows-user-path created ' 'windows-user-path C:\a%b' 'windows-user-path ;C:\a"b' 'windows-user-path ;\\;srv\share'; do
        grep -v '^cli_path=' "$f" >"$f.old" && mv -f -- "$f.old" "$f" && printf 'cli_path=%s\n' "$bad" >>"$f" || return 1
        st state_read
        assert_rc 1 "[$bad] is not a record uninstall could work from"
        assert_contains "$ERR" "bad cli_path" "[$bad] is refused at read, like every other bad value"
    done
    st state_write 0.1.0 no '' '' '' '' '' no no '' $'macos-block 1 0 /a\n/b' ''
    assert_rc 1 "a newline in the record"
    assert_contains "$ERR" "contains a newline" "says why"
}

# ^ coupled the split lives in lib/core/state.sh, never in the hook; GSG_WINDIR_RE is the folder rule of bin/gsg-path.ps1, DEL included
test_the_windows_record_splits_into_form_and_folder_and_refuses_what_the_user_path_cannot_carry() {
    local row rec mode folder
    for row in 'windows-user-path ;C:\a b\bin|sep|C:\a b\bin' 'windows-user-path C:\bin|bare|C:\bin' 'windows-user-path created \\srv\share|create|\\srv\share' \
        'windows-user-path created C:\x|create|C:\x' 'macos-block 1 0 /h/.zprofile||' 'windows-user-path relative\dir||' 'windows-user-path ;C:\a;b||' \
        'windows-user-path C:\a%b||' 'windows-user-path ;C:\a"b||' 'windows-user-path created ||' $'windows-user-path ;C:\\a\x7fb||' $'windows-user-path ;C:\\a\tb||'; do
        IFS='|' read -r rec mode folder <<<"$row"
        # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
        st eval 'if state_winrec_split '"${rec@Q}"'; then printf "rc0|%s|%s" "$ST_WINREC_MODE" "$ST_WINREC_FOLDER"; else printf "rc1|%s|%s" "$ST_WINREC_MODE" "$ST_WINREC_FOLDER"; fi'
        if [ -n "$mode" ]; then
            assert_eq "$OUT" "rc0|$mode|$folder" "[$rec] splits"
        else
            assert_eq "$OUT" "rc1||" "[$rec] is refused and leaves both empty"
        fi
    done
}

st_drop_created_key() { grep -v '^created_by_install=' "$1" >"$1.old" && mv -f -- "$1.old" "$1"; }

# ^ coupled issue #74 makes created_by_install the optional key for what install brought into being; an older file reads as nothing created
test_state_records_what_install_created() {
    local f="$SANDBOX/st-state/git-secret-guard/state" bad
    state_dir_env || return 1
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'state_created_encode "/a b/%20/t"$'"'"'\t'"'"'"x"; e="$REPLY"; state_created_decode "$e"; printf "[%s][%s]" "$e" "$REPLY"'
    assert_eq "$OUT" $'[/a%20b/%2520/t%09x][/a b/%20/t\tx]' "% space and tab are encoded and come back exactly"
    st eval "state_write 0.1.0 no '' '' '' '' '' no no '' '' 'file:/h/.gitconfig dir:/h/a%20b' && state_read && printf '[%s]' \"\$ST_CREATED\""
    assert_rc 0 "write then read a record"
    assert_eq "$OUT" "[file:/h/.gitconfig dir:/h/a%20b]" "the record comes back as written"
    assert_eq "$(tail -n 1 -- "$f")" "created_by_install=file:/h/.gitconfig dir:/h/a%20b" "the record is the last key of the file"
    st_drop_created_key "$f" || return 1
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'state_read && printf "[%s][%s]" "$ST_EXISTS" "$ST_CREATED"'
    assert_eq "$OUT" "[1][]" "a file written before created_by_install existed records nothing as created"
    for bad in 'dir:relative' 'link:/h/x' 'dir:/h/100%' 'file:/%2%250' 'dir:/h/x%41'; do
        st_drop_created_key "$f" && printf 'created_by_install=%s\n' "$bad" >>"$f" || return 1
        st state_read
        assert_rc 1 "[$bad] is not a record uninstall could work from"
        assert_contains "$ERR" "bad created_by_install" "[$bad] is refused at read"
    done
}

# ^ invariant st_exec_dir runs gsg_exec_dir t in the st shell, its folders removed on exit as install does; prints the folder it got
# shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
st_exec_dir() { st eval 'trap gsg_exec_cleanup EXIT; gsg_exec_dir t && printf "%s" "$REPLY"'; }

# ^ invariant a state dir inside TMPDIR or /tmp is never run from (#101); the noted TMPDIR fallback is used and the state dir is not made
test_a_state_dir_inside_the_temp_folder_is_not_used_for_programs() {
    local probe="/tmp/gsg-test-state-$$-$RANDOM"
    state_dir_env || return 1
    set_env XDG_STATE_HOME="$SANDBOX/tmp/st"
    st_exec_dir
    assert_rc 0 "the TMPDIR fallback"
    assert_contains "$ERR" "note: the state dir $SANDBOX/tmp/st/git-secret-guard is inside the temp folder" "a note says why"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
    assert_no_file "$SANDBOX/tmp/st" "the state dir was not made for it"
    set_env XDG_STATE_HOME="$probe"
    st_exec_dir
    assert_rc 0 "a state dir in /tmp"
    assert_contains "$ERR" "note: the state dir $probe/git-secret-guard is inside the temp folder" "is not used either"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
    assert_no_file "$probe" "and nothing was made in /tmp"
}

# ^ invariant locations are compared resolved => a link to TMPDIR, or a TMPDIR given through a link, still counts as inside it
test_a_state_dir_inside_the_temp_folder_through_a_link_is_not_used_for_programs() {
    state_dir_env || return 1
    ln -s -- "$SANDBOX/tmp" "$SANDBOX/tmp-alias" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/tmp-alias/st"
    st_exec_dir
    assert_rc 0 "a state dir under a link to TMPDIR"
    assert_contains "$ERR" "is inside the temp folder" "is not used"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
    assert_no_file "$SANDBOX/tmp/st" "and was not made"
    set_env XDG_STATE_HOME="$SANDBOX/tmp/st2" TMPDIR="$SANDBOX/tmp-alias"
    st_exec_dir
    assert_rc 0 "a TMPDIR given through a link"
    assert_contains "$ERR" "is inside the temp folder" "still holds the state dir"
    assert_contains "$OUT" "$SANDBOX/tmp-alias/t." "the folder is in TMPDIR as given"
    assert_no_file "$SANDBOX/tmp/st2" "which was not made"
}

# ^ invariant a failed removal keeps the folder recorded; gsg_exec_drop names it with rc 1, the EXIT cleanup removes it once rm works
test_a_folder_that_cannot_be_removed_stays_recorded_for_the_exit_cleanup() {
    if [ "$(id -u)" -eq 0 ]; then skip_test "root removes a read-only folder, so the failed removal cannot be made"; fi
    local dir
    state_dir_env || return 1
    set_env ST_DIR_FILE="$SANDBOX/st.dir"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'trap gsg_exec_cleanup EXIT; gsg_exec_dir t || exit 1; d="$REPLY"; printf "%s" "$d" >"$ST_DIR_FILE" || exit 1
        mkdir -- "$d/sub" && : >"$d/sub/f" && chmod 500 -- "$d/sub" || exit 1
        rc=0; gsg_exec_drop "$d" || rc=$?; printf "drop=%s" "$rc"
        chmod 700 -- "$d/sub" || exit 3'
    assert_rc 0 "the run, the folder writable again before the exit"
    dir="$(<"$SANDBOX/st.dir")" && [ -n "$dir" ] || { fail "the run did not record its folder"; return 1; }
    assert_eq "$OUT" "drop=1" "the first removal failed with status 1"
    assert_contains "$ERR" "could not remove the folder $dir" "and said so"
    assert_no_file "$dir" "the EXIT cleanup removed it"
}

# ^ invariant only the recorded missing folders are made => a state dir with more than GSG_EXEC_MAX_PARENTS missing ones is refused, nothing made
test_a_state_dir_deeper_than_the_bound_is_refused_and_nothing_is_made() {
    local deep="$SANDBOX/deep" bound i
    state_dir_env || return 1
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'printf "%s" "$GSG_EXEC_MAX_PARENTS"'
    assert_rc 0 "the bound is read" || return 1
    bound="$OUT"
    if [[ ! $bound =~ ^[1-9][0-9]*$ ]]; then
        fail "GSG_EXEC_MAX_PARENTS is not a number: [$bound]"
        return 1
    fi
    for ((i = 0; i < bound; i++)); do deep+="/d"; done
    set_env XDG_STATE_HOME="$deep"
    st_exec_dir
    assert_rc 0 "the TMPDIR fallback"
    assert_contains "$ERR" "has more than $bound missing folders above it" "a note says why"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
    assert_no_file "$SANDBOX/deep" "no folder of that path was made"
}

# ^ invariant both paths are compared with trailing slashes cut, also on their missing part => TMPDIR "<state dir>/" still holds the state dir
test_an_absent_temp_folder_with_a_trailing_slash_that_names_the_state_dir_is_not_used() {
    state_dir_env || return 1
    set_env XDG_STATE_HOME="$SANDBOX/fresh" TMPDIR="$SANDBOX/fresh/git-secret-guard/"
    st_exec_dir
    assert_rc 1 "neither folder can be used"
    assert_contains "$ERR" "note: the state dir $SANDBOX/fresh/git-secret-guard is inside the temp folder" "the state dir is not used"
    assert_no_file "$SANDBOX/fresh" "nothing of that path was made"
}

# ^ invariant a . or empty component is the folder before it => it is never made, recorded or pruned; the folders made are pruned, the one there stays
test_dot_components_below_a_missing_folder_are_made_once_and_pruned() {
    state_dir_env || return 1
    mkdir -- "$SANDBOX/have" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/have/./missing/." TMPDIR="$SANDBOX/no-tmp"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'trap "gsg_exec_cleanup; gsg_exec_prune" EXIT; gsg_exec_dir t && printf "%s" "$REPLY"'
    assert_rc 0 "the state dir is used"
    assert_not_contains "$ERR" "note:" "no fallback to the missing TMPDIR"
    assert_contains "$OUT" "$SANDBOX/have/./missing/./git-secret-guard/t." "the folder is in the state dir"
    assert_no_file "$SANDBOX/have/missing" "the folders made for it are pruned"
    assert_file "$SANDBOX/have" "the folder that was there stays"
}

# ^ invariant a check folder left behind stops the allocation => no second folder in TMPDIR beside it
test_a_check_folder_that_cannot_be_removed_refuses_before_the_temp_folder() {
    local left
    state_dir_env || return 1
    standin_fail_on_name chmod 'gsg-exec-probe*' && standin_fail_on_name cp 'gsg-exec-probe*' && standin_fail_on_name rm 't.*' || return 1
    set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
    st eval 'gsg_exec_dir t'
    assert_rc 1 "the allocation refuses"
    assert_contains "$ERR" "could not remove the folder $SANDBOX/st-state/git-secret-guard/t." "the folder left is named"
    assert_not_contains "$ERR" "instead" "no fallback to TMPDIR"
    left="$(compgen -G "$SANDBOX/tmp/t.*")" || left=""
    assert_empty "$left" "no folder was made in TMPDIR"
}

# ^ invariant a control character in either path makes the comparison doubtful ($(...) cuts a final newline) => the state dir is skipped with a note
test_a_temp_folder_with_a_control_character_takes_the_announced_fallback() {
    local t="$SANDBOX/temp"$'\n'
    state_dir_env || return 1
    mkdir -p -- "$t/state" || return 1
    set_env TMPDIR="$t" XDG_STATE_HOME="$t/state"
    st_exec_dir
    assert_rc 0 "the TMPDIR fallback"
    assert_contains "$ERR" "control character" "a note says why"
    [[ $OUT == "$t/t."* ]] || fail "the folder is not in TMPDIR: [$OUT]"
    assert_no_file "$t/state/git-secret-guard" "the state dir was not made"
    assert_contains "$ERR" "go to $SANDBOX/temp? instead" "the note prints the control character as ?, on one line"
}

# ^ invariant a state dir equal to a bind mount of TMPDIR is never run from => the device and inode check sees what a path check cannot
# ^ see doc:install.md known limits; a state dir below a bind of TMPDIR (or of a folder in it) is not detected, no test asserts it
test_a_state_dir_that_is_a_bind_mount_of_the_temp_folder_takes_the_announced_fallback() {
    local alias="$SANDBOX/bind-alias/st/git-secret-guard"
    if ! unshare -rm true </dev/null >/dev/null 2>&1; then skip_test "needs unshare -rm for a private bind mount"; fi
    state_dir_env && mkdir -p -- "$alias" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/bind-alias/st"
    # shellcheck disable=SC2016 # the namespace shell and the inner bash expand their own "$1", "$2", "$@" and $REPLY
    run_cap unshare -rm bash -c 'mount --bind "$1" "$2" || exit 9; shift 2; exec "$@"' _ "$SANDBOX/tmp" "$alias" \
        env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c 'set -u; source "$1/lib/core/common.sh" && source "$1/lib/core/state.sh" &&
            paths_init && trap gsg_exec_cleanup EXIT && gsg_exec_dir t && printf "%s" "$REPLY"' _ "$GSG_PROJECT"
    assert_rc 0 "the TMPDIR fallback"
    assert_contains "$ERR" "is inside the temp folder" "a note says why"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
}

# ^ invariant only the resolved state dir counts => a link inside TMPDIR to a folder outside it leads to a usable state dir
test_a_state_dir_through_a_link_in_the_temp_folder_to_a_folder_outside_is_used() {
    state_dir_env && mkdir -p -- "$SANDBOX/outside" || return 1
    ln -s -- "$SANDBOX/outside" "$SANDBOX/tmp/out-link" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/tmp/out-link"
    st_exec_dir
    assert_rc 0 "a folder for programs"
    assert_not_contains "$ERR" "note:" "no fallback note"
    assert_contains "$OUT" "$SANDBOX/tmp/out-link/git-secret-guard/t." "the folder is in the state dir"
    assert_file "$SANDBOX/outside/git-secret-guard" "the state dir was made outside TMPDIR"
}

# ^ invariant a linked state dir counts as its resolved folder => used outside TMPDIR, refused with a note when it leads into TMPDIR
test_a_state_dir_that_is_a_link_is_used_unless_it_leads_into_the_temp_folder() {
    state_dir_env && mkdir -p -- "$SANDBOX/st-state" "$SANDBOX/real-state" "$SANDBOX/tmp/in-tmp" || return 1
    ln -s -- "$SANDBOX/real-state" "$SANDBOX/st-state/git-secret-guard" || return 1
    st_exec_dir
    assert_rc 0 "a folder for programs"
    assert_not_contains "$ERR" "note:" "no fallback note"
    assert_contains "$OUT" "$SANDBOX/st-state/git-secret-guard/t." "the folder is in the linked state dir"
    rm -f -- "$SANDBOX/st-state/git-secret-guard" && ln -s -- "$SANDBOX/tmp/in-tmp" "$SANDBOX/st-state/git-secret-guard" || return 1
    st_exec_dir
    assert_rc 0 "the TMPDIR fallback"
    assert_contains "$ERR" "note: the state dir $SANDBOX/st-state/git-secret-guard is inside the temp folder" "a link into TMPDIR is not used"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
}

# ^ external Git for Windows mkdir -m makes the folder and fails its chmod ("cannot change permissions"); the stand-in does the same
# ^ invariant an MSYS host (forced here) never passes mkdir -m, also under a simulated macOS => rc 0, mode 700, the caller's umask back (#114 CI)
test_the_msys_host_mkdir_route_is_taken_whatever_the_simulated_platform() {
    local real
    real="$(standin_real_path mkdir)" || return 1
    mkdir -p -- "$SANDBOX/mkdir-bin" || return 1
    # shellcheck disable=SC2016 # the stand-in expands its own "$@" and $a
    printf '#!/bin/sh\nfor a; do case "$a" in -m) %q "$@" 2>/dev/null; exit 1 ;; esac; done\nexec %q "$@"\n' "$real" "$real" \
        >"$SANDBOX/mkdir-bin/mkdir" && chmod 755 -- "$SANDBOX/mkdir-bin/mkdir" || return 1
    set_env PATH="$SANDBOX/mkdir-bin:$TEST_BASE_PATH" MK_DIR="$SANDBOX/mk-made"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'GSG_UNAME_S=Darwin; gsg_host_msys() { return 0; }; umask 022 || exit 1; gsg_exec_mkdir "$MK_DIR" && gsg_exec_mkdir "$MK_DIR/b" || exit 1; umask'
    assert_rc 0 "both folders made"
    assert_eq "$OUT" 0022 "the caller's umask is back"
    assert_eq "$([ -d "$SANDBOX/mk-made/b" ] && echo yes)" yes "the folder exists"
    # ^ external NTFS ignores modes under Git for Windows (stat shows 755) => modes are checked off Windows only
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then
        assert_eq "$(stat -c %a -- "$SANDBOX/mk-made" "$SANDBOX/mk-made/b")" $'700\n700' "both folders are private"
    fi
}

# ^ external a default ACL on the parent replaces the umask on Linux; mkdir -m 700 masks it, umask 077 alone gave 770 (#114 review)
# ^ invariant the parent made, the state dir and the per-run folder are mode 700 under a parent whose default ACL grants the group rwx
test_folders_stay_private_under_a_parent_with_a_default_acl() {
    local acl="$SANDBOX/acl" got
    [ "$TEST_OS" = Linux ] || skip_test "default POSIX ACLs are tested on Linux only"
    command -v setfacl >/dev/null 2>&1 || skip_test "setfacl is not available"
    rm -rf -- "$acl" && mkdir -p -- "$acl" "$SANDBOX/st-home" || return 1
    setfacl -d -m g::rwx -- "$acl" 2>/dev/null || skip_test "the sandbox filesystem has no ACL support (setfacl -d failed)"
    set_env HOME="$SANDBOX/st-home" XDG_STATE_HOME="$acl/state" XDG_DATA_HOME="$SANDBOX/st-data" ST_DIR_FILE="$SANDBOX/st.dir"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'trap gsg_exec_cleanup EXIT; gsg_exec_dir t || exit 1; printf "%s" "$REPLY" >"$ST_DIR_FILE" && stat -c %a -- "$REPLY"'
    assert_rc 0 "a folder for programs"
    assert_not_contains "$ERR" "note:" "no fallback note"
    got="$(<"$SANDBOX/st.dir")" || got=""
    assert_contains "$got" "$acl/state/git-secret-guard/t." "the folder is in the state dir"
    assert_eq "$OUT" 700 "the per-run folder is private"
    assert_eq "$(stat -c %a -- "$acl/state" "$acl/state/git-secret-guard")" $'700\n700' "the parent made and the state dir are private"
}

# ^ invariant off Windows a cygpath stand-in (prints its last argument) goes first on PATH => a forced gsg_is_windows resolves paths as given
force_windows_paths() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then return 0; fi
    mkdir -p -- "$SANDBOX/cygpath-bin" || return 1
    # shellcheck disable=SC2016 # the stand-in expands its own $a and $l
    printf '#!/bin/sh\nfor a; do l="$a"; done\nprintf "%%s\\n" "$l"\n' >"$SANDBOX/cygpath-bin/cygpath" &&
        chmod 755 -- "$SANDBOX/cygpath-bin/cygpath" || return 1
    set_env PATH="$SANDBOX/cygpath-bin:$TEST_BASE_PATH"
}

# ^ external System32 tar.exe -C fails on a folder over 258 characters (probed); staging extracts into <state dir>/gsg-stage.<12 hex>/out (#114 CI)
# ^ invariant on Windows (forced here) a resolved state dir of 231 = 258 - 27 characters is used, of 232 refused with a reason naming the length
test_a_state_dir_too_long_for_windows_programs_is_refused_with_a_reason() {
    local max=231 base pad suffix=/git-secret-guard
    state_dir_env || return 1
    base="$(cd -P -- "$SANDBOX" && pwd -P)" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        base="$(cygpath -m -l -- "$base")" || return 1
    fi
    force_windows_paths || return 1
    pad=$((max - ${#base} - ${#suffix} - 1))
    printf -v pad '%0*d' "$pad" 0
    set_env XDG_STATE_HOME="$SANDBOX/$pad"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'gsg_is_windows() { return 0; }; gsg_exec_state_usable; printf "rc=%s %s" "$?" "$REPLY"'
    assert_contains "$OUT" "rc=0" "a state dir of $max characters is used"
    set_env XDG_STATE_HOME="$SANDBOX/${pad}0"
    # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
    st eval 'gsg_is_windows() { return 0; }; gsg_exec_state_usable; printf "rc=%s %s" "$?" "$REPLY"'
    assert_contains "$OUT" "rc=1 the state dir $SANDBOX/${pad}0$suffix is too long for Windows programs" "one more is refused"
    assert_contains "$OUT" "($((max + 1)) characters, at most $max)" "the reason names the length"
}

# ^ external Git for Windows curl and System32 tar.exe get a path outside the ANSI code page with ? (probed; curl exit 23, tar cannot open)
# ^ invariant on Windows (forced here) an ASCII state dir is used, a non-ASCII one (Han, also Latin-1) refused with a reason, in any locale
test_a_state_dir_with_non_ascii_characters_is_refused_on_windows() {
    local loc name locales=(C)
    state_dir_env && force_windows_paths || return 1
    if utf8_locale_pick; then locales+=("$TEST_UTF8_LOCALE"); fi
    for loc in "${locales[@]}"; do
        set_env LC_ALL="$loc" XDG_STATE_HOME="$SANDBOX/st-state"
        # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
        st eval 'gsg_is_windows() { return 0; }; gsg_exec_state_usable; printf "rc=%s %s" "$?" "$REPLY"'
        assert_contains "$OUT" "rc=0" "an ASCII state dir is used (LC_ALL=$loc)"
        for name in "st-"$'\xe6\xbc\xa2\xe5\xad\x97' "st-"$'\xc3\xa9'; do
            set_env XDG_STATE_HOME="$SANDBOX/$name"
            # shellcheck disable=SC2016 # the code is single-quoted on purpose, the child shell expands it
            st eval 'gsg_is_windows() { return 0; }; gsg_exec_state_usable; printf "rc=%s %s" "$?" "$REPLY"'
            assert_contains "$OUT" "rc=1 the state dir $SANDBOX/$name/git-secret-guard has characters Windows programs cannot use" \
                "a non-ASCII state dir is refused with the reason (LC_ALL=$loc)"
        done
    done
}

# ^ invariant no state dir set (no paths_init) => the announced TMPDIR fallback, never an unbound-variable abort under set -u
test_an_unset_state_dir_takes_the_announced_fallback() {
    state_dir_env || return 1
    st eval "unset GSG_STATE_DIR; trap gsg_exec_cleanup EXIT; gsg_exec_dir t && printf '%s' \"\$REPLY\""
    assert_rc 0 "a folder for programs"
    assert_not_contains "$ERR" "unbound variable" "no abort"
    assert_contains "$ERR" "note: the state dir is not set; the files git-secret-guard runs go to $SANDBOX/tmp instead" "a note says why"
    assert_contains "$OUT" "$SANDBOX/tmp/t." "the folder is in TMPDIR"
}

run_file_tests
