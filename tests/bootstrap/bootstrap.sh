#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2034
# ^ order sourced after tests/support/lib.sh by the tests/bootstrap files; real git, a local bare origin with annotated tags, a recording stand-in CLI
# ^ invariant offline, nothing outside the sandbox; the clone path a test passes (GSG_CLONE_DIR) or the default under the sandbox HOME

BS_SRC="" BS_ORIGIN="" BS_URL="" BS_CO="" BS_LOG="" BS_PLAN=""
# ^ invariant the summary line the stand-in doctor prints; a doctor warning of the script must carry it
BS_SUMMARY='summary: 3 repos, 3 covered'
BS_SUPPORT='https://github.com/LightspeedDMS/git-secret-guard/issues'

# ^ invariant the stand-in logs "run ARGS", the VERSION of its tree ($0 with \ as /; the .cmd passes %~dp0) and what its stdin is (tty, data, eof)
# ^ invariant install call N follows line N of BS_PLAN ("CODE", "CODE|stderr text" or "CODE|stderr text|FLAG"), exit 0 past the end
# ^ invariant FLAG goes to GSG_INSTALL_HINT_FILE, its path to BS_LOG.where; the log says hint set, stale or unset; status and doctor follow BS_*_RC
bs_stub_text() {
    cat <<'EOF'
#!/bin/sh
log="$BS_LOG"
me="$(printf '%s\n' "$0" | tr '\\' '/')"
printf 'run %s\n' "$*" >>"$log"
printf 'version %s\n' "$(cat "${me%/*}/../VERSION")" >>"$log"
case "$1" in
    install)
        if [ -t 0 ]; then
            printf 'stdin tty\n' >>"$log"
        elif IFS= read -r line; then
            printf 'stdin data\n' >>"$log"
        else
            printf 'stdin eof\n' >>"$log"
        fi
        if [ -z "${GSG_INSTALL_HINT_FILE:-}" ]; then
            printf 'hint unset\n' >>"$log"
        elif [ -e "$GSG_INSTALL_HINT_FILE" ]; then
            printf 'hint stale\n' >>"$log"
        else
            printf 'hint set\n' >>"$log"
        fi
        if [ -n "${GSG_INSTALL_HINT_FILE:-}" ]; then printf '%s\n' "$GSG_INSTALL_HINT_FILE" >"$log.where"; fi
        n="$(grep -c '^run install' "$log")"
        row="$(sed -n "${n}p" "$BS_PLAN" 2>/dev/null)"
        code="${row%%|*}"
        [ -n "$code" ] || code=0
        rest=""
        case "$row" in *'|'*) rest="${row#*|}" && printf '%s\n' "${rest%%|*}" >&2 ;; esac
        case "$rest" in *'|'*) if [ -n "${GSG_INSTALL_HINT_FILE:-}" ]; then printf '%s\n' "${rest#*|}" >"$GSG_INSTALL_HINT_FILE"; fi ;; esac
        exit "$code"
        ;;
    status)
        echo "status: everything is in place"
        exit "${BS_STATUS_RC:-0}"
        ;;
    doctor)
        echo "doctor: the machine report"
        echo "$BS_SUMMARY_LINE"
        exit "${BS_DOCTOR_RC:-0}"
        ;;
esac
exit 0
EOF
}

bs_release() {
    printf '%s\n' "$1" >"$BS_SRC/VERSION" || return 1
    gitx -C "$BS_SRC" add -A && gitx -C "$BS_SRC" commit -q --no-verify -m "release $1" && gitx -C "$BS_SRC" tag -a "v$1" -m "v$1"
}

bs_publish() { gitx -C "$BS_SRC" push -q origin main --tags; }

# ^ invariant origin holds v1.0.0 on main; the clone path is the default under the sandbox HOME
# ^ external bin\git-secret-guard.cmd is what bootstrap/install.ps1 runs; it starts the same stand-in with the bash BS_BASH names (Windows only)
bs_setup() {
    BS_SRC="$SANDBOX/bs-src" BS_ORIGIN="$SANDBOX/bs-origin.git" BS_CO="$SANDBOX/home/.local/src/git-secret-guard"
    BS_URL="file://$BS_ORIGIN" BS_LOG="$SANDBOX/bs.log" BS_PLAN="$SANDBOX/bs.plan"
    rm -rf -- "$BS_SRC" "$BS_ORIGIN" "$SANDBOX/home/.local" "$BS_LOG" "$BS_LOG.where" "$BS_PLAN" || return 1
    : >"$BS_PLAN" || return 1
    gitx init -q "$BS_SRC" && mkdir -p -- "$BS_SRC/bin" || return 1
    bs_stub_text >"$BS_SRC/bin/git-secret-guard" && chmod 755 "$BS_SRC/bin/git-secret-guard" || return 1
    printf '@echo off\r\n"%%BS_BASH%%" "%%~dp0git-secret-guard" %%*\r\nexit /b %%ERRORLEVEL%%\r\n' >"$BS_SRC/bin/git-secret-guard.cmd" || return 1
    bs_release 1.0.0 || return 1
    gitx clone -q --bare "$BS_SRC" "$BS_ORIGIN" && gitx -C "$BS_SRC" remote add origin "$BS_ORIGIN"
}

bs_plan() { printf '%s\n' "$@" >"$BS_PLAN"; }

# ^ invariant the environment of a run; git of the suite first on PATH, the stand-in's knobs, the test's EXTRA_ENV last (a later value wins)
bs_env() {
    BS_ENV=("${GSG_ENV[@]}" PATH="${GIT%/*}:$TEST_BASE_PATH" GSG_REPO_URL="$BS_URL" BS_LOG="$BS_LOG" BS_PLAN="$BS_PLAN"
        BS_SUMMARY_LINE="$BS_SUMMARY" "${EXTRA_ENV[@]}")
}

bs_log() { if [ -f "$BS_LOG" ]; then cat -- "$BS_LOG"; fi; }

bs_tag_commit() { gitx -C "$BS_SRC" rev-parse "refs/tags/$1^{commit}"; }

# ^ coupled doc:auto-update.md#what-one-run-does step 4 to 6; full, origin, on main, clean, HEAD at the tag => update is no skip
bs_assert_clone_at() {
    local co="$1" tag="$2"
    assert_eq "$(gitx -C "$co" rev-parse --is-shallow-repository)" false "the clone is full"
    assert_eq "$(gitx -C "$co" remote get-url origin)" "$BS_URL" "origin is the repository"
    assert_eq "$(gitx -C "$co" symbolic-ref HEAD 2>&1)" refs/heads/main "HEAD is on main"
    assert_empty "$(gitx -C "$co" status --porcelain --untracked-files=no)" "no change to a tracked file"
    assert_eq "$(gitx -C "$co" rev-parse HEAD)" "$(bs_tag_commit "$tag")" "HEAD is the commit of $tag"
    gitx -C "$co" rev-parse --verify -q refs/remotes/origin/main >/dev/null || fail "origin/main is known to the clone"
    assert_eq "$(gitx -C "$co" rev-parse --verify -q "refs/tags/$tag")" "$(gitx -C "$BS_SRC" rev-parse "refs/tags/$tag")" "the tag is in the clone"
}
