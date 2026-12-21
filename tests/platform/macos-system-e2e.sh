#!/usr/bin/env bash
set -u
set -o pipefail

# ^ invariant macos-system-e2e.sh --logs DIR; real install --system of #189 as root, enrolment to teardown; exit 0 = all passed, 1 = a FAIL, 2 = refused
# ^ security disposable machines or the baseline-checked manual run only; it makes two accounts, a sandbox release key and a local CA, and undoes all of them
# ^ security the sandbox key signs only a throwaway repository under WORK; the project key, the checkout's .git and any remote are never used

LABEL=com.lightspeeddms.git-secret-guard.system-update
PLIST="/Library/LaunchDaemons/$LABEL.plist"
SYS_VAR=/private/var/db/git-secret-guard
SYS_OPT=/opt/git-secret-guard
SRC_PARENT=/opt/gsg-ci-src
SRC="$SRC_PARENT/git-secret-guard"
ACCT_NAMES=(gsgcione gsgcitwo)
UID_FIRST=601
UID_LAST=699
KICK_POLLS=150
PORT_POLLS=50
SERVER_POLLS=25
EXCERPT_MAX=300
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
CHECKOUT="${HERE%/tests/platform}"
LOGS="" PREFIX="" OWNER="" CFG="" CFG_OWNER="" CFG_KEPT="" INSTALLED=0 INSTALL_TRIED=0 REPLY_TAKEN="" MADE=() SRC_MADE=0
WORK="" SERVER_PID="" CA_FILE="" CA_KEPT="" ORIGIN="" V1="" V2="" OPT_REF=""

say() { printf 'macos-system-e2e.sh: %s\n' "$1" >&2; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --logs) [ "$#" -ge 2 ] || { say "--logs needs a folder"; exit 2; }; LOGS="$2"; shift 2 ;;
        *) say "unknown argument [$1]"; exit 2 ;;
    esac
done
if [ "$(uname -s)" != Darwin ]; then say "macOS only (the Linux run is tests/run.sh plus the Rocky VM table)"; exit 2; fi
if [ "$EUID" -ne 0 ]; then say "must run as root (sudo)"; exit 2; fi
if [ -z "$LOGS" ]; then say "--logs DIR is required"; exit 2; fi
mkdir -p -- "$LOGS" || exit 2
umask 022

# shellcheck source=tests/platform/autoupdate-e2e-lib.sh
source "$HERE/autoupdate-e2e-lib.sh" || exit 2
# ^ coupled tests/support/release_key.sh reads SANDBOX, TEST_IS_WINDOWS, RK_KEYGEN and gitx; set below, before any rk_* call
# shellcheck source=tests/support/release_key.sh
source "$CHECKOUT/tests/support/release_key.sh" || exit 2
TEST_IS_WINDOWS=0
RK_KEYGEN=/usr/bin/ssh-keygen

# ^ security built from fragments at run time and never printed => no credential-looking literal; see tests/support/lib.sh:fake_aws_key
fake_key() { printf '%s%s' "AKI""A" "Q7XK2MWB4HZ5NR3T"; }
# ^ see tests/support/lib.sh:fake_github_token; the same value, the project rule for fixtures
fake_token() { printf '%s%s' "ghp""_" "aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6"; }

# ^ invariant gitx = Homebrew git for the sandbox repositories; no system config => the installed hook never scans the sandbox's own commits
gitx() { env -i HOME="$WORK/home" PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 "$PREFIX/bin/git" -c user.name=gsg-ci -c user.email=gsg-ci@example.invalid "$@"; }

# ^ invariant cli CMD... runs the root-owned source the documented way (cd /, env -i, the SIP /bin/bash)
cli() { (cd / && env -i /bin/bash "$SRC/bin/git-secret-guard" "$@"); }

# ^ invariant gen_cli CMD... runs the live generation's CLI, the one status-after names; the source CLI gets generation-changed (#189 T1)
gen_cli() {
    local c
    c="$(sed -n 's/^ *info *CLI: //p' "$LOGS/status-after.out" | head -n 1)"
    case "$c" in
        "$SYS_OPT"/releases/*/share/bin/git-secret-guard) ;;
        *) printf 'status-after.out names no generation CLI: [%s]\n' "$c" >&2 && return 2 ;;
    esac
    (cd / && env -i /bin/bash "$c" "$@")
}

# ^ invariant as_acct_path NAME PATH CMD... runs CMD as the account with only HOME, PATH and LANG (sudo as root asks for no password)
as_acct_path() {
    local n="$1" p="$2"
    shift 2
    /usr/bin/sudo -n -u "$n" -- /usr/bin/env -i HOME="/Users/$n" PATH="$p" LANG=en_US.UTF-8 "$@"
}

# ^ invariant as_acct NAME CMD... = the minimal GUI PATH (AC1, no Homebrew); the commits and the write probes
as_acct() { as_acct_path "$1" /usr/bin:/bin:/usr/sbin:/sbin "${@:2}"; }

# ^ why the terminal PATH (brew shellenv), not the GUI one; a non-root CLI finds the Homebrew bash only through brew on PATH (review R2-1)
acct_cli() { (cd / && as_acct_path "$1" "$PREFIX/bin:/usr/bin:/bin:/usr/sbin:/sbin" /bin/bash "$SRC/bin/git-secret-guard" "${@:2}"); }

# ^ invariant agit NAME REPO ARGS... = Homebrew git as the account in REPO with a fixed identity
agit() {
    local n="$1" r="$2"
    shift 2
    as_acct "$n" "$PREFIX/bin/git" -C "$r" -c user.name=gsg-ci -c user.email=gsg-ci@example.invalid "$@"
}

# ^ invariant free_uid sets REPLY = the first uid in UID_FIRST..UID_LAST no local record uses nor REPLY_TAKEN names
free_uid() {
    local u used
    used=" $(dscl . -list /Users UniqueID | awk '{print $2}' | tr '\n' ' ') $REPLY_TAKEN "
    for ((u = UID_FIRST; u <= UID_LAST; u++)); do
        if [[ $used != *" $u "* ]]; then REPLY="$u"; return 0; fi
    done
    return 1
}

# ^ invariant make_acct NAME makes a local standard account (gid 20, home /Users/NAME, no password); an existing record refuses, never reused
make_acct() {
    local n="$1"
    if dscl . -read "/Users/$n" >/dev/null 2>&1 || [ -e "/Users/$n" ]; then say "the account $n exists already; refused"; return 1; fi
    free_uid || return 1
    REPLY_TAKEN+=" $REPLY"
    MADE+=("$n")
    dscl . -create "/Users/$n" && dscl . -create "/Users/$n" UniqueID "$REPLY" && dscl . -create "/Users/$n" PrimaryGroupID 20 &&
        dscl . -create "/Users/$n" UserShell /bin/bash && dscl . -create "/Users/$n" NFSHomeDirectory "/Users/$n" &&
        mkdir -m 700 -- "/Users/$n" && chown "$REPLY:20" "/Users/$n"
}

# ^ invariant drop_acct NAME deletes a record this run made and its home; only names of ACCT_NAMES reach it
drop_acct() {
    case "$1" in gsgcione | gsgcitwo) ;; *) return 1 ;; esac
    dscl . -delete "/Users/$1" >/dev/null 2>&1
    rm -rf -- "/Users/$1"
}

# ^ invariant gone_pid PID polls at most SERVER_POLLS times 0.2 s apart; rc 0 = PID has ended
gone_pid() {
    local i
    for ((i = 0; i < SERVER_POLLS; i++)); do
        if ! kill -0 "$1" 2>/dev/null; then return 0; fi
        sleep 0.2
    done
    return 1
}

# ^ invariant stop_server ends the HTTPS server this run started (TERM before KILL, each bounded) and reaps it; rc 1 = it is still alive
stop_server() {
    if [ -z "$SERVER_PID" ]; then return 0; fi
    kill "$SERVER_PID" 2>/dev/null
    if ! gone_pid "$SERVER_PID"; then kill -9 "$SERVER_PID" 2>/dev/null; gone_pid "$SERVER_PID" || return 1; fi
    wait "$SERVER_PID" 2>/dev/null
    SERVER_PID=""
}

# ^ invariant restore_ca writes the kept bytes back over the CA file in place (owner, mode and inode kept) and its mtime (cp -p kept it); rc 1 = a step failed
restore_ca() {
    if [ -z "$CA_KEPT" ]; then return 0; fi
    cat -- "$CA_KEPT" >"$CA_FILE" && cmp -s -- "$CA_KEPT" "$CA_FILE" && touch -r "$CA_KEPT" "$CA_FILE" || return 1
    CA_KEPT=""
}

# ^ invariant sys_left rc 0 = a machine root (state, pending, D4's empty folders) or the plist exists after a refused or killed install (review R4-1)
sys_left() {
    local p
    for p in "$SYS_VAR" "$SYS_OPT" "$PLIST"; do if [ -e "$p" ] || [ -L "$p" ]; then return 0; fi; done
    return 1
}

# ^ order uninstall before the server before the CA file before the accounts => a failed run leaves the machine as it was
cleanup() {
    local n
    if [ "$INSTALLED" -eq 1 ] || { [ "$INSTALL_TRIED" -eq 1 ] && sys_left; }; then cli uninstall --system >"$LOGS/cleanup-uninstall.out" 2>&1; fi
    stop_server || say "the HTTPS server (pid $SERVER_PID) did not stop"
    if [ -n "$CA_KEPT" ] && ! restore_ca; then
        rm -rf -- "$WORK/tls"
        say "CA file $CA_FILE: restore it from $CA_KEPT by hand (the CA key is deleted)"
    fi
    for n in "${MADE[@]}"; do drop_acct "$n"; done
    if [ "$SRC_MADE" -eq 1 ]; then rm -rf -- "$SRC_PARENT"; fi
    if [ -n "$OPT_REF" ]; then touch -r "$OPT_REF" /opt || say "/opt: its mtime was not restored"; fi
    if [ -z "$CA_KEPT" ] && [[ $WORK == /private/var/tmp/gsg-e2e.* ]]; then rm -rf -- "$WORK"; fi
    chmod -R a+rX "$LOGS" 2>/dev/null
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# ^ invariant bump X.Y.Z prints X.Y.(Z+1)
bump() { local v="$1"; printf '%s.%s' "${v%.*}" "$((${v##*.} + 1))"; }

# ^ invariant release VERSION commits the sandbox tree with VERSION and signs tag vVERSION on main with the sandbox key; the bare copy serves it
release() {
    printf '%s\n' "$1" >"$WORK/src/VERSION" && gitx -C "$WORK/src" add -A && gitx -C "$WORK/src" commit -q -m "release $1" &&
        rk_tag "$WORK/src" sandbox "v$1" && gitx -C "$WORK/src" push -q "$WORK/srv/gsg.git" main "v$1" &&
        gitx -C "$WORK/srv/gsg.git" update-server-info
}

# ^ security the tree is the checkout's files (tracked and untracked, ignored left out), never its .git; allowed_signers holds the sandbox key alone
sandbox_repo() {
    WORK="$(mktemp -d /private/var/tmp/gsg-e2e.XXXXXX)" || return 1
    SANDBOX="$WORK/keys"
    mkdir -p -- "$WORK/src" "$WORK/srv" "$WORK/home" "$SANDBOX" || return 1
    "$PREFIX/bin/git" -c safe.directory="$CHECKOUT" -C "$CHECKOUT" ls-files -z -co --exclude-standard | tar -C "$CHECKOUT" --null -T - -cf - |
        tar -C "$WORK/src" -xf - || return 1
    rk_put "$WORK/src" sandbox || return 1
    V1="$(cat "$WORK/src/VERSION")" && V2="$(bump "$V1")" || return 1
    gitx init -q -b main "$WORK/src" && gitx init -q --bare -b main "$WORK/srv/gsg.git" && release "$V1"
}

# ^ invariant certs makes a throwaway CA and a localhost server certificate signed by it under WORK/tls
# ^ why -set_serial, not -CAcreateserial; LibreSSL cuts the CA path at its first dot => /private/var/tmp/gsg-e2e.srl outside WORK
certs() {
    local d="$WORK/tls"
    mkdir -p -- "$d" && printf '%s\n' '[req]' 'distinguished_name = dn' '[dn]' '[ca]' 'basicConstraints = critical,CA:TRUE' \
        'keyUsage = critical,keyCertSign,cRLSign' '[srv]' 'basicConstraints = CA:FALSE' 'subjectAltName = DNS:localhost,IP:127.0.0.1' \
        'extendedKeyUsage = serverAuth' >"$d/x.cnf" || return 1
    openssl req -new -x509 -nodes -days 2 -newkey rsa:2048 -subj /CN=gsg-e2e-ca -config "$d/x.cnf" -extensions ca \
        -keyout "$d/ca.key" -out "$d/ca.pem" 2>>"$LOGS/tls.log" &&
        openssl req -new -nodes -newkey rsa:2048 -subj /CN=localhost -config "$d/x.cnf" -keyout "$d/srv.key" -out "$d/srv.csr" 2>>"$LOGS/tls.log" &&
        openssl x509 -req -days 2 -in "$d/srv.csr" -CA "$d/ca.pem" -CAkey "$d/ca.key" -set_serial 2 -extfile "$d/x.cnf" -extensions srv \
            -out "$d/srv.pem" 2>>"$LOGS/tls.log"
}

# ^ invariant serve starts python3's http.server wrapped in TLS on 127.0.0.1, read-only over WORK/srv; ORIGIN = https://localhost:PORT/gsg.git
serve() {
    local i port=""
    /usr/bin/python3 -c 'import functools, http.server, ssl, sys
d, cert, key, pf = sys.argv[1:5]
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(http.server.SimpleHTTPRequestHandler, directory=d))
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
c.load_cert_chain(cert, key)
s.socket = c.wrap_socket(s.socket, server_side=True)
open(pf, "w").write(str(s.server_address[1]))
s.serve_forever()' "$WORK/srv" "$WORK/tls/srv.pem" "$WORK/tls/srv.key" "$WORK/port" >>"$LOGS/https.log" 2>&1 </dev/null &
    SERVER_PID=$!
    for ((i = 0; i < PORT_POLLS; i++)); do
        if [ -s "$WORK/port" ]; then port="$(cat "$WORK/port")"; break; fi
        sleep 0.2
    done
    [[ $port =~ ^[0-9]{1,5}$ ]] || return 1
    ORIGIN="https://localhost:$port/gsg.git"
}

# ^ external Homebrew git on macOS uses the system libcurl (LibreSSL), CAfile /etc/ssl/cert.pem on macOS 12; read, never assumed
# ^ invariant trust_ca sets CA_FILE = the file Homebrew git reads, keeps its bytes in WORK, appends the CA and proves a clone works
trust_ca() {
    CA_FILE="$(env -i PATH=/usr/bin:/bin GIT_CURL_VERBOSE=1 "$PREFIX/bin/git" ls-remote "$ORIGIN" 2>&1 | sed -n 's/.*CAfile: //p' | head -n 1)"
    if [ -z "$CA_FILE" ] || [ ! -f "$CA_FILE" ]; then say "Homebrew git names no CA file (GIT_CURL_VERBOSE)"; return 1; fi
    cp -p -- "$CA_FILE" "$WORK/ca-kept" || return 1
    CA_KEPT="$WORK/ca-kept"
    printf 'CA file modified (restored on exit): %s\n' "$CA_FILE" | tee -a "$LOGS/facts.txt"
    cat -- "$WORK/tls/ca.pem" >>"$CA_FILE" || return 1
    env -i PATH=/usr/bin:/bin "$PREFIX/bin/git" ls-remote "$ORIGIN" >"$LOGS/ls-remote.out" 2>&1
}

# ^ invariant cfg_state prints the sha256 of the Homebrew system config, or "absent"
cfg_state() { if [ -e "$CFG" ]; then shasum -a 256 "$CFG" | awk '{print $1}'; else printf absent; fi; }

prepare() {
    if [ -e "$SRC_PARENT" ] || [ -L "$SRC_PARENT" ]; then say "$SRC_PARENT exists already; refused"; return 1; fi
    if sys_left; then say "a system install is on this machine already ($SYS_VAR or $PLIST); refused"; return 1; fi
    PREFIX=/usr/local
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then PREFIX=/opt/homebrew; fi
    OWNER="$(stat -f %Su "$PREFIX/bin")" || return 1
    CFG="$PREFIX/etc/gitconfig"
    CFG_KEPT="$LOGS/gitconfig.before"
    if [ -e "$CFG" ]; then cp -p -- "$CFG" "$CFG_KEPT" || return 1; fi
    # ^ external macos-15-arm64 runs sudo git lfs install --system => a root-owned config before install; design §6 keeps the earlier owner (#189 round 9 E2)
    CFG_OWNER="$OWNER"
    if [ -e "$CFG" ]; then CFG_OWNER="$(stat -f %Su "$CFG")" || return 1; fi
    ls -1 /Library/LaunchDaemons >"$LOGS/launchdaemons.before" || return 1
    printf 'prefix %s\nowner %s\nconfig %s\nconfig-owner %s\ngit %s\n' "$PREFIX" "$OWNER" "$(cfg_state)" "$CFG_OWNER" "$("$PREFIX/bin/git" --version)" >"$LOGS/facts.txt" &&
        sandbox_repo && certs && serve && trust_ca || return 1
    printf 'origin %s\nreleases v%s then v%s\n' "$ORIGIN" "$V1" "$V2" >>"$LOGS/facts.txt"
    OPT_REF="$WORK/opt-ref" && touch -r /opt "$OPT_REF" || return 1
    mkdir -- "$SRC_PARENT" || return 1
    SRC_MADE=1
    chmod 755 "$SRC_PARENT" &&
        env -i PATH=/usr/bin:/bin "$PREFIX/bin/git" clone -q "$ORIGIN" "$SRC" && chown -R root:wheel "$SRC_PARENT"
}

# ^ invariant accounts makes both accounts, each with a clean work repository and planted, whose commit-msg event is off; the audit must name it
accounts() {
    local n
    for n in "${ACCT_NAMES[@]}"; do
        make_acct "$n" || return 1
        as_acct "$n" "$PREFIX/bin/git" init -q "/Users/$n/work" && as_acct "$n" "$PREFIX/bin/git" init -q "/Users/$n/planted" &&
            as_acct "$n" "$PREFIX/bin/git" -C "/Users/$n/planted" config hook.commit-msg.enabled false || return 1
    done
}

# ^ invariant put NAME FILE TEXT writes TEXT to FILE as the account and stages it; rc 1 = either step failed
put() { printf '%s\n' "$3" | as_acct "$1" /usr/bin/tee "$2" >/dev/null && agit "$1" "${2%/*}" add "${2##*/}"; }

commits() {
    local n w
    for n in "${ACCT_NAMES[@]}"; do
        w="/Users/$n/work"
        if ! put "$n" "$w/readme.txt" notes; then report bad "$n: stage a clean file"; continue; fi
        run "$n-clean" agit "$n" "$w" commit -q -m "a clean commit"
        check_rc 0 "$n: a clean commit passes"
        if ! put "$n" "$w/cfg.ini" "aws_access_key_id = $(fake_key)"; then report bad "$n: stage the fake key"; continue; fi
        run "$n-staged" agit "$n" "$w" commit -q -m "add settings"
        check_ok "$n: a staged fake key is blocked" test "$RC" -ne 0
        agit "$n" "$w" rm -q --cached cfg.ini >/dev/null || report bad "$n: unstage the fake key"
        run "$n-message" agit "$n" "$w" commit -q --allow-empty -m "token $(fake_token)"
        check_ok "$n: a fake token in the message is blocked" test "$RC" -ne 0
    done
}

# ^ invariant gap_rc = RC is 1 (a known gap) or 2 (an incomplete account); 0 would be an all-clear the planted state forbids
gap_rc() { [ "$RC" -eq 1 ] || [ "$RC" -eq 2 ]; }

inspect() {
    local n
    run status cli status --system
    printf 'status --system exit %s\n' "$RC" >>"$LOGS/exit-codes.txt"
    check_rc 0 "status --system"
    check_has "$OUTF" "ours, generation $V1." "status names the generation of v$V1"
    check_has "$OUTF" "Apple Git" "status reports Apple Git separately"
    check_has "$OUTF" "GNUBIN_DIR: $PREFIX/opt/coreutils/libexec/gnubin" "the generation's settings hold GNUBIN_DIR (R5-1)"
    run doctor cli doctor --system --with-repos
    printf 'doctor --system --with-repos exit %s\n' "$RC" >>"$LOGS/exit-codes.txt"
    check_ok "doctor --system --with-repos reports a gap (exit 1 or 2, never 0)" gap_rc
    for n in "${ACCT_NAMES[@]}"; do check_has "$OUTF" "commit-msg: event-disabled (/Users/$n/planted)" "doctor names $n's disabled event"; done
}

# ^ invariant each account is refused a write on the machine paths and gets the read-only view of status --system (review F1, F5)
accounts_view() {
    local n p
    for n in "${ACCT_NAMES[@]}"; do
        for p in "$SYS_OPT/.gsg-e2e-$n" "$SYS_VAR/.gsg-e2e-$n"; do
            if as_acct "$n" /usr/bin/touch "$p" 2>/dev/null; then report bad "$n can write in ${p%/*}"; rm -f -- "$p"; else report ok "$n cannot write in ${p%/*}"; fi
        done
        if as_acct "$n" /usr/bin/touch -c "$PLIST" 2>/dev/null; then report bad "$n can write $PLIST"; else report ok "$n cannot write $PLIST"; fi
    done
    run acct-status acct_cli gsgcione status --system
    check_rc 0 "status --system as gsgcione"
    check_has "$OUTF" "unavailable (needs root)" "gsgcione gets the unavailable row"
}

# ^ invariant ld_field NAME prints the value of "NAME = " in launchctl print of the job, or nothing
ld_field() { launchctl print "system/$LABEL" 2>/dev/null | sed -n "s/^[[:space:]]*$1 = //p" | head -n 1; }

# ^ invariant one update through the LaunchDaemon; the job ran once more since the kickstart, is no longer running and exited 0
daemon() {
    local i before runs="" state=""
    check_ok "the LaunchDaemon plist exists" test -f "$PLIST"
    run ld-print launchctl print "system/$LABEL"
    check_rc 0 "launchctl print system/$LABEL"
    if ! (cd "$WORK/src" && printf 'marker %s\n' "$V2" >ci-marker.txt) || ! release "$V2"; then report bad "publish v$V2"; return; fi
    before="$(ld_field runs)"
    before="${before:-0}"
    run ld-kick launchctl kickstart "system/$LABEL"
    check_rc 0 "launchctl kickstart"
    for ((i = 0; i < KICK_POLLS; i++)); do
        runs="$(ld_field runs)" state="$(ld_field state)"
        # ^ invariant one ps of the running update in the artifact shows if the logged parent and its child share launchd's group (review R2-6)
        if [ "$state" = running ] && [ ! -e "$LOGS/ld-running-ps.txt" ]; then
            /bin/ps -A -o pid,ppid,pgid,stat,command | awk 'NR == 1 || /git-secret-guard/' >"$LOGS/ld-running-ps.txt" 2>&1
        fi
        # ^ external right after kickstart launchd says state = xpcproxy, runs = 1 (spawning, macOS 15) => only "not running" ends a run (#189 round 9 E1)
        if [[ $runs =~ ^[0-9]+$ ]] && [ "$runs" -gt "$before" ] && [ "$state" = "not running" ]; then break; fi
        sleep 2
    done
    launchctl print "system/$LABEL" >"$LOGS/ld-after-kick.txt" 2>&1
    cp -- "$SYS_VAR/update.log" "$LOGS/ld-update.log" 2>/dev/null || printf 'no %s\n' "$SYS_VAR/update.log" >"$LOGS/ld-update.log"
    check_eq "$(ld_field 'last exit code')" 0 "the LaunchDaemon run exited 0"
    check_ok "the update record says updated" grep -qx 'result=updated' "$SYS_VAR/update"
    run status-after cli status --system
    check_has "$OUTF" "ours, generation $V2." "status names the generation of v$V2"
    run update gen_cli update --system
    printf 'update --system exit %s\n' "$RC" >>"$LOGS/exit-codes.txt"
    check_rc 0 "update --system by hand"
    check_has "$OUTF" "current, $V2 is installed" "update --system says current"
}

finish() {
    run uninstall cli uninstall --system
    check_rc 0 "uninstall --system"
    INSTALLED=0
    check_ok "the plist and machine folders are gone" gone "$PLIST" "$SYS_VAR" "$SYS_OPT"
    run ld-gone launchctl print "system/$LABEL"
    check_ok "launchctl print fails after the uninstall" test "$RC" -ne 0
    if [ -e "$CFG_KEPT" ]; then
        check_ok "the Homebrew gitconfig is byte-identical" cmp -s -- "$CFG_KEPT" "$CFG"
    else
        check_ok "the Homebrew gitconfig is absent again" gone "$CFG"
    fi
    ls -1 /Library/LaunchDaemons >"$LOGS/launchdaemons.after" || report bad "list /Library/LaunchDaemons"
    check_ok "the other LaunchDaemons are unchanged" cmp -s -- "$LOGS/launchdaemons.before" "$LOGS/launchdaemons.after"
    check_ok "the HTTPS server stopped" stop_server
    check_ok "the CA file $CA_FILE is byte-identical again" restore_ca
}

main() {
    INSTALL_TRIED=1
    run install cli install --system --trust-homebrew-owner "$OWNER" --auto-update
    check_rc 0 "install --system --trust-homebrew-owner $OWNER --auto-update"
    if [ "$RC" -ne 0 ]; then return; fi
    INSTALLED=1
    check_eq "$(stat -f %Su "$CFG" 2>/dev/null)" "$CFG_OWNER" "the Homebrew gitconfig keeps its owner from before install ($CFG_OWNER)"
    commits
    inspect
    accounts_view
    daemon
    finish
}

fixture prepare prepare || exit 1
fixture accounts accounts || exit 1
main
if grep -rqF -e "$(fake_key)" -e "$(fake_token)" -- "$LOGS"; then report bad "a fake value reached the logs"; else report ok "no fake value in the logs"; fi
printf 'RESULT: %s passed, %s failed\n' "$PASSED" "$FAILED" | tee "$LOGS/summary.txt"
[ "$FAILED" -eq 0 ]
