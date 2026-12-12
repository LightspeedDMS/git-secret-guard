# shellcheck shell=bash disable=SC2153
# ^ coupled install_run in lib/install/install.sh calls these in order; install_tools_ready calls the macOS helpers defined there

# ^ invariant ST_PLACED words = "<tool>:<sha256>"; two words for one tool = old and new hash of an unconfirmed placement
# ^ invariant an older state without tools_placed falls back to the newest tools_replaced hash of the tool
install_placed_hashes() {
    local w tool="$1" found=""
    local -a words=()
    read -r -a words <<<"$ST_PLACED"
    for w in "${words[@]}"; do
        if [ "${w%%:*}" = "$tool" ]; then found+="${found:+ }${w#*:}"; fi
    done
    if [ -z "$found" ]; then
        read -r -a words <<<"$ST_REPLACED"
        for w in "${words[@]}"; do
            if [[ $w == "$tool.gsg-replaced-"*:* ]]; then found="${w##*:}"; fi
        done
    fi
    printf '%s\n' "$found"
}

# ^ invariant true only for a regular file whose SHA-256 is ANY hash install recorded for the tool => install's own file, never a user's
install_owns_file() {
    local path got h
    local -a want=()
    tools_binary_fill "$1"
    path="$GSG_BIN_DIR/$REPLY"
    read -r -a want <<<"$(install_placed_hashes "$1")"
    if [ "${#want[@]}" -eq 0 ] || [ -L "$path" ] || [ ! -f "$path" ]; then return 1; fi
    got="$(sha256sum -- "$path")" || got=""
    got="${got%% *}"
    if [ -z "$got" ]; then return 1; fi
    for h in "${want[@]}"; do
        if [ "$h" = "$got" ]; then return 0; fi
    done
    return 1
}

# ^ invariant a record whose aside file is gone is dropped here => a failed earlier run cannot hide the user's real original behind a stale record
install_prune_replaced() {
    local entry aside kept=""
    local -a words=()
    read -r -a words <<<"$ST_REPLACED"
    for entry in "${words[@]}"; do
        aside="${entry%:*}"
        if [[ $aside =~ $GSG_ASIDE_RE ]] && [ ! -e "$GSG_BIN_DIR/$aside" ] && [ ! -L "$GSG_BIN_DIR/$aside" ]; then
            printf '%s: %s is gone; its record is dropped\n' "$GSG_NAME" "$GSG_BIN_DIR/$aside" >&2
            continue
        fi
        kept+="${kept:+ }$entry"
    done
    ST_REPLACED="$kept"
}

# ^ invariant Windows only; a jq on PATH install did not place stays in use, one recorded in tools_placed stays managed on every rerun
# ^ invariant the file at the install path with the pinned SHA-256 is install's own after an uninstall kept it => adopted, recorded in both state keys now
# ^ order after state_read and before install_plan_lock => jq joins the parallel arrays and gets the same lock, staging, ownership and aside handling
install_manage_jq() {
    if ! tools_is_windows; then return 0; fi
    tools_binary_fill jq
    local jq_path="$GSG_BIN_DIR/$REPLY"
    if [[ " $ST_PLACED " != *" jq:"* ]]; then
        if [ -z "$INSTALL_JQ_BIN" ]; then
            install_adopt_jq || true
        elif [ "$INSTALL_JQ_BIN" -ef "$jq_path" ]; then
            install_adopt_jq || return 0
        else
            return 0
        fi
    fi
    GSG_TOOL_NAMES+=(jq)
    INSTALL_JQ_BIN="$jq_path"
    # shellcheck disable=SC2034
    INSTALL_JQ_WRAPPER="$GSG_SHARE/jq"
}

# ^ why the lock row decides, not a record; uninstall without --remove-tools deletes the state and keeps the file => its hash is the only proof left
# ^ security a link, another directory or another hash is the user's file => never recorded, never replaced, never removed
# ^ invariant rc 1 = nothing adopted, no error; tools_installed_by_us gets the tool too = uninstall_tools walks only the list of tools_installed_by_us
install_adopt_if_hash() {
    local tool="$1" expect="$2" path sha
    tools_binary_fill "$tool"
    path="$GSG_BIN_DIR/$REPLY"
    if [ -z "$expect" ] || [ ! -f "$path" ] || [ -L "$path" ]; then return 1; fi
    sha="$(sha256sum -- "$path")" || return 1
    sha="${sha%% *}"
    if [ -z "$sha" ] || [ "$sha" != "$expect" ]; then return 1; fi
    ST_PLACED+="${ST_PLACED:+ }$tool:$sha"
    if [[ " $ST_TOOLS " != *" $tool "* ]]; then ST_TOOLS+="${ST_TOOLS:+ }$tool"; fi
}

# ^ invariant the jq asset is the bare binary => the lock row's archive hash is its binary hash
install_adopt_jq() {
    local plat row
    plat="$(tools_platform_key jq "$GSG_OS" "$GSG_ARCH")" || return 1
    row="$(tools_lock_lookup "$(tools_lock_path)" jq "$plat")" || return 1
    install_adopt_if_hash jq "${row##* }"
}

# ^ invariant scanners always sit at $GSG_BIN_DIR => no PATH condition as for jq; a tool with a hash in tools_placed is left alone
# ^ invariant a row without the fifth column adopts nothing; a file kept from an older pin does not match the new row and stays the user's
# ^ order after state_read, before install_plan_lock and install_manage_jq => the adopted words are in ST_PLACED when the plan and install_write_state read them
install_adopt_scanners() {
    local tool plat want
    for tool in "${GSG_TOOL_NAMES[@]}"; do
        if [[ " $ST_PLACED " == *" $tool:"* ]]; then continue; fi
        plat="$(tools_platform_key "$tool" "$GSG_OS" "$GSG_ARCH")" || continue
        want="$(tools_lock_binary_sha "$(tools_lock_path)" "$tool" "$plat" 2>/dev/null)" || continue
        install_adopt_if_hash "$tool" "$want" || true
    done
}

# ^ order pure bash, no timeout needed => install_run calls it before the brew install, a missing or invalid lock row refuses with the machine untouched
# ^ invariant parallel arrays indexed like GSG_TOOL_NAMES, holding platform key, version, archive SHA-256 and binary SHA-256 ("" without the fifth column)
install_plan_lock() {
    local tool plat row lock
    GSG_TOOL_VER=() GSG_TOOL_SHA=() GSG_TOOL_PLAT=() GSG_TOOL_BSHA=()
    lock="$(tools_lock_path)"
    for tool in "${GSG_TOOL_NAMES[@]}"; do
        plat="$(tools_platform_key "$tool" "$GSG_OS" "$GSG_ARCH")" || return 1
        row="$(tools_lock_lookup "$lock" "$tool" "$plat")" || return 1
        GSG_TOOL_PLAT+=("$plat")
        GSG_TOOL_VER+=("${row%% *}")
        GSG_TOOL_SHA+=("${row##* }")
        GSG_TOOL_BSHA+=("$(tools_lock_binary_sha "$lock" "$tool" "$plat")") || return 1
    done
}

# ^ invariant parallel arrays indexed like GSG_TOOL_NAMES; NEED=1 means the pinned version is not in ~/.local/bin yet; needs install_plan_lock first
# ^ invariant ASIDE = name the user's file moves to (<tool>.gsg-replaced-<UTC stamp>); "" when the path is empty or holds install's own file, replaced in place
install_plan_tools() {
    local i tool stamp aside bin
    GSG_TOOL_NEED=() GSG_TOOL_ASIDE=()
    stamp="$(date -u +%Y%m%dT%H%M%SZ)" || return 1
    install_prune_replaced
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        tool="${GSG_TOOL_NAMES[$i]}"
        aside=""
        tools_binary_fill "$tool"
        bin="$GSG_BIN_DIR/$REPLY"
        if tools_has_version "$bin" "${GSG_TOOL_VER[$i]}" "$INSTALL_TIMEOUT_BIN"; then
            GSG_TOOL_NEED+=(0)
        else
            GSG_TOOL_NEED+=(1)
            if { [ -e "$bin" ] || [ -L "$bin" ]; } && ! install_owns_file "$tool"; then aside="$tool.gsg-replaced-$stamp"; fi
        fi
        if [ -n "$aside" ] && { [ -e "$GSG_BIN_DIR/$aside" ] || [ -L "$GSG_BIN_DIR/$aside" ]; }; then
            printf '%s: %s already exists, so %s cannot be moved there; %s\n' "$GSG_NAME" "$GSG_BIN_DIR/$aside" "$bin" "$(brew_unchanged_text)" >&2
            return 1
        fi
        GSG_TOOL_ASIDE+=("$aside")
    done
}

# ^ invariant $1 = a git older than 2.54; prints the install warning for it on stderr (it ignores config hooks, its commits are not scanned)
# ^ invariant shared by install_report_other_gits, the Desktop link step (after a failed link) and install_cleanup (a held warning)
install_warn_old_git() {
    local ver
    ver="$(install_git_version "$1")" || ver="of unknown version"
    printf '%s: warning: %s is git %s; %s (the git in use is %s, git %s)%s\n' \
        "$GSG_NAME" "$(gitup_display_path "$1")" "$ver" "$(install_old_git_effect "$1")" "$(gitup_display_path "$GSG_GIT")" "$(install_git_version "$GSG_GIT")" "$(gitup_takeover_note "$1")" >&2
    brew_old_git_note "$1"
}

# shellcheck disable=SC2329
# ^ invariant $1 = the exit status (install_exit passes it), else $?; rc 1 = a gsg_exec_dir folder is left (named), the other steps keep their own reports
install_cleanup() {
    local rc="${1:-$?}" bad=0
    gitup_abort_cleanup "$rc"
    # ^ invariant DG_WARN_HELD=1 = the report held back Desktop's warning for a link still to be made; the Desktop step clears it after a good link only
    if [ "${DG_WARN_HELD:-0}" -eq 1 ]; then
        DG_WARN_HELD=0
        install_warn_old_git "$DG_GIT"
    fi
    if [ -n "${IRK_RUN_PID:-}${IRK_DIR:-}" ] || [ "${IRK_RUN_SPAWN:-0}" -eq 1 ]; then install_release_key_abort || :; fi
    if [ -n "${GITUP_BUILD_DIR:-}" ]; then gitup_source_cleanup; fi
    # ^ invariant the one owner of every gsg_exec_dir folder (staging GSG_STAGE included); one it cannot remove is named
    gsg_exec_cleanup || bad=1
    # ^ invariant GSG_SHARE_NEW is "" once the tree is renamed to the share dir => this never deletes the live share
    if [ -n "${GSG_SHARE_NEW:-}" ]; then rm -rf -- "$GSG_SHARE_NEW"; fi
    # ^ invariant IRK_RECORD_TMP is "" once renamed over the record => this never deletes the live record
    if [ -n "${IRK_RECORD_TMP:-}" ]; then rm -f -- "$IRK_RECORD_TMP"; fi
    return "$bad"
}

# ^ invariant the EXIT trap of install; a refusal or signal status stays, a failed cleanup or lock release makes 0 into 1
# ^ order install_cleanup first (it reads the status), the lock release next, gsg_exec_prune last and only after a good release; the lock is in the state dir
install_exit() {
    local rc=$? bad=0
    install_cleanup "$rc" || bad=1
    if install_lock_drop "${GSG_UPDATE_LOCK:-}"; then gsg_exec_prune; else bad=1; fi
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 1 ]; then exit 1; fi
}

# ^ invariant rc 0 = no link at $1, a link naming another pid (an update parent's, another run's), or ours released; rc 1 = unreadable or still ours, named
# ^ invariant the lock is ours only when its link reads $$ => a TERM inside the lock take still releases it; the same checked read runs before and after
install_lock_drop() {
    local lock="$1" owner pass
    for pass in before after; do
        if [ -z "$lock" ] || [ ! -L "$lock" ]; then return 0; fi
        if ! owner="$(readlink -- "$lock")"; then
            printf '%s: cannot read the update lock %s; remove it once no other run is active\n' "$GSG_NAME" "$lock" >&2
            return 1
        fi
        if [ "$owner" != "$$" ]; then return 0; fi
        if [ "$pass" = after ]; then
            printf '%s: the update lock %s still names this run; remove it once no other run is active\n' "$GSG_NAME" "$lock" >&2
            return 1
        fi
        AU_LOCK_HELD=1 autoupdate_lock_release || return 1
    done
}

# ^ invariant always returns 1; the closing line of a staging refusal, true before and after a brew install
install_stage_refused() {
    printf '%s: install refused; %s\n' "$GSG_NAME" "$(brew_unchanged_text)" >&2
    return 1
}

# ^ invariant rc 0 when $3 is empty (the lock row has no binary hash) or equals the SHA-256 of $2; rc 1 with a message otherwise
# ^ why before the version probe, not after; the probe would run a file the lock does not vouch for
install_check_binary_sha() {
    local tool="$1" bin="$2" want="$3" got
    if [ -z "$want" ]; then return 0; fi
    got="$(sha256sum -- "$bin")" || return 1
    got="${got%% *}"
    if [ "$got" = "$want" ]; then return 0; fi
    printf '%s: the extracted %s does not match the SHA-256 in the lock for the binary (want %s, got %s)\n' "$GSG_NAME" "$tool" "$want" "${got:-none}" >&2
    return 1
}

GSG_STAGE_QUOTE_MAX_CHARS=200

# ^ invariant rc 0 when the staged binary of TOOL ($1, index $2) exits 0 reporting its pinned version, as tools_has_version judges; else one message, rc 1
# ^ why one run with its status and output kept, not a second probe for the message; a slow wrong binary delayed the refusal by a whole deadline
# ^ external GNU timeout exits 126 when exec is denied (noexec mount, Windows execute deny); a binary of another machine goes to /bin/sh => bash 126, dash 127
install_stage_check_version() {
    local tool="$1" i="$2" bin out rc=0
    tools_binary_fill "$tool"
    bin="$GSG_STAGE/out/$REPLY"
    out="$("$INSTALL_TIMEOUT_BIN" "$GSG_VERSION_PROBE_SECONDS" "$bin" --version 2>&1)" || rc=$?
    if [ "$rc" -eq 0 ] && tools_version_matches "$out" "${GSG_TOOL_VER[$i]}"; then return 0; fi
    if [ "$rc" -eq 126 ]; then
        printf '%s: the extracted %s cannot be executed from %s: the folder is on a filesystem mounted noexec, or the binary is not for this machine. Set XDG_STATE_HOME to a folder where programs can run\n' \
            "$GSG_NAME" "$tool" "${GSG_STAGE//[[:cntrl:]]/?}" >&2
        return 1
    fi
    out="${out:0:GSG_STAGE_QUOTE_MAX_CHARS}"
    printf '%s: the extracted %s does not report version %s (it said: %s)\n' "$GSG_NAME" "$tool" "${GSG_TOOL_VER[$i]}" "${out//[^[:print:]]/?}" >&2
    return 1
}

# ^ order every needed tool is downloaded, verified and version-checked before any file leaves the staging dir => a bad second tool installs nothing
install_stage_tools() {
    local i tool tarball bin
    GSG_STAGE=""
    if [[ " ${GSG_TOOL_NEED[*]} " != *" 1 "* ]]; then return 0; fi
    install_require_curl || install_stage_refused || return 1
    gsg_exec_dir gsg-stage || install_stage_refused || return 1
    GSG_STAGE="$REPLY"
    mkdir -p -- "$GSG_STAGE/out" || return 1
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        if [ "${GSG_TOOL_NEED[$i]}" -ne 1 ]; then continue; fi
        tool="${GSG_TOOL_NAMES[$i]}"
        printf '%s: downloading %s %s\n' "$GSG_NAME" "$tool" "${GSG_TOOL_VER[$i]}" >&2
        tarball="$(tools_fetch_verified "$tool" "${GSG_TOOL_VER[$i]}" "${GSG_TOOL_PLAT[$i]}" "${GSG_TOOL_SHA[$i]}" "$GSG_STAGE")" || install_stage_refused || return 1
        tools_extract_binary "$tarball" "$tool" "$GSG_STAGE/out" || install_stage_refused || return 1
        tools_binary_fill "$tool"
        bin="$GSG_STAGE/out/$REPLY"
        install_check_binary_sha "$tool" "$bin" "${GSG_TOOL_BSHA[$i]:-}" || install_stage_refused || return 1
        install_stage_check_version "$tool" "$i" || install_stage_refused || return 1
    done
}

install_plan_and_stage() {
    install_plan_tools || return 1
    install_stage_tools || return 1
}
install_tools_ready() {
    if ! brew_is_macos; then
        install_plan_and_stage
        return
    fi
    # ^ order an existing GNU timeout lets the plan and the staging run before brew; without one the version probes wait for the brewed timeout
    if [ -n "$INSTALL_TIMEOUT_BIN" ]; then
        install_macos_use_gnubin || return 1
        install_plan_and_stage || return 1
        install_macos_finish
    else
        install_macos_finish || return 1
        install_plan_and_stage
    fi
}

install_hash_staged() {
    local i tool sha
    GSG_TOOL_NEWSHA=()
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        GSG_TOOL_NEWSHA+=("")
        if [ "${GSG_TOOL_NEED[$i]}" -ne 1 ]; then continue; fi
        tool="${GSG_TOOL_NAMES[$i]}"
        tools_binary_fill "$tool"
        sha="$(sha256sum -- "$GSG_STAGE/out/$REPLY")" || sha=""
        sha="${sha%% *}"
        if [ -z "$sha" ]; then
            printf '%s: cannot hash the staged %s\n' "$GSG_NAME" "$tool" >&2
            install_stage_refused || return 1
        fi
        GSG_TOOL_NEWSHA[i]="$sha"
    done
}

# ^ invariant prints BETTERLEAKS_RULE_SHA256 from the settings of the installed share, "" when there is none (not installed, or an install from before #26)
install_recorded_rule_sha() {
    (
        load_settings "$GSG_SHARE/settings" >/dev/null 2>&1 || exit 0
        printf '%s' "${BETTERLEAKS_RULE_SHA256:-}"
    )
}

# ^ invariant sets INSTALL_RULE_SHA = the SHA-256 install_write_settings records for the rule file the share will hold; rc 1 = refused, nothing changed
# ^ security from the installed copy the source is the share's own file => a record must still match it, else the hook's "reinstall" advice would bless an edit
# ^ why hash the file on disk for rc 0 and rc 2, not only rc 2; a match hashes to itself, the first record after an upgrade trusts the share (docs/scan.md)
install_record_rule_hash() {
    local file="$GSG_ROOT/lib/scan/betterleaks-rule.toml" recorded reason rc sha
    INSTALL_RULE_SHA=""
    if [ "$GSG_ROOT" -ef "$GSG_SHARE" ]; then
        recorded="$(install_recorded_rule_sha)" || return 1
        reason="$(BETTERLEAKS_RULE_SHA256="$recorded" rule_file_hash_check "$file")"
        rc=$?
        if [ "$rc" -eq 1 ]; then
            printf '%s: the shipped rule file %s %s; install from a checkout or a release\n' "$GSG_NAME" "$file" "$reason" >&2
            install_stage_refused || return 1
        fi
    fi
    if ! sha="$(sha256sum <"$file")"; then
        printf '%s: cannot hash the rule file %s\n' "$GSG_NAME" "$file" >&2
        install_stage_refused || return 1
    fi
    sha="${sha%% *}"
    if [[ ! $sha =~ ^[0-9a-f]{64}$ ]]; then
        printf '%s: cannot hash the rule file %s\n' "$GSG_NAME" "$file" >&2
        install_stage_refused || return 1
    fi
    # shellcheck disable=SC2034
    INSTALL_RULE_SHA="$sha"
}

# ^ order install_write_state before install_commit_tools => every aside name and placed hash is recorded before a user's file moves
# ^ external coreutils 8.32 (el9) mv -n exits 0 when it skips => the move is verified by looking at both paths
install_commit_tools() {
    local i tool target aside new err name
    mkdir -p -- "$GSG_BIN_DIR" || return 1
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        if [ "${GSG_TOOL_NEED[$i]}" -ne 1 ]; then continue; fi
        tool="${GSG_TOOL_NAMES[$i]}"
        tools_binary_fill "$tool"
        name="$REPLY"
        target="$GSG_BIN_DIR/$name"
        aside="${GSG_TOOL_ASIDE[$i]}"
        new="$GSG_BIN_DIR/.$tool.gsg-new"
        # ^ why install -T, not a plain destination; a directory at $new would take the file inside it and the cleanup rm -f would add "Is a directory"
        # ^ why capture install's stderr, not let it through; coreutils prints its own line before ours, and the reason belongs inside the one message
        err="$(install -m 755 -T -- "$GSG_STAGE/out/$name" "$new" 2>&1)" || {
            err="${err%%$'\n'*}"
            # ^ why strip through the name, not only its start; an absolute-path exec wrapper, as the lifecycle stand-ins are, makes install print its full path
            err="${err#*install: }"
            err="${err//[[:cntrl:]]/?}"
            # ^ why our own text for a directory, not install's; one wording on every platform and no reliance on coreutils phrasing
            if [ -d "$new" ]; then err="a directory is in the way"; fi
            printf '%s: could not place %s (cannot write %s%s)\n' "$GSG_NAME" "$target" "$new" "${err:+: ${err:0:200}}" >&2
            return 1
        }
        if [ -n "$aside" ]; then
            mv -T -n -- "$target" "$GSG_BIN_DIR/$aside"
            if [ -e "$target" ] || [ -L "$target" ] || { [ ! -e "$GSG_BIN_DIR/$aside" ] && [ ! -L "$GSG_BIN_DIR/$aside" ]; }; then
                rm -f -- "$new"
                printf '%s: could not move %s aside to %s; your original was left where it was%s\n' "$GSG_NAME" "$target" "$GSG_BIN_DIR/$aside" \
                    "${BREW_INSTALLED:+; the Homebrew install of $BREW_INSTALLED in this run was kept}" >&2
                return 1
            fi
        fi
        mv -T -f -- "$new" "$target" || {
            rm -f -- "$new"
            printf '%s: could not place %s\n' "$GSG_NAME" "$target" >&2
            if [ -n "$aside" ] && ! mv -T -n -- "$GSG_BIN_DIR/$aside" "$target"; then
                printf '%s: your original is at %s\n' "$GSG_NAME" "$GSG_BIN_DIR/$aside" >&2
            fi
            return 1
        }
        if [ -n "$aside" ]; then
            printf '%s: %s does not report version %s; it was moved to %s (uninstall puts it back)\n' \
                "$GSG_NAME" "$target" "${GSG_TOOL_VER[$i]}" "$GSG_BIN_DIR/$aside"
        fi
    done
}
