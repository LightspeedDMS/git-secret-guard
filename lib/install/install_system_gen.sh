# shellcheck shell=bash

SYS_MAX_GENERATIONS=1000
SYS_CHECK_MAX_LINES=16
SYS_CHECK_SHOWN=3
SYS_CHECK_LINE_MAX=200
SYS_CHECK_SECONDS=60
SYS_CHECK_FAIL_RE=$'^fail\t(/[^\t]+)\t([0-9]{1,3})$'
SYS_MAX_MOUNTS=10000
SYS_NOBODY_ID=65534
# ^ external S-1-5-19 = LOCAL SERVICE, on every Windows, member of Users and not of Administrators; the counterpart of nobody
SYS_CHECK_SID=S-1-5-19

# ^ invariant sets SYS_ST_* from the state record ("" without one); rc 1 = an unusable record, said
sys_state_load() {
    local -a keys=("${SYS_STATE_KEYS[@]}")
    SYS_ST_EXISTS=0 SYS_ST_VERSION="" SYS_ST_GENERATION="" SYS_ST_PREVIOUS="" SYS_ST_COMMAND="" SYS_ST_TARGET="" SYS_ST_CREATED="" SYS_ST_IDENTITY="" SYS_ST_BINDING=""
    if [ ! -e "$SYS_STATE" ] && [ ! -L "$SYS_STATE" ]; then return 0; fi
    # ^ see lib/platform/win_system.sh:win_git_binding; the version and the file ids of git.exe and bash.exe, only on Windows (#190)
    if sys_is_windows; then keys+=(git_binding); fi
    sys_record_read "$SYS_STATE" "$SYS_STATE_MAGIC" "${keys[@]}" || { sys_say "the machine state cannot be used: $REPLY; nothing changed"; return 1; }
    # shellcheck disable=SC2034 # read by lib/install/install_system.sh
    SYS_ST_EXISTS=1 SYS_ST_VERSION="${SR[version]}" SYS_ST_GENERATION="${SR[generation]}" SYS_ST_PREVIOUS="${SR[previous]}" SYS_ST_COMMAND="${SR[command]}" \
        SYS_ST_TARGET="${SR[target]}" SYS_ST_CREATED="${SR[target_created]}" SYS_ST_IDENTITY="${SR[target_identity]}" SYS_ST_BINDING="${SR[git_binding]:-}"
}

# ^ invariant sys_glob_names DIR fills SYS_NAMES with the entry names of DIR (dot names too); rc 1 above SYS_MAX_GENERATIONS, said
sys_glob_names() {
    local had=0 p
    local -a all=()
    shopt -q nullglob && had=1
    shopt -s nullglob
    all=("$1"/* "$1"/.[!.]*)
    if [ "$had" -eq 0 ]; then shopt -u nullglob; fi
    SYS_NAMES=()
    if [ "${#all[@]}" -gt "$SYS_MAX_GENERATIONS" ]; then sys_say "$1 holds more than $SYS_MAX_GENERATIONS entries"; return 1; fi
    for p in "${all[@]}"; do SYS_NAMES+=("${p##*/}"); done
}

# ^ invariant REPLY = VERSION.<1 + the highest serial on the machine>; a same-version replacement gets a fresh id
# ^ invariant a rolled-back serial can be given again (N1; its folder is gone, the state never named it; doc:rarities)
sys_gen_next_id() {
    local max=0 name s
    local -a seen=("$SYS_ST_GENERATION" "$SYS_ST_PREVIOUS")
    sys_glob_names "$SYS_RELEASES" || return 1
    seen+=("${SYS_NAMES[@]}")
    sys_glob_names "$SYS_GENRECS" || return 1
    seen+=("${SYS_NAMES[@]}")
    for name in "${seen[@]}"; do
        sys_gen_id_valid "$name" || continue
        s="${name##*.}"
        if [ "$s" -gt "$max" ]; then max="$s"; fi
    done
    REPLY="$1.$((max + 1))"
}

# ^ invariant sys_gen_drop DIR NAME removes the entry NAME (a generation or a .ID.build leftover) of DIR; rc 1 = left in place
# ^ external Windows renames no folder holding an open file => a generation in use stays whole; rm alone would delete half of it under a running hook
sys_gen_drop() {
    local entry="${1:?}/${2:?}" build="$1/.$2.build"
    if sys_is_windows && [ -e "$entry" ] && [[ $2 != .*.build ]]; then
        rm -rf -- "$build" && mv -T -- "$entry" "$build" 2>/dev/null || return 1
        entry="$build"
    fi
    rm -rf -- "$entry"
}

# ^ invariant sys_plan_lock = install_plan_lock; on Windows jq is a managed tool too, its binary hash = the hash of its asset (the executable itself)
sys_plan_lock() {
    local i
    if sys_is_windows && [[ " ${GSG_TOOL_NAMES[*]} " != *" jq "* ]]; then GSG_TOOL_NAMES+=(jq); fi
    install_plan_lock || return 1
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        # shellcheck disable=SC2153 # set by lib/install/install_tools.sh:install_plan_lock, the lock's archive column
        if [ "${GSG_TOOL_NAMES[$i]}" = jq ]; then GSG_TOOL_BSHA[i]="${GSG_TOOL_SHA[$i]}"; fi
    done
}

# ^ invariant SYS_TOOL_SRC[i] = kept:<id>, from or download per tool; a --tools-from archive is hash-checked here, before any lasting change
# ^ why a kept tool is judged by the lock's binary hash, not its version; the hash is what install checks a download against too
sys_tools_plan() {
    local i tool name f got bin active="$SYS_ST_GENERATION"
    SYS_TOOL_SRC=() SYS_NEED_CURL=0
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        tool="${GSG_TOOL_NAMES[$i]}"
        tools_binary_fill "$tool"
        bin="$SYS_RELEASES/$active/libexec/$REPLY"
        if [ -n "$active" ] && [ -n "${GSG_TOOL_BSHA[$i]}" ] && sys_path_protected "$bin" exec && got="$(sha256sum <"$bin")" &&
            [ "${got%% *}" = "${GSG_TOOL_BSHA[$i]}" ]; then
            SYS_TOOL_SRC+=("kept:$active")
            continue
        fi
        if [ -z "$SYS_TOOLS_FROM" ]; then
            # shellcheck disable=SC2034 # read by lib/install/install_system.sh:system_install_run
            SYS_TOOL_SRC+=(download) SYS_NEED_CURL=1
            continue
        fi
        name="$(tools_tarball_name "$tool" "${GSG_TOOL_VER[$i]}" "${GSG_TOOL_PLAT[$i]}")" || return 1
        f="$SYS_TOOLS_FROM/$name"
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then sys_say "--tools-from: $f is missing"; return 1; fi
        if ! sys_path_protected "$f" file; then sys_say "--tools-from: $REPLY"; return 1; fi
        got="$(sha256sum <"$f")" || { sys_say "--tools-from: cannot hash $f"; return 1; }
        got="${got%% *}"
        # shellcheck disable=SC2153 # set by lib/install/install_tools.sh:install_plan_lock, the lock's archive column
        if [ "$got" != "${GSG_TOOL_SHA[$i]}" ]; then
            sys_say "--tools-from: $f does not match the lock (want ${GSG_TOOL_SHA[$i]}, got $got)"
            return 1
        fi
        SYS_TOOL_SRC+=(from)
    done
}

# ^ invariant every tool lands in GSG_STAGE/out and passes the lock's binary hash and its version probe before any generation is built
# ^ security a --tools-from archive is copied first and hashed again => a swap after the plan's check is refused
sys_tools_stage() {
    local i tool src name tarball got bin
    sys_mkdir_private "$GSG_STAGE/out" || return 1
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        tool="${GSG_TOOL_NAMES[$i]}" src="${SYS_TOOL_SRC[$i]}"
        tools_binary_fill "$tool"
        bin="$REPLY"
        case "$src" in
            kept:*) cp -- "$SYS_RELEASES/${src#kept:}/libexec/$bin" "$GSG_STAGE/out/$bin" || return 1 ;;
            from)
                name="$(tools_tarball_name "$tool" "${GSG_TOOL_VER[$i]}" "${GSG_TOOL_PLAT[$i]}")" || return 1
                tarball="$GSG_STAGE/$name"
                cp -- "$SYS_TOOLS_FROM/$name" "$tarball" && got="$(sha256sum <"$tarball")" || return 1
                if [ "${got%% *}" != "${GSG_TOOL_SHA[$i]}" ]; then sys_say "--tools-from: $SYS_TOOLS_FROM/$name changed during the install"; return 1; fi
                tools_extract_binary "$tarball" "$tool" "$GSG_STAGE/out" || return 1
                ;;
            *)
                printf '%s: downloading %s %s\n' "$GSG_NAME" "$tool" "${GSG_TOOL_VER[$i]}" >&2
                tarball="$(tools_fetch_verified "$tool" "${GSG_TOOL_VER[$i]}" "${GSG_TOOL_PLAT[$i]}" "${GSG_TOOL_SHA[$i]}" "$GSG_STAGE")" || return 1
                tools_extract_binary "$tarball" "$tool" "$GSG_STAGE/out" || return 1
                ;;
        esac
        install_check_binary_sha "$tool" "$GSG_STAGE/out/$bin" "${GSG_TOOL_BSHA[$i]:-}" || return 1
        install_stage_check_version "$tool" "$i" || return 1
    done
}

# ^ invariant sys_gen_write_settings ID FILE; the unchanged install_write_settings with the generation's libexec and the judged tools
# ^ invariant GNUBIN_DIR = sys_gnubin_dir (macOS, #189 item R) => the hook and the generation check find sha256sum under a GUI PATH
# shellcheck disable=SC2030,SC2034 # the subshell scopes the globals install_write_settings reads
sys_gen_write_settings() {
    local gnubin gen="$SYS_RELEASES/$1" wrapper="" kill=""
    sys_gnubin_dir || { sys_say "the coreutils folder for the hook is not protected: $REPLY"; return 1; }
    gnubin="$REPLY"
    # ^ coupled lib/core/common.sh:tool_unusable takes /x paths only => the settings hold the POSIX form; the wrapper adds jq -b (install_write_jq_wrapper)
    if sys_is_windows; then
        gen="$(cygpath -u -- "$gen")" && kill="$(cygpath -u -- "$INSTALL_TASKKILL_BIN")" || return 1
        wrapper="$gen/share/jq"
        install_write_jq_wrapper "${2%/*}/jq" "$gen/libexec/jq.exe" "$SYS_BASH" || return 1
    fi
    (
        GSG_BIN_DIR="$gen/libexec" INSTALL_JQ_WRAPPER="$wrapper" INSTALL_TASKKILL_BIN="$kill" INSTALL_BASH_BIN="$SYS_BASH" INSTALL_GNUBIN_DIR="$gnubin" INSTALL_TIMER_BIN=""
        unset GIT_CONFIG_GLOBAL
        install_write_settings "$2"
    )
}

# ^ invariant prints the type, x bit and SHA-256 of every share item below DIR; equal output = an equal share (modes as a generation sets them)
sys_tree_digest() {
    (
        cd -- "$1" || exit 1
        find "${SYS_SHARE_ITEMS[@]}" \( -type f -perm /111 -printf 'x %p\n' \) -o \( -type f -printf 'f %p\n' \) -o -printf '%y %p\n' | LC_ALL=C sort &&
            find "${SYS_SHARE_ITEMS[@]}" -type f -exec sha256sum -- {} + | LC_ALL=C sort
    )
}

# ^ invariant sys_gen_healthy ID; rc 0 = generation ID equals what this run would build (tools kept from it, the share, settings, command)
sys_gen_healthy() {
    local id="$1" i a b want
    for i in "${!SYS_TOOL_SRC[@]}"; do [ "${SYS_TOOL_SRC[$i]}" = "kept:$id" ] || return 1; done
    want="$(hook_command_text "$SYS_RELEASES/$id/share" "$SYS_BASH")" || return 1
    [ "$want" = "$SYS_ST_COMMAND" ] || return 1
    a="$(sys_tree_digest "$GSG_ROOT")" && b="$(sys_tree_digest "$SYS_RELEASES/$id/share")" || return 1
    [ "$a" = "$b" ] || return 1
    sys_gen_write_settings "$id" "$GSG_STAGE/settings.check" || return 1
    if sys_is_windows && ! cmp -s -- "$GSG_STAGE/jq" "$SYS_RELEASES/$id/share/jq"; then return 1; fi
    cmp -s -- "$GSG_STAGE/settings.check" "$SYS_RELEASES/$id/share/settings"
}

# ^ invariant sys_gen_build ID publishes releases/ID whole or not at all; built in .ID.build (0700) with explicit modes, published by one mv -T
# ^ why cp --no-preserve=all, not cp -a; -a carries the checkout's SELinux label and its modes into the generation
sys_gen_build() {
    local id="$1" build="$SYS_RELEASES/.$1.build" final="$SYS_RELEASES/$1"
    if ! (
        umask 022
        sys_mkdir_private "$build" && mkdir -- "$build/share" "$build/libexec" || exit 1
        for item in "${SYS_SHARE_ITEMS[@]}"; do cp -R --no-preserve=all -- "$GSG_ROOT/$item" "$build/share/" || exit 1; done
        find "$build" -type d -exec chmod 0755 -- {} + && find "$build/share" -type f -exec chmod 0644 -- {} + || exit 1
        (cd -- "$GSG_ROOT" && find "${SYS_SHARE_ITEMS[@]}" -type f -perm /111 -exec chmod 0755 -- "$build/share/{}" \;) || exit 1
        for tool in "${GSG_TOOL_NAMES[@]}"; do
            tools_binary_fill "$tool"
            install -m 0755 -T -- "$GSG_STAGE/out/$REPLY" "$build/libexec/$REPLY" || exit 1
        done
        sys_gen_write_settings "$id" "$build/share/settings" && chmod 0644 -- "$build/share/settings" || exit 1
        if sys_is_windows && ! win_seal "$build"; then sys_say "$REPLY"; exit 1; fi
        chmod 0755 -- "$build" && mv -T -- "$build" "$final"
    ); then
        sys_say "cannot build generation $id in $SYS_RELEASES"
        rm -rf -- "$build" || :
        return 1
    fi
    if sys_find_tool selinuxenabled && "$REPLY" >/dev/null 2>&1; then
        if ! sys_find_tool restorecon || ! "$REPLY" -R -F -- "$final"; then sys_say "restorecon cannot label $final"; return 1; fi
    fi
}

# ^ invariant sets SYS_CHECK_UID and SYS_CHECK_GID = nobody from the passwd database, else 65534 (the documented fallback)
sys_nobody() {
    local line uid gid
    if sys_is_darwin; then
        SYS_CHECK_UID="$DSCL_NOBODY_ID" SYS_CHECK_GID="$DSCL_NOBODY_ID"
        if sys_dscl_ids "$INSTALL_TIMEOUT_BIN" nobody && [ "${REPLY%% *}" != 0 ]; then SYS_CHECK_UID="${REPLY%% *}" SYS_CHECK_GID="${REPLY#* }"; fi
        return 0
    fi
    SYS_CHECK_UID="$SYS_NOBODY_ID" SYS_CHECK_GID="$SYS_NOBODY_ID"
    sys_find_tool getent || return 0
    # ^ invariant REPLY = the protected getent path sys_find_tool just set; timeout bounds a slow passwd source (review R4)
    line="$("$INSTALL_TIMEOUT_BIN" "$SYS_GETENT_SECONDS" "$REPLY" passwd nobody 2>/dev/null)" || return 0
    uid="${line#*:*:}" uid="${uid%%:*}" gid="${line#*:*:*:}" gid="${gid%%:*}"
    if [[ $uid =~ ^[0-9]{1,9}$ && $gid =~ ^[0-9]{1,9}$ ]] && [ "$uid" -ne 0 ]; then SYS_CHECK_UID="$uid" SYS_CHECK_GID="$gid"; fi
}

# ^ invariant prints the cause of a failed execution check; a noexec or read-only mount (longest mount prefix), fapolicyd, else the generic words
# ^ external mountinfo fields 1-4 = mount id, parent id, major:minor, root => 4 skips reach field 5 (mount point, spaces as \040), field 6 = options
sys_exec_cause() {
    local gen="$1" best="" opts="" line rest mp f i
    local -a lines=()
    if sys_is_darwin; then sys_say "blocked: an ordinary account could not run the generation (a noexec volume or a security product)"; return 0; fi
    if sys_is_windows; then sys_say "blocked: AppLocker, App Control or an antivirus product may stop programs below $SYS_RELEASES; allow that folder and run install --system again"; return 0; fi
    mapfile -t -n "$SYS_MAX_MOUNTS" lines </proc/self/mountinfo 2>/dev/null || lines=()
    for line in "${lines[@]}"; do
        rest="$line"
        for ((i = 0; i < 4; i++)); do rest="${rest#* }"; done
        mp="${rest%% *}" rest="${rest#* }"
        f="${rest%% *}" mp="${mp//\\040/ }"
        if { [ "$mp" = / ] || [ "$gen" = "$mp" ] || [[ $gen == "$mp"/* ]]; } && [ "${#mp}" -ge "${#best}" ]; then best="$mp" opts="$f"; fi
    done
    # ^ see lib/install/install_system_paths.sh:sys_paths_init; SYS_OPT = the generation root folder
    case ",$opts," in
        *,noexec,*) sys_say "the generation root $best is mounted noexec; $SYS_OPT must allow execution"; return 0 ;;
        *,ro,*) sys_say "the generation root $best is on a read-only mount"; return 0 ;;
    esac
    # ^ why a rule on the releases folder, not fapolicyd-cli --file add of the generation; the rollback removed it first (native VM F1)
    if [ -p "$SYS_FAPOLICYD_FIFO" ]; then
        sys_say "fapolicyd is active and denied the generation; allow the releases folder once, then run install --system again:"
        printf "  echo 'allow perm=any all : dir=%s/' > /etc/fapolicyd/rules.d/35-git-secret-guard.rules\n  fagenrules --load\n" "$SYS_RELEASES" >&2
        return 0
    fi
    sys_say "blocked: an application allowlist, a missing SELinux label or the binary is not for this machine"
}

# ^ invariant sys_gen_exec_check ID runs lib/install/install_system_check.sh of the generation as an ordinary account (under the seam the current user)
# ^ security setpriv drops every capability and group and sets no_new_privs; no PAM session, no login shell
sys_gen_exec_check() {
    local id="$1" share="$SYS_RELEASES/$1/share" out="$GSG_STAGE/exec-check.out" rc=0 line named=0 prog=0 shown=""
    local rule="$SYS_RELEASES/$1/share/lib/scan/betterleaks-rule.toml"
    local -a lines=()
    if sys_is_windows; then
        share="$(cygpath -u -- "$share")" || return 1
        rule="$share/lib/scan/betterleaks-rule.toml"
        win_run_as "$SYS_CHECK_SID" service "$SYS_CHECK_SECONDS" "$share" "$share/lib/install/install_system_check.sh" "$share" >"$out" || rc=$?
        # ^ why the reason alone, not sys_exec_cause; a task with no result says nothing of a block below the releases (#211 F1)
        if [ "$rc" -eq "$WIN_RUN_FAILED" ]; then
            sys_say "the execution check did not run: $REPLY"
            return 1
        fi
    else
        sys_test_mode || sys_nobody
        sys_drop_cmd "$SYS_EXEC_SETSID" "$INSTALL_TIMEOUT_BIN" "$SYS_CHECK_SECONDS" "${SYS_CHECK_UID:-}" "${SYS_CHECK_GID:-}" "" || { sys_say "$REPLY"; return 1; }
        # ^ security G2 of review E2, #196; sys_close_fds before setsid => no root descriptor, no controlling terminal of root; a failed close fails the check
        (cd / && sys_close_fds && exec "${SYS_DROP[@]}" "$SYS_EXEC_ENV" -i PATH=/usr/bin:/bin HOME=/ LC_ALL=C \
            "$SYS_BASH" --norc --noprofile "$share/lib/install/install_system_check.sh" "$share") </dev/null >"$out" 2>/dev/null || rc=$?
    fi
    mapfile -t -n "$((SYS_CHECK_MAX_LINES + 1))" lines <"$out" || lines=()
    if [ "$rc" -eq 0 ] && [ "${#lines[@]}" -eq 1 ] && [ "${lines[0]}" = ok ]; then return 0; fi
    # ^ invariant only a program or an unnamed failure gets sys_exec_cause; a hash or settings failure is no exec block (#189 D3 printed a wrong cause)
    for line in "${lines[@]:0:SYS_CHECK_MAX_LINES}"; do
        if gsg_re "$line" "$SYS_CHECK_FAIL_RE" SYS_CHECK_FAIL_RE; then
            named=1
            if [ "${BASH_REMATCH[1]}" = "$rule" ]; then
                sys_say "generation $id: an ordinary account cannot hash its rule file $rule (status ${BASH_REMATCH[2]}); GNUBIN_DIR of its settings names no working sha256sum"
            elif [ "${BASH_REMATCH[1]}" = "$share/settings" ]; then
                sys_say "generation $id: an ordinary account cannot load its settings $share/settings or their GNUBIN_DIR (status ${BASH_REMATCH[2]})"
            else
                sys_say "generation $id does not run as an ordinary account: ${BASH_REMATCH[1]} (status ${BASH_REMATCH[2]})"
                prog=1
            fi
        fi
    done
    # ^ security the check's lines are shown bounded, a TAB as a space, other control characters as ?; the check keeps no tool output => no scanned value
    if [ "$named" -eq 0 ] && [ "${#lines[@]}" -eq 0 ]; then sys_say "the execution check of generation $id failed (status $rc) and printed nothing" && prog=1; fi
    if [ "$named" -eq 0 ] && [ "${#lines[@]}" -gt 0 ]; then
        for line in "${lines[@]:0:SYS_CHECK_SHOWN}"; do line="${line//$'\t'/ }" && line="${line//[[:cntrl:]]/?}" && shown+="${shown:+; }${line:0:SYS_CHECK_LINE_MAX}"; done
        sys_say "the execution check of generation $id failed (status $rc): $shown"
    fi
    if [ "$prog" -eq 1 ]; then sys_exec_cause "$SYS_RELEASES/$id"; fi
    return 1
}

# ^ invariant keeps the state's generation and previous and the one the live command names; removes every other generation and build leftover
# ^ invariant rc 1 = something was left, each named as a warning; never the exit status of the command
sys_gen_prune() {
    local keep=" $SYS_ST_GENERATION $SYS_ST_PREVIOUS " name id bad=0
    if sys_cfg_values "$SYS_TARGET" && [ "${#SYS_LIVE_CMD[@]}" -eq 1 ] && sys_cmd_generation "${SYS_LIVE_CMD[0]}"; then keep+="$REPLY "; fi
    sys_glob_names "$SYS_RELEASES" || return 1
    for name in "${SYS_NAMES[@]}"; do
        id="$name"
        if [[ $name == .*.build ]]; then id="${name#.}" id="${id%.build}"; fi
        sys_gen_id_valid "$id" || continue
        if [ "$id" = "$name" ] && [[ $keep == *" $id "* ]]; then continue; fi
        if sys_gen_drop "$SYS_RELEASES" "$name" && { [ "$id" != "$name" ] || rm -rf -- "${SYS_GENRECS:?}/$id"; }; then
            if [ "$id" = "$name" ]; then printf '%s: removed generation %s\n' "$GSG_NAME" "$id"; fi
        else
            printf '%s: warning: could not remove %s; the next lifecycle command tries again\n' "$GSG_NAME" "$SYS_RELEASES/$name" >&2
            bad=1
        fi
    done
    return "$bad"
}
