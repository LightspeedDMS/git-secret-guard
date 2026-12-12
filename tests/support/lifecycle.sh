#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# ^ order sourced after tests/support/lib.sh and before run_file_tests => configure_hook is a no-op when sandbox_create runs
# ^ security HOME, XDG_*, GIT_CONFIG_GLOBAL and PATH all point into the sandbox => no lifecycle test touches the real ~/.gitconfig, ~/.local or ~/.config

configure_hook() { :; }

# shellcheck source=tests/support/apt.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/apt.sh"

LC_ENV=()
# shellcheck disable=SC2034
LC_HOME="" LC_BIN="" LC_DATA="" LC_STATE="" LC_FIX=""

# ^ security the stand-in records its arguments and touches nothing else => no lifecycle test can reach a real user systemd manager
# ^ coupled with lc_begin and lc_path_without; both put this file first on every PATH a lifecycle test uses
lc_systemctl_standin() {
    cat >"$SANDBOX/pathbin/systemctl" <<'EOF' || return 1
#!/bin/sh
d="${0%/*}/.."
printf '%s\n' "$*" >>"$d/systemctl.log"
if [ -f "$d/systemctl.fail" ]; then
    want="$(cat "$d/systemctl.fail")"
    case " $* " in *"$want"*) echo "Failed: injected systemctl failure" >&2; exit 1 ;; esac
fi
exit 0
EOF
    chmod 755 "$SANDBOX/pathbin/systemctl"
}

# ^ security the stand-in records its arguments and keeps its tasks as files beside it => no lifecycle test can reach the real Task Scheduler
# ^ invariant /Create stores its arguments under the task name (a second one needs /F), /Query prints them, /Delete removes them; an unmodeled call fails loudly
# ^ coupled schtasks.fail fails every call whose arguments hold its text; a test plants a foreign task by writing schtasks.tasks/NAME; lc_begin cleans all
lc_schtasks_standin() {
    cat >"$SANDBOX/pathbin/schtasks" <<'EOF' || return 1
#!/bin/sh
d="${0%/*}/.."
all="$*"
printf '%s\n' "$all" >>"$d/schtasks.log"
if [ -f "$d/schtasks.fail" ]; then
    want="$(cat "$d/schtasks.fail")"
    case " $* " in *"$want"*) echo "ERROR: injected schtasks failure" >&2; exit 1 ;; esac
fi
op="$1"
shift
name="" force=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        /TN) name="$2"; shift ;;
        /F) force=1 ;;
    esac
    shift
done
tasks="$d/schtasks.tasks"
case "$op" in
    /Create)
        if [ -f "$tasks/$name" ] && [ "$force" -ne 1 ]; then echo "ERROR: the task $name exists and /F was not given" >&2; exit 1; fi
        mkdir -p "$tasks" && printf '%s\n' "$all" >"$tasks/$name" ;;
    /Query)
        if [ -z "$name" ]; then
            for f in "$tasks"/*; do if [ -f "$f" ]; then printf '"%s","N/A","Ready"\n' "\\${f##*/}"; fi; done
            exit 0
        fi
        if [ ! -f "$tasks/$name" ]; then echo "ERROR: The system cannot find the file specified." >&2; exit 1; fi
        cat "$tasks/$name" ;;
    /Delete)
        if [ ! -f "$tasks/$name" ]; then echo "ERROR: The system cannot find the file specified." >&2; exit 1; fi
        rm -f "$tasks/$name" ;;
    *) echo "ERROR: the schtasks stand-in does not know the operation [$op]" >&2; exit 1 ;;
esac
exit 0
EOF
    chmod 755 "$SANDBOX/pathbin/schtasks"
}

# ^ security the stand-in records its arguments and touches only files beside it => no lifecycle test can reach the real launchd
# ^ invariant bootstrap marks the agent of its plist loaded, bootout unloads the agent of its target, print fails with 113 until the agent is loaded
# ^ invariant the flag is launchctl.loaded.<label>, the label from the gui/<uid>/<label> target or the plist basename; an unmodeled subcommand fails loudly
lc_launchctl_standin() {
    # ^ invariant print of a bare domain (gui/<uid>) succeeds unless launchctl.nodomain exists, the SSH-only account of #89
    cat >"$SANDBOX/pathbin/launchctl" <<'EOF' || return 1
#!/bin/sh
d="${0%/*}/.."
printf '%s\n' "$*" >>"$d/launchctl.log"
for kind in fail failonce; do
    if [ -f "$d/launchctl.$kind" ]; then
        want="$(cat "$d/launchctl.$kind")"
        case " $* " in *"$want"*)
            if [ "$kind" = failonce ]; then rm -f "$d/launchctl.failonce"; fi
            echo "Failed: injected launchctl failure" >&2
            exit 1 ;;
        esac
    fi
done
case "$1" in
    print)
        case "$2" in
            gui/*/*) [ -f "$d/launchctl.loaded.${2##*/}" ] || { echo "Could not find service" >&2; exit 113; } ;;
            *) [ ! -f "$d/launchctl.nodomain" ] || { printf 'Bad request.\nCould not find domain for port identifier\n' >&2; exit 113; } ;;
        esac ;;
    bootstrap) l="${3##*/}"; : >"$d/launchctl.loaded.${l%.plist}" ;;
    bootout) rm -f "$d/launchctl.loaded.${2##*/}" ;;
    *) echo "Error: the launchctl stand-in does not know the subcommand [$1]" >&2; exit 1 ;;
esac
exit 0
EOF
    chmod 755 "$SANDBOX/pathbin/launchctl"
}

# ^ security the stand-in records its arguments and reads one file beside it => no lifecycle test can reach the real directory service
# ^ invariant dscl . -read /Users/NAME UserShell prints one UserShell line from dscl.shell and fails as for an unknown record when dscl.shell is absent
# ^ invariant any other call of the stand-in fails loudly
lc_dscl_standin() {
    cat >"$SANDBOX/pathbin/dscl" <<'EOF' || return 1
#!/bin/sh
d="${0%/*}/.."
printf '%s\n' "$*" >>"$d/dscl.log"
if [ "$1" = . ] && [ "$2" = -read ] && [ "$4" = UserShell ]; then
    if [ -f "$d/dscl.shell" ]; then printf 'UserShell: %s\n' "$(cat "$d/dscl.shell")"; exit 0; fi
    echo "<dscl_cmd> DS Error: -14136 (eDSRecordNotFound)" >&2
    exit 56
fi
echo "Error: the dscl stand-in does not know the call [$*]" >&2
exit 1
EOF
    chmod 755 "$SANDBOX/pathbin/dscl"
}

# ^ security these stand-ins log their arguments to $SANDBOX/gitup.log and touch only sandbox files => no lifecycle test runs a real sudo, dnf or restorecon
# ^ invariant sudo runs the given command as the test user; dnf answers from files beside it (dnf.candidate, dnf.repos) and fails loudly on an unmodeled call
lc_gitup_standins() {
    local tool src dir
    cat >"$SANDBOX/pathbin/sudo" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "sudo $*" >>"$d/gitup.log"
if [ -f "$d/sudo.stall" ]; then
    case " $* " in
        *"$(cat "$d/sudo.stall")"*)
            stallskip=0
            if [ -f "$d/sudo.stallskip" ]; then stallskip="$(cat "$d/sudo.stallskip")"; fi
            if [ "$stallskip" -gt 0 ]; then
                echo $((stallskip - 1)) >"$d/sudo.stallskip"
            else
                rm -f "$d/sudo.stall" "$d/sudo.stallskip"
                : >"$d/sudo.stalled"
                exec sleep 30
            fi
            ;;
    esac
fi
if [ -f "$d/sudo.fail" ]; then
    echo "sudo: injected failure" >&2
    exit 1
fi
if [ -f "$d/sudo.failon" ]; then
    case " $* " in
        *"$(cat "$d/sudo.failon")"*)
            skip=0
            if [ -f "$d/sudo.skip" ]; then skip="$(cat "$d/sudo.skip")"; fi
            if [ "$skip" -gt 0 ]; then
                echo $((skip - 1)) >"$d/sudo.skip"
            else
                rm -f "$d/sudo.failon" "$d/sudo.skip"
                echo "sudo: injected one-shot failure" >&2
                exit 1
            fi
            ;;
    esac
fi
if [ "$1" = "--" ]; then shift; fi
exec "$@"
EOF
    cat >"$SANDBOX/pathbin/rpm" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "rpm $*" >>"$d/gitup.log"
# ^ invariant rpm.broken makes every later rpm call fail: the dnf stand-in creates it on its dry run when dnf.flip exists, so a test can change the rpm answer between plan and apply
if [ -f "$d/rpm.broken" ]; then echo "error: rpm database is locked" >&2; exit 1; fi
answer() { if [ -f "$d/$1" ]; then cat "$d/$1"; exit 0; fi; echo "error: the rpm stand-in has no $1" >&2; exit 1; }
case "$*" in
    "-qf --qf %{NAME}\n -- "*) if [ -f "$d/rpm.owner" ]; then cat "$d/rpm.owner"; exit 0; fi; echo "file $5 is not owned by any package" >&2; exit 1 ;;
    "-q --qf %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n git-core") answer rpm.nevra ;;
    "-q --qf %{NAME}\n git-core") answer rpm.nevra ;;
    "-q --qf %{NAME}\n "*) if [ -f "$d/rpm.installed" ] && grep -qx -- "$4" "$d/rpm.installed"; then echo "$4"; exit 0; fi; echo "package $4 is not installed" >&2; exit 1 ;;
    "-ql git-core") answer rpm.files ;;
    "-q --qf %{SOURCERPM}\n git-core") answer rpm.srpm ;;
    "-qa --qf %{NAME} %{SOURCERPM}\n") answer rpm.all ;;
    "-V git-core") if [ -f "$d/rpm.verify" ]; then cat "$d/rpm.verify"; fi; exit 0 ;;
esac
printf '%s\n' "Error: the rpm stand-in does not know the call [$*]" >&2
exit 1
EOF
    cat >"$SANDBOX/pathbin/dnf" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "dnf $*" >>"$d/gitup.log"
case " $* " in *" repoquery "* | *" repolist "*) if [ -t 0 ]; then echo "query-stdin-is-a-terminal" >>"$d/gitup.log"; fi ;; esac
if [ -f "$d/dnf.fail" ]; then
    case " $* " in *"$(cat "$d/dnf.fail")"*) echo "Error: injected dnf failure" >&2; exit 1 ;; esac
fi
repo=""
for a in "$@"; do
    case "$a" in --enablerepo=*) repo="${a#--enablerepo=}" ;; esac
done
case " $* " in
    *" repoquery "*)
        if [ -f "$d/dnf.hang" ] && { [ -z "$repo" ] || [ "$repo" = "$(cat "$d/dnf.hang")" ] || [ "$(cat "$d/dnf.hang")" = "*" ]; }; then exec sleep 60; fi
        if [ -f "$d/dnf.badrepo" ] && { [ -z "$repo" ] || [ "$repo" = "$(cat "$d/dnf.badrepo")" ]; }; then
            printf '%s\n' "Importing GPG key 0xDEADBEEF:" ' Userid     : "Some Vendor"' ' Fingerprint: 0000' ' From       : https://vendor.invalid/key' "Is this ok [y/N]: Operation aborted." >&2
            echo "Error: Failed to download metadata for repo '${repo:-all}': repomd.xml GPG signature verification error: Bad GPG signature" >&2
            exit 1
        fi
        if [ -n "$repo" ] && [ -f "$d/dnf.candidate.$repo" ]; then cat "$d/dnf.candidate.$repo"; exit 0; fi
        if [ -f "$d/dnf.candidate" ]; then cat "$d/dnf.candidate"; fi
        exit 0
        ;;
    *" repolist "*)
        echo "repo id    repo name"
        if [ -f "$d/dnf.repos" ]; then cat "$d/dnf.repos"; else echo baseos; fi
        exit 0
        ;;
    *" --assumeno install "*)
        # ^ invariant the unprivileged dry run: dnf.summary is its output, rc 1 like dnf's "Operation aborted"; no file = dnf 4 refusing a user
        if [ -f "$d/dnf.flip" ]; then : >"$d/rpm.broken"; fi
        if [ -f "$d/dnf.install.hang" ]; then exec sleep 60; fi
        if [ -f "$d/dnf.summary" ]; then cat "$d/dnf.summary"; else echo "Error: This command has to be run with superuser privileges (under the root user on most systems)." >&2; fi
        exit 1
        ;;
    *" install "* | *" upgrade "*)
        # ^ invariant dnf.upgrade_to names the version a package upgrade brings; the git on the sandbox PATH then reports it and runs the real git
        if [ -f "$d/dnf.upgrade_to" ]; then
            printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version %s"; exit 0; fi\nexec %s "$@"\n' "$(cat "$d/dnf.upgrade_to")" "$(cat "$d/real-git")" >"$d/pathbin/git" || exit 1
            chmod 755 "$d/pathbin/git"
        fi
        exit 0
        ;;
esac
printf '%s\n' "Error: the dnf stand-in does not know the call [$*]" >&2
exit 1
EOF
    cat >"$SANDBOX/pathbin/restorecon" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "restorecon $*" >>"$d/gitup.log"
exit 0
EOF
    cat >"$SANDBOX/pathbin/make" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "make $*" >>"$d/gitup.log"
{ echo "PATH=$PATH"; env | cut -d= -f1 | LC_ALL=C sort | tr '\n' ' '; echo; echo "cwd=$(pwd)"; } >>"$d/make.env"
if [ -f "$d/make.hang" ]; then : >"$d/make.started"; exec sleep 60; fi
if [ -f "$d/make.fail" ]; then echo "make: *** injected failure" >&2; exit 2; fi
destdir="" prefix="" cdir="" prev=""
for a in "$@"; do
    case "$a" in DESTDIR=*) destdir="${a#DESTDIR=}" ;; prefix=*) prefix="${a#prefix=}" ;; esac
    if [ "$prev" = -C ]; then cdir="$a"; fi
    prev="$a"
done
if [ -n "$cdir" ]; then
    printf '#!/bin/sh\nexit 0\n' >"$cdir/gsg-make-probe" && chmod 755 "$cdir/gsg-make-probe" || { echo "make: cannot write a program into $cdir" >&2; exit 1; }
    "$cdir/gsg-make-probe" || { echo "make: cannot run a program from $cdir" >&2; exit 126; }
    echo "built-in=$cdir tmpdir=$TMPDIR" >>"$d/make.env"
fi
case " $* " in
    *" install "*)
        ver="$(cat "$d/make.version" 2>/dev/null || echo 2.56.0)"
        b="$destdir$prefix/bin"
        mkdir -p "$b" "$destdir$prefix/libexec/git-core" "$destdir$prefix/share/man/man1" || exit 1
        real="$(cat "$d/real-git")"
        printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version %s"; exit 0; fi\ncase " $* " in *" commit "*) if [ -f "%s/newgit.broken" ]; then exit 0; fi ;; esac\nexec %s "$@"\n' \
            "$ver" "$d" "$real" >"$b/git" || exit 1
        chmod 755 "$b/git" || exit 1
        for s in receive-pack upload-pack upload-archive; do
            printf '#!/bin/sh\nexec %s %s "$@"\n' "$real" "$s" >"$b/git-$s" || exit 1
            chmod 755 "$b/git-$s" || exit 1
        done
        for s in git-shell scalar; do
            printf '#!/bin/sh\nexit 0\n' >"$b/$s" || exit 1
            chmod 755 "$b/$s" || exit 1
        done
        ln -f "$b/git" "$destdir$prefix/libexec/git-core/git" || exit 1
        echo "built by the make stand-in" >"$destdir$prefix/libexec/git-core/git-stand-in-helper"
        echo "man page of the make stand-in" >"$destdir$prefix/share/man/man1/git.1"
        ;;
esac
exit 0
EOF
    cat >"$SANDBOX/pathbin/df" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
for last; do :; done
if [ -f "$d/df.avail.dirs" ]; then
    while read -r kb dir; do
        if [ "$dir" = "$last" ]; then
            echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
            echo "fake 1000000 1 $kb 1% /"
            exit 0
        fi
    done <"$d/df.avail.dirs"
fi
if [ -f "$d/df.avail" ]; then
    echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
    echo "fake 1000000 1 $(cat "$d/df.avail") 1% /"
    exit 0
fi
for real in /usr/bin/df /bin/df; do
    if [ -x "$real" ]; then exec "$real" "$@"; fi
done
exit 1
EOF
    cat >"$SANDBOX/pathbin/ldd" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "ldd $*" >>"$d/gitup.log"
if [ -f "$d/ldd.out" ]; then
    if [ ! -f "$d/ldd.only" ]; then cat "$d/ldd.out"; exit 0; fi
    case "$1" in *"$(cat "$d/ldd.only")"*) cat "$d/ldd.out"; exit 0 ;; esac
fi
echo "	not a dynamic executable" >&2
exit 1
EOF
    lc_apt_standins || return 1
    chmod 755 "$SANDBOX/pathbin/sudo" "$SANDBOX/pathbin/dnf" "$SANDBOX/pathbin/restorecon" "$SANDBOX/pathbin/make" "$SANDBOX/pathbin/df" "$SANDBOX/pathbin/ldd" "$SANDBOX/pathbin/rpm" || return 1
    # ^ why exec wrappers, not symlinks or copies; gitup_system_bin wants a regular file owned by the test user, and macOS kills a copied system binary
    # ^ why TEST_BASE_PATH, not /usr/bin; on macOS the GNU directory comes first, and the install needs GNU mv -T
    local -a base_dirs
    IFS=: read -r -a base_dirs <<<"$TEST_BASE_PATH"
    for tool in cp rm mv mkdir install ln rmdir touch env; do
        src=""
        for dir in "${base_dirs[@]}"; do
            if [ -x "$dir/$tool" ]; then
                src="$dir/$tool"
                break
            fi
        done
        if [ -z "$src" ]; then
            printf 'lc_gitup_standins: no %s on TEST_BASE_PATH (%s)\n' "$tool" "$TEST_BASE_PATH" >&2
            return 1
        fi
        printf '#!/bin/sh\nexec %s "$@"\n' "$src" >"$SANDBOX/pathbin/$tool" || return 1
        chmod 755 "$SANDBOX/pathbin/$tool" || return 1
    done
    printf '%s' "$GIT" >"$SANDBOX/real-git"
}

# ^ invariant the fake uname answers these; lc_platform builds the fixture rows for the same platform the CLI will ask about
LC_FAKE_OS="" LC_FAKE_ARCH=""
# ^ invariant the suffix of a tool file under test; lc_begin sets it per platform, a faked uname clears it
LC_EXE=""

# ^ security the stand-in only links files inside $SANDBOX/brewprefix => no lifecycle test can run a real brew install
# ^ invariant brew.map lines are formula|path under the prefix|source; install links what it is given, brew.fail fails it, brew.nopopulate makes it do nothing
# ^ invariant an unmapped formula or an unknown subcommand fails loudly => a test never passes on a call the stand-in cannot answer
lc_brew_standin() {
    cat >"$SANDBOX/pathbin/brew" <<'EOF' || return 1
#!/bin/sh
d="$(cd "${0%/*}/.." && pwd -P)" || exit 1
printf '%s\n' "$*" >>"$d/brew.log"
case "$1" in
    --prefix)
        echo "$d/brewprefix"
        exit 0
        ;;
    install)
        fail_install=0
        if [ -f "$d/brew.fail" ]; then fail_install=1; fi
        if [ -f "$d/brew.failon" ]; then
            case " $* " in *"$(cat "$d/brew.failon")"*) fail_install=1 ;; esac
        fi
        if [ "$fail_install" -eq 1 ]; then
            echo "Error: injected brew failure" >&2
            exit 1
        fi
        shift
        if [ -f "$d/brew.nopopulate" ]; then exit 0; fi
        for f in "$@"; do
            found=0
            while IFS='|' read -r formula dest src; do
                [ "$formula" = "$f" ] || continue
                found=1
                if [ -d "$src" ]; then
                    mkdir -p "$d/brewprefix/$dest" || exit 1
                    for entry in "$src"/*; do
                        case "${entry##*/}" in uname) continue ;; esac
                        ln -sfn "$entry" "$d/brewprefix/$dest/" || exit 1
                    done
                    continue
                fi
                mkdir -p "$d/brewprefix/$(dirname "$dest")" && ln -sfn "$src" "$d/brewprefix/$dest" || exit 1
            done <"$d/brew.map"
            if [ "$found" -eq 0 ]; then
                echo "Error: no brew.map entry for $f" >&2
                exit 1
            fi
        done
        exit 0
        ;;
    upgrade)
        fail_upgrade=0
        if [ -f "$d/brew.fail" ]; then fail_upgrade=1; fi
        if [ -f "$d/brew.failon" ]; then
            case " $* " in *"$(cat "$d/brew.failon")"*) fail_upgrade=1 ;; esac
        fi
        if [ "$fail_upgrade" -eq 1 ]; then
            echo "Error: injected brew failure" >&2
            exit 1
        fi
        if [ -f "$d/brew.upgrade_src" ]; then ln -sfn "$(cat "$d/brew.upgrade_src")" "$d/brewprefix/bin/git" || exit 1; fi
        exit 0
        ;;
esac
echo "Error: the brew stand-in does not know the subcommand [$1]" >&2
exit 1
EOF
    chmod 755 "$SANDBOX/pathbin/brew" || return 1
    lc_brew_map
}

# ^ external macOS keeps GNU coreutils in one gnubin directory, Linux has them on PATH already; the fake prefix links only what the tests need
lc_brew_map() {
    {
        if [ "$TEST_OS" = Darwin ]; then
            printf '%s\n' "bash|bin/bash|$TEST_BASH" "coreutils|opt/coreutils/libexec/gnubin|$TEST_GNUBIN"
        else
            printf '%s\n' "bash|bin/bash|$BASH" "coreutils|opt/coreutils/libexec/gnubin/timeout|$TEST_TIMEOUT"
        fi
        printf '%s\n' "util-linux|opt/util-linux/bin/setsid|${TEST_SETSID:-$TEST_TRUE}" "jq|bin/jq|$TEST_JQ"
    } >"$SANDBOX/brew.map"
}

lc_brew_reset() { rm -rf -- "$SANDBOX/brewprefix" "$SANDBOX/brew.log" "$SANDBOX/brew.fail" "$SANDBOX/brew.failon" "$SANDBOX/brew.nopopulate" "$SANDBOX/brew.upgrade_src" && mkdir -p -- "$SANDBOX/brewprefix"; }

# ^ invariant populates the fake prefix with the given formulae and leaves brew.log absent; a test sees only the calls install makes
lc_brew_have() {
    "$SANDBOX/pathbin/brew" install "$@" || return 1
    rm -f -- "$SANDBOX/brew.log"
}

# ^ coupled lc_platform reads LC_FAKE_OS and LC_FAKE_ARCH; the CLI reads the same answers through the fake uname on PATH
# ^ invariant the fake answers -s and -m only and fails loudly on anything else; its two values are plain words, they are written into a script
lc_fake_uname() {
    LC_EXE=""
    if [[ ! $1 =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || [[ ! $2 =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        printf 'lc_fake_uname: [%s] [%s] are not plain words\n' "$1" "$2" >&2
        return 1
    fi
    LC_FAKE_OS="$1" LC_FAKE_ARCH="$2"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\ncase "$1" in\n    -s) echo %s ;;\n    -m) echo %s ;;\n    *) echo "Error: the uname stand-in does not know [$*]" >&2; exit 1 ;;\nesac\n' \
        "$1" "$2" >"$SANDBOX/pathbin/uname" || return 1
    chmod 755 "$SANDBOX/pathbin/uname"
}

lc_real_uname() {
    LC_FAKE_OS="" LC_FAKE_ARCH=""
    rm -f -- "$SANDBOX/pathbin/uname"
}

# ^ external on a Mac these run against the real uname (lc_begin installed a fake Linux one, lc_real_uname removes it); elsewhere a fake uname says Darwin
as_macos() {
    if [ "$TEST_OS" = Darwin ]; then lc_real_uname; else lc_fake_uname Darwin arm64; fi
}

# ^ invariant lc_mac_begin [SHELL] = a scratch macOS with fixtures whose dscl names SHELL (default /bin/zsh) as the login shell; PATH tests start here
lc_mac_begin() {
    lc_begin && as_macos && lc_make_fixtures && lc_use_fixtures || return 1
    printf '%s\n' "${1:-/bin/zsh}" >"$SANDBOX/dscl.shell"
}

lc_begin() {
    LC_HOME="$SANDBOX/home"
    LC_BIN="$LC_HOME/.local/bin"
    LC_FIX="$SANDBOX/fixtures"
    LC_DATA="$SANDBOX/xdg/data/git-secret-guard"
    LC_STATE="$SANDBOX/xdg/state/git-secret-guard"
    LC_FAKE_OS="" LC_FAKE_ARCH="" LC_EXE=""
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then LC_EXE=.exe; fi
    rm -rf -- "$LC_HOME" "$SANDBOX/xdg" "$SANDBOX/pathbin" "$LC_FIX" "$SANDBOX/systemctl.log" "$SANDBOX/systemctl.fail" \
        "$SANDBOX/schtasks.log" "$SANDBOX/schtasks.fail" "$SANDBOX/schtasks.tasks" \
        "$SANDBOX/launchctl.log" "$SANDBOX/launchctl.fail" "$SANDBOX/launchctl.failonce" "$SANDBOX/launchctl.nodomain" "$SANDBOX"/launchctl.loaded.* "$SANDBOX/brew.map" "$SANDBOX/dscl.log" "$SANDBOX/dscl.shell" \
        "$SANDBOX"/gitup.log "$SANDBOX"/sudo.fail "$SANDBOX"/dnf.* "$SANDBOX"/make.* "$SANDBOX"/rpm.* "$SANDBOX"/sudo.failon "$SANDBOX"/sudo.skip "$SANDBOX"/newgit.* "$SANDBOX"/df.avail "$SANDBOX"/df.avail.dirs "$SANDBOX"/ldd.out "$SANDBOX"/apt.* "$SANDBOX/root" "$SANDBOX/os-release" || return 1
    mkdir -p -- "$LC_HOME" "$SANDBOX/xdg/data" "$SANDBOX/xdg/state" "$SANDBOX/pathbin" || return 1
    lc_brew_reset || return 1
    lc_systemctl_standin || return 1
    lc_schtasks_standin || return 1
    lc_launchctl_standin || return 1
    lc_dscl_standin || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then winpath_standin_create || return 1; fi
    lc_brew_standin || return 1
    lc_gitup_standins || return 1
    # ^ why a neutral distribution by default, not the host's; on Rocky the real os-release would route every old-git test into the RPM upgrade offer
    printf 'ID=gsgtestos\n' >"$SANDBOX/os-release" || return 1
    lc_brew_have bash coreutils util-linux jq || return 1
    # ^ why the Linux flow by default on a Mac, not the real Darwin one; tests/platform/test_macos.sh opts into Darwin with lc_real_uname
    if [ "$TEST_OS" = Darwin ]; then lc_fake_uname Linux "$(uname -m)" || return 1; fi
    : >"$SANDBOX/gitconfig" || return 1
    EXTRA_ENV=()
    # ^ invariant gitx commits keep the scanner-only fixture; LC_ENV selects the separate install state for CLI and gitreal calls
    sandbox_llm_off "$SANDBOX/xdg/hook-state" || return 1
    TEST_GIT_ENV=(XDG_STATE_HOME="$SANDBOX/xdg/hook-state")
    LC_ENV=("${GSG_ENV[@]}" PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"
        XDG_DATA_HOME="$SANDBOX/xdg/data" XDG_STATE_HOME="$SANDBOX/xdg/state")
    # ^ why the two Linux overrides off Windows only, not everywhere; the windows module announces any override it finds and neither changes anything there
    # ^ why GSG_GITUP_ROOT in the sandbox by default, not the host's /usr; a host with Desktop adds a WARNING to status, and set_env wins later
    # ^ coupled the root stays off on Windows too; gitup_windows_sysdir reads GSG_GITUP_ROOT there; GSG_WINPATH_ROOT comes with GSG_ENV (sandbox_winpath_seam)
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then LC_ENV+=(GSG_OS_RELEASE="$SANDBOX/os-release" GSG_GITUP_BUILD_PATH="$SANDBOX/pathbin" GSG_GITUP_ROOT="$SANDBOX/root"); fi
    gitx config --global user.name "Test User" || return 1
    gitx config --global user.email "test@example.invalid" || return 1
    gitx config --global commit.gpgsign false || return 1
    gitx config --global init.defaultBranch main || return 1
}

# ^ external on Windows JQ_BIN is the wrapper in the share dir adding -b; elsewhere the jq on PATH
lc_expected_jq() {
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then printf '%s' "$LC_DATA/jq"; else env -i HOME="$SANDBOX/home" PATH="$SANDBOX/pathbin:$TEST_BASE_PATH" bash -c 'type -P jq' </dev/null; fi
}

# ^ order seed the installed hook state after a successful install; failure and pre-install cases observe an untouched state directory
# ^ why the seed leaves before each install, not stays; install turns a machine-wide enabled=0 back on and reports it (#148)
gsg() {
    local seeded=0
    if [ "${1:-}" = install ] && [ "${LC_KEEP_LLM_DEFAULT:-0}" -eq 0 ] && [ -f "$LC_STATE/llm-scan" ] && [ "$(<"$LC_STATE/llm-scan")" = enabled=0 ]; then
        rm -f -- "$LC_STATE/llm-scan" || fail "could not lift the installed LLM settings fixture"
        seeded=1
    fi
    run_cap env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$GSG_PROJECT/bin/git-secret-guard" "$@"
    if [ "${1:-}" = install ] && [ "${LC_KEEP_LLM_DEFAULT:-0}" -eq 0 ] && { [ "$seeded" -eq 1 ] || { [ "$RC" -eq 0 ] && [ -f "$LC_STATE/state" ]; }; } &&
        [ ! -e "$LC_STATE/llm-scan" ] && [ ! -L "$LC_STATE/llm-scan" ]; then
        sandbox_llm_off "${LC_STATE%/*}" || fail "could not seed the installed LLM settings fixture"
    fi
}

# ^ external the first git on the lifecycle PATH is the one install records in the timer unit; RHEL keeps it in /usr/local/bin, an Ubuntu PPA git is in /usr/bin
lc_first_git_dir() {
    local g
    g="$(env -i HOME="$SANDBOX/home" PATH="$SANDBOX/pathbin:$TEST_BASE_PATH" bash -c 'type -P git' </dev/null)" || return 1
    printf '%s' "${g%/*}"
}

state_value() {
    [ -f "$LC_STATE/state" ] || return 1
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$LC_STATE/state"
}

lc_platform() {
    (
        source "$GSG_PROJECT/lib/core/common.sh" && source "$GSG_PROJECT/lib/install/tools.sh" \
            && tools_platform_key "$1" "${LC_FAKE_OS:-$(uname -s)}" "${LC_FAKE_ARCH:-$(uname -m)}"
    )
}

# ^ invariant prints the fifth column of the product lock for a tool and platform key, "" when the row has none
lc_lock_binary_sha() {
    (
        source "$GSG_PROJECT/lib/core/common.sh" && source "$GSG_PROJECT/lib/install/tools.sh" \
            && tools_lock_binary_sha "$GSG_PROJECT/tools.lock" "$1" "$2"
    )
}

# ^ invariant lc_hook_command SHARE_DIR prints the command install writes for the share, from the production function
# ^ external a Mac records Homebrew's bash, others the first bash on the lifecycle PATH (a .exe on Windows)
lc_hook_command() {
    local b="${2:-}"
    if [ -z "$b" ]; then b="$(lc_recorded_bash)" || return 1; fi
    # ^ why the fake uname directory first, not the plain PATH; install ran with it, and on Windows the real uname adds cygpath -m to the text
    # shellcheck disable=SC2016
    env PATH="$SANDBOX/pathbin:$PATH" bash -c 'source "$1/lib/core/common.sh" && hook_command_text "$2" "$3"' _ "$GSG_PROJECT" "$1" "$b"
}

# ^ invariant prints the bash an install under the lifecycle PATH records, as the settings hold it (POSIX form, .exe on Git for Windows)
lc_recorded_bash() {
    local b
    # shellcheck disable=SC2016
    b="${TEST_BASH:-$(env -i PATH="$SANDBOX/pathbin:$TEST_BASE_PATH" bash -c 'printf %s "$BASH"' </dev/null)}" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ] && [ -f "$b.exe" ]; then b="$b.exe"; fi
    printf '%s' "$b"
}

lc_asset_name() { (source "$GSG_PROJECT/lib/core/common.sh" && source "$GSG_PROJECT/lib/install/tools.sh" && tools_tarball_name "$@"); }

# ^ security the fakes print the version and nothing else => a passing test never needed the real tool
# ^ invariant LC_BINSHA=1 adds the SHA-256 of the fake binary as the fifth lock column; without it the rows have four fields, as before
lc_make_fixtures() {
    local tv="${1:-3.99.2}" gv="${2:-1.9.0}" tool ver plat dir tar sha bin bsha
    mkdir -p -- "$LC_FIX/src" || return 1
    : >"$LC_FIX/fixture.lock" || return 1
    for tool in trufflehog betterleaks; do
        ver="$tv"
        if [ "$tool" = betterleaks ]; then ver="$gv"; fi
        plat="$(lc_platform "$tool")" || return 1
        dir="$LC_FIX/src/$tool"
        bin="$tool"
        if [ "$TEST_IS_WINDOWS" -eq 1 ] && [ -z "$LC_FAKE_OS" ]; then bin="$tool.exe"; fi
        mkdir -p -- "$dir" || return 1
        if [ "$tool" = betterleaks ]; then
            printf '#!/bin/sh\necho "betterleaks version %s"\n' "$ver" >"$dir/$bin" || return 1
        else
            printf '#!/bin/sh\necho "trufflehog %s"\n' "$ver" >"$dir/$bin" || return 1
        fi
        chmod 755 "$dir/$bin" || return 1
        printf 'licence text\n' >"$dir/LICENSE" || return 1
        printf 'readme text\n' >"$dir/README.md" || return 1
        tar="$LC_FIX/$(lc_asset_name "$tool" "$ver" "$plat")"
        # ^ external the betterleaks Windows asset is a .zip; only the System32 bsdtar writes one, GNU tar cannot
        if [[ $tar == *.zip ]]; then
            "$TEST_SYSTEM32/tar.exe" -a -cf "$(cygpath -m "$tar")" -C "$(cygpath -m "$dir")" "$bin" LICENSE README.md || return 1
        else
            tar -czf "$tar" -C "$dir" "$bin" LICENSE README.md || return 1
        fi
        sha="$(sha256sum -- "$tar" | cut -d' ' -f1)" || return 1
        bsha=""
        if [ "${LC_BINSHA:-0}" -eq 1 ]; then bsha=" $(sha256sum -- "$dir/$bin" | cut -d' ' -f1)" || return 1; fi
        printf '%s %s %s %s%s\n' "$tool" "$ver" "$plat" "$sha" "$bsha" >>"$LC_FIX/fixture.lock" || return 1
    done
}

# ^ invariant prints the share files with hashes, the state, the global git config and the tool files with hashes; equal output = nothing changed
au_share_state() {
    (cd -- "$LC_DATA" && find . -type f -exec sha256sum {} + | LC_ALL=C sort) || return 1
    cat -- "$LC_STATE/state" || return 1
    cat -- "$SANDBOX/gitconfig" || return 1
    (cd -- "$LC_BIN" && find . -type f -exec sha256sum {} + | LC_ALL=C sort)
}

# ^ invariant lc_path_without NAME... => PATH = LC_PATH_WITHOUT = $SANDBOX/pathfarm-$1 (stand-ins) + TEST_BASE_PATH, a dir holding a NAME as a farm without
# ^ perf only a dir holding a NAME is linked, once per -ef dir; on Windows each ln -s writes a file (System32 = ~4,000, #172)
lc_path_without() {
    local farm="$SANDBOX/pathfarm-$1" trims="$SANDBOX/pathtrim-$1" wanted=" $* " d i j name trim held rc
    local -a dirs=() farm_src=() farm_dst=()
    rm -rf -- "$farm" "$trims" || return 1
    mkdir -p -- "$farm" "$trims" || return 1
    for name in systemctl schtasks launchctl dscl brew uname git sudo dnf restorecon make df ldd rpm apt-get apt-cache add-apt-repository gpg; do
        if [[ $wanted == *" $name "* ]] || [ ! -e "$SANDBOX/pathbin/$name" ]; then continue; fi
        ln -s -- "$SANDBOX/pathbin/$name" "$farm/$name" || return 1
    done
    LC_PATH_WITHOUT="$farm"
    IFS=: read -r -a dirs <<<"$TEST_BASE_PATH"
    for ((i = 0; i < ${#dirs[@]}; i++)); do
        d="${dirs[$i]}" trim="" held=0
        # ^ external MSYS -e dir/git is true for dir/git.exe; the farm drops both names
        for name; do
            if [ -e "$d/$name" ] || [ -L "$d/$name" ]; then held=1; fi
        done
        if [ "$held" -eq 0 ]; then
            LC_PATH_WITHOUT+=":$d"
            continue
        fi
        for ((j = 0; j < ${#farm_src[@]}; j++)); do
            if [ "$d" -ef "${farm_src[$j]}" ]; then trim="${farm_dst[$j]}" && break; fi
        done
        if [ -z "$trim" ]; then
            trim="$trims/$i"
            mkdir -- "$trim" && ln -s -- "$d"/* "$trim/" || return 1
            for name; do rm -f -- "$trim/$name" "$trim/$name.exe" || return 1; done
            farm_src+=("$d") farm_dst+=("$trim")
        fi
        LC_PATH_WITHOUT+=":$trim"
    done
    # ^ invariant only status 1 = every NAME absent; bash runs by path => a PATH without bash cannot pass as absent
    # shellcheck disable=SC2016 # the child shell expands its own "$@"
    env -i PATH="$LC_PATH_WITHOUT" "$BASH" -c 'for n; do type -P -- "$n" && exit 0; done; exit 1' _ "$@" </dev/null >/dev/null
    rc=$?
    if [ "$rc" -ne 1 ]; then
        printf 'lc_path_without: %s not provably absent from %s (status %s)\n' "$*" "$LC_PATH_WITHOUT" "$rc" >&2
        return 1
    fi
    set_env PATH="$LC_PATH_WITHOUT"
}

# ^ invariant lc_standin NAME BODY puts a stand-in for command NAME first on the install's PATH; BODY runs before the real NAME gets the arguments
# ^ invariant lc_standin NAME BODY after = the real NAME first, BODY after it, the exit status is the real one
lc_standin() {
    local real
    real="$(env -i PATH="$TEST_BASE_PATH" bash -c "type -P $1" </dev/null)" || return 1
    lc_path_without "$1" || return 1
    if [ "${3:-}" = after ]; then
        printf "#!/bin/sh\n%q \"\$@\"\nrc=\$?\n%s\nexit \"\$rc\"\n" "$real" "$2" >"$SANDBOX/pathfarm-$1/$1" || return 1
    else
        printf "#!/bin/sh\n%s\nexec %q \"\$@\"\n" "$2" "$real" >"$SANDBOX/pathfarm-$1/$1" || return 1
    fi
    chmod 755 "$SANDBOX/pathfarm-$1/$1"
}

# ^ coupled lc_begin:LC_ENV PATH; lc_path_reset drops a stand-in farm => the steps after it run with the plain lifecycle PATH
lc_path_reset() { set_env PATH="$SANDBOX/pathbin:$TEST_BASE_PATH"; }

# ^ invariant lc_wait_until SECONDS CMD... polls CMD every tenth of a second; rc 1 = it still failed after SECONDS
lc_wait_until() {
    local i limit=$(($1 * 10))
    shift
    for ((i = 0; i < limit; i++)); do
        if "$@"; then return 0; fi
        sleep 0.1
    done
    return 1
}

# ^ why the state from ps, not kill -0; a child ended and not yet waited for is a zombie and still answers kill -0
lc_gone() {
    local state
    state="$(ps -o stat= -p "$1" 2>/dev/null)" || return 0
    state="${state//[[:space:]]/}"
    [ -z "$state" ] || [ "${state:0:1}" = Z ]
}

lc_seed_real_tools() {
    mkdir -p -- "$LC_BIN" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        cp -- "$REAL_TRUFFLEHOG" "$REAL_BETTERLEAKS" "$LC_BIN/" || return 1
        return 0
    fi
    ln -s "$REAL_TRUFFLEHOG" "$LC_BIN/trufflehog$LC_EXE" || return 1
    ln -s "$REAL_BETTERLEAKS" "$LC_BIN/betterleaks$LC_EXE" || return 1
}

lc_fake_git() {
    printf '#!/bin/sh\necho "git version %s"\n' "$1" >"$SANDBOX/pathbin/git" || return 1
    chmod 755 "$SANDBOX/pathbin/git"
}

# ^ security HOME and XDG_CONFIG_HOME stay inside the sandbox => git's real global lookup runs against scratch files, never ~/.gitconfig
lc_real_lookup() {
    local e
    local -a keep=()
    for e in "${LC_ENV[@]}"; do
        case "$e" in GIT_CONFIG_GLOBAL=*) ;; *) keep+=("$e") ;; esac
    done
    LC_ENV=("${keep[@]}" XDG_CONFIG_HOME="$LC_HOME/.config")
    mkdir -p -- "$LC_HOME/.config/git"
}

gitreal() { env -i "${LC_ENV[@]}" "${EXTRA_ENV[@]}" "$GIT" "$@"; }

# ^ security the wrapper execs the absolute $GIT after the injected failure => nothing else about git changes
lc_git_wrapper() {
    printf '#!/bin/sh\nif %s; then echo "fatal: injected failure" >&2; exit 1; fi\nexec %s "$@"\n' "$1" "$GIT" >"$SANDBOX/pathbin/git" || return 1
    chmod 755 "$SANDBOX/pathbin/git"
}

# ^ invariant lc_file_url DIR prints a file URL native curl can open; on Windows DIR goes through cygpath -m, an MSYS path such as /c/dir is not readable there
lc_file_url() { if [ "$TEST_IS_WINDOWS" -eq 1 ]; then printf 'file:///%s' "$(cygpath -m "$1")"; else printf 'file://%s' "$1"; fi; }
lc_fixture_url() { lc_file_url "$LC_FIX"; }
lc_use_fixtures() { set_env GSG_TOOLS_BASE_URL="$(lc_fixture_url)" GSG_TOOLS_LOCK="$LC_FIX/fixture.lock"; }

# ^ invariant lc_betterleaks_file FILE copies FILE over the betterleaks fixture, packs it again and fixes its lock row (after lc_make_fixtures)
# ^ why a file the test wrote, not a string; $(...) drops the NUL bytes of a binary fixture
lc_betterleaks_file() {
    local plat tar sha
    cp -- "$1" "$LC_FIX/src/betterleaks/betterleaks" || return 1
    plat="$(lc_platform betterleaks)" || return 1
    tar="$LC_FIX/$(lc_asset_name betterleaks 1.9.0 "$plat")"
    tar -czf "$tar" -C "$LC_FIX/src/betterleaks" betterleaks LICENSE README.md || return 1
    sha="$(sha256sum -- "$tar")" && sha="${sha%% *}" && [ -n "$sha" ] || return 1
    sed -i "s/^betterleaks 1.9.0 $plat .*/betterleaks 1.9.0 $plat $sha/" "$LC_FIX/fixture.lock"
}

# ^ invariant the template holds home, xdg and the global config, what install changes, plus fixtures (a restored copy needs GSG_TOOLS_* back)
LC_TEMPLATE_ITEMS=(home xdg gitconfig fixtures)
LC_TEMPLATE_NAME=lc-install-template

# ^ invariant prints the path and the checksum of everything in the sandbox outside the template items, the template and the runner's own files
# ^ why the harness files are left out, not listed; run_file_tests writes .fails .testout .skip and run_cap writes .out .err during a test
lc_outside_listing() {
    local e name names sums
    local -a entries=()
    for e in "$SANDBOX"/* "$SANDBOX"/.[!.]*; do
        if [ ! -e "$e" ] && [ ! -L "$e" ]; then continue; fi
        name="${e##*/}"
        case " ${LC_TEMPLATE_ITEMS[*]} $LC_TEMPLATE_NAME $LC_TEMPLATE_NAME.part .fails .testout .skip .out .err " in *" $name "*) continue ;; esac
        entries+=("$e")
    done
    if [ "${#entries[@]}" -eq 0 ]; then return 0; fi
    # ^ why a variable each, not a pipe to sort; a pipe hides the exit status of find and cksum, a broken listing must fail the caller
    names="$(find "${entries[@]}")" || return 1
    sums="$(find "${entries[@]}" -type f -exec cksum {} +)" || return 1
    printf '%s\n' "$names" | LC_ALL=C sort || return 1
    printf '%s\n' "$sums" | LC_ALL=C sort
}

# ^ invariant lc_template_save NAME ITEM... copies the sandbox items into $SANDBOX/NAME through a .part dir and one mv => a template is whole or absent
# ^ invariant lc_template_restore NAME ITEM... replaces each sandbox item by its template copy; both fail with a message and return 1
# ^ security an empty name or item, or one with a slash, fails before any rm => no call can remove the sandbox itself
lc_template_args_ok() {
    local arg
    if [ "$#" -lt 2 ]; then fail "template helper: a name and at least one item are needed"; return 1; fi
    for arg in "$@"; do
        case "$arg" in "" | */* | . | ..) fail "template helper: [$arg] is not a plain name"; return 1 ;; esac
    done
}

# ^ why save clears an older template first, not only its .part; the autoupdate template is rebuilt in place
lc_template_save() {
    local tpl="$SANDBOX/$1" item
    lc_template_args_ok "$@" || return 1
    shift
    { rm -rf -- "${tpl:?}" "${tpl:?}.part" && mkdir -p -- "$tpl.part"; } || { fail "save the install: template dir"; return 1; }
    for item in "$@"; do cp -a -- "$SANDBOX/$item" "$tpl.part/" || { fail "save the install ($item)"; return 1; }; done
    mv -- "$tpl.part" "$tpl" || { fail "save the install (mv)"; return 1; }
}

lc_template_restore() {
    local tpl="$SANDBOX/$1" item
    lc_template_args_ok "$@" || return 1
    shift
    for item in "$@"; do { rm -rf -- "${SANDBOX:?}/$item" && cp -a -- "$tpl/$item" "$SANDBOX/"; } || { fail "restore the saved install ($item)"; return 1; }; done
}

# ^ invariant fresh_install leaves a healthy install; the first call per file installs for real and saves a copy, later calls restore it after lc_begin
# ^ why a copy on disk at the same paths, not shell state; each test runs in its own subshell and the install records absolute paths under the fixed SANDBOX
# ^ invariant the first call fails when install changed anything outside the template items; a stand-in log written by install shows here, never as a stale copy
fresh_install() {
    local tpl="$SANDBOX/$LC_TEMPLATE_NAME" before after
    lc_begin || { fail "fresh_install: lc_begin"; return 1; }
    if [ ! -d "$tpl" ]; then
        { lc_make_fixtures && lc_use_fixtures; } || { fail "fresh_install: fixtures"; return 1; }
        before="$(lc_outside_listing)" || { fail "fresh_install: listing before install"; return 1; }
        gsg install
        assert_rc 0 "install" || return 1
        after="$(lc_outside_listing)" || { fail "fresh_install: listing after install"; return 1; }
        if [ "$after" != "$before" ]; then
            fail "install changed the sandbox outside the template items (${LC_TEMPLATE_ITEMS[*]}); add the entry to LC_TEMPLATE_ITEMS: $(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | tr '\n' ' ')"
            return 1
        fi
        lc_template_save "$LC_TEMPLATE_NAME" "${LC_TEMPLATE_ITEMS[@]}" || return 1
        return 0
    fi
    lc_template_restore "$LC_TEMPLATE_NAME" "${LC_TEMPLATE_ITEMS[@]}" || return 1
    lc_use_fixtures || { fail "fresh_install: fixtures"; return 1; }
}
