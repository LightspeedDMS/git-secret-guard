# shellcheck shell=bash disable=SC2034
# ^ invariant #104; install reads the tree's release keys, checks a release tag at HEAD with them and records them; auto-update checks tags with the record
# ^ security a release's own key file never checks the release; trust on first use only, a record changes only by install_release_key_action
# ^ coupled lib/core/state.sh:paths_init names the record GSG_RELEASE_KEY_RECORD; tests/support/release_key.sh builds keys of this shape

# ^ why under lib/, not a top-level folder; every tree install runs from (checkout, tag export, installed share, test copies) carries lib/
GSG_RELEASE_KEY_REL=lib/install/allowed_signers
GSG_RELEASE_PRINCIPAL='git-secret-guard-release'
GSG_RELEASE_KEY_RE='^git-secret-guard-release namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}$'
GSG_RELEASE_FPR_RE='^SHA256:[A-Za-z0-9+/]{43}$'
GSG_RELEASE_TAG_LINE_RE='^([0-9a-f]{40,64}) (tag|commit) (.+)$'
GSG_RELEASE_KEY_MAX_LINES=50
# ^ invariant 50 lines of a key file are about 6 KiB; a larger file is refused before it is read
GSG_RELEASE_KEY_MAX_BYTES=8192
# ^ invariant the most bytes of git's last error line a message carries
GSG_RELEASE_ERR_MAX_BYTES=300
# ^ invariant the limit of each git and ssh-keygen call of install's key check, and the grace before KILL
GSG_RELEASE_GIT_SECONDS=60
GSG_RELEASE_GIT_KILL_SECONDS=5
# ^ invariant without a timeout binary install_release_key_run polls the call this many times a second, each tick a foreground sleep
GSG_RELEASE_TICKS_PER_SECOND=10
GSG_RELEASE_TICK_S=0.1
# ^ invariant the status of a check whose answer is no (no repository, a tag not signed, a changed work tree), apart from 1 = refused
GSG_RELEASE_RC_NO=4
# ^ external GNU timeout exits 124 when the limit ended the command, 137 when it had to send KILL after the grace
GSG_RELEASE_RC_TIMEOUT=124
GSG_RELEASE_RC_KILLED=137
# ^ invariant the most files the copied items of a tagged tree may list; a longer listing refuses
GSG_RELEASE_TREE_MAX_FILES=2000
# ^ invariant a plain file of git ls-tree -r; a link, a submodule or a quoted path does not match
GSG_RELEASE_BLOB_LINE_RE=$'^(100644|100755) blob ([0-9a-f]{40,64})\t([^"].*)$'
GSG_RELEASE_GIT_ARGS=()
GSG_RELEASE_KEYS=()
GSG_RELEASE_FPRS=()
IRK_GIT=()
IRK_HEAD_TAGS=() IRK_HEAD_OBJS=() IRK_BLOBS=()
IRK_DIR=""
# ^ invariant the process group of the call install_release_key_run polls, "" otherwise; install_cleanup ends it when install exits during the poll
# ^ invariant IRK_RUN_SPAWN=1 from just before the spawn until the call is reaped, IRK_RUN_LASTBG = $! before it (install_release_key_abort)
IRK_RUN_PID="" IRK_RUN_SPAWN=0 IRK_RUN_LASTBG=""
IRK_FINAL=()
# ^ invariant the staged record file (install_release_key_stage); install_cleanup removes it when install ends before the rename
IRK_RECORD_TMP=""
# ^ security no global, system or injected -c config and no repository-selection variable reaches the check; no replace object swaps a checked object
# ^ security no system gitattributes (GIT_ATTR_NOSYSTEM); with core.attributesFile pinned in IRK_GIT only the signed tree's attributes count (finding 4a)
# ^ external /dev/null as GIT_CONFIG_GLOBAL = no global config, native git on Windows too (the update tests run there)
GSG_RELEASE_GIT_ENV=(env -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_CONFIG -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE
    -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_COMMON_DIR -u GIT_NAMESPACE -u GIT_CEILING_DIRECTORIES
    -u GIT_REPLACE_REF_BASE -u GIT_GRAFT_FILE -u GIT_SHALLOW_FILE GIT_NO_REPLACE_OBJECTS=1 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    GIT_ATTR_NOSYSTEM=1)

# ^ invariant GSG_RELEASE_KEYS = the key lines of file $1 (comments, blank lines allowed), one or more; rc 1 = REPLY says why
# ^ why more than one key, not exactly one; a rotation's transition release lists the old and the new key (docs/agents.md#releases)
release_key_read() {
    local line size
    local -a lines=()
    GSG_RELEASE_KEYS=() REPLY=""
    if [ ! -f "$1" ]; then
        REPLY="$1 is missing"
        return 1
    fi
    size="$({ wc -c <"$1"; } 2>/dev/null)" || size=""
    size="${size//[[:space:]]/}"
    if ! gsg_re "$size" '^[0-9]+$' || [ "$size" -gt "$GSG_RELEASE_KEY_MAX_BYTES" ]; then
        REPLY="$1 cannot be read or is larger than $GSG_RELEASE_KEY_MAX_BYTES bytes"
        return 1
    fi
    { mapfile -t -n "$((GSG_RELEASE_KEY_MAX_LINES + 1))" lines <"$1"; } 2>/dev/null || {
        REPLY="$1 cannot be read"
        return 1
    }
    if [ "${#lines[@]}" -gt "$GSG_RELEASE_KEY_MAX_LINES" ]; then
        REPLY="$1 has more than $GSG_RELEASE_KEY_MAX_LINES lines"
        return 1
    fi
    for line in "${lines[@]}"; do
        line="${line%$'\r'}"
        if [ -z "$line" ] || [[ $line == "#"* ]]; then continue; fi
        if ! gsg_re "$line" "$GSG_RELEASE_KEY_RE" GSG_RELEASE_KEY_RE; then
            GSG_RELEASE_KEYS=()
            REPLY="$1 holds a line that is not a release key ($GSG_RELEASE_PRINCIPAL namespaces=\"git\" ssh-ed25519 ...)"
            return 1
        fi
        GSG_RELEASE_KEYS+=("$line")
    done
    if [ "${#GSG_RELEASE_KEYS[@]}" -eq 0 ]; then
        REPLY="$1 holds no release key ($GSG_RELEASE_PRINCIPAL namespaces=\"git\" ssh-ed25519 ...)"
        return 1
    fi
}

# ^ invariant rc 0 = $1 is a usable record, GSG_RELEASE_KEYS = its keys; rc 1 = REPLY says why
# ^ security a link (to a checkout's key file, say) or a file another user may write => someone else chooses the trusted keys
# ^ why no owner or mode check on Windows, not a refusal of every record; MSYS reports each file as the user's and makes its mode bits up
release_key_record_check() {
    local writable
    if [ -L "$1" ]; then
        REPLY="$1 is a symbolic link"
        return 1
    fi
    if [ ! -f "$1" ]; then
        REPLY="$1 is not a regular file"
        return 1
    fi
    if ! tools_is_windows; then
        if [ ! -O "$1" ]; then
            REPLY="$1 is not owned by this user"
            return 1
        fi
        writable="$(find "$1" -prune \( -perm -020 -o -perm -002 \) -print 2>/dev/null)" || {
            REPLY="the mode of $1 cannot be read"
            return 1
        }
        if [ -n "$writable" ]; then
            REPLY="$1 is writable by group or others"
            return 1
        fi
    fi
    release_key_read "$1"
}

# ^ invariant REPLY = the last line of file $1, control characters as ?, at most GSG_RELEASE_ERR_MAX_BYTES bytes; "" when it cannot be read
release_key_last_line() {
    REPLY="$({ tail -n 1 -- "$1" | head -c "$GSG_RELEASE_ERR_MAX_BYTES"; } 2>/dev/null)" || REPLY=""
    REPLY="${REPLY//[[:cntrl:]]/?}"
}

# ^ invariant release_key_git_args KEYGEN SIGNERS DIR sets GSG_RELEASE_GIT_ARGS, the -c options of a verify-tag trusting only the keys of file SIGNERS
# ^ security gpg and x509 programs = DIR/no-gpg (never made), minTrustLevel fully, DIR/revoked empty => only a key of SIGNERS passes, no program a config names
# ^ external native git on Windows reads C:/dir paths, never the MSYS form; ssh-keygen of Git for Windows reads both
release_key_git_args() {
    local keygen="$1" signers="$2" dir="$3"
    : >"$dir/revoked" || return 1
    if tools_is_windows; then
        keygen="$(cygpath -m "$keygen")" && signers="$(cygpath -m "$signers")" && dir="$(cygpath -m "$dir")" || return 1
    fi
    GSG_RELEASE_GIT_ARGS=(-c gpg.format=ssh -c "gpg.ssh.program=$keygen" -c "gpg.ssh.allowedSignersFile=$signers" -c "gpg.ssh.revocationFile=$dir/revoked"
        -c gpg.minTrustLevel=fully -c "gpg.program=$dir/no-gpg" -c "gpg.openpgp.program=$dir/no-gpg" -c "gpg.x509.program=$dir/no-gpg")
}

# ^ invariant runs CMD with HUP, INT and TERM ignored; an ignored signal stays ignored across exec => a group signal never stops a rename half way
release_key_shielded() { (trap '' HUP INT TERM && exec "$@"); }

# ^ invariant prints one refusal line ending in brew_unchanged_text; rc 1
install_release_key_refuse() {
    printf '%s: %s; install refused, %s\n' "$GSG_NAME" "$1" "$(brew_unchanged_text)" >&2
    return 1
}

# ^ invariant removes path $1 (a folder with its content); a failure is said on stderr and is rc 1
install_release_key_rm() {
    if rm -rf -- "$1"; then return 0; fi
    printf '%s: cannot remove %s\n' "$GSG_NAME" "$1" >&2
    return 1
}

# ^ invariant prints the arguments joined by ", "
install_release_key_join() {
    local all IFS=$'\n'
    all="$*"
    printf '%s' "${all//$'\n'/, }"
}

# ^ invariant install_release_key_run IN OUT ERR CMD... runs CMD for at most GSG_RELEASE_GIT_SECONDS; rc = CMD's, or GSG_RELEASE_RC_TIMEOUT or KILLED
# ^ why timeout without --foreground, not with it; the limit must end ssh-keygen under git as well, a Ctrl-C waits for the limit at most
# ^ why a poll without a timeout binary (a first macOS install before brew), not no limit; the foreground-sleep poll of lib/core/proc.sh:proc_supervise
install_release_key_run() {
    local in="$1" out="$2" err="$3" pid i jobs_on=0
    shift 3
    if [ -n "${INSTALL_TIMEOUT_BIN:-}" ]; then
        "$INSTALL_TIMEOUT_BIN" -k "$GSG_RELEASE_GIT_KILL_SECONDS" "$GSG_RELEASE_GIT_SECONDS" "$@" <"$in" >"$out" 2>"$err"
        return
    fi
    # ^ why loaded here, not at CLI start; status must name a broken proc.sh (test:test_the_installed_cli_reports_every_missing_file_the_hook_reads)
    if ! declare -F proc_wait_groups >/dev/null; then
        # shellcheck source=/dev/null
        source "$GSG_ROOT/lib/core/proc.sh" || return 1
    fi
    # ^ why set -m, not setsid; job control gives the call its own process group (macOS has no setsid) => one kill ends git and its ssh-keygen
    if [[ $- == *m* ]]; then jobs_on=1; fi
    # ^ order the spawn mark and the last pid before the spawn => a trap between '&' and the record finds the job as $! (install_release_key_abort)
    IRK_RUN_LASTBG="${!:-}" IRK_RUN_SPAWN=1
    set -m
    "$@" <"$in" >"$out" 2>"$err" &
    pid=$!
    IRK_RUN_PID="$pid"
    if [ "$jobs_on" -eq 0 ]; then set +m; fi
    for ((i = 0; i < GSG_RELEASE_GIT_SECONDS * GSG_RELEASE_TICKS_PER_SECOND; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep "$GSG_RELEASE_TICK_S" || break
    done
    if ! kill -0 "$pid" 2>/dev/null; then
        IRK_RUN_PID="" IRK_RUN_SPAWN=0
        wait "$pid"
        return
    fi
    install_release_key_kill_group "$pid"
    IRK_RUN_PID="" IRK_RUN_SPAWN=0
    return "$GSG_RELEASE_RC_TIMEOUT"
}

# ^ invariant ends the polled call $1 with everything under it and reaps it; the walk of lib/core/proc.sh:proc_wait_groups, no second implementation
# ^ external Windows has no process groups => proc_windows_tree and taskkill /T /F end ssh-keygen under git; elsewhere one KILL to the group
install_release_key_kill_group() { TASKKILL_BIN="${INSTALL_TASKKILL_BIN:-${TASKKILL_BIN:-}}" proc_wait_groups 0 "$1" "$1"; }

# ^ invariant for the exit trap; ends a polled call (also one spawned before its pid was recorded), waits for its group (bounded), removes IRK_DIR
install_release_key_abort() {
    local pid="${IRK_RUN_PID:-}" i
    if [ -z "$pid" ] && [ "${IRK_RUN_SPAWN:-0}" -eq 1 ] && [ -n "${!:-}" ] && [ "${!}" != "${IRK_RUN_LASTBG:-}" ]; then pid="$!"; fi
    if [ -n "$pid" ]; then
        install_release_key_kill_group "$pid"
        if ! gsg_is_windows; then
            for ((i = 0; i < GSG_RELEASE_GIT_KILL_SECONDS * GSG_RELEASE_TICKS_PER_SECOND; i++)); do
                kill -0 -- "-$pid" 2>/dev/null || break
                sleep "$GSG_RELEASE_TICK_S" || break
            done
        fi
    fi
    IRK_RUN_PID="" IRK_RUN_SPAWN=0
    install_release_key_finish
}

# ^ invariant rc 0 = exit status $1 is one the limit of install_release_key_run gives
install_release_key_timed_out() { [ "$1" -eq "$GSG_RELEASE_RC_TIMEOUT" ] || [ "$1" -eq "$GSG_RELEASE_RC_KILLED" ]; }

# ^ invariant removes IRK_DIR, the temp dir of the precheck and the tag check; rc 1 = it cannot be removed (said on stderr)
install_release_key_finish() {
    local dir="$IRK_DIR"
    IRK_DIR=""
    if [ -z "$dir" ]; then return 0; fi
    install_release_key_rm "$dir"
}

# ^ invariant install_release_key_fingerprint LINE sets REPLY = the SHA256 fingerprint of LINE's key; rc 1 = ssh-keygen failed or printed none
install_release_key_fingerprint() {
    local out
    REPLY=""
    printf '%s\n' "${1#* namespaces=\"git\" }" >"$IRK_DIR/fpr.pub" || return 1
    install_release_key_run /dev/null "$IRK_DIR/fpr.out" "$IRK_DIR/fpr.err" "$IRK_KEYGEN" -l -E sha256 -f "$IRK_DIR/fpr.pub" || return 1
    out="$(<"$IRK_DIR/fpr.out")"
    out="${out#* }"
    out="${out%% *}"
    if ! gsg_re "$out" "$GSG_RELEASE_FPR_RE" GSG_RELEASE_FPR_RE; then return 1; fi
    REPLY="$out"
}

# ^ invariant install_release_key_fprs WHAT LINE... sets GSG_RELEASE_FPRS = one fingerprint per LINE; rc 1 = refused, naming WHAT
install_release_key_fprs() {
    local what="$1" line
    shift
    GSG_RELEASE_FPRS=()
    for line in "$@"; do
        install_release_key_fingerprint "$line" || {
            install_release_key_refuse "$IRK_KEYGEN cannot read $what (OpenSSH 8.2 or newer is needed)"
            return 1
        }
        GSG_RELEASE_FPRS+=("$REPLY")
    done
}

# ^ why a real signature, not a version number; ssh-keygen prints no version, the probe runs what git verify-tag runs (find-principals, verify)
# ^ invariant rc 0 = IRK_KEYGEN made a key, signed a message with it, found its principal and verified the signature, each call bounded
install_release_key_keygen_probe() {
    local k="$IRK_DIR/probe" o="$IRK_DIR/probe.out" e="$IRK_DIR/probe.err"
    local -a pub=()
    install_release_key_run /dev/null "$o" "$e" "$IRK_KEYGEN" -q -t ed25519 -N '' -C probe -f "$k" || return 1
    printf 'probe\n' >"$k.msg" && install_release_key_run /dev/null "$o" "$e" "$IRK_KEYGEN" -Y sign -f "$k" -n git "$k.msg" || return 1
    read -r -a pub <"$k.pub" || return 1
    # ^ security a binary exiting 0 with an empty or malformed key line is unusable; checked before set -u meets a missing field (Codex r4 finding 6)
    if [ "${#pub[@]}" -lt 2 ] || [ "${pub[0]}" != ssh-ed25519 ] || ! gsg_re "${pub[1]}" '^[A-Za-z0-9+/]+={0,2}$'; then return 1; fi
    printf 'probe namespaces="git" %s %s\n' "${pub[0]}" "${pub[1]}" >"$k.signers" || return 1
    install_release_key_run /dev/null "$o" "$e" "$IRK_KEYGEN" -Y find-principals -f "$k.signers" -s "$k.msg.sig" || return 1
    install_release_key_run "$k.msg" "$o" "$e" "$IRK_KEYGEN" -Y verify -f "$k.signers" -I probe -n git -s "$k.msg.sig"
}

# ^ invariant sets IRK_KEYGEN = ssh-keygen on PATH or "", IRK_KEYGEN_OK = 1 when it passed install_release_key_keygen_probe, else IRK_KEYGEN_WHY says why not
install_release_key_keygen_check() {
    IRK_KEYGEN_OK=0 IRK_KEYGEN_WHY=""
    install_find_bin ssh-keygen || :
    IRK_KEYGEN="$REPLY"
    if [ -z "$IRK_KEYGEN" ]; then
        IRK_KEYGEN_WHY="ssh-keygen was not found on PATH"
    elif install_release_key_keygen_probe; then
        IRK_KEYGEN_OK=1
    else
        IRK_KEYGEN_WHY="$IRK_KEYGEN cannot sign and verify a test message (OpenSSH 8.2 or newer is needed)"
    fi
}

# ^ invariant prints where ssh-keygen comes from on this platform, the package to install on Linux
install_release_key_keygen_hint() {
    if tools_is_windows; then
        printf 'Git for Windows ships it in its usr/bin folder; check that PATH holds that folder'
        return 0
    fi
    if brew_is_macos; then
        printf 'macOS ships it as /usr/bin/ssh-keygen; check that PATH holds /usr/bin'
        return 0
    fi
    install_os_family
    case "$REPLY" in
        ubuntu | debian) printf 'install it with: sudo apt install openssh-client' ;;
        rpm) printf 'install it with: sudo dnf install openssh-clients' ;;
        *) printf 'install OpenSSH 8.2 or newer with your package manager' ;;
    esac
}

# ^ invariant rc 0 = this install sets up auto-update (--auto-update) or keeps a recorded one; 1 = neither, or a state it cannot read
# ^ coupled lib/autoupdate/install_timer.sh:install_prepare_update keeps a recorded auto_update=yes on a plain install
# ^ order state checks refuse an unreadable state before any change, after the upgrade; test:test_a_refusal_after_the_upgrade_says_what_the_upgrade_changed
install_release_key_auto_update() {
    if [ "${AUTO_UPDATE_FLAG:-0}" -eq 1 ]; then return 0; fi
    if [ -z "${ST_EXISTS:-}" ]; then state_read 2>/dev/null || {
        ST_EXISTS=""
        return 1
    }; fi
    [ "${ST_AUTO_UPDATE:-no}" = yes ]
}

# ^ invariant SIGNING_KEY_PIN set => IRK_LINES and IRK_FPRS keep the pinned key alone (the one key a tag must be signed by, the one recorded); rc 1 = refused
install_release_key_pin() {
    local i
    if [ -z "${SIGNING_KEY_PIN:-}" ]; then return 0; fi
    if [ "$IRK_KEYGEN_OK" -ne 1 ]; then
        install_release_key_refuse "--signing-key-fingerprint cannot be compared: $IRK_KEYGEN_WHY"
        return 1
    fi
    for i in "${!IRK_FPRS[@]}"; do
        if [ "${IRK_FPRS[$i]}" != "$SIGNING_KEY_PIN" ]; then continue; fi
        IRK_LINES=("${IRK_LINES[$i]}") IRK_FPRS=("$SIGNING_KEY_PIN")
        return 0
    done
    install_release_key_refuse "the release key of $GSG_ROOT is $(install_release_key_join "${IRK_FPRS[@]}"), not the $SIGNING_KEY_PIN given with --signing-key-fingerprint"
}

# ^ invariant the work of install_release_key_precheck; IRK_DIR is made here and left to the caller
install_release_key_prepare() {
    local file="$GSG_ROOT/$GSG_RELEASE_KEY_REL" rc=0
    release_key_read "$file" || {
        install_release_key_refuse "the release signing key file $REPLY"
        return 1
    }
    IRK_LINES=("${GSG_RELEASE_KEYS[@]}")
    if [ -e "$GSG_RELEASE_KEY_RECORD" ] || [ -L "$GSG_RELEASE_KEY_RECORD" ]; then
        release_key_record_check "$GSG_RELEASE_KEY_RECORD" || {
            install_release_key_refuse "the recorded release key cannot be used, $REPLY; remove it to record the key of $GSG_ROOT again"
            return 1
        }
        IRK_REC_LINES=("${GSG_RELEASE_KEYS[@]}")
    fi
    # ^ hazard a relative TMPDIR => git -C GSG_ROOT puts the index and verify-tag's temp file under the checkout, or fails (#126)
    if gsg_tmpdir_refused; then return 1; fi
    IRK_DIR="$(mktemp -d)" || {
        install_release_key_refuse "cannot make a temp dir to check the release keys"
        return 1
    }
    install_release_key_keygen_check
    install_release_key_auto_update || rc=$?
    if [ "$rc" -eq 0 ] && [ "$IRK_KEYGEN_OK" -ne 1 ]; then
        install_release_key_refuse "auto-update needs ssh-keygen (OpenSSH 8.2 or newer) to check every release: $IRK_KEYGEN_WHY; $(install_release_key_keygen_hint)"
        return 1
    fi
    if [ "$IRK_KEYGEN_OK" -eq 1 ]; then
        install_release_key_fprs "the release key of $file" "${IRK_LINES[@]}" || return 1
        IRK_FPRS=("${GSG_RELEASE_FPRS[@]}")
        install_release_key_fprs "the recorded release key $GSG_RELEASE_KEY_RECORD" "${IRK_REC_LINES[@]}" || return 1
        IRK_REC_FPRS=("${GSG_RELEASE_FPRS[@]}")
    fi
    install_release_key_pin
}

# ^ invariant sets IRK_LINES = the tree's keys (the pinned one alone with a pin), IRK_REC_LINES = the recorded ones (none = first install), their fingerprints
# ^ invariant an install with auto-update refuses without an ssh-keygen able to verify (maintainer decision B); IRK_DIR stays for install_release_key_tag_check
# ^ order before any lasting change and before the git offers; it runs no git
install_release_key_precheck() {
    IRK_LINES=() IRK_REC_LINES=() IRK_FPRS=() IRK_REC_FPRS=() IRK_KEYGEN="" IRK_KEYGEN_OK=0 IRK_KEYGEN_WHY="" IRK_TAG="" IRK_WHY="" IRK_REC_OK=0 IRK_ACTION="" IRK_FINAL=()
    if install_release_key_prepare; then return 0; fi
    install_release_key_finish || :
    return 1
}

# ^ invariant rc 0 = the tree's keys are the recorded ones, line for line
install_release_key_same() {
    local IFS=$'\n'
    [ "${IRK_LINES[*]}" = "${IRK_REC_LINES[*]}" ]
}

# ^ invariant rc 0 = folder $1 holds no entry, hidden ones included
install_release_key_empty_dir() { (shopt -s nullglob dotglob && set -- "$1"/* && [ "$#" -eq 0 ]); }

# ^ invariant rc 0 = GSG_ROOT holds a repository to judge; GSG_RELEASE_RC_NO = none, IRK_WHY says why; rc 1 = refused
# ^ why a missing .git, or an empty .git folder, is no repository, not a failure; git reports none there and would search the parent folders
# ^ security a .git with refs or objects and no HEAD may be a release whose HEAD was removed => refused, never taken for no repository
install_release_key_repo_present() {
    local gd="$GSG_ROOT/.git"
    if [ ! -e "$gd" ] && [ ! -L "$gd" ]; then
        IRK_WHY="no .git in $GSG_ROOT, a tag export or an installed copy"
        return "$GSG_RELEASE_RC_NO"
    fi
    if [ -d "$gd" ] && [ ! -e "$gd/HEAD" ]; then
        if install_release_key_empty_dir "$gd"; then
            IRK_WHY="$gd is no git repository, an empty folder"
            return "$GSG_RELEASE_RC_NO"
        fi
        install_release_key_refuse "$gd has no HEAD and is not empty; git cannot read it, and it may be a release whose HEAD was removed"
        return 1
    fi
    # ^ why install's missing-git refusal, not one of ours; it names the fix per distribution (test:test_a_missing_git_on_ubuntu_names_the_same_command)
    if [ -z "$GSG_GIT" ] && ! lifecycle_require_git; then
        install_git_hint
        return 1
    fi
}

# ^ invariant sets IRK_TAG = the release tags at HEAD, each checked, or IRK_WHY = why the tree is no verified release; removes IRK_DIR; rc 1 = refused
# ^ security a repository is present => any git failure or timeout refuses; a verify-tag answering no is the verdict
install_release_key_tag_check() {
    local rc=0
    IRK_TAG="" IRK_WHY="" IRK_REC_OK=0
    install_release_key_repo_present || rc=$?
    if [ "$rc" -eq 0 ]; then
        install_release_key_tag_judge || rc=1
    elif [ "$rc" -eq "$GSG_RELEASE_RC_NO" ]; then
        rc=0
    fi
    install_release_key_finish || rc=1
    return "$rc"
}

# ^ invariant install_release_key_git ARGS... runs git on GSG_ROOT bounded, output in IRK_DIR/git.out and git.err; rc 1 = refused (failed or timed out)
install_release_key_git() {
    local rc=0
    install_release_key_run /dev/null "$IRK_DIR/git.out" "$IRK_DIR/git.err" "${IRK_GIT[@]}" "$@" || rc=$?
    if [ "$rc" -eq 0 ]; then return 0; fi
    install_release_key_git_refuse "$rc" "$1"
}

# ^ invariant install_release_key_git_refuse RC WHAT prints the refusal of a git call ended with status RC; rc 1
install_release_key_git_refuse() {
    if install_release_key_timed_out "$1"; then
        install_release_key_refuse "git $2 in $GSG_ROOT timed out after $GSG_RELEASE_GIT_SECONDS s"
        return 1
    fi
    release_key_last_line "$IRK_DIR/git.err"
    install_release_key_refuse "git cannot read the repository in $GSG_ROOT${REPLY:+ ($REPLY)}"
}

# ^ invariant the work of install_release_key_tag_check on a present repository; every file it writes is in IRK_DIR
# ^ security --git-dir and --work-tree name the source install copies; safe.directory names it on the command line for a follower's first install
# ^ security GIT_INDEX_FILE is a fresh index in IRK_DIR => the checkout's index, its flags and stat data take no part, git never writes it
install_release_key_tag_judge() {
    local root="$GSG_ROOT" idx="$IRK_DIR/index" rc=0
    if tools_is_windows; then idx="$(cygpath -m "$idx")" || return 1; fi
    IRK_GIT=("${GSG_RELEASE_GIT_ENV[@]}" "GIT_INDEX_FILE=$idx" "$GSG_GIT" --no-optional-locks "--git-dir=$root/.git" "--work-tree=$root"
        -c core.fsmonitor=false -c core.attributesFile=/dev/null -c "safe.directory=$root" -C "$root")
    install_release_key_git rev-parse --verify -q 'HEAD^{commit}' || return 1
    IRK_HEAD="$(<"$IRK_DIR/git.out")"
    install_release_key_tags_at_head || return 1
    if [ "${#IRK_HEAD_TAGS[@]}" -eq 0 ]; then
        IRK_WHY="HEAD is not at a release tag"
        return 0
    fi
    install_release_key_unchanged || rc=$?
    if [ "$rc" -eq "$GSG_RELEASE_RC_NO" ]; then return 0; fi
    if [ "$rc" -ne 0 ]; then return 1; fi
    if [ "$IRK_KEYGEN_OK" -ne 1 ]; then
        IRK_WHY="tag ${IRK_HEAD_TAGS[0]} at HEAD cannot be checked: $IRK_KEYGEN_WHY"
        return 0
    fi
    install_release_key_tags_signed tree "${IRK_LINES[@]}" || rc=$?
    if [ "$rc" -eq "$GSG_RELEASE_RC_NO" ]; then
        install_release_key_refuse "tag $IRK_BAD_TAG at HEAD of $root is not signed by the release key $(install_release_key_join "${IRK_FPRS[@]}") of $GSG_RELEASE_KEY_REL (git: $REPLY)"
        return 1
    fi
    if [ "$rc" -ne 0 ]; then return 1; fi
    IRK_TAG="${IRK_HEAD_TAGS[*]}"
    if [ "${#IRK_REC_LINES[@]}" -eq 0 ] || install_release_key_same; then return 0; fi
    # ^ invariant IRK_REC_OK = 1 only when every release tag at HEAD is signed by a recorded key too; the record may be replaced only with it
    install_release_key_tags_signed recorded "${IRK_REC_LINES[@]}" || rc=$?
    if [ "$rc" -eq 0 ]; then IRK_REC_OK=1; fi
    [ "$rc" -ne 1 ]
}

# ^ invariant sets IRK_HEAD_TAGS = the release tags pointing at commit IRK_HEAD and IRK_HEAD_OBJS = the tag object of each ("" for a lightweight tag)
# ^ invariant one read of the refs; rc 1 = refused (git failed, more tags than the bound)
# ^ coupled lib/autoupdate/autoupdate.sh:GSG_UPDATE_TAG_RE and GSG_UPDATE_MAX_TAGS; a release tag is what the updater would pick
install_release_key_tags_at_head() {
    local line obj id type name
    local -a lines=()
    IRK_HEAD_TAGS=() IRK_HEAD_OBJS=()
    install_release_key_git for-each-ref "--points-at=$IRK_HEAD" '--format=%(objectname) %(objecttype) %(refname:lstrip=2)' 'refs/tags/v*' || return 1
    if ! mapfile -t -n "$((GSG_UPDATE_MAX_TAGS + 1))" lines <"$IRK_DIR/git.out"; then
        install_release_key_refuse "cannot read the list of tags at HEAD of $GSG_ROOT"
        return 1
    fi
    if [ "${#lines[@]}" -gt "$GSG_UPDATE_MAX_TAGS" ]; then
        install_release_key_refuse "more than $GSG_UPDATE_MAX_TAGS tags at HEAD of $GSG_ROOT; they cannot all be checked"
        return 1
    fi
    for line in "${lines[@]}"; do
        gsg_re "$line" "$GSG_RELEASE_TAG_LINE_RE" GSG_RELEASE_TAG_LINE_RE || { [ "$?" -eq 1 ] || return 1; continue; }
        id="${BASH_REMATCH[1]}" type="${BASH_REMATCH[2]}" name="${BASH_REMATCH[3]}"
        gsg_re "$name" "$GSG_UPDATE_TAG_RE" GSG_UPDATE_TAG_RE || { [ "$?" -eq 1 ] || return 1; continue; }
        obj=""
        if [ "$type" = tag ]; then obj="$id"; fi
        IRK_HEAD_TAGS+=("$name") IRK_HEAD_OBJS+=("$obj")
    done
}

# ^ invariant IRK_BLOBS = the blob ids of commit IRK_HEAD's files under GSG_SHARE_ITEMS, IRK_DIR/paths their paths in the same order
# ^ invariant rc GSG_RELEASE_RC_NO = an entry is no plain file blob, or its work tree path is a link or no regular file; rc 1 = refused
install_release_key_tree_blobs() {
    local line path mode
    local -a lines=()
    IRK_BLOBS=()
    install_release_key_git ls-tree -r --full-tree "$IRK_HEAD" -- "${GSG_SHARE_ITEMS[@]}" || return 1
    mapfile -t -n "$((GSG_RELEASE_TREE_MAX_FILES + 1))" lines <"$IRK_DIR/git.out" || return 1
    if [ "${#lines[@]}" -gt "$GSG_RELEASE_TREE_MAX_FILES" ]; then
        install_release_key_refuse "HEAD of $GSG_ROOT lists more than $GSG_RELEASE_TREE_MAX_FILES files to copy"
        return 1
    fi
    if [ "${#lines[@]}" -eq 0 ]; then return "$GSG_RELEASE_RC_NO"; fi
    : >"$IRK_DIR/paths" || return 1
    for line in "${lines[@]}"; do
        gsg_re "$line" "$GSG_RELEASE_BLOB_LINE_RE" GSG_RELEASE_BLOB_LINE_RE || { [ "$?" -eq 1 ] || return 1; return "$GSG_RELEASE_RC_NO"; }
        path="${BASH_REMATCH[3]}" mode="${BASH_REMATCH[1]}"
        IRK_BLOBS+=("${BASH_REMATCH[2]}")
        if [ -L "$GSG_ROOT/$path" ] || [ ! -f "$GSG_ROOT/$path" ]; then return "$GSG_RELEASE_RC_NO"; fi
        # ^ security the executable bit is signed too (100755 or 100644); same bytes with the other mode are no verified release (finding 4b)
        # ^ external NTFS has no executable bit, MSYS derives -x from the name => not compared on Windows (docs/auto-update.md#signed-releases)
        if ! tools_is_windows && { [ "$mode" = 100755 ] && [ ! -x "$GSG_ROOT/$path" ] || { [ "$mode" = 100644 ] && [ -x "$GSG_ROOT/$path" ]; }; }; then
            return "$GSG_RELEASE_RC_NO"
        fi
        printf '%s\n' "$path" >>"$IRK_DIR/paths" || return 1
    done
}

# ^ invariant install_release_key_eol_ok I... rc 0 = each path I of IRK_DIR/paths is eol=crlf in IRK_HEAD and holds its blob with LF -> CRLF
# ^ security expected bytes come from the signed blob alone; check-attr runs no filter => a checkout can pick only this conversion of signed bytes
# ^ hazard awk ends a last line with no LF in CRLF too; such a blob never matches => not verified, never a false pass
install_release_key_eol_ok() {
    local i k=0 rc=0 attr
    local -a paths=() attrs=()
    # ^ security attributes outside the signed tree could allow converted bytes (finding 4a); global and system ones are off in IRK_GIT
    # ^ security the info/attributes git reads, asked of git; a worktree or --separate-git-dir keeps it in the common dir, not <root>/.git (r5 finding 1)
    install_release_key_git rev-parse --git-path info/attributes || return 1
    attr="$(<"$IRK_DIR/git.out")"
    if [ -z "$attr" ]; then
        install_release_key_refuse "git named no info/attributes file for $GSG_ROOT"
        return 1
    fi
    if [ -s "$attr" ]; then return "$GSG_RELEASE_RC_NO"; fi
    mapfile -t paths <"$IRK_DIR/paths" || return 1
    : >"$IRK_DIR/eol.paths" || return 1
    for i in "$@"; do printf '%s\n' "${paths[$i]}" >>"$IRK_DIR/eol.paths" || return 1; done
    install_release_key_run "$IRK_DIR/eol.paths" "$IRK_DIR/git.out" "$IRK_DIR/git.err" "${IRK_GIT[@]}" check-attr "--source=$IRK_HEAD" --stdin eol || rc=$?
    if [ "$rc" -ne 0 ]; then
        install_release_key_git_refuse "$rc" check-attr
        return 1
    fi
    mapfile -t attrs <"$IRK_DIR/git.out" || return 1
    for i in "$@"; do
        if [ "${attrs[$k]:-}" != "${paths[$i]}: eol: crlf" ]; then return "$GSG_RELEASE_RC_NO"; fi
        k=$((k + 1))
    done
    for i in "$@"; do
        install_release_key_git cat-file blob "${IRK_BLOBS[$i]}" || return 1
        awk 'BEGIN { ORS = "\r\n" } 1' "$IRK_DIR/git.out" >"$IRK_DIR/eol.want" || return 1
        rc=0
        cmp -s "$IRK_DIR/eol.want" "$GSG_ROOT/${paths[$i]}" || rc=$?
        if [ "$rc" -eq 1 ]; then return "$GSG_RELEASE_RC_NO"; fi
        if [ "$rc" -ne 0 ]; then
            install_release_key_refuse "cannot compare $GSG_ROOT/${paths[$i]} with its signed blob"
            return 1
        fi
    done
}

# ^ invariant rc 0 = each copied file holds its blob's bytes in IRK_HEAD, none untracked; rc GSG_RELEASE_RC_NO = they differ (IRK_WHY says how); rc 1 = refused
# ^ security bytes, not git's view; hash-object --no-filters skips autocrlf, ident, filters and encodings; only the signed tree's eol=crlf may differ (eol_ok)
# ^ hazard a writer changing the checkout during the install can still differ from what was checked; a local writer is out of scope (docs/install.md)
install_release_key_unchanged() {
    local i rc=0
    local -a got=() bad=()
    install_release_key_tree_blobs || rc=$?
    if [ "$rc" -eq 0 ]; then
        install_release_key_run "$IRK_DIR/paths" "$IRK_DIR/git.out" "$IRK_DIR/git.err" "${IRK_GIT[@]}" hash-object --no-filters --stdin-paths || rc=$?
        if [ "$rc" -ne 0 ]; then
            install_release_key_git_refuse "$rc" hash-object
            return 1
        fi
        mapfile -t -n "$((GSG_RELEASE_TREE_MAX_FILES + 1))" got <"$IRK_DIR/git.out" || return 1
        if [ "${#got[@]}" -ne "${#IRK_BLOBS[@]}" ]; then rc="$GSG_RELEASE_RC_NO"; fi
        for ((i = 0; i < ${#IRK_BLOBS[@]}; i++)); do
            if [ "${got[$i]:-}" != "${IRK_BLOBS[$i]}" ]; then bad+=("$i"); fi
        done
        if [ "$rc" -eq 0 ] && [ "${#bad[@]}" -gt 0 ]; then install_release_key_eol_ok "${bad[@]}" || rc=$?; fi
    fi
    if [ "$rc" -eq 0 ]; then
        install_release_key_git read-tree "$IRK_HEAD" || return 1
        install_release_key_git ls-files --others -- "${GSG_SHARE_ITEMS[@]}" || return 1
        if [ ! -s "$IRK_DIR/git.out" ]; then return 0; fi
        rc="$GSG_RELEASE_RC_NO"
    fi
    if [ "$rc" -ne "$GSG_RELEASE_RC_NO" ]; then return 1; fi
    IRK_WHY="the work tree has changes"
    return "$GSG_RELEASE_RC_NO"
}

# ^ invariant install_release_key_tags_signed NAME LINE... checks the tag objects of IRK_HEAD_OBJS against the key lines, written to IRK_DIR/NAME
# ^ invariant rc 0 = all signed; GSG_RELEASE_RC_NO = IRK_BAD_TAG is not, REPLY = git's last line; rc 1 = refused (no check prepared, or the limit ended one)
install_release_key_tags_signed() {
    local signers="$IRK_DIR/$1" i rc
    shift
    IRK_BAD_TAG=""
    if ! printf '%s\n' "$@" >"$signers" || ! release_key_git_args "$IRK_KEYGEN" "$signers" "$IRK_DIR"; then
        install_release_key_refuse "cannot prepare the check of the release tags in $IRK_DIR"
        return 1
    fi
    for i in "${!IRK_HEAD_TAGS[@]}"; do
        if [ -z "${IRK_HEAD_OBJS[$i]}" ]; then
            IRK_BAD_TAG="${IRK_HEAD_TAGS[$i]}" REPLY="a lightweight tag, no signature"
            return "$GSG_RELEASE_RC_NO"
        fi
        rc=0
        install_release_key_run /dev/null "$IRK_DIR/verify" "$IRK_DIR/verify.err" "${IRK_GIT[@]}" "${GSG_RELEASE_GIT_ARGS[@]}" verify-tag "${IRK_HEAD_OBJS[$i]}" || rc=$?
        if [ "$rc" -eq 0 ]; then continue; fi
        if install_release_key_timed_out "$rc"; then
            install_release_key_refuse "git verify-tag of tag ${IRK_HEAD_TAGS[$i]} at HEAD of $GSG_ROOT timed out after $GSG_RELEASE_GIT_SECONDS s"
            return 1
        fi
        release_key_last_line "$IRK_DIR/verify.err"
        IRK_BAD_TAG="${IRK_HEAD_TAGS[$i]}"
        return "$GSG_RELEASE_RC_NO"
    done
}

# ^ invariant sets IRK_ACTION = enrol (no record), same, replace (a tag at HEAD signed by a recorded key, or update's child) or keep
# ^ security update's child installs an export of a tag its parent checked with the record (lib/autoupdate/autoupdate.sh:autoupdate_tag_signed)
# ^ coupled lib/install/install_path.sh:install_path_is_update_child, lib/install/install_system_update.sh:sys_update_letin; both true only for update's child
install_release_key_action() {
    if [ "${#IRK_REC_LINES[@]}" -eq 0 ]; then
        IRK_ACTION=enrol
    elif install_release_key_same; then
        IRK_ACTION=same
    elif [ "$IRK_REC_OK" -eq 1 ] || install_path_is_update_child || [ "$SYS_UPDATE_CHILD" = 1 ]; then
        IRK_ACTION=replace
    else
        IRK_ACTION=keep
    fi
}

# ^ invariant IRK_RECORD_TMP = a file beside the record holding IRK_FINAL, renamed over it by install_release_key_promote; "" = the record stays
# ^ order before the signal window of install_publish => a signal here leaves share and record as they were (review r5 finding 2)
# ^ hazard the name is kept even when mktemp ends badly after making the file => install_cleanup removes it
install_release_key_stage() {
    IRK_RECORD_TMP=""
    release_record_drop || return 1
    if [ "$IRK_ACTION" = same ] || [ "$IRK_ACTION" = keep ]; then return 0; fi
    if ! state_make_dir || ! IRK_RECORD_TMP="$(umask 077 && mktemp "$GSG_STATE_DIR/allowed_signers.staged.XXXXXX")"; then
        printf '%s: cannot make a temp file in %s for the release key\n' "$GSG_NAME" "$GSG_STATE_DIR" >&2
        return 1
    fi
    if printf '%s\n' "${IRK_FINAL[@]}" >"$IRK_RECORD_TMP"; then return 0; fi
    printf '%s: cannot write the release key to %s\n' "$GSG_NAME" "$IRK_RECORD_TMP" >&2
    return 1
}

# ^ invariant rc 0 = the record on disk is the one the precheck judged (the same keys, or still none); rc 1 = it changed or cannot be used (said)
# ^ security read under the update lock => a record another install or update wrote since the precheck is never overwritten from a stale judgement
install_release_key_live() {
    local live="" IFS=$'\n'
    if [ -e "$GSG_RELEASE_KEY_RECORD" ] || [ -L "$GSG_RELEASE_KEY_RECORD" ]; then
        if ! release_key_record_check "$GSG_RELEASE_KEY_RECORD"; then
            printf '%s: the recorded release key cannot be used, %s; the release key was not recorded\n' "$GSG_NAME" "$REPLY" >&2
            return 1
        fi
        live="${GSG_RELEASE_KEYS[*]}"
    fi
    if [ "$live" = "${IRK_REC_LINES[*]}" ]; then return 0; fi
    printf '%s: the recorded release key changed during this install (another install or an update wrote %s); it was left as it is, run install again\n' \
        "$GSG_NAME" "$GSG_RELEASE_KEY_RECORD" >&2
    return 1
}

# ^ order under the update lock, before the first state write of install_run => a refusal changes no state, tools, share or record
# ^ invariant IRK_FINAL = the key lines the record holds after this install
install_release_key_judge() {
    install_release_key_live || return 1
    install_release_key_action
    if [ "$IRK_ACTION" = same ] || [ "$IRK_ACTION" = keep ]; then
        IRK_FINAL=("${IRK_REC_LINES[@]}")
    else
        IRK_FINAL=("${IRK_LINES[@]}")
    fi
}

# ^ order after the share rename => the record never holds keys before the share they were judged with is installed
# ^ invariant one shielded rename of the file install_release_key_stage made; nothing else runs in the signal window after the share rename
# ^ security a KILL before it leaves the record behind (contract b); update trusts the record alone, install run again records the keys
install_release_key_promote() {
    if [ -z "$IRK_RECORD_TMP" ]; then return 0; fi
    if release_key_shielded mv -f -- "$IRK_RECORD_TMP" "$GSG_RELEASE_KEY_RECORD"; then
        IRK_RECORD_TMP=""
        return 0
    fi
    printf '%s: the share is installed, its release keys are not recorded; auto-update goes on checking with the record; run install again to record them\n' "$GSG_NAME" >&2
    return 1
}

# ^ invariant a KILL in contract a or b leaves allowed_signers.staged.XXXXXX (review r6 N1); install_publish calls this after a full success, under the lock
# ^ security only the staged shape, never a name a user picks (allowed_signers.backup; review r7 N3), never this run's own file (install_leftover_remove)
install_release_key_tidy() {
    local f
    for f in "$GSG_STATE_DIR"/allowed_signers.staged.??????; do
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
        if [ "$f" = "$IRK_RECORD_TMP" ]; then continue; fi
        install_leftover_remove "$f" f
    done
}

# ^ invariant prints what was recorded on stdout (a kept record or no usable ssh-keygen = a warning on stderr), after it whether this tree is a verified release
install_release_key_report() {
    local rec="" version
    version="$(<"$GSG_ROOT/VERSION")" || version=""
    if [ "${#IRK_REC_FPRS[@]}" -gt 0 ]; then rec=" $(install_release_key_join "${IRK_REC_FPRS[@]}")"; fi
    if [ "$IRK_ACTION" = keep ]; then
        printf '%s: warning: kept the recorded release signing key%s in %s; the key file of %s differs and no release tag at HEAD is signed by a recorded key; %s\n' \
            "$GSG_NAME" "$rec" "$GSG_RELEASE_KEY_RECORD" "$GSG_ROOT" "auto-update goes on checking releases with the recorded key" >&2
    elif [ "${#IRK_FPRS[@]}" -gt 0 ]; then
        printf '%s: release signing key %s recorded in %s\n' "$GSG_NAME" "$(install_release_key_join "${IRK_FPRS[@]}")" "$GSG_RELEASE_KEY_RECORD"
    else
        printf '%s: warning: release signing key recorded in %s; its fingerprint cannot be shown: %s; %s\n' "$GSG_NAME" "$GSG_RELEASE_KEY_RECORD" \
            "$IRK_KEYGEN_WHY" "auto-update skips every release until install runs again with ssh-keygen (OpenSSH 8.2 or newer)" >&2
    fi
    if [ -n "$IRK_TAG" ]; then
        printf '%s: tag %s at HEAD is signed by this key, a verified release\n' "$GSG_NAME" "$IRK_TAG"
    # ^ invariant review D1; the system update child only => a per-user update child prints its line of before #188, byte for byte
    elif [ "$SYS_UPDATE_CHILD" = 1 ] && install_release_update_checked "$version"; then
        printf '%s: tag v%s was checked by update against the recorded key, a verified release\n' "$GSG_NAME" "$version"
    else
        printf '%s: not a verified release (%s); auto-update checks every release against the recorded key\n' "$GSG_NAME" "$IRK_WHY"
    fi
    install_release_record_write
}
