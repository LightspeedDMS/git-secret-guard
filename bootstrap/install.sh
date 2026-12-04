#!/usr/bin/env bash
# ^ invariant the one-line installer of Linux, macOS and WSL; curl -fsSL <release>/install.sh | bash, attached to every v* release
# ^ invariant only definitions until the last line, the bare call of gsg_bootstrap_install => a download cut anywhere runs nothing
# ^ invariant a thin wrapper; a clone, bin/git-secret-guard install --auto-update, status and doctor; it never edits git config

# ^ external macOS /bin/bash 3.2 runs this before install sets up a newer bash => no bash 4 construct, no GNU-only flag

# ^ coupled lib/autoupdate/autoupdate.sh GSG_UPDATE_TAG_RE, the tag names auto-update accepts
GSG_BS_TAG_RE='^v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$'
# ^ invariant the most tags read from the clone; a repository with more is refused, never cut silently
GSG_BS_MAX_TAGS=100000
GSG_BS_SUPPORT='https://github.com/LightspeedDMS/git-secret-guard/issues'
GSG_BS_PS1_LINE='irm https://github.com/LightspeedDMS/git-secret-guard/releases/latest/download/install.ps1 | iex'
# ^ invariant a signal ends the run with 128 plus its number, as the CLI does
GSG_BS_EXIT_HUP=129 GSG_BS_EXIT_INT=130 GSG_BS_EXIT_TERM=143
GSG_BS_WORK="" GSG_BS_DIR="" GSG_BS_TAG="" GSG_BS_COMMIT="" GSG_BS_AUTO=on GSG_BS_RC=0 GSG_BS_NEW=0

gsg_bs_say() { printf 'git-secret-guard installer: %s\n' "$*" >&2; }

# ^ invariant progress only for a person; stderr a terminal and GSG_QUIET not 1 (a piped script takes no flags)
gsg_bs_step() {
    if [ -t 2 ] && [ "${GSG_QUIET:-}" != 1 ]; then printf '[%s/6] %s\n' "$1" "$2" >&2; fi
}

# ^ why stdin from /dev/null, not inherited; with curl | bash stdin is the rest of this script and git must read none of it
gsg_bs_git() { GIT_TERMINAL_PROMPT=0 git "$@" </dev/null; }

# ^ invariant two spellings of one GitHub repository compare equal (https or ssh, .git or not, any case); other URLs compare as written
gsg_bs_norm_url() {
    local u="$1"
    u="${u%/}"
    u="${u%.git}"
    case "$u" in
        git@github.com:*) u="https://github.com/${u#git@github.com:}" ;;
        ssh://git@github.com/*) u="https://github.com/${u#ssh://git@github.com/}" ;;
    esac
    case "$u" in
        https://github.com/*) u="$(printf '%s' "$u" | tr '[:upper:]' '[:lower:]')" || return 1 ;;
    esac
    printf '%s' "$u"
}

gsg_bs_refuse_folder() {
    gsg_bs_say "$GSG_BS_DIR $1; nothing was changed"
    gsg_bs_say "move it away, or set GSG_CLONE_DIR to another folder, and run the one-line installer again"
    return 1
}

# ^ invariant the checks auto-update makes on an owner's checkout, before any change; a clone failing one would never be updated
gsg_bs_check_existing() {
    local want="$1" origin norm_origin norm_want shallow head rc=0 dirty
    origin="$(gsg_bs_git -C "$GSG_BS_DIR" config --get remote.origin.url)" || {
        gsg_bs_refuse_folder "is a git repository with no origin remote, not a git-secret-guard clone"
        return 1
    }
    if ! norm_origin="$(gsg_bs_norm_url "$origin")" || ! norm_want="$(gsg_bs_norm_url "$want")"; then
        gsg_bs_refuse_folder "has an origin URL that could not be compared"
        return 1
    fi
    if [ "$norm_origin" != "$norm_want" ]; then
        gsg_bs_refuse_folder "is a clone of $origin, not of $want"
        return 1
    fi
    shallow="$(gsg_bs_git -C "$GSG_BS_DIR" rev-parse --is-shallow-repository)" || {
        gsg_bs_refuse_folder "cannot be read by git"
        return 1
    }
    if [ "$shallow" != false ]; then
        gsg_bs_refuse_folder "is a shallow clone, which auto-update skips"
        return 1
    fi
    head="$(gsg_bs_git -C "$GSG_BS_DIR" symbolic-ref -q HEAD)" || rc=$?
    case "$rc" in
        0) ;;
        1) head="a detached HEAD" ;;
        *)
            gsg_bs_refuse_folder "cannot be read by git symbolic-ref (exit $rc)"
            return 1
            ;;
    esac
    if [ "$head" != refs/heads/main ]; then
        gsg_bs_refuse_folder "is on ${head#refs/heads/}, not on main, which auto-update skips"
        return 1
    fi
    dirty="$(gsg_bs_git -C "$GSG_BS_DIR" --no-optional-locks status --porcelain --untracked-files=no)" || {
        gsg_bs_refuse_folder "cannot be read by git status"
        return 1
    }
    if [ -n "$dirty" ]; then
        gsg_bs_refuse_folder "has changes to tracked files, which auto-update skips"
        return 1
    fi
}

# ^ invariant a newer x.y.z wins; each part has at most 9 digits => [ -gt ] compares them as decimal numbers, leading zeros included
gsg_bs_newer() {
    local a1 a2 a3 b1 b2 b3
    IFS=. read -r a1 a2 a3 <<<"$1" || return 1
    IFS=. read -r b1 b2 b3 <<<"$2" || return 1
    if [ "$a1" -ne "$b1" ]; then
        [ "$a1" -gt "$b1" ]
        return
    fi
    if [ "$a2" -ne "$b2" ]; then
        [ "$a2" -gt "$b2" ]
        return
    fi
    [ "$a3" -gt "$b3" ]
}

# ^ invariant sets GSG_BS_TAG and GSG_BS_COMMIT to the newest tag vX.Y.Z merged into origin/main whose VERSION blob is exactly X.Y.Z and a newline
# ^ coupled lib/autoupdate/autoupdate.sh autoupdate_tags_sized (the size), docs/install.md "What one run does" step 5, the valid tag of auto-update
gsg_bs_pick_tag() {
    local tags t ver have size n=0 best=""
    tags="$(gsg_bs_git -C "$GSG_BS_DIR" tag --merged refs/remotes/origin/main --list 'v*')" || {
        gsg_bs_say "git cannot list the release tags of $GSG_BS_DIR"
        return 1
    }
    for t in $tags; do
        n=$((n + 1))
        if [ "$n" -gt "$GSG_BS_MAX_TAGS" ]; then
            gsg_bs_say "$GSG_BS_DIR has more than $GSG_BS_MAX_TAGS tags; refusing to guess the release"
            return 1
        fi
        [[ $t =~ $GSG_BS_TAG_RE ]] || continue
        ver="${t#v}"
        # ^ why the size first, not the text alone; $(...) drops every trailing newline, and the size says the one stripped byte was the only one
        size="$(gsg_bs_git -C "$GSG_BS_DIR" cat-file -s "refs/tags/$t:VERSION" 2>/dev/null)" || continue
        [ "$size" = "$((${#ver} + 1))" ] || continue
        have="$(gsg_bs_git -C "$GSG_BS_DIR" show "refs/tags/$t:VERSION" 2>/dev/null)" || continue
        [ "$have" = "$ver" ] || continue
        if [ -z "$best" ] || gsg_bs_newer "$ver" "$best"; then best="$ver"; fi
    done
    if [ -z "$best" ]; then
        gsg_bs_say "$GSG_BS_DIR has no release tag (vX.Y.Z on main with VERSION X.Y.Z); nothing was installed"
        return 1
    fi
    GSG_BS_TAG="v$best"
    GSG_BS_COMMIT="$(gsg_bs_git -C "$GSG_BS_DIR" rev-parse --verify -q "refs/tags/$GSG_BS_TAG^{commit}")" || {
        gsg_bs_say "git cannot read the commit of $GSG_BS_TAG"
        return 1
    }
}

# ^ invariant removes the clone this run started (GSG_BS_NEW 1 = the folder was missing, 2 = it was empty and is emptied); 0 = none, nothing removed
gsg_bs_remove_new_clone() {
    local rm_rc=0 kind="$GSG_BS_NEW"
    GSG_BS_NEW=0
    case "$kind" in
        1) rm -rf -- "${GSG_BS_DIR:?}" || rm_rc=$? ;;
        2) rm -rf -- "${GSG_BS_DIR:?}"/* "${GSG_BS_DIR:?}"/.[!.]* "${GSG_BS_DIR:?}"/..?* || rm_rc=$? ;;
        *) return 0 ;;
    esac
    if [ "$rm_rc" -ne 0 ]; then
        gsg_bs_say "the new clone in $GSG_BS_DIR was not finished, and removing it failed; delete $GSG_BS_DIR by hand"
        return 1
    fi
    gsg_bs_say "the new clone in $GSG_BS_DIR was not finished and was removed again"
}

# ^ invariant a full clone of main (never --depth), main reset to the release => on main, clean, HEAD at the tag
# ^ invariant from the clone to the reset GSG_BS_NEW is set => a failure or a signal removes the clone again (an empty folder is emptied)
gsg_bs_fresh_clone() {
    local url="$1" was_empty="$2"
    mkdir -p -- "${GSG_BS_DIR%/*}" || {
        gsg_bs_say "cannot create the folder ${GSG_BS_DIR%/*}; nothing was changed"
        return 1
    }
    GSG_BS_NEW=1
    if [ "$was_empty" = 1 ]; then GSG_BS_NEW=2; fi
    if ! gsg_bs_git clone -q --no-checkout -b main -- "$url" "$GSG_BS_DIR"; then
        gsg_bs_say "git could not clone the main branch of $url into $GSG_BS_DIR"
        gsg_bs_remove_new_clone
        return 1
    fi
    gsg_bs_step 3 "moving to the newest release"
    if gsg_bs_pick_tag && gsg_bs_git -C "$GSG_BS_DIR" reset -q --hard "$GSG_BS_COMMIT"; then
        GSG_BS_NEW=0
        return 0
    fi
    gsg_bs_remove_new_clone
    return 1
}

# ^ invariant fetch main and the v* tags, never forcing a tag, and a fast-forward only => no merge commit, HEAD never past the tag
gsg_bs_update_clone() {
    gsg_bs_git -C "$GSG_BS_DIR" fetch -q --no-tags origin '+refs/heads/main:refs/remotes/origin/main' 'refs/tags/v*:refs/tags/v*' || {
        gsg_bs_say "git could not fetch origin into $GSG_BS_DIR; nothing else was changed"
        return 1
    }
    gsg_bs_step 3 "moving to the newest release"
    gsg_bs_pick_tag || return 1
    gsg_bs_git -C "$GSG_BS_DIR" merge-base --is-ancestor HEAD "$GSG_BS_COMMIT" || {
        gsg_bs_say "$GSG_BS_DIR has commits $GSG_BS_TAG does not have, which auto-update skips; only the fetch changed it"
        return 1
    }
    gsg_bs_git -C "$GSG_BS_DIR" merge -q --ff-only "$GSG_BS_COMMIT" || {
        gsg_bs_say "git could not fast-forward $GSG_BS_DIR to $GSG_BS_TAG"
        return 1
    }
}

# ^ invariant a missing path or an empty folder gets a fresh clone, a clone of ours an update; anything else is refused before any change
gsg_bs_get_release() {
    local url="$1" entries
    if [ ! -e "$GSG_BS_DIR" ] && [ ! -L "$GSG_BS_DIR" ]; then
        gsg_bs_step 2 "cloning $url into $GSG_BS_DIR"
        gsg_bs_fresh_clone "$url" 0
        return
    fi
    if [ -d "$GSG_BS_DIR" ] && [ ! -L "$GSG_BS_DIR" ]; then
        entries="$(ls -A -- "$GSG_BS_DIR")" || {
            gsg_bs_refuse_folder "cannot be read"
            return 1
        }
        if [ -z "$entries" ]; then
            gsg_bs_step 2 "cloning $url into $GSG_BS_DIR"
            gsg_bs_fresh_clone "$url" 1
            return
        fi
        if [ -d "$GSG_BS_DIR/.git" ] && [ ! -L "$GSG_BS_DIR/.git" ]; then
            gsg_bs_check_existing "$url" || return 1
            gsg_bs_step 2 "updating the clone in $GSG_BS_DIR"
            gsg_bs_update_clone
            return
        fi
    fi
    gsg_bs_refuse_folder "exists and is not a git-secret-guard clone"
}

# ^ invariant runs install ARGS with stdin from the terminal when /dev/tty opens, else /dev/null; sets GSG_BS_RC; its output is never captured
# ^ coupled lib/install/install.sh install_hint_flag writes the flag a refusal names to GSG_INSTALL_HINT_FILE; removed before each run
gsg_bs_install() {
    local input=/dev/null
    if (: </dev/tty) 2>/dev/null; then input=/dev/tty; fi
    rm -f -- "$GSG_BS_WORK/hint" || {
        gsg_bs_say "cannot clear $GSG_BS_WORK/hint; install did not run"
        GSG_BS_RC=1
        return 0
    }
    GSG_INSTALL_HINT_FILE="$GSG_BS_WORK/hint" "$GSG_BS_DIR/bin/git-secret-guard" install "$@" <"$input"
    GSG_BS_RC=$?
}

# ^ invariant sets REPLY to the flag install's last refusal recorded (--replace-hooks-path or --upgrade-git), empty when it recorded none
gsg_bs_hint() {
    local flag=""
    REPLY=""
    if [ ! -f "$GSG_BS_WORK/hint" ]; then return 0; fi
    IFS= read -r flag <"$GSG_BS_WORK/hint" || [ -n "$flag" ] || return 0
    case "$flag" in --replace-hooks-path | --upgrade-git) REPLY="$flag" ;; esac
}

# ^ invariant the command install's refusal asks for, against this clone, with the flag install recorded (none when it recorded none)
# ^ why no --auto-update after the plain run refused, not the first run's command; --auto-update did not finish
gsg_bs_follow_up() {
    local cmd="$GSG_BS_DIR/bin/git-secret-guard install"
    if [ "$GSG_BS_AUTO" = on ]; then cmd="$cmd --auto-update"; fi
    gsg_bs_hint
    if [ -n "$REPLY" ]; then cmd="$cmd $REPLY"; fi
    gsg_bs_say "install stopped with exit 1 (the reason is above); once you have read it, run:"
    printf '\n    %s\n\n' "$cmd" >&2
    gsg_bs_say "if that does not help, ask in $GSG_BS_SUPPORT"
}

gsg_bs_handed_off() {
    gsg_bs_say "install handed a git upgrade off (exit 3): finish the git upgrade as it says above, then run the one-line installer again"
    return 3
}

# ^ invariant install --auto-update once; on a refusal (exit 1) naming no flag one plain install, never a third run; exit 3 stops at once
# ^ why no plain install after a refusal naming a flag, not one more try; it would refuse the same way and ask the git question again
# ^ invariant sets GSG_BS_AUTO to on or off; any other exit is passed on with the support channel
gsg_bs_run_install() {
    GSG_BS_AUTO=on
    gsg_bs_install --auto-update
    case "$GSG_BS_RC" in
        0) return 0 ;;
        1)
            gsg_bs_hint
            if [ -n "$REPLY" ]; then
                gsg_bs_follow_up
                return 1
            fi
            ;;
        3)
            gsg_bs_handed_off
            return
            ;;
        *)
            gsg_bs_say "install --auto-update failed with exit $GSG_BS_RC (above); see $GSG_BS_SUPPORT"
            return "$GSG_BS_RC"
            ;;
    esac
    # ^ why did not finish, not refused with nothing changed; install --auto-update can exit 1 after its changes (a failed enable of the update job)
    gsg_bs_say "install --auto-update did not finish (exit 1, see above); trying a plain install (no auto-update) once"
    GSG_BS_AUTO=off
    gsg_bs_install
    case "$GSG_BS_RC" in
        0)
            # ^ why status's auto-update line, not on or off from here; a plain install keeps a recorded auto-update, the exit status says nothing of it
            gsg_bs_say "install --auto-update did not finish this run (see above); the auto-update line of status below shows whether auto-update is set up"
            return 0
            ;;
        1)
            gsg_bs_follow_up
            return 1
            ;;
        3)
            gsg_bs_handed_off
            return
            ;;
        *)
            gsg_bs_say "install failed with exit $GSG_BS_RC (above); see $GSG_BS_SUPPORT"
            return "$GSG_BS_RC"
            ;;
    esac
}

# ^ invariant doctor's output is shown whole; a failure is a warning naming its summary line, never a failed run
gsg_bs_doctor() {
    local out="$GSG_BS_WORK/doctor.out" rc summary=""
    "$GSG_BS_DIR/bin/git-secret-guard" doctor </dev/null >"$out" 2>&1
    rc=$?
    cat -- "$out" || gsg_bs_say "cannot show the output of doctor"
    if [ "$rc" -eq 0 ]; then return 0; fi
    summary="$(grep '^summary:' "$out" | tail -n 1)" || summary=""
    if [ -z "$summary" ]; then summary="$(tail -n 1 "$out")" || summary=""; fi
    gsg_bs_say "warning: doctor reports a problem (exit $rc): $summary"
    gsg_bs_say "the hook is installed; read the report above, or run git-secret-guard doctor again later"
}

# ^ coupled lib/platform/wsl.sh reads the kernel release the same way, GSG_WSL_OSRELEASE is the same test seam
gsg_bs_is_wsl() {
    local f="${GSG_WSL_OSRELEASE:-/proc/sys/kernel/osrelease}" k=""
    [ -r "$f" ] || return 1
    IFS= read -r k <"$f" || [ -n "$k" ] || return 1
    case "$k" in *[Mm]icrosoft* | *WSL*) return 0 ;; esac
    return 1
}

# ^ invariant rc 0 = terminal mode of stdout; a terminal, NO_COLOR unset or empty, TERM set and not dumb, a UTF-8 charset
# ^ coupled lib/core/common.sh ui_decide, the same rule without CLICOLOR_FORCE; the charset is the first non-empty of LC_ALL, LC_CTYPE, LANG
gsg_bs_terminal() {
    local loc="${LC_ALL:-}"
    if [ -n "${NO_COLOR:-}" ] || [ -z "${TERM:-}" ] || [ "$TERM" = dumb ] || [ ! -t 1 ]; then return 1; fi
    if [ -z "$loc" ]; then loc="${LC_CTYPE:-}"; fi
    if [ -z "$loc" ]; then loc="${LANG:-}"; fi
    case "$loc" in *[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*) return 0 ;; esac
    return 1
}

gsg_bs_finish() {
    local version="" bindir="$HOME/.local/bin" mark=""
    IFS= read -r version <"$GSG_BS_DIR/VERSION" || [ -n "$version" ] || version="${GSG_BS_TAG#v}"
    if gsg_bs_terminal; then mark='✅ '; fi
    printf '%sgit-secret-guard %s is installed and scans every commit (clone: %s)\n' "$mark" "$version" "$GSG_BS_DIR"
    if gsg_bs_is_wsl; then
        printf 'WSL: this protects the git inside WSL only; Windows has its own git, install there too, in PowerShell: %s\n' "$GSG_BS_PS1_LINE"
    fi
    case ":${PATH:-}:" in
        *":$bindir:"*) ;;
        *) printf '%s is not on your PATH in this shell: open a new terminal, or add it to your shell profile, to run git-secret-guard\n' "$bindir" ;;
    esac
}

# ^ invariant the clone folder is absolute, without trailing slashes, below a parent folder; anything else is refused before any change
gsg_bs_clone_dir() {
    GSG_BS_DIR="${GSG_CLONE_DIR:-$HOME/.local/src/git-secret-guard}"
    case "$GSG_BS_DIR" in /*) ;; *) GSG_BS_DIR="$PWD/$GSG_BS_DIR" ;; esac
    GSG_BS_DIR="${GSG_BS_DIR%"${GSG_BS_DIR##*[!/]}"}"
    case "$GSG_BS_DIR" in
        /?*/?*) ;;
        *)
            gsg_bs_say "the clone folder [${GSG_CLONE_DIR:-}] needs a parent folder (GSG_CLONE_DIR); nothing was changed"
            return 1
            ;;
    esac
}

gsg_bs_main() {
    local url="${GSG_REPO_URL:-https://github.com/LightspeedDMS/git-secret-guard.git}" rc=0
    if [ -z "${HOME:-}" ]; then
        gsg_bs_say "HOME is not set; nothing was changed"
        return 1
    fi
    gsg_bs_clone_dir || return 1
    gsg_bs_step 1 "checking git"
    command -v git >/dev/null 2>&1 || {
        gsg_bs_say "git is not installed or not on PATH; install git (any version, install offers an upgrade) and run the one-line installer again"
        return 1
    }
    GSG_BS_WORK="$(mktemp -d "${TMPDIR:-/tmp}/gsg-bootstrap.XXXXXX")" || {
        gsg_bs_say "cannot create a temporary folder; nothing was changed"
        return 1
    }
    gsg_bs_get_release "$url" || return 1
    gsg_bs_step 4 "installing $GSG_BS_TAG: git-secret-guard install --auto-update"
    gsg_bs_run_install || return
    gsg_bs_step 5 "checking the install: git-secret-guard status"
    "$GSG_BS_DIR/bin/git-secret-guard" status </dev/null || rc=$?
    if [ "$rc" -ne 0 ]; then
        gsg_bs_say "status reports a problem (exit $rc, above); the install is not complete; see $GSG_BS_SUPPORT"
        return 1
    fi
    gsg_bs_step 6 "checking the machine: git-secret-guard doctor"
    gsg_bs_doctor
    gsg_bs_finish
}

# ^ invariant on a signal also the clone this run started and did not finish goes (GSG_BS_NEW); a clone the run found is never removed
gsg_bs_cleanup() {
    gsg_bs_remove_new_clone || :
    if [ -n "$GSG_BS_WORK" ] && [ -d "$GSG_BS_WORK" ]; then
        rm -rf -- "$GSG_BS_WORK" || gsg_bs_say "cannot remove the temporary folder $GSG_BS_WORK"
    fi
}

# ^ why exit, not return; with curl | bash a line after the call would run next, and nothing after it may run
gsg_bootstrap_install() {
    local rc=0
    set -u
    trap 'gsg_bs_cleanup; exit "$GSG_BS_EXIT_HUP"' HUP
    trap 'gsg_bs_cleanup; exit "$GSG_BS_EXIT_INT"' INT
    trap 'gsg_bs_cleanup; exit "$GSG_BS_EXIT_TERM"' TERM
    gsg_bs_main || rc=$?
    gsg_bs_cleanup
    exit "$rc"
}

gsg_bootstrap_install
