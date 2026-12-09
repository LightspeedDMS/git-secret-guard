# shellcheck shell=bash
# ^ invariant sourced after tests/support/lib.sh by every test starting the claude stand-in (tests/stubs/claude); modes in tests/scan/README.md
# ^ why a private 0755 copy, not tests/stubs/claude itself; the locator refuses a group-writable folder and a file inside the repository
# ^ coupled tests/stubs/claude reads $HOME/.gsg-claude-standin/scenario; mode and log_dir come from here, a test adds any other key

CLAUDE_STANDIN_DIR=""
CLAUDE_STANDIN_BIN=""
CLAUDE_STANDIN_LOG=""
CLAUDE_STANDIN_PID=""
CLAUDE_STANDIN_ENV=()
CLAUDE_STANDIN_RUN_ENV=()
CLAUDE_STANDIN_ARGV=()

# ^ invariant claude_standin_install [DIR] copies the stand-in into DIR (default $SANDBOX/claude-bin) and sets CLAUDE_STANDIN_BIN to what a locator finds
# ^ external Windows looks for claude.exe, next claude.cmd; the .cmd names the recorded bash, a shebang means nothing there
# ^ why the recorded bash in the shebang, not env bash; a child PATH of system folders finds bash 3.2 first on macOS
claude_standin_install() {
    local dir="${1:-$SANDBOX/claude-bin}" bash_win
    mkdir -p -- "$dir" && chmod 755 -- "$dir" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        cp -- "$STUBS_DIR/claude" "$dir/claude-standin.sh" || return 1
        bash_win="$(cygpath -w "$TEST_RECORDED_BASH")" || return 1
        printf '@"%s" "%%~dp0claude-standin.sh" %%*\r\n' "$bash_win" >"$dir/claude.cmd" || return 1
        CLAUDE_STANDIN_BIN="$dir/claude.cmd"
    else
        { printf '#!%s\n' "$TEST_RECORDED_BASH" && tail -n +2 -- "$STUBS_DIR/claude"; } >"$dir/claude" || return 1
        chmod 755 -- "$dir/claude" || return 1
        CLAUDE_STANDIN_BIN="$dir/claude"
    fi
    CLAUDE_STANDIN_DIR="$dir"
}

# ^ invariant claude_standin_scenario MODE [KEY=VALUE...] writes the scenario under the sandbox HOME and empties the log folder CLAUDE_STANDIN_LOG
claude_standin_scenario() {
    local dir="$SANDBOX/home/.gsg-claude-standin" kv
    CLAUDE_STANDIN_LOG="$SANDBOX/claude-log"
    rm -rf -- "$CLAUDE_STANDIN_LOG" && mkdir -p -- "$dir" "$CLAUDE_STANDIN_LOG" || return 1
    {
        printf 'mode=%s\nlog_dir=%s\n' "$1" "$CLAUDE_STANDIN_LOG"
        shift
        for kv in "$@"; do printf '%s\n' "$kv"; done
    } >"$dir/scenario"
}

# ^ invariant claude_standin_env fills CLAUDE_STANDIN_RUN_ENV as the hook will; only HOME, a private TMPDIR, the CLI folder plus system folders
# ^ invariant CLAUDE_STANDIN_ENV adds NAME=value pairs (a login variable); the empty cwd $SANDBOX/claude-cwd is made again
claude_standin_env() {
    local path="$CLAUDE_STANDIN_DIR:/usr/bin:/bin"
    CLAUDE_STANDIN_RUN_ENV=(HOME="$SANDBOX/home" TMPDIR="$SANDBOX/claude-tmp" CLAUDE_CODE_DISABLE_AUTO_MEMORY=1)
    rm -rf -- "$SANDBOX/claude-cwd" && mkdir -p -- "$SANDBOX/claude-cwd" "$SANDBOX/claude-tmp" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        path="$path:$TEST_SYSTEM32"
        CLAUDE_STANDIN_RUN_ENV+=(SYSTEMROOT="$SYSTEMROOT")
    fi
    CLAUDE_STANDIN_RUN_ENV+=(PATH="$path" "${CLAUDE_STANDIN_ENV[@]}")
}

# ^ invariant claude_standin_run STDIN_FILE [ARG...] runs the copy in the empty cwd; the raw stdout stays in $SANDBOX/.out for byte checks
claude_standin_run() {
    local input="$1"
    shift
    claude_standin_env || return 1
    # shellcheck disable=SC2016 # $1 and $@ belong to the child shell
    run_cap bash -c 'cd -- "$1" && shift && exec "$@"' _ "$SANDBOX/claude-cwd" env -i "${CLAUDE_STANDIN_RUN_ENV[@]}" "$CLAUDE_STANDIN_BIN" "$@" <"$input"
}

# ^ invariant claude_standin_start STDIN_FILE [ARG...] starts the copy in the background, its own process group off Windows; pid in CLAUDE_STANDIN_PID
# ^ external Git for Windows has no setsid; a test stops the tree there with taskkill /T
claude_standin_start() {
    local input="$1"
    shift
    claude_standin_env || return 1
    local -a lead=()
    if [ -n "$TEST_SETSID" ]; then lead=("$TEST_SETSID"); fi
    # shellcheck disable=SC2016 # $1 and $@ belong to the child shell
    "${lead[@]}" bash -c 'cd -- "$1" && shift && exec "$@"' _ "$SANDBOX/claude-cwd" env -i "${CLAUDE_STANDIN_RUN_ENV[@]}" "$CLAUDE_STANDIN_BIN" "$@" \
        <"$input" >"$SANDBOX/.out" 2>"$SANDBOX/.err" &
    # shellcheck disable=SC2034 # read by the tests sourcing this file
    CLAUDE_STANDIN_PID=$!
}

# ^ invariant claude_standin_flags SCHEMA_FILE fills CLAUDE_STANDIN_ARGV with the flags of #132's Isolation row, the schema inline on one line
# ^ external cmd %* of a .cmd shim ends an argument at its first newline; a multi-line schema reached the stand-in as "{" on Windows
claude_standin_flags() {
    local schema
    schema="$("$TEST_JQ" -c . "$1")" && [ -n "$schema" ] || return 1
    # shellcheck disable=SC2034 # read by the tests sourcing this file
    CLAUDE_STANDIN_ARGV=(-p --tools "" --setting-sources "" --strict-mcp-config --disable-slash-commands --no-session-persistence
        --output-format json --model sonnet --effort low --system-prompt-file "$GSG_PROJECT/lib/scan/llm-prompt.md" --json-schema "$schema")
}

# ^ invariant claude_standin_one_log SUFFIX prints the one file of the last call ending in .SUFFIX (log or stdin); rc 1 unless exactly one
claude_standin_one_log() {
    local -a files=("$CLAUDE_STANDIN_LOG"/*."$1")
    [ "${#files[@]}" -eq 1 ] && [ -f "${files[0]}" ] || return 1
    printf '%s' "${files[0]}"
}
