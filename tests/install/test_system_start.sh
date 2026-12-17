#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"

PLANTED=(git readlink ls realpath uname cat env bash getent stat jq setsid timeout awk sha256sum tar curl ssh-keygen mktemp rm)

# ^ invariant every planted helper and the BASH_ENV file touch $SANDBOX/marker/<name> => an empty marker folder proves none ran
plant_helpers() {
    local name
    mkdir -p -- "$SANDBOX/evil" "$SANDBOX/marker" || return 1
    for name in "${PLANTED[@]}" bash_env; do
        printf '#!/bin/sh\ntouch %q/marker/%s\n' "$SANDBOX" "$name" >"$SANDBOX/evil/$name" || return 1
        chmod 755 "$SANDBOX/evil/$name" || return 1
    done
    # ^ invariant bash sources BASH_ENV => the marker names the environment it ran in; caller = the caller's own bash, before any script line
    # shellcheck disable=SC2016 # the bash sourcing BASH_ENV expands it
    printf 'touch %q/marker/bash_env.${GSG_SYSTEM_CLEAN:-caller}\n' "$SANDBOX" >"$SANDBOX/evil/bash_env" || return 1
    printf '[broken\n' >"$SANDBOX/broken.gitconfig" || return 1
}

marker_count() { local -a m=("$SANDBOX"/marker/*); if [ -e "${m[0]}" ]; then printf '%s' "${#m[@]}"; else printf 0; fi; }
marker_names() { local -a m=("$SANDBOX"/marker/*); if [ -e "${m[0]}" ]; then printf '%s ' "${m[@]##*/}"; fi; }
preload_lines() { local l n=0; while IFS= read -r l; do if [[ $l == *"cannot be preloaded"* ]]; then n=$((n + 1)); fi; done <<<"$1"; printf '%s' "$n"; }

test_hostile_variables_and_planted_helpers_never_reach_the_system_run() {
    sys_begin || return 1
    plant_helpers || return 1
    "$SANDBOX/evil/git"
    assert_eq "$(marker_count)" 1 "a planted helper that runs leaves its marker"
    rm -f -- "$SANDBOX"/marker/* || return 1
    set_env PATH="$SANDBOX/evil:$TEST_BASE_PATH" BASH_ENV="$SANDBOX/evil/bash_env" LD_PRELOAD="$SANDBOX/evil/missing.so" \
        "BASH_FUNC_git%%=() { touch $SANDBOX/marker/function; }" GIT_DIR="$SANDBOX/nowhere" GIT_CONFIG_GLOBAL="$SANDBOX/broken.gitconfig" \
        GIT_CONFIG_COUNT=bogus GIT_EXEC_PATH="$SANDBOX/evil" XDG_CONFIG_HOME="$SANDBOX/evil" XDG_STATE_HOME="$SANDBOX/evil"
    set_env GSG_SYSTEM_TEST_FAIL_AT=planned
    gsgsys install --system
    assert_rc 1 "the injected stop after every check"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
    assert_eq "$(marker_names)" "bash_env.caller " "only the caller's own bash read BASH_ENV; no planted helper or function ran"
    # ^ invariant 3 = the caller's bash, the touch its BASH_ENV runs, the /usr/bin/env of the clean start; one git call more would add a line
    assert_eq "$(preload_lines "$ERR")" 3 "LD_PRELOAD reached no process after the clean start"
}

test_the_reentry_marker_grants_nothing_and_unexpected_variables_are_named() {
    sys_begin || return 1
    set_env GSG_SYSTEM_CLEAN=1
    gsgsys install --system
    assert_rc 1 "a caller with the marker is refused"
    assert_contains "$ERR" "unexpected variables in the clean start:" "the refusal"
    assert_contains "$ERR" "TMPDIR" "names the variable"
    assert_not_contains "$ERR" "$SANDBOX/tmp" "never its value"
    assert_not_contains "$OUT" "$SYS_DONE"
    sys_machine_untouched "the marker refusal"
}

test_a_relative_script_path_is_refused() {
    sys_begin || return 1
    # shellcheck disable=SC2016 # the child shell expands its own "$1"
    run_cap env -i "${SYS_ENV[@]}" bash -c 'cd -- "$1" && exec /usr/bin/bash bin/git-secret-guard install --system' _ "$SYS_SRC"
    assert_rc 2 "relative path"
    assert_contains "$ERR" "start it by the absolute path of bin/git-secret-guard"
    sys_machine_untouched "a relative path"
}

# ^ invariant one row = what is done to the source copy, the words the refusal names; each runs on a fresh copy
test_an_unprotected_source_tree_is_refused_before_anything_runs() {
    local row act want
    local -a rows=(
        "chmod g+w lib|SRC/lib"
        "chmod o+w lib/core/common.sh|SRC/lib/core/common.sh"
        "chmod g+w lib/scan|SRC/lib/scan is writable by group or other"
        "chmod o+w VERSION|SRC/VERSION is writable by group or other"
        "ln -s ../VERSION lib/VERSION.link|SRC/lib/VERSION.link is a link"
    )
    for row in "${rows[@]}"; do
        sys_begin || return 1
        act="${row%%|*}" want="${row#*|}"
        want="${want/#SRC/$SYS_SRC}"
        (cd -- "$SYS_SRC" && $act) || return 1
        gsgsys install --system
        assert_rc 1 "[$act] is refused"
        assert_contains "$ERR" "$want" "[$act] names the path"
        assert_not_contains "$OUT" "$SYS_DONE" "[$act] stops before the checks"
        sys_machine_untouched "[$act]"
    done
}

test_a_link_in_the_source_path_is_refused_with_the_physical_path_hint() {
    sys_begin || return 1
    ln -s -- "$SYS_SRC" "$SANDBOX/srclink" || return 1
    run_cap env -i "${SYS_ENV[@]}" /usr/bin/bash "$SANDBOX/srclink/bin/git-secret-guard" install --system
    assert_rc 1 "a link in the source path"
    assert_contains "$ERR" "start it by its physical path"
    sys_machine_untouched "a linked source"
}

test_an_acl_on_a_source_file_is_refused() {
    sys_begin || return 1
    [ -x /usr/bin/setfacl ] || skip_test "no setfacl"
    /usr/bin/setfacl -m "u:$(id -u):r" "$SYS_SRC/lib/install/install.sh" 2>/dev/null || skip_test "this file system takes no ACL"
    gsgsys install --system
    assert_rc 1 "an ACL"
    assert_contains "$ERR" "$SYS_SRC/lib/install/install.sh has an ACL"
    sys_machine_untouched "an ACL"
}

# ^ invariant a folder above the seam's sandbox belongs to the host running the tests; an ACL there (the GitHub runner's /home) refuses nothing
test_an_acl_above_the_seam_sandbox_refuses_nothing() {
    sys_require_linux
    [ -x /usr/bin/setfacl ] || skip_test "no setfacl (the GitHub Ubuntu image ships the acl package)"
    mkdir -p -- "$SANDBOX/acl/box" && chmod 755 -- "$SANDBOX/acl" "$SANDBOX/acl/box" || return 1
    /usr/bin/setfacl -m "u:$(id -u):rx" "$SANDBOX/acl" 2>/dev/null || skip_test "this file system takes no ACL"
    sys_begin "$SANDBOX/acl/box" || return 1
    set_env GSG_SYSTEM_TEST_FAIL_AT=planned
    gsgsys install --system
    assert_rc 1 "the run reaches the plan below a folder with an ACL"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
    assert_not_contains "$ERR" "has an ACL" "no folder above the sandbox is judged"
}

test_an_unprotected_trusted_dir_is_dropped_with_a_note() {
    sys_begin || return 1
    mkdir -p -- "$SANDBOX/loose" && chmod 777 "$SANDBOX/loose" || return 1
    ln -s -- "$SANDBOX/evil-never" "$SANDBOX/loose/git" || return 1
    set_env GSG_SYSTEM_TEST_PATH="$SANDBOX/loose:$SYS_GITBIN:$SYS_BIN"
    set_env GSG_SYSTEM_TEST_FAIL_AT=planned
    gsgsys install --system
    assert_rc 1 "the run reaches the plan without the dropped folder"
    assert_contains "$ERR" "note: $SANDBOX/loose is not searched: $SANDBOX/loose is writable by group or other"
    assert_contains "$ERR" "$SYS_STOP_PLANNED"
}

test_a_git_older_than_2_54_is_refused_and_named() {
    sys_begin || return 1
    rm -f -- "$SYS_GITBIN/git" || return 1
    printf '#!/bin/sh\necho "git version 2.40.1"\n' >"$SYS_GITBIN/git" && chmod 755 "$SYS_GITBIN/git" || return 1
    gsgsys install --system
    assert_rc 1 "no usable git"
    assert_contains "$ERR" "no trusted git 2.54 or newer: $SYS_GITBIN/git is git 2.40.1, older than 2.54"
    sys_machine_untouched "an old git"
}

test_a_relative_caller_tmpdir_gives_the_install_refusal() {
    sys_begin || return 1
    set_env TMPDIR=relative/tmp
    gsgsys install --system
    assert_rc 1 "a relative TMPDIR"
    assert_contains "$ERR" "git-secret-guard: TMPDIR must be an absolute path (it is [relative/tmp]); install refused"
    sys_machine_untouched "a relative TMPDIR"
}

# shellcheck disable=SC2016 # the child shell expands its own "$1"
test_a_source_below_an_account_home_is_judged_by_the_passwd_homes() {
    local out
    out="$(bash -c 'source "$1/lib/core/common.sh" && source "$1/lib/install/install_system_paths.sh" && source "$1/lib/install/install_system_start.sh" || exit 9
        pw=$'\''root:x:0:0:root:/root:/bin/bash\nnobody:x:65534:65534::/:/sbin/nologin\nalice:x:1001:1001::/srv/people/alice/:/bin/bash\nsvc:x:990:990::/opt/app:/sbin/nologin'\''
        for r in /opt/src/gsg /srv/people/alice/src/gsg /opt/app /opt/application/gsg /root/src/gsg; do REPLY=""; sys_home_holding "$r" "$pw"; printf "%s=%s:%s\n" "$r" "$?" "$REPLY"; done
        many="$(for i in $(seq 501); do printf "u%s:x:%s:1::/h/%s:/bin/sh\n" "$i" "$i" "$i"; done)"
        sys_home_holding /opt/x "$many"; printf "cap=%s\n" "$?"' _ "$GSG_PROJECT")"
    assert_eq "$out" $'/opt/src/gsg=1:\n/srv/people/alice/src/gsg=0:/srv/people/alice\n/opt/app=0:/opt/app\n/opt/application/gsg=1:\n/root/src/gsg=1:\ncap=2' \
        "a home of / or of uid 0 holds nothing, a nested path is held, a name prefix is not"
}

# shellcheck disable=SC2016 # the child shell expands its own "$1"
test_a_folder_judged_protected_is_listed_once_per_run_and_a_machine_folder_each_time() {
    local out
    sys_require_linux
    mkdir -p -- "$SANDBOX/walk/a" "$SANDBOX/machine/var/lib/git-secret-guard/x" && chmod -R go-w -- "$SANDBOX/walk" "$SANDBOX/machine" || return 1
    printf '#!/bin/sh\necho >>"%s"\nexec /usr/bin/ls "$@"\n' "$SANDBOX/ls.calls" >"$SANDBOX/ls" && chmod 755 "$SANDBOX/ls" && : >"$SANDBOX/ls.calls" || return 1
    out="$(GSG_SYSTEM_TEST_ROOT="$SANDBOX/machine" bash -c 'source "$1/lib/core/common.sh" && source "$1/lib/install/install_system_paths.sh" && sys_paths_init || exit 9
        SYS_LS="$2" calls="$3" top="$4"
        n() { wc -l <"$calls" | tr -d " "; }
        sys_path_protected "$top/walk/a" dir && a="$(n)" && sys_path_protected "$top/walk/a" dir && b="$(n)" &&
            sys_path_protected "$SYS_VAR/x" dir && c="$(n)" && sys_path_protected "$SYS_VAR/x" dir && d="$(n)" || { echo "$REPLY"; exit 8; }
        printf "%s %s %s\n" "$((b - a))" "$((c - b))" "$((d - c))"' _ "$GSG_PROJECT" "$SANDBOX/ls" "$SANDBOX/ls.calls" "$SANDBOX" 2>&1)"
    assert_eq "$out" "0 5 2" "a protected folder is listed once per run; the machine state folder and below each time"
}

# shellcheck disable=SC2016 # the child shell expands its own "$1"
test_the_share_item_list_of_the_clean_start_equals_the_install_list() {
    local out
    out="$(bash -c 'source "$1/lib/install/install_system_paths.sh" && a="${SYS_SHARE_ITEMS[*]}" && source "$1/lib/install/install.sh" &&
        [ "$a" = "${GSG_SHARE_ITEMS[*]}" ] && echo same' _ "$GSG_PROJECT" 2>&1)"
    assert_eq "$out" same "SYS_SHARE_ITEMS = GSG_SHARE_ITEMS"
}

run_file_tests
