# shellcheck shell=bash

# ^ invariant #188 enrolment (design §3.7) = the autoupdate record and the root-owned checkout of update --system, made by install --system --auto-update
# ^ order lib/install/install_system.sh:system_install_run calls load and check before the lock, build under it, place after sys_finalize

SYS_AU_KEYS=(origin checkout checkout_identity action_sha256 service_sha256 timer_sha256 target_dir job)
# ^ security assigned at load, never read from the environment; only sys_cli_install sets SYS_ENROL=1
SYS_ENROL=0 SYS_ENROL_BUILD="" SYS_ENROL_ORIGIN="" SYS_ENROL_TAG_OBJ="" SYS_ENROL_ID=""
SYS_AU_ENROLLED=0 SYS_AU_ORIGIN="" SYS_AU_CHECKOUT="" SYS_AU_IDENTITY="" SYS_AU_TARGET_DIR="" SYS_AU_JOB=""
SYS_AU_SHAS=()

# ^ invariant rc 0 = SYS_AU_ENROLLED says whether the record exists, SYS_AU_* hold it; rc 1 = a record exists and cannot be used, REPLY says why
sys_autoupdate_load() {
    local rec="$SYS_VAR/autoupdate"
    SYS_AU_ENROLLED=0 SYS_AU_ORIGIN="" SYS_AU_CHECKOUT="" SYS_AU_IDENTITY="" SYS_AU_TARGET_DIR="" SYS_AU_JOB="" SYS_AU_SHAS=()
    if [ ! -e "$rec" ] && [ ! -L "$rec" ]; then return 0; fi
    if ! sys_path_protected "$rec" file; then REPLY="it is not protected: $REPLY"; return 1; fi
    sys_record_read "$rec" "$SYS_AUTOUPDATE_MAGIC" "${SYS_AU_KEYS[@]}" || return 1
    # shellcheck disable=SC2034 # SYS_AU_ORIGIN and SYS_AU_IDENTITY are read by lib/autoupdate/sysupdate.sh:sys_update_cycle
    SYS_AU_ENROLLED=1 SYS_AU_ORIGIN="${SR[origin]}" SYS_AU_CHECKOUT="${SR[checkout]}" SYS_AU_IDENTITY="${SR[checkout_identity]}" \
        SYS_AU_TARGET_DIR="${SR[target_dir]}" SYS_AU_JOB="${SR[job]}"
    SYS_AU_SHAS=("${SR[action_sha256]}" "${SR[service_sha256]}" "${SR[timer_sha256]}")
}

# ^ invariant sys_autoupdate_write JOB replaces the record from SYS_AU_*; SYS_AU_JOB = JOB after a write
sys_autoupdate_write() {
    sys_record_write "$SYS_VAR/autoupdate" "$SYS_AUTOUPDATE_MAGIC" "origin=$SYS_AU_ORIGIN" "checkout=$SYS_AU_CHECKOUT" "checkout_identity=$SYS_AU_IDENTITY" \
        "action_sha256=${SYS_AU_SHAS[0]}" "service_sha256=${SYS_AU_SHAS[1]}" "timer_sha256=${SYS_AU_SHAS[2]}" "target_dir=$SYS_AU_TARGET_DIR" "job=$1" || return 1
    # shellcheck disable=SC2034 # read by lib/autoupdate/sysupdate_job.sh:sys_job_setup
    SYS_AU_JOB="$1"
}

# ^ security REPLY = the kind of a refused origin, never its value (design §3.7)
sys_origin_class() {
    local scheme="${1%%://*}"
    if [ -z "$1" ]; then
        REPLY="no remote.origin.url"
    elif [ "$scheme" = "$1" ]; then
        REPLY="a URL without a scheme"
    elif [ "$scheme" = https ]; then
        REPLY="an https URL with a user, a port above 5 digits, a query or a character outside [A-Za-z0-9._/~-]"
    elif gsg_re "$scheme" '^[a-z][a-z0-9+.-]{0,15}$' SYS_SCHEME_RE; then
        REPLY="a URL with the scheme $scheme"
    else
        REPLY="a URL with another scheme"
    fi
}

# ^ invariant before the lock, after install_release_key_tag_check and SYS_VERSION; rc 1 = refused, nothing changed; sets SYS_ENROL_ORIGIN and _TAG_OBJ
# ^ security the would-be keep case refuses (review F10); a record no release at HEAD is signed by would make the updater skip bad-signature for ever
sys_enrol_check() {
    local origin="" rc=0 i
    SYS_ENROL_TAG_OBJ=""
    if [ "$IRK_KEYGEN_OK" -ne 1 ]; then sys_say "--auto-update needs ssh-keygen (OpenSSH 8.2 or newer): $IRK_KEYGEN_WHY; nothing changed"; return 1; fi
    if [ -z "$IRK_TAG" ]; then sys_say "--auto-update needs a verified release: $IRK_WHY; nothing changed"; return 1; fi
    for i in "${!IRK_HEAD_TAGS[@]}"; do
        if [ "${IRK_HEAD_TAGS[$i]}" = "v$SYS_VERSION" ]; then SYS_ENROL_TAG_OBJ="${IRK_HEAD_OBJS[$i]}"; fi
    done
    if [ -z "$SYS_ENROL_TAG_OBJ" ]; then sys_say "--auto-update needs the signed tag v$SYS_VERSION at HEAD of $GSG_ROOT; nothing changed"; return 1; fi
    # ^ security --file without --includes reads no include.path; the value goes to the class only (design §3.7, Q1 A)
    origin="$(GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null "$SYS_GIT" config --file "$GSG_ROOT/.git/config" --get remote.origin.url 2>/dev/null)" || rc=$?
    if [ "$rc" -gt 1 ]; then sys_say "cannot read remote.origin.url of $GSG_ROOT (git config status $rc); nothing changed"; return 1; fi
    if ! sys_record_value_ok origin "$origin"; then
        sys_origin_class "$origin"
        sys_say "--auto-update needs an https origin; got $REPLY; nothing changed"
        return 1
    fi
    if [ "${#IRK_REC_LINES[@]}" -gt 0 ] && ! install_release_key_same && [ "$IRK_REC_OK" -ne 1 ]; then
        sys_say "--auto-update would keep the recorded release key $(install_release_key_join "${IRK_REC_FPRS[@]}"), which signs no release tag at HEAD of $GSG_ROOT \
(its key is $(install_release_key_join "${IRK_FPRS[@]}")); every update would be refused; nothing changed"
        return 1
    fi
    SYS_ENROL_ORIGIN="$origin"
}

# ^ invariant sys_enrol_git_failed WHAT says WHAT failed with git's first stderr line of the build; rc 1
sys_enrol_git_failed() {
    autoupdate_git_line err
    sys_say "--auto-update: $1 failed${REPLY:+: $REPLY}; nothing changed"
    return 1
}

# ^ invariant under the lock, after GSG_STAGE; rc 0 = SYS_ENROL_BUILD holds a D9-clean checkout at the verified tag, or the record exists already (none built)
# ^ security the fetched tag object must equal the one verified at HEAD of the source => the network checkout is the release the admin checked
# ^ invariant a refusal leaves SYS_ENROL_BUILD for sys_install_exit to remove; a killed build is pruned by sys_stage_prune
sys_enrol_build() {
    local dir commit i
    # shellcheck disable=SC2034 # read by lib/autoupdate/autoupdate.sh:autoupdate_fetch and autoupdate_git_bounded through dynamic scope
    local TIMEOUT_BIN="$INSTALL_TIMEOUT_BIN" SETSID_BIN="${SYS_EXEC_SETSID:-}" AU_WORK="$GSG_STAGE"
    local -a keys=(remote.origin.url remote.origin.fetch branch.main.remote branch.main.merge)
    local -a vals=("$SYS_ENROL_ORIGIN" "$SYS_CHECKOUT_FETCH" "origin" "refs/heads/main")
    if ! sys_autoupdate_load; then sys_say "the auto-update record $SYS_VAR/autoupdate cannot be used: $REPLY; remove it and run again; nothing changed"; return 1; fi
    if [ "$SYS_AU_ENROLLED" -eq 1 ]; then return 0; fi
    if [ -e "$SYS_OPT/checkout" ] || [ -L "$SYS_OPT/checkout" ]; then
        sys_say "$SYS_OPT/checkout exists and no auto-update record names it; remove it and run again; nothing changed"
        return 1
    fi
    SYS_ENROL_BUILD="$(mktemp -d "$SYS_OPT/.checkout.build.XXXXXX")" || { SYS_ENROL_BUILD="" && sys_say "cannot create a folder in $SYS_OPT; nothing changed"; return 1; }
    dir="$SYS_ENROL_BUILD"
    chmod 0755 -- "$dir" && sys_checkout_git "$dir" || return 1
    autoupdate_git init -q --template= -b main || { sys_enrol_git_failed "git init"; return; }
    for i in "${!keys[@]}"; do
        autoupdate_git config --file "$dir/.git/config" "${keys[$i]}" "${vals[$i]}" || { sys_enrol_git_failed "git config ${keys[$i]}"; return; }
    done
    autoupdate_fetch || { sys_enrol_git_failed "the fetch from origin"; return; }
    autoupdate_git rev-parse --verify -q "refs/tags/v$SYS_VERSION" || { sys_enrol_git_failed "finding tag v$SYS_VERSION on origin"; return; }
    autoupdate_git_line out
    if [ "$REPLY" != "$SYS_ENROL_TAG_OBJ" ]; then
        sys_say "--auto-update: tag v$SYS_VERSION on origin is not the tag verified at HEAD of $GSG_ROOT; nothing changed"
        return 1
    fi
    autoupdate_git rev-parse --verify -q "$SYS_ENROL_TAG_OBJ^{commit}" || { sys_enrol_git_failed "reading the commit of tag v$SYS_VERSION"; return; }
    autoupdate_git_line out
    commit="$REPLY"
    if ! autoupdate_git merge-base --is-ancestor "$commit" refs/remotes/origin/main; then
        sys_say "--auto-update: tag v$SYS_VERSION is not merged into main on origin; nothing changed"
        return 1
    fi
    autoupdate_git_bounded checkout -q -B main "$commit" || { sys_enrol_git_failed "git checkout"; return; }
    # ^ external Git for Windows accepts a repository owned by Administrators for SYSTEM and every elevated administrator, not one owned by a person
    if sys_is_windows && ! win_seal "$dir"; then sys_say "--auto-update: the access list of the new checkout cannot be set: $REPLY; nothing changed"; return 1; fi
    sys_target_identity "$dir" || return 1
    SYS_ENROL_ID="$REPLY"
    if ! sys_checkout_trusted "$dir" "$SYS_ENROL_ORIGIN" "$SYS_ENROL_ID"; then sys_say "--auto-update: the new checkout fails its check: $REPLY; nothing changed"; return 1; fi
}

# ^ invariant sys_enrol_place ID; after sys_finalize or the healthy rerun; rc 1 = the generation ID stays live, the line says what to run
# ^ order the rename before the record => a record never names a missing checkout; a kill between leaves a checkout no record names (doc:rarities)
sys_enrol_place() {
    local co="$SYS_OPT/checkout" why=""
    if [ "$SYS_ENROL" -ne 1 ]; then return 0; fi
    if [ -z "$SYS_ENROL_BUILD" ]; then return 0; fi
    if ! mv -T -- "$SYS_ENROL_BUILD" "$co"; then
        why="cannot move the checkout to $co"
    else
        SYS_ENROL_BUILD=""
        # ^ invariant the hashes of the texts this install writes (sys_job_probe); absent files count as ours until the job phase writes them
        SYS_AU_ORIGIN="$SYS_ENROL_ORIGIN" SYS_AU_CHECKOUT="$co" SYS_AU_IDENTITY="$SYS_ENROL_ID" SYS_AU_TARGET_DIR="${SYS_TARGET%/*}" SYS_AU_ENROLLED=1
        SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}")
        sys_autoupdate_write pending || why="cannot write $SYS_VAR/autoupdate"
    fi
    if [ -n "$why" ]; then
        sys_say "scanning is active (generation $1); auto-update is not set up: $why; run install --system --auto-update again"
        return 1
    fi
}
