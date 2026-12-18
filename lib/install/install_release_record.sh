# shellcheck shell=bash
# ^ invariant #128; <state dir>/release says whether the installed release was verified, written when install or update decides it; status and doctor read it
# ^ why a file of its own, not keys in the state; state_read refuses a key it does not know => an older CLI would refuse the whole state
# ^ invariant line 1 GSG_RELREC_MAGIC; version= verdict= (verified, not-verified) by= (install, update), tag= and signers= or reason= follow

GSG_RELREC_MAGIC="git-secret-guard release record 1"
GSG_RELREC_NAME=release
GSG_RELREC_MAX_LINES=8
GSG_RELREC_TEXT_MAX=600
# ^ coupled lib/install/install_reenable.sh:GSG_REEN_TEXT_MAX; a reason cut by trunc_text ends in a multibyte "…" => the reader allows a few bytes more
GSG_RELREC_TEXT_SLACK=8
# ^ invariant the newest release keeping no release record (the unknown line names it) = the newest updater passing no GSG_UPDATE_SIGNED_TAG
GSG_RELREC_LAST_WITHOUT=1.9.0
# ^ invariant from this version on every update checks the tag with the recorded key before its child install (#104)
GSG_RELREC_FIRST_CHECKING=1.6.0
GSG_RELREC_KEYGEN_SECONDS=10
GSG_RELREC_TAGS_RE='^v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}( v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})*$'
GSG_RELREC_FPRS_RE='^SHA256:[A-Za-z0-9+/]{43}( SHA256:[A-Za-z0-9+/]{43})*$'
RR_VERSION="" RR_VERDICT="" RR_BY="" RR_TAG="" RR_SIGNERS="" RR_REASON=""

release_record_path() { REPLY="$GSG_STATE_DIR/$GSG_RELREC_NAME"; }

# ^ order from install_release_key_stage, before the share swap => an install ending after it leaves no record of the release it replaced (unknown)
# ^ invariant rc 1 = a record rm cannot remove (a directory, say), said on stderr; install stops before the swap
release_record_drop() {
    release_record_path
    if [ ! -e "$REPLY" ] && [ ! -L "$REPLY" ]; then return 0; fi
    if rm -f -- "$REPLY"; then return 0; fi
    printf '%s: cannot remove the release record %s\n' "$GSG_NAME" "$REPLY" >&2
    return 1
}

# ^ security rc 0 = a let-in update child (system or per-user) whose update checked tag v<VERSION> against the recorded key (review F5)
install_release_update_checked() {
    { install_path_is_update_child || [ "$SYS_UPDATE_CHILD" = 1 ]; } && [ -n "$1" ] && [ "${GSG_UPDATE_SIGNED_TAG:-}" = "v$1" ]
}

# ^ invariant from install_release_key_report after the share is installed; a failure is a stderr warning, never install's status, and leaves no record
# ^ security update child verified = GSG_UPDATE_SIGNED_TAG is this version's tag, or 1.6.0 <= updater ST_VERSION <= 1.9.0 (they check all, name none)
# ^ coupled ST_VERSION = the prior state, "" in a system update child; test:test_the_update_childs_verdict_follows_the_checked_tag_or_a_checking_updater
install_release_record_write() {
    local version f tmp="" signers="" verdict=not-verified by=install st="${ST_VERSION:-}"
    local -a lines=()
    version="$(<"$GSG_ROOT/VERSION")" || version=""
    if [ -n "${IRK_TAG:-}" ]; then
        verdict=verified signers="${IRK_FPRS[*]}" lines=("tag=$IRK_TAG")
    elif ! { install_path_is_update_child || [ "$SYS_UPDATE_CHILD" = 1 ]; }; then
        trunc_text "${IRK_WHY//[[:cntrl:]]/?}" "$GSG_RELREC_TEXT_MAX"
        lines=("reason=$REPLY")
    elif install_release_update_checked "$version" ||
        { gitup_version_at_least "$st" "$GSG_RELREC_FIRST_CHECKING" && gitup_version_at_least "$GSG_RELREC_LAST_WITHOUT" "$st"; }; then
        verdict=verified by=update signers="${IRK_REC_FPRS[*]}" lines=("tag=v$version")
    elif gitup_version_at_least "$st" "$GSG_RELREC_FIRST_CHECKING"; then
        by=update lines=("reason=the update from ${st//[[:cntrl:]]/?} named no checked tag for v$version")
    else
        by=update lines=("reason=the update from ${st//[[:cntrl:]]/?} checks no release signature")
    fi
    if [ "$verdict" = verified ]; then lines+=("signers=$signers"); fi
    release_record_path
    f="$REPLY"
    if [ -n "$version" ] && { [ "$verdict" != verified ] || [ -n "$signers" ]; } && tmp="$(umask 077 && mktemp "$f.tmp.XXXXXX")" &&
        printf '%s\n' "$GSG_RELREC_MAGIC" "version=$version" "verdict=$verdict" "by=$by" "${lines[@]}" >"$tmp" && mv -f -- "$tmp" "$f"; then
        return 0
    fi
    if [ -n "$tmp" ]; then rm -f -- "$tmp" || :; fi
    printf '%s: warning: cannot write the release record %s; status and doctor show the installed release as unknown\n' "$GSG_NAME" "$f" >&2
    return 0
}

# ^ invariant rc 0 = RR_* hold a record whose values fit together; rc 1 = REPLY says why in fixed words; the caller knows the file exists
release_record_read() {
    local f line key val seen=" "
    local -a lines=()
    RR_VERSION="" RR_VERDICT="" RR_BY="" RR_TAG="" RR_SIGNERS="" RR_REASON=""
    release_record_path
    f="$REPLY"
    if [ -L "$f" ] || [ ! -f "$f" ]; then REPLY="it is not a regular file"; return 1; fi
    if ! { mapfile -t -n "$((GSG_RELREC_MAX_LINES + 1))" lines <"$f"; } 2>/dev/null; then REPLY="it cannot be read"; return 1; fi
    if [ "${#lines[@]}" -gt "$GSG_RELREC_MAX_LINES" ]; then REPLY="it has too many lines"; return 1; fi
    if [ "${lines[0]:-}" != "$GSG_RELREC_MAGIC" ]; then REPLY="line 1 is not its header"; return 1; fi
    for line in "${lines[@]:1}"; do
        key="${line%%=*}" val="${line#*=}"
        if [[ $line != *=* ]] || [[ $seen == *" $key "* ]] || [[ $val == *[[:cntrl:]]* ]] ||
            [ "${#val}" -gt "$((GSG_RELREC_TEXT_MAX + GSG_RELREC_TEXT_SLACK))" ]; then
            REPLY="a line is malformed"
            return 1
        fi
        seen+="$key "
        case "$key" in
            version) RR_VERSION="$val" ;;
            verdict) RR_VERDICT="$val" ;;
            by) RR_BY="$val" ;;
            tag) RR_TAG="$val" ;;
            signers) RR_SIGNERS="$val" ;;
            reason) RR_REASON="$val" ;;
            *)
                REPLY="a line is malformed"
                return 1
                ;;
        esac
    done
    if release_record_fits; then return 0; fi
    REPLY="its values do not fit together"
    return 1
}

# ^ invariant rc 0 = verified with release tags and fingerprints and no reason, or not-verified with a reason alone; by and version set
release_record_fits() {
    if [ -z "$RR_VERSION" ] || { [ "$RR_BY" != install ] && [ "$RR_BY" != update ]; }; then return 1; fi
    case "$RR_VERDICT" in
        verified)
            [ -z "$RR_REASON" ] && gsg_re "$RR_TAG" "$GSG_RELREC_TAGS_RE" GSG_RELREC_TAGS_RE && gsg_re "$RR_SIGNERS" "$GSG_RELREC_FPRS_RE" GSG_RELREC_FPRS_RE
            ;;
        not-verified) [ -n "$RR_REASON" ] && [ -z "$RR_TAG$RR_SIGNERS" ] ;;
        *) return 1 ;;
    esac
}

# ^ invariant release_record_lines CALLBACK = CALLBACK level label text for the release key and for the installed release, in this order
# ^ security files are only read here; no git runs, one bounded ssh-keygen -l over all recorded keys gives their fingerprints
# ^ coupled status passes status_line, doctor release_record_doctor_line => both print the same words at the same levels (#128 criterion 3)
release_record_lines() {
    release_record_key_line "$1"
    release_record_verdict_line "$1"
}

release_record_doctor_line() { doctor_machine_line "$1" "$2: $3"; }

# ^ invariant a record auto-update and install refuse (release_key_record_check) is a PROBLEM; none recorded is a WARNING with auto-update, else info
# ^ invariant needs the settings loaded (SSH_KEYGEN_BIN, TIMEOUT_BIN); without a usable pair the line names the key types and why
# ^ perf one ssh-keygen -l over every key line; a line it cannot read is skipped silently => the fingerprint count must equal the key count
release_record_key_line() {
    local cb="$1" rec="$GSG_RELEASE_KEY_RECORD" kg="${SSH_KEYGEN_BIN:-}" to="${TIMEOUT_BIN:-}" line out rest fpr why="" fprs="" types="" n=0
    local -a pubs=()
    if [ ! -e "$rec" ] && [ ! -L "$rec" ]; then
        if [ "${ST_AUTO_UPDATE:-no}" = yes ]; then
            "$cb" WARNING "release key" "none recorded ($rec); auto-update skips every release (no-signing-key); run install from a release"
        else
            "$cb" info "release key" "none recorded ($rec)"
        fi
        return 0
    fi
    if ! release_key_record_check "$rec"; then
        "$cb" PROBLEM "release key" "the recorded release key cannot be used, $REPLY; auto-update skips every release (bad-signing-key) and install refuses; remove it and run install from a release"
        return 0
    fi
    for line in "${GSG_RELEASE_KEYS[@]}"; do
        pubs+=("${line#* namespaces=\"git\" }")
        types+="${types:+, }${pubs[${#pubs[@]} - 1]%% *}"
    done
    # ^ perf the subshell of tool_unusable only when a path fails; its checks are absolute, -f and -x
    if [ "${kg#/}" = "$kg" ] || [ ! -f "$kg" ] || [ ! -x "$kg" ]; then
        why="$(tool_unusable ssh-keygen "$kg")" || why="ssh-keygen cannot be used"
    elif [ "${to#/}" = "$to" ] || [ ! -f "$to" ] || [ ! -x "$to" ]; then
        why="$(tool_unusable timeout "$to")" || why="timeout cannot be used"
    fi
    if [ -z "$why" ]; then
        out="$(printf '%s\n' "${pubs[@]}" | "$to" "$GSG_RELREC_KEYGEN_SECONDS" "$kg" -l -E sha256 -f - 2>/dev/null)" || out=""
        rest="$out"$'\n'
        while [ -n "$rest" ] && [ "$n" -le "${#pubs[@]}" ]; do
            line="${rest%%$'\n'*}" rest="${rest#*$'\n'}" n=$((n + 1))
            fpr="${line#* }"
            fpr="${fpr%% *}"
            if ! gsg_re "$fpr" "$GSG_RELEASE_FPR_RE" GSG_RELEASE_FPR_RE; then
                why="$kg -l printed no SHA256 fingerprint"
                break
            fi
            fprs+="${fprs:+, }$fpr"
        done
        if [ -z "$why" ] && [ "$n" -ne "${#pubs[@]}" ]; then why="$kg -l printed $n fingerprints for ${#pubs[@]} keys"; fi
    fi
    if [ -z "$why" ]; then
        "$cb" ok "release key" "$fprs ($rec)"
    else
        "$cb" info "release key" "$types ($rec; fingerprint not shown: $why)"
    fi
}

# ^ invariant one line labelled with the installed version; a record of another version or none says unknown, an invalid one is a WARNING
release_record_verdict_line() {
    local cb="$1" label="installed release v${ST_VERSION:-}" f signed="signed by"
    release_record_path
    f="$REPLY"
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then
        "$cb" info "$label" "unknown (no record of it; installs by $GSG_RELREC_LAST_WITHOUT and older keep none)"
    elif ! release_record_read; then
        "$cb" WARNING "$label" "unknown (the record $f is not valid, $REPLY; the next install replaces it)"
    elif [ "$RR_VERSION" != "${ST_VERSION:-}" ]; then
        "$cb" info "$label" "unknown (the record $f is of v$RR_VERSION; the next install replaces it)"
    elif [ "$RR_VERDICT" = verified ]; then
        # ^ security the check proves a listed key signed, never the exact key => two or more keys read "one of"
        if [ "${RR_SIGNERS// /}" != "$RR_SIGNERS" ]; then signed="signed by one of"; fi
        "$cb" ok "$label" "verified at $RR_BY (tag $RR_TAG, $signed ${RR_SIGNERS// /, })"
    else
        "$cb" info "$label" "not a verified release ($RR_REASON)"
    fi
}
