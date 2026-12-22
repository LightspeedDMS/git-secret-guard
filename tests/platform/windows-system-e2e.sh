#!/usr/bin/env bash
set -u
set -o pipefail

# ^ invariant windows-system-e2e.sh --logs DIR; real install --system of #190, enrolment to teardown; exit 0 = all passed, 1 = a FAIL, 2 = refused
# ^ security a disposable GitHub runner only; it makes two accounts, gives one the batch right, adds a local CA to the machine's roots, undoes all of it
# ^ security the sandbox key signs only a throwaway repository under WORK; the project key, the checkout's .git and any remote are never used

NAME=git-secret-guard
TASK=git-secret-guard-system-update
OPT="/c/Program Files/$NAME"
VAR="/c/ProgramData/$NAME"
GIT_ROOT="/c/Program Files/Git"
CFG="$GIT_ROOT/etc/gitconfig"
SRC_PARENT="/c/Program Files/gsg-ci-src"
SRC="$SRC_PARENT/$NAME"
ACCT_BATCH=gsgcione
ACCT_PLAIN=gsgcitwo
ACCT_SECONDS=300
RAW_MARK=gsg-e2e-raw-config-value
TASK_POLLS=300
TASK_POLL_SECONDS=3
FILE_POLLS=300
FILE_POLL_SECONDS=0.2
PROC_POLLS=30
PROC_POLL_SECONDS=1
CERT_DAYS=2
KEY_BITS=2048
PW_BYTES=24
EXCERPT_MAX=300
# ^ external git commit ends with 1 when a hook refuses; the helper ends with 97 when the account's program never started
RC_BLOCKED=1

# ^ security built from fragments at run time and never printed => no credential-looking literal; see tests/support/lib.sh:fake_aws_key
fake_key() { printf '%s%s' "AKI""A" "Q7XK2MWB4HZ5NR3T"; }
# ^ see tests/support/lib.sh:fake_github_token; the same value, the project rule for fixtures
fake_token() { printf '%s%s' "ghp""_" "aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6"; }

# ^ invariant acct_main CMD runs as one of the two accounts (this file, started again by acct); the exit status is the answer of the one git or probe call
acct_main() {
    local home p
    home="$(cygpath -u -- "$USERPROFILE")" || return 9
    export HOME="$home"
    case "$1" in
        init)
            git config --global user.name gsg-ci && git config --global user.email gsg-ci@example.invalid && git init -q "$home/work" &&
                git init -q "$home/planted" && git -C "$home/planted" config hook.commit-msg.enabled false &&
                git -C "$home/planted" config gsg.raw "$RAW_MARK"
            ;;
        clean) cd "$home/work" && printf 'notes\n' >readme.txt && git add readme.txt && git commit -q -m "a clean commit" ;;
        staged) cd "$home/work" && printf 'aws_access_key_id = %s\n' "$(fake_key)" >cfg.ini && git add cfg.ini && git commit -q -m "add settings" ;;
        message) cd "$home/work" && git rm -q --cached cfg.ini && git commit -q --allow-empty -m "token $(fake_token)" ;;
        hooks) cd "$home/work" && git hook list pre-commit && git hook list commit-msg ;;
        where) printf '%s\n' "$home" ;;
        elevated) if /c/Windows/System32/net.exe session >/dev/null 2>&1; then printf 'elevated\n'; else printf 'limited\n'; fi ;;
        write)
            # ^ invariant one line per successful write, done at the end; done alone = every machine path refused this account
            for p in "$OPT" "$OPT/releases" "$VAR" "$GIT_ROOT/etc" "$SRC"; do
                if : 2>/dev/null >"$p/.gsg-e2e-$USERNAME"; then printf 'wrote in %s\n' "$p"; rm -f -- "$p/.gsg-e2e-$USERNAME"; fi
            done
            if : 2>/dev/null >>"$CFG"; then printf 'opened %s\n' "$CFG"; fi
            for p in "$OPT" "$VAR"; do
                if mv -T -- "$p" "$p.moved" 2>/dev/null; then printf 'renamed %s\n' "$p"; mv -T -- "$p.moved" "$p"; fi
            done
            if ls -- "$VAR" >/dev/null 2>&1; then printf 'listed %s\n' "$VAR"; fi
            if MSYS2_ARG_CONV_EXCL='*' schtasks /Delete /F /TN "$TASK" >/dev/null 2>&1; then printf 'deleted the task\n'; fi
            printf 'done\n'
            ;;
        status) bash "$SRC/bin/$NAME" status --system ;;
        report) bash "$2" doctor --account-report ;;
        wait)
            : >"$2.ready" || return 1
            for ((p = 0; p < ACCT_SECONDS; p++)); do if [ -e "$2" ]; then return 0; fi; sleep 1; done
            return 1
            ;;
        *) return 9 ;;
    esac
}
if [ "${1:-}" = --as-account ]; then
    shift
    acct_main "$@"
    exit
fi

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
CHECKOUT="${HERE%/tests/platform}"
LOGS="" INSTALL_TRIED=0 MADE=() SRC_MADE=0 CFG_MOVED="" BATCH_GIVEN=0
WORK="" SERVER_PIDS=() CA_ADDED="" ORIGIN="" CRL_PORT="" V1="" V2="" STOP="" FOREIGN=0
declare -A HOMES=()

say() { printf 'windows-system-e2e.sh: %s\n' "$1" >&2; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --logs) [ "$#" -ge 2 ] || { say "--logs needs a folder"; exit 2; }; LOGS="$2"; shift 2 ;;
        *) say "unknown argument [$1]"; exit 2 ;;
    esac
done
case "$(uname -s)" in MINGW* | MSYS*) ;; *) say "Git Bash of Git for Windows only"; exit 2 ;; esac
if [ "${GITHUB_ACTIONS:-}" != true ]; then say "a disposable GitHub runner only"; exit 2; fi
if ! /c/Windows/System32/net.exe session >/dev/null 2>&1; then say "must run elevated"; exit 2; fi
if [ -z "$LOGS" ]; then say "--logs DIR is required"; exit 2; fi
mkdir -p -- "$LOGS" && LOGS="$(cd -- "$LOGS" && pwd -P)" || exit 2

# shellcheck source=tests/platform/autoupdate-e2e-lib.sh
source "$HERE/autoupdate-e2e-lib.sh" || exit 2

# ^ why redefined here, not in the lib; a PASS line of this runner shows the measured value too, the other runners keep their output
check_rc() {
    if [ "$RC" -eq "$1" ]; then report ok "$2 (exit $RC)"; else report bad "$2 (exit $RC, wanted $1; stdout: $(excerpt "$OUTF"); stderr: $(excerpt "$ERRF"))"; fi
}

# ^ invariant check_eq GOT WANTED LABEL; two empty values never pass
check_eq() {
    if [ -n "$1$2" ] && [ "$1" = "$2" ]; then report ok "$3 [$1]"; else report bad "$3 (measured [$1], wanted [$2])"; fi
}

# ^ invariant check_has FILE TEXT LABEL, TEXT is a fixed string
check_has() {
    if grep -qF -- "$2" "$1"; then report ok "$3 ([$2] in ${1##*/})"; else report bad "$3 (wanted [$2] in ${1##*/}, measured: $(excerpt "$1"))"; fi
}

# ^ invariant check_fail LABEL; the last run must have failed
check_fail() {
    if [ "$RC" -ne 0 ]; then report ok "$1 (exit $RC)"; else report bad "$1 (exit 0, wanted a failure; stdout: $(excerpt "$OUTF"))"; fi
}

# ^ invariant check_same LABEL WANTED GOT compares two files byte for byte; a FAIL line holds the start of their diff
check_same() {
    if cmp -s -- "$2" "$3"; then report ok "$1 (${3##*/} equals ${2##*/})"; return; fi
    report bad "$1 (${3##*/} differs from ${2##*/}: $(diff -- "$2" "$3" 2>&1 | head -c "$EXCERPT_MAX" | tr '\n\r' '  '))"
}
# ^ coupled tests/support/release_key.sh reads SANDBOX, TEST_IS_WINDOWS, RK_KEYGEN and gitx; set below, before any rk_* call
# shellcheck source=tests/support/release_key.sh
source "$CHECKOUT/tests/support/release_key.sh" || exit 2
TEST_IS_WINDOWS=1
RK_KEYGEN=/usr/bin/ssh-keygen
PS_EXE=/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe

win() { cygpath -w -- "$1"; }
mix() { cygpath -m -- "$1"; }

# ^ invariant ps VERB ARGS... runs windows-system-e2e.ps1; the caller gives a path argument in its Windows form
ps() {
    MSYS2_ARG_CONV_EXCL='*' MSYS2_ENV_CONV_EXCL='*' "$PS_EXE" -NoProfile -NonInteractive -ExecutionPolicy Bypass \
        -File "$(win "$HERE/windows-system-e2e.ps1")" "$@" </dev/null
}

# ^ invariant gitx = the machine Git for the sandbox repositories; no system config => the installed hook never scans the sandbox's own commits
# ^ external git.exe writes the ssh signing buffer under TMPDIR, default /tmp => tag -s fails; WORK/tmp in its C:/ form serves git.exe and ssh-keygen
gitx() {
    env -i HOME="$WORK/home" PATH=/usr/bin TMPDIR="$(mix "$WORK/tmp")" GIT_CONFIG_NOSYSTEM=1 "$GIT_ROOT/cmd/git.exe" -c user.name=gsg-ci -c user.email=gsg-ci@example.invalid \
        -c "safe.directory=*" "$@"
}

# ^ invariant cli CMD... runs the protected source the documented way, through the .cmd launcher from cmd.exe
cli() { MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/cmd.exe /d /c call "$(win "$SRC/bin/$NAME.cmd")" "$@"; }

# ^ invariant live_gen prints the generation the machine state names, "" without one
live_gen() { sed -n 's/^generation=//p' "$VAR/state" 2>/dev/null | head -n 1; }

# ^ invariant gen_cli CMD... runs the live generation's own CLI through Git Bash; the source CLI gets generation-changed
gen_cli() { "$GIT_ROOT/bin/bash.exe" "$OPT/releases/$(live_gen)/share/bin/$NAME" "$@"; }

# ^ invariant acct ACCOUNT NAME CMD ARGS... runs acct_main CMD as the account, not elevated; RC, OUTF and ERRF as run
acct() {
    local who="$1" name="$2" words p
    shift 2
    OUTF="$LOGS/$name.out" ERRF="$LOGS/$name.err"
    : >"$OUTF" && : >"$ERRF" || return 1
    words="--norc \"$(mix "$WORK/pub/e2e.sh")\" --as-account"
    for p in "$@"; do words+=" \"$p\""; done
    E2E_WORDS="$words" ps run "$who" "$(win "$OUTF")" "$(win "$ERRF")" "$ACCT_SECONDS" "$(win "$GIT_ROOT/bin/bash.exe")" 2>>"$LOGS/acct-start.log"
    RC=$?
}

# ^ invariant one_line prints FILE on one line without carriage returns
one_line() { tr -d '\r' <"$1" | tr '\n' ' '; }

# ^ invariant wait_file FILE polls at most FILE_POLLS times
wait_file() {
    local i
    for ((i = 0; i < FILE_POLLS; i++)); do
        if [ -s "$1" ] || { [ "${2:-}" = empty ] && [ -e "$1" ]; }; then return 0; fi
        sleep "$FILE_POLL_SECONDS"
    done
    return 1
}

# ^ invariant runs_left prints the check tasks and channel folders of the product still there, none without any
runs_left() {
    local left
    if ! ps snapshot "$(win "$WORK/now")" "$(win "$CFG")"; then printf 'snapshot failed'; return; fi
    left="$({ tr -d '\r' <"$WORK/now/tasks.txt" | grep -o 'git-secret-guard-run-[^[:space:]]*'; compgen -G "$VAR/git-secret-guard-run-*"; } | tr '\n' ' ')"
    printf '%s' "${left:-none}"
}

# ^ invariant present PATH... prints the existing ones (a dangling link too), none without any
present() {
    local p left=""
    for p in "$@"; do if [ -e "$p" ] || [ -L "$p" ]; then left+="$p "; fi; done
    printf '%s' "${left:-none}"
}

# ^ invariant procs_left ACCOUNT polls at most PROC_POLLS times until the account has no process; prints the last count
procs_left() {
    local i n=""
    for ((i = 0; i < PROC_POLLS; i++)); do
        n="$(ps procs "$1" | tr -d '\r')" || n="$(unreadable)"
        if [ "$n" = 0 ]; then break; fi
        sleep "$PROC_POLL_SECONDS"
    done
    printf '%s' "$n"
}

# ^ invariant acct_state ACCOUNT prints the hash of the account's .gitconfig and of its git-secret-guard state folder, absent for a missing one
# ^ see tests/platform/autoupdate-e2e-lib.sh:unreadable; a failed read equals nothing else
acct_state() {
    local h="${HOMES[$1]}" a=absent b=absent
    if [ -f "$h/.gitconfig" ]; then a="$(sha256sum <"$h/.gitconfig")" || a="$(unreadable)"; fi
    if [ -d "$h/.local/state/git-secret-guard" ]; then b="$(tree_hash "$h/.local/state/git-secret-guard")" || b="$(unreadable)"; fi
    printf '%s %s' "${a%% *}" "$b"
}

schtasks_x() { MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/schtasks.exe "$@"; }

# ^ order uninstall before the config before the server before the CA before the accounts => a failed run leaves the machine as it was as far as it can
# ^ hazard CFG_MOVED set = WORK holds the real system config; put it back over any other file before WORK is removed
# ^ invariant finish = the EXIT trap; every failed step is a FAIL line; afterwards each thing the run made is checked gone; exit 1 on a FAIL or a failed run
finish() {
    local rc=$? p left
    local -a secret=(-e "$(fake_key)" -e "$(fake_token)")
    trap - EXIT
    if [ -n "$STOP" ]; then : >"$STOP" || report bad "teardown: release the waiting process ($STOP)"; fi
    if [ "$FOREIGN" -eq 1 ]; then schtasks_x /Delete /F /TN "$TASK" >>"$LOGS/teardown.log" 2>&1 || report bad "teardown: delete the foreign task (exit $?)"; fi
    if [ "$INSTALL_TRIED" -eq 1 ] && [ "$(present "$VAR" "$OPT")" != none ]; then
        cli uninstall --system >"$LOGS/teardown-uninstall.out" 2>&1 || report bad "teardown: uninstall --system (exit $?; teardown-uninstall.out)"
    fi
    if [ -n "$CFG_MOVED" ]; then
        if mv -f -T -- "$CFG_MOVED" "$CFG"; then CFG_MOVED=""; else report bad "teardown: the system config was not put back; it is $CFG_MOVED"; WORK=""; fi
    fi
    for p in "${SERVER_PIDS[@]}"; do kill "$p" 2>>"$LOGS/teardown.log" || report bad "teardown: stop the server $p (exit $?)"; done
    if [ -n "$CA_ADDED" ]; then
        MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/certutil.exe -delstore Root "$CA_ADDED" >>"$LOGS/tls.log" 2>&1 || report bad "teardown: remove the CA (exit $?)"
    fi
    if [ "$BATCH_GIVEN" -eq 1 ]; then ps batch-off "$(win "$WORK/sec")" "$ACCT_BATCH" >>"$LOGS/teardown.log" 2>&1 || report bad "teardown: take the batch right back (exit $?)"; fi
    for p in "${MADE[@]}"; do ps account-drop "$p" >>"$LOGS/teardown.log" 2>&1 || report bad "teardown: delete the account $p (exit $?)"; done
    if [ "$SRC_MADE" -eq 1 ]; then rm -rf -- "${SRC_PARENT:?}" || report bad "teardown: remove $SRC_PARENT"; fi
    if [[ $WORK == /c/gsg-e2e.* ]]; then rm -rf -- "$WORK" || report bad "teardown: remove $WORK"; fi
    check_eq "$(present "$OPT" "$VAR" "$SRC_PARENT" "${WORK:-/c/gsg-e2e.none}")" none "teardown: no folder of the run is left"
    check_eq "$(ps task "$TASK" | tr -d '\r')" absent "teardown: no task of our name"
    for p in "$ACCT_BATCH" "$ACCT_PLAIN"; do
        if /c/Windows/System32/net.exe user "$p" >/dev/null 2>&1; then left=present; else left=absent; fi
        check_eq "$left" absent "teardown: no account $p"
    done
    if [ -n "$CA_ADDED" ]; then
        if MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/certutil.exe -verifystore Root "$CA_ADDED" >/dev/null 2>&1; then left=present; else left=absent; fi
        check_eq "$left" absent "teardown: the CA is not in the machine's roots"
    fi
    left="$(compgen -G '/c/ProgramData/git-secret-guard-tmp.*' | tr '\n' ' ')"
    check_eq "${left:-none}" none "teardown: no private temporary folder is left"
    if [ -n "${E2E_PW:-}" ]; then secret+=(-e "$E2E_PW"); fi
    if grep -rqF "${secret[@]}" -- "$LOGS"; then report bad "a fake value or the password reached the logs"; else report ok "no fake value and no password in the logs"; fi
    printf 'RESULT: %s passed, %s failed (run status %s)\n' "$PASSED" "$FAILED" "$rc" | tee "$LOGS/summary.txt"
    if [ "$FAILED" -eq 0 ] && [ "$rc" -eq 0 ]; then exit 0; fi
    exit 1
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# ^ invariant bump X.Y.Z prints X.Y.(Z+1)
bump() { local v="$1"; printf '%s.%s' "${v%.*}" "$((${v##*.} + 1))"; }

# ^ invariant release VERSION commits the sandbox tree with VERSION and signs tag vVERSION on main with the sandbox key; the bare copy serves it
release() {
    local src bare
    src="$(mix "$WORK/src")" && bare="$(mix "$WORK/srv/gsg.git")" || return 1
    printf '%s\n' "$1" >"$WORK/src/VERSION" && gitx -C "$src" add -A && gitx -C "$src" commit -q -m "release $1" && rk_tag "$src" sandbox "v$1" &&
        gitx -C "$src" push -q "$bare" main "v$1" && gitx -C "$bare" update-server-info
}

# ^ security the tree is the checkout's files (tracked and untracked, ignored left out), never its .git; allowed_signers holds the sandbox key alone
sandbox_repo() {
    local -a skip=()
    SANDBOX="$WORK/keys"
    mkdir -p -- "$WORK/src" "$WORK/srv" "$WORK/home" "$WORK/tmp" "$WORK/pub" "$WORK/sec" "$SANDBOX" && cp -- "${BASH_SOURCE[0]}" "$WORK/pub/e2e.sh" || return 1
    # ^ coupled acct_main wait writes its ready file in pub as a standard account
    MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/icacls.exe "$(win "$WORK/pub")" /grant '*S-1-5-32-545:(OI)(CI)M' /Q >/dev/null || return 1
    # ^ why LOGS left out of the copy, not copied; the runner's --logs is ci-logs inside the checkout => its files reached the release tree
    case "$LOGS" in "$CHECKOUT"/?*) skip=(":(exclude,top)${LOGS#"$CHECKOUT"/}") ;; esac
    gitx -C "$(mix "$CHECKOUT")" ls-files -z -co --exclude-standard -- "${skip[@]}" | tar -C "$CHECKOUT" --null -T - -cf - | tar -C "$WORK/src" -xf - || return 1
    rk_put "$WORK/src" sandbox || return 1
    V1="$(tr -d '\r\n' <"$WORK/src/VERSION")" && V2="$(bump "$V1")" || return 1
    gitx init -q -b main "$(mix "$WORK/src")" && gitx init -q --bare -b main "$(mix "$WORK/srv/gsg.git")" && release "$V1"
}

# ^ invariant serve PORTFILE [CERT KEY] starts Python's http.server on 127.0.0.1, read-only over WORK/srv, with TLS when CERT is given; REPLY = its port
serve() {
    rm -f -- "$WORK/$1"
    python -c 'import functools, http.server, os, ssl, sys
d, pf = sys.argv[1:3]
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(http.server.SimpleHTTPRequestHandler, directory=d))
if len(sys.argv) > 3:
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain(sys.argv[3], sys.argv[4])
    s.socket = c.wrap_socket(s.socket, server_side=True)
with open(pf + ".new", "w") as f:
    f.write(str(s.server_address[1]))
os.replace(pf + ".new", pf)
s.serve_forever()' "$(mix "$WORK/srv")" "$(mix "$WORK/$1")" "${@:2}" >>"$LOGS/https.log" 2>&1 </dev/null &
    SERVER_PIDS+=("$!")
    wait_file "$WORK/$1" || return 1
    REPLY="$(<"$WORK/$1")"
    [[ $REPLY =~ ^[0-9]{1,5}$ ]]
}

# ^ external the isolated git uses schannel, with its revocation check on (measured, 2.56) => the server certificate names a revocation list the CA signed
# ^ invariant certs makes a throwaway CA, its empty list and a localhost certificate; the list is served over plain HTTP on CRL_PORT
certs() {
    local d="$WORK/tls" ssl=/usr/bin/openssl
    local -a key=(-nodes -newkey "rsa:$KEY_BITS" -config "$WORK/tls/x.cnf")
    mkdir -p -- "$d" && : >"$d/index.txt" && printf '01\n' >"$d/crlnumber" || return 1
    printf '%s\n' '[req]' 'distinguished_name = dn' '[dn]' '[ca_ext]' 'basicConstraints = critical,CA:TRUE' 'keyUsage = critical,keyCertSign,cRLSign' \
        'subjectKeyIdentifier = hash' '[srv]' 'basicConstraints = CA:FALSE' 'subjectAltName = DNS:localhost,IP:127.0.0.1' 'extendedKeyUsage = serverAuth' \
        'authorityKeyIdentifier = keyid' "crlDistributionPoints = URI:http://localhost:$CRL_PORT/ca.crl" '[ca]' 'default_ca = c' '[c]' \
        "database = $d/index.txt" "crlnumber = $d/crlnumber" 'default_md = sha256' "default_crl_days = $CERT_DAYS" >"$d/x.cnf" || return 1
    {
        "$ssl" req -new -x509 -days "$CERT_DAYS" -subj /CN=gsg-e2e-ca "${key[@]}" -extensions ca_ext -keyout "$d/ca.key" -out "$d/ca.pem" &&
            "$ssl" req -new -subj /CN=localhost "${key[@]}" -keyout "$d/srv.key" -out "$d/srv.csr" &&
            "$ssl" x509 -req -days "$CERT_DAYS" -in "$d/srv.csr" -CA "$d/ca.pem" -CAkey "$d/ca.key" -set_serial 2 -extfile "$d/x.cnf" -extensions srv -out "$d/srv.pem" &&
            "$ssl" ca -gencrl -config "$d/x.cnf" -cert "$d/ca.pem" -keyfile "$d/ca.key" -out "$d/ca.crl.pem" &&
            "$ssl" crl -in "$d/ca.crl.pem" -outform DER -out "$WORK/srv/ca.crl"
    } >>"$LOGS/tls.log" 2>&1
}

# ^ invariant trust_ca adds the CA to the machine's roots and proves the isolated git of the updater reads the origin
trust_ca() {
    local sha
    sha="$(/usr/bin/openssl x509 -in "$WORK/tls/ca.pem" -noout -fingerprint -sha1)" || return 1
    sha="${sha#*=}"
    MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/certutil.exe -addstore Root "$(win "$WORK/tls/ca.pem")" >>"$LOGS/tls.log" 2>&1 || return 1
    CA_ADDED="${sha//:/}"
    gitx ls-remote "$ORIGIN" >"$LOGS/ls-remote.out" 2>&1 || { cat -- "$LOGS/ls-remote.out" >&2; return 1; }
}

prepare() {
    local v p
    for p in "$SRC_PARENT" "$OPT" "$VAR"; do if [ -e "$p" ]; then say "$p exists already; refused"; return 1; fi; done
    if [ ! -f "$CFG" ]; then say "no $CFG"; return 1; fi
    v="$("$GIT_ROOT/cmd/git.exe" --version)" || return 1
    printf 'git %s\nwindows %s\n' "$v" "$(uname -s)" >"$LOGS/facts.txt" || return 1
    v="${v#git version }"
    if [ "$(printf '%s\n' 2.54.0 "${v%.windows*}" | sort -V | head -n 1)" != 2.54.0 ]; then say "Git for Windows $v is older than 2.54"; return 1; fi
    if ! command -v python >/dev/null; then say "no python for the HTTPS server"; return 1; fi
    # ^ external net start fails when the service runs already => its state is asked, not the status of the start
    /c/Windows/System32/net.exe start seclogon >>"$LOGS/acct-start.log" 2>&1 || :
    if ! /c/Windows/System32/sc.exe query seclogon | grep -q RUNNING; then say "the service seclogon does not run; no program starts as another account"; return 1; fi
    WORK="$(mktemp -d /c/gsg-e2e.XXXXXX)" && cp -p -- "$CFG" "$LOGS/gitconfig.before" && ps snapshot "$(win "$LOGS/before")" "$(win "$CFG")" || return 1
    sandbox_repo && serve crl-port || return 1
    CRL_PORT="$REPLY"
    certs && serve port "$(mix "$WORK/tls/srv.pem")" "$(mix "$WORK/tls/srv.key")" || return 1
    ORIGIN="https://localhost:$REPLY/gsg.git"
    trust_ca || return 1
    printf 'origin %s\nreleases v%s then v%s\n' "$ORIGIN" "$V1" "$V2" >>"$LOGS/facts.txt"
    mkdir -- "$SRC_PARENT" || return 1
    SRC_MADE=1
    gitx clone -q "$ORIGIN" "$(mix "$SRC")" && step2
}

# ^ invariant accounts makes both accounts, each with a clean repository work and planted, whose commit-msg event is off
# ^ invariant an audit row naming planted = a made-up result, neither account is started; test:check_not_started
accounts() {
    local n
    E2E_PW="Aa1!$(head -c "$PW_BYTES" /dev/urandom | base64 | tr -d '/+=\n')"
    export E2E_PW
    for n in "$ACCT_BATCH" "$ACCT_PLAIN"; do
        ps account-add "$n" || return 1
        MADE+=("$n")
        acct "$n" "$n-init" init
        if [ "$RC" -ne 0 ]; then say "$n: init ended with $RC: $(excerpt "$ERRF") $(excerpt "$LOGS/acct-start.log")"; return 1; fi
        acct "$n" "$n-where" where
        HOMES[$n]="$(tr -d '\r\n' <"$OUTF")"
        if [ "$RC" -ne 0 ] || [ ! -d "${HOMES[$n]}" ]; then say "$n: no home (exit $RC, measured [${HOMES[$n]}])"; return 1; fi
    done
    # ^ order BATCH_GIVEN before batch-on => a failed check after a grant still takes the right back before the account is deleted
    BATCH_GIVEN=1
    ps batch-on "$(win "$WORK/sec")" "$ACCT_BATCH" || return 1
}

# ^ invariant config_same LABEL; bytes and access list of the system config are the ones from before the test
config_same() {
    check_same "$1: the system config is byte-identical" "$LOGS/gitconfig.before" "$CFG"
    if ps snapshot "$(win "$WORK/cfg")" "$(win "$CFG")"; then
        check_same "$1: the access list of the system config is the same" "$LOGS/before/config-access.txt" "$WORK/cfg/config-access.txt"
    else
        report bad "$1: snapshot of the system config (exit $?)"
    fi
}

# ^ invariant evidence NAME saves for the artifacts the task XML, the access lists of the machine folders, config and generation, and gitconfig.NAME
# ^ invariant evidence for a person to read, no claim; a failed step writes its exit status into the file it would have filled
evidence() {
    local p
    schtasks_x /Query /TN "$TASK" /XML >"$LOGS/task-$1.xml" 2>&1 || printf 'schtasks /Query: exit %s\n' "$?" >>"$LOGS/task-$1.xml"
    for p in "$OPT" "$VAR" "$CFG" "$OPT/releases/$(live_gen)"; do
        MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/icacls.exe "$(win "$p")" >>"$LOGS/acl-$1.txt" 2>&1 || printf 'icacls %s: exit %s\n' "$p" "$?" >>"$LOGS/acl-$1.txt"
    done
    cp -- "$CFG" "$LOGS/gitconfig.$1" 2>>"$LOGS/acl-$1.txt" || printf 'no system config (cp exit %s)\n' "$?" >"$LOGS/gitconfig.$1"
}

# ^ coupled docs/system-install-windows.md step 2 on the copy's parent; the runner's account owns what it makes => CREATOR OWNER names it
# ^ order /setowner before /reset => the inherited CREATOR OWNER entry is mapped to Administrators, not to the account
step2() {
    MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/icacls.exe "$(win "$SRC_PARENT")" /setowner '*S-1-5-32-544' /T /Q >>"$LOGS/setowner.log" 2>&1 &&
        MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/icacls.exe "$(win "$SRC_PARENT")" /reset /T /Q >>"$LOGS/setowner.log" 2>&1
}

owner() { MSYS2_ARG_CONV_EXCL='*' /c/Windows/System32/icacls.exe "$(win "$SRC_PARENT")" /setowner "$1" /T /Q >>"$LOGS/setowner.log" 2>&1 || report bad "icacls /setowner $1"; }

# ^ invariant each refusal leaves no machine folder and the config as it was
refusals() {
    local foreign p
    owner "$USERNAME"
    run unowned cli install --system
    check_fail "a source tree a person owns is refused"
    check_has "$ERRF" "the source tree is not protected" "the refusal names the reason"
    check_has "$ERRF" "is owned by" "the refusal names the owner, the one fault of this copy"
    # ^ coupled docs/system-install-windows.md names this command
    owner '*S-1-5-32-544'
    acct "$ACCT_PLAIN" acct-elevated elevated
    check_eq "$(one_line "$OUTF")" "limited " "the accounts are not elevated"
    # ^ invariant a started non-program of evil => the helper's verdict fails and the report differs; before any install both runs exit 1
    mkdir -p -- "$WORK/evil/System32/WindowsPowerShell/v1.0" || report bad "make evil/System32"
    for p in cmd icacls schtasks taskkill whoami WindowsPowerShell/v1.0/powershell; do
        printf 'not a program\n' >"$WORK/evil/System32/$p.exe" || report bad "plant evil/System32/$p.exe"
    done
    run unpoisoned "$GIT_ROOT/usr/bin/bash.exe" "$SRC/bin/$NAME" status --system
    check_rc 1 "status --system before any install reports no system install"
    run poisoned env SYSTEMROOT="$(win "$WORK/evil")" windir="$(win "$WORK/evil")" "$GIT_ROOT/usr/bin/bash.exe" "$SRC/bin/$NAME" status --system
    check_rc 1 "a changed SYSTEMROOT: the same status as without it"
    check_same "a changed SYSTEMROOT starts no program of its folder" "$LOGS/unpoisoned.out" "$LOGS/poisoned.out"
    check_has "$OUTF" "system:" "the poisoned run prints its system section"
    check_has "$OUTF" "no system install" "the poisoned run judges the machine, not a planted program"
    if schtasks_x /Create /F /TN "$TASK" /TR "cmd /c exit" /SC ONCE /ST 23:59 >"$LOGS/foreign-task.log" 2>&1; then FOREIGN=1; else report bad "make a foreign task (exit $?)"; fi
    foreign="$(ps task "$TASK" | tr -d '\r')"
    run foreign cli install --system --auto-update
    check_fail "a foreign task of our name refuses the install"
    check_has "$ERRF" "was not created by git-secret-guard" "the refusal names the task"
    check_has "$ERRF" "schtasks /Query /TN $TASK" "the refusal names the command to look at it"
    check_has "$ERRF" "schtasks /Delete /TN $TASK" "the refusal names the command to delete it"
    check_eq "$(ps task "$TASK" | tr -d '\r')" "$foreign" "the foreign task is untouched"
    if schtasks_x /Delete /F /TN "$TASK" >>"$LOGS/foreign-task.log" 2>&1; then FOREIGN=0; else report bad "delete the foreign task (exit $?)"; fi
    config_same "after the refusals"
}

# ^ invariant check_any TEXT LABEL; TEXT, a fixed string in any case, is in OUTF or ERRF of the last run or acct
check_any() {
    if grep -qiF -- "$1" "$OUTF" "$ERRF"; then report ok "$2 ([$1] in ${OUTF##*/})"; else report bad "$2 (wanted [$1]; stdout: $(excerpt "$OUTF"); stderr: $(excerpt "$ERRF"))"; fi
}

# ^ invariant blocked ACCOUNT NAME CMD WORD; the commit of CMD is refused by the hook, whose text holds WORD
blocked() {
    acct "$1" "$2" "$3"
    check_rc "$RC_BLOCKED" "$2: the commit is blocked"
    check_any "$4" "$2: the block names $4"
}

one_hook() {
    acct "$1" "$1-$2" hooks
    check_eq "$(one_line "$OUTF")" "$NAME $NAME " "$1: one hook for each event ($2)"
}

commits() {
    local n
    for n in "$ACCT_BATCH" "$ACCT_PLAIN"; do
        one_hook "$n" hooks
        acct "$n" "$n-clean" clean
        check_rc 0 "$n: a clean commit passes"
        check_any "$NAME" "$n: the pass line is printed"
        blocked "$n" "$n-staged" staged cfg.ini
        blocked "$n" "$n-message" message message
        acct "$n" "$n-write" write
        check_eq "$(one_line "$OUTF")" "done " "$n: no machine path can be written, renamed or listed, the task not deleted"
        acct "$n" "$n-status" status
        check_rc 0 "$n: status --system"
        check_has "$OUTF" "unavailable (needs" "$n: status --system names what it cannot read"
    done
}

# ^ invariant check_not_started LABEL ACCOUNT; the account's block of the last doctor run = an incomplete header and the S4U refusal, no other row
# ^ see docs/system-install-windows.md#maintainer-notes; why Windows refuses these tasks, #211
check_not_started() {
    local block head why="Windows lets an administrator register a task of another account only with that account's password, and none is asked for"
    why="  PROBLEM  incomplete: $why (0x80070005); run doctor --account-report as this account"
    block="$(awk -v head="account $2 (SID " '/^[^ ]/ { on = index($0, head) == 1 } on' "$OUTF")"
    head="${block%%$'\n'*}"
    head="${head##*): }"
    check_eq "${head%% \[*}" incomplete "$1: the account is incomplete"
    check_eq "${block#*$'\n'}" "$why" "$1: its only row is the reason and what to run"
    check_eq "$(grep -c "$2/planted" "$OUTF")" 0 "$1: no result is made up (lines naming its repository)"
}

# ^ invariant rights_naming ACCOUNT prints the user rights whose line names the account's SID, none without any, or why they cannot be read
rights_naming() {
    local sid hit
    sid="$(ps account-sid "$1" | tr -d '\r')"
    if [[ $sid != S-1-5-21-* ]]; then printf 'no SID [%s]' "$sid"; return; fi
    if ! ps snapshot "$(win "$WORK/rights")" "$(win "$CFG")" || [ ! -s "$WORK/rights/rights.txt" ]; then printf 'no rights export'; return; fi
    hit="$(tr -d '\r' <"$WORK/rights/rights.txt" | grep -F -- "$sid" | cut -d' ' -f1 | tr '\n' ' ')"
    printf '%s' "${hit:-none}"
}

# ^ invariant #211 measurement only; one line per S4U registration variant for ACCT_BATCH in s4u-probe.txt, one PASS line once recorded
s4u_probe() {
    local out="$LOGS/s4u-probe.txt" rc=0 lines=0
    mkdir -p -- "$WORK/s4u" && ps s4u-probe "$ACCT_BATCH" "$(win "$out")" "$(win "$WORK/s4u")" 2>"$LOGS/s4u-probe.err" || rc=$?
    if [ -f "$out" ]; then lines="$(wc -l <"$out")"; fi
    if [ "$rc" -eq 0 ] && [ "$lines" -gt 0 ]; then
        report ok "the S4U registration probe recorded $lines lines in s4u-probe.txt"
    else
        report bad "the S4U registration probe ended with $rc after $lines lines (stderr: $(excerpt "$LOGS/s4u-probe.err"))"
    fi
}

# ^ order loaded profile before unloaded; a process of ACCT_BATCH keeps it loaded for the first doctor run
inspect() {
    local pid rc held n
    run status cli status --system
    check_rc 0 "status --system"
    check_has "$OUTF" "ours, generation $V1." "status names the generation of v$V1"
    check_has "$OUTF" "ours (task, wrapper and action unchanged)" "the task read back is the recorded one"
    STOP="$WORK/pub/stop"
    # ^ invariant acct returns 0 and leaves the program's status in RC => the subshell exits with RC
    (acct "$ACCT_BATCH" keep-profile wait "$(mix "$STOP")"; exit "$RC") &
    pid=$!
    if ! wait_file "$STOP.ready" empty; then report bad "precondition: the account holding its profile started (no $STOP.ready after $FILE_POLLS polls)"; fi
    run doctor-loaded cli doctor --system --with-repos
    check_rc 2 "doctor --system is incomplete, both standard accounts cannot be started"
    check_not_started "the account with the batch right, its profile loaded" "$ACCT_BATCH"
    check_not_started "the account without the batch right" "$ACCT_PLAIN"
    check_eq "$(runs_left)" none "no task and no folder of a check is left"
    if kill -0 "$pid" 2>/dev/null; then held=running; else held=ended; fi
    check_eq "$held" running "the profile was still held"
    : >"$STOP"
    wait "$pid"
    rc=$?
    check_eq "$rc" 0 "the account holding its profile ended well (keep-profile.err: $(excerpt "$LOGS/keep-profile.err"))"
    STOP=""
    run doctor-unloaded cli doctor --system --with-repos
    check_rc 2 "doctor --system with the profile unloaded"
    check_not_started "the account with the batch right, its profile unloaded" "$ACCT_BATCH"
    check_eq "$(rights_naming "$ACCT_PLAIN")" none "the audit gave the account no user right (rights naming its SID)"
    if grep -qF -- "$RAW_MARK" "$LOGS/doctor-loaded.out" "$LOGS/doctor-unloaded.out" "$VAR/accounts"; then
        report bad "a raw config value reached the report or the machine record"
    else
        report ok "no raw config value in the report or the machine record"
    fi
    for n in "$ACCT_BATCH" "$ACCT_PLAIN"; do
        acct "$n" "$n-report" report "$OPT/releases/$(live_gen)/share/bin/$NAME"
        check_rc 0 "$n: doctor --account-report covers the account the audit cannot start"
        check_has "$OUTF" "the system generation wins" "$n: its report names the winning command"
    done
}

# ^ invariant an audit stopped by TERM during a check task leaves no task, no channel folder and no process of the account
# ^ invariant the MSYS bash starts the CLI by its MSYS path with spaces (/c/Program Files/...)
interrupted() {
    local pid i seen=none
    "$GIT_ROOT/usr/bin/bash.exe" "$SRC/bin/$NAME" doctor --system --with-repos >"$LOGS/interrupted.out" 2>"$LOGS/interrupted.err" </dev/null &
    pid=$!
    for ((i = 0; i < FILE_POLLS; i++)); do
        if compgen -G "$VAR/git-secret-guard-run-*" >/dev/null; then seen=running; break; fi
        sleep "$FILE_POLL_SECONDS"
    done
    check_eq "$seen" running "precondition: a check task of the audit runs"
    kill -TERM "$pid" || report bad "TERM to the audit (exit $?; it had ended)"
    wait "$pid"
    RC=$? OUTF="$LOGS/interrupted.out" ERRF="$LOGS/interrupted.err"
    check_fail "the stopped audit does not end well"
    check_eq "$(runs_left)" none "the stopped audit leaves no task and no folder of a check"
    check_eq "$(procs_left "$ACCT_BATCH")" 0 "the stopped audit leaves no process of $ACCT_BATCH"
}

# ^ invariant one update through the SYSTEM task; the log, not the last record, proves it (a timed run right after writes current over it)
updater() {
    local i state="" result="" when="" user="" line old work now done_line="updated $V1 -> $V2"
    old="$(live_gen)"
    printf 'task before: %s\n' "$(ps task "$TASK" | tr -d '\r')" >>"$LOGS/facts.txt"
    if ! printf 'marker %s\n' "$V2" >"$WORK/src/ci-marker.txt" || ! release "$V2"; then report bad "publish v$V2"; return; fi
    run task-run schtasks_x /Run /TN "$TASK"
    check_rc 0 "schtasks /Run"
    for ((i = 0; i < TASK_POLLS; i++)); do
        line="$(ps task "$TASK")" || { report bad "ps task: the task state could not be read (status $?)"; break; }
        line="${line//$'\r'/}"
        if ! read -r state result when user <<<"$line" || [ -z "$state" ]; then report bad "ps task: no task state in [$line]"; break; fi
        if [ "$state" = Ready ] && grep -qF -- "$done_line" "$VAR/update.log" 2>/dev/null; then break; fi
        sleep "$TASK_POLL_SECONDS"
    done
    printf 'task after: %s %s %s %s\n' "$state" "$result" "$when" "$user" >>"$LOGS/facts.txt"
    cp -- "$VAR/update.log" "$LOGS/update.log" || report bad "no update log"
    check_eq "$user" SYSTEM "the task runs as SYSTEM"
    check_eq "$result" 0 "the task ended with 0"
    check_has "$LOGS/update.log" "$done_line" "the log says $done_line"
    check_eq "$(tr -d '\r' <"$LOGS/update.log" | grep -Evc '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z ')" 0 "each line of the log has a time stamp"
    work="$(compgen -G "$VAR/update-work.*" | tr '\n' ' ')"
    check_eq "${work:-none}" none "no work folder is left"
    now="$(live_gen)"
    if [ -n "$now" ] && [ "$now" != "$old" ]; then report ok "a new generation is live [$old -> $now]"; else report bad "a new generation is live (measured [$now], wanted another than [$old])"; fi
    run status-after gen_cli status --system
    check_rc 0 "status --system after the update"
    check_has "$OUTF" "ours, generation $V2." "status names the generation of v$V2"
    check_has "$OUTF" "verified at update" "the release was verified"
    check_has "$OUTF" "ours (task, wrapper and action unchanged)" "the update left the task alone"
    run update gen_cli update --system
    check_rc 0 "update --system by hand"
    check_has "$OUTF" "current, $V2 is installed" "update --system says current"
    one_hook "$ACCT_PLAIN" updated
}

# ^ invariant an open file of the live generation; the task goes first, the generation stays whole, the same command ends the work later
teardown() {
    local gen n pid rc
    gen="$OPT/releases/$(live_gen)" STOP="$WORK/stop-hold"
    n="$(find "$gen" -type f | wc -l)"
    ps hold "$(win "$gen/share/VERSION")" "$(win "$WORK/holding")" "$(win "$STOP")" 2>>"$LOGS/hold.log" &
    pid=$!
    if ! wait_file "$WORK/holding"; then
        report bad "precondition: a file of the live generation is open (no $WORK/holding after $FILE_POLLS polls; hold.log: $(excerpt "$LOGS/hold.log"))"
        : >"$STOP"
        wait "$pid"
        return
    fi
    run uninstall-blocked cli uninstall --system
    check_fail "uninstall with an open generation does not end well"
    check_has "$ERRF" "kept the pending record" "it says what is left"
    check_eq "$(ps task "$TASK" | tr -d '\r')" absent "the task is gone before the files"
    check_eq "$(find "$gen" -type f | wc -l)" "$n" "the open generation is whole (files)"
    config_same "after the blocked uninstall"
    : >"$STOP"
    wait "$pid"
    rc=$?
    check_eq "$rc" 0 "the open file was held and let go (hold.log: $(excerpt "$LOGS/hold.log"))"
    STOP=""
    run uninstall cli uninstall --system
    check_rc 0 "the same command finishes the uninstall"
    check_eq "$(present "$OPT" "$VAR")" none "the machine folders are gone"
    config_same "after the uninstall"
}

# ^ invariant a Git without a system config; the install makes one, the uninstall removes it again
without_config() {
    CFG_MOVED="$WORK/gitconfig.kept"
    mv -T -- "$CFG" "$CFG_MOVED" || { CFG_MOVED=""; report bad "move the system config aside (exit $?)"; return; }
    run install-bare cli install --system
    check_rc 0 "install --system without a system config"
    blocked "$ACCT_PLAIN" bare-staged staged cfg.ini
    run uninstall-bare cli uninstall --system
    check_rc 0 "uninstall --system"
    check_eq "$(present "$CFG")" none "the system config is absent again"
    if mv -f -T -- "$CFG_MOVED" "$CFG"; then CFG_MOVED=""; else report bad "put the system config back (exit $?)"; fi
}

# ^ order after the accounts are gone; rights, tasks, groups and Path are compared line by line
unchanged() {
    local f n
    if ps batch-off "$(win "$WORK/sec")" "$ACCT_BATCH"; then BATCH_GIVEN=0; else report bad "take the batch right back (exit $?)"; fi
    for n in "${MADE[@]}"; do ps account-drop "$n" || report bad "delete $n (exit $?)"; done
    MADE=()
    cp -- "$CFG" "$LOGS/gitconfig.after" || report bad "copy the system config after the run (exit $?)"
    ps snapshot "$(win "$LOGS/after")" "$(win "$CFG")" || report bad "the last snapshot (exit $?)"
    for f in rights tasks groups path config-access config-hash; do
        check_same "unchanged: $f" "$LOGS/before/$f.txt" "$LOGS/after/$f.txt"
    done
}

main() {
    local n
    local -A before=()
    refusals
    INSTALL_TRIED=1
    run install cli install --system --auto-update
    check_rc 0 "install --system --auto-update"
    if [ "$RC" -ne 0 ]; then return; fi
    evidence installed
    check_has "$OUTF" "SYSTEM runs code from releases signed by the recorded key" "the install says who runs updates"
    run again cli install --system --auto-update
    check_rc 0 "the same install again"
    check_has "$OUTF" "already set up" "the task is not made twice"
    commits
    s4u_probe
    inspect
    interrupted
    for n in "$ACCT_BATCH" "$ACCT_PLAIN"; do before[$n]="$(acct_state "$n")"; done
    updater
    evidence updated
    teardown
    evidence uninstalled
    for n in "$ACCT_BATCH" "$ACCT_PLAIN"; do
        check_eq "$(acct_state "$n")" "${before[$n]}" "$n: update and uninstall --system leave the account's .gitconfig and state untouched"
    done
    without_config
    unchanged
}

fixture prepare prepare || exit 1
fixture accounts accounts || exit 1
main
