# Claude Code: the #132 fact check

Observations of the Claude Code CLI behind the [adapter contract](llm-scan.md#claude-code-adapter): the #132 fact check (T0,
2026-12-08; the dead proxy T15, 2026-12-09), for the CLI versions named, not re-run since. A new adapter repeats these checks for its
CLI ([adding a CLI adapter](llm-cli-adapters.md)).

An "isolated run" is the adapter's command line on a 3-line synthetic diff on stdin, from an empty private folder, under `env -i` with
only the variables named, with a small findings-only schema instead of the shipped one.

| Platform | Install form | Versions |
|---|---|---|
| Linux x86_64 (Rocky 9) | native installer | 2.1.339 (every case), 2.1.336 (baseline, not logged in, auto-memory, persistence), 2.1.337 (`--version` only) |
| Windows Server 2019, Git for Windows 2.56 bash | native installer | 2.1.339 |
| macOS 12 x86_64, from ssh, login by `CLAUDE_CODE_OAUTH_TOKEN` | native installer | 2.1.339 |

Not checked: npm, Homebrew and the Windows `.cmd` forms (not installed anywhere); on macOS the project `CLAUDE.md` and skill
canaries, a system-call trace, the unmeetable-schema and dead-proxy cases.

## Command line

- Every flag of the isolated run is accepted by 2.1.336 and 2.1.339 on all three platforms, `--setting-sources ""` included.
  `--bare` ignores the OAuth login.
- `--json-schema` takes the schema text: a path or invalid JSON fails with `Error: --json-schema is not valid JSON`, exit 1, nothing
  on stdout. A missing `--system-prompt-file` fails with `Error: System prompt file not found: <path>`, exit 1.
- An empty stdin fails at once: `Error: Input must be provided either through stdin or as a prompt argument when using --print`,
  exit 1.
- `--model sonnet` is an alias the CLI resolves (2.1.339: `claude-sonnet-5-5`). An unknown model: exit 1, `is_error` true,
  `api_error_status` 404, stderr `[claude-code:unrecognized_model] {...}`.
- **An unknown `--effort` is not an error:** `Warning: Unknown --effort value '<v>' — ignoring it and using the default effort. ...`
  on stderr, a normal answer, exit 0; the envelope does not report the effort used. Valid: `low`, `medium`, `high`, `xhigh`, `max`.
  Accepted limit: the version gate is a minimum, so a later build that dropped `low` would answer at the default effort (slower,
  more expensive, still a valid scan).
- Four isolated runs in parallel all answered (Linux).

## The envelope

- stdout held one line, one JSON object; stderr was empty on success except for the effort warning. The field list varied by case
  and is not a contract.
- **`structured_output` is a top-level key present only when the CLI accepted an object for the schema** (absent, not `null`,
  otherwise). `result` repeats the answer as a JSON string, so the envelope is about twice the answer: the 1 MiB cap counts stdout bytes.
- **`subtype` is `success` even when `is_error` is true.**
- Key names repeat in nested objects (`type`, `input_tokens`, ...): a duplicate-key check compares keys within one object only.

| Case (where observed) | Exit | stdout | Signal in the envelope |
|---|---|---|---|
| success (all three) | 0 | envelope | `is_error` false, `structured_output` object |
| schema the answer cannot meet (Linux) | 0 | envelope | `is_error` false, no `structured_output`, `result` is prose |
| not logged in (all three) | 1 | envelope | `is_error` true, `api_error` `no_credential`, `result` `Not logged in · Please run /login`, stderr empty |
| unknown model (all three) | 1 | envelope | `is_error` true, `api_error_status` 404 |
| SIGINT (Linux, macOS) | 0 | envelope | `is_error` true, `subtype` `error_during_execution`, `terminal_reason` `aborted_streaming`, no `result` |
| SIGINT (Windows, Git Bash `kill -INT` at 1 s) | 130 | a complete success envelope | none: the exit status and the envelope disagree |
| SIGTERM / SIGKILL / SIGHUP (Linux, macOS) | 143 / 137 / 129 | empty | none |
| SIGTERM / SIGKILL (Windows) | 143 / 137 | empty | none; no `claude.exe` left |
| unreachable proxy (Linux, `HTTPS_PROXY` to a closed port) | — | empty | no output, still running at 150 s when killed |

A runner that stops the CLI records that it did: the exit status alone does not say so.

## Not logged in

`api_error` = `no_credential` with `is_error` true, exit 1, no stderr: Linux 2.1.339 and 2.1.336, Windows (also with `HOME` and
`USERPROFILE` pointing to an empty folder), macOS from ssh without the token. `CLAUDE_CONFIG_DIR` pointing to a folder without a login
gives the same (Linux). The `result` text is for people and may change.

## Engine health

Linux 2.1.339, one run per row: a local stand-in API (through `ANTHROPIC_BASE_URL` with a fake API key, probe only) answering every
request with one scripted error, and the real API with a fake OAuth token. Nothing real was exhausted.

| Case | Exit | `api_error_status` | `api_error_type` | `result` (for people; may change) |
|---|---|---|---|---|
| 429 rate limit | 1 | 429 | `rate_limit_error` | `API Error: Request rejected (429) · <server message>` |
| 429 usage limit (`anthropic-ratelimit-unified-status: rejected`, a reset header) | 1 | 429 | `rate_limit_error` | as above |
| 529 overloaded | 1 | 529 | `overloaded_error` | `API Error: 529 Overloaded. This is a server-side issue, usually temporary ...` |
| 400 credit balance too low | 1 | 400 | `invalid_request_error` | `Credit balance is too low` |
| 401 with an API key | 1 | 401 | `authentication_error` | `Invalid API key · Fix external API key` |
| 401, real API, invalid OAuth token | 1 | 401 | `authentication_error` | `Failed to authenticate. API Error: 401 OAuth access token is invalid.` |

- Every case: `is_error` true, `subtype` `success`, `terminal_reason` `api_error`, stderr empty, no `api_error` key.
- **Retries:** by default the 429, 529 and API-key 401 runs made 11 requests over about 180 s; `CLAUDE_CODE_MAX_RETRIES=0` ended
  each after one request in about 1 s (the 400 made one request either way). The variable bounds the count, not the time.
- **No reset time** reaches the envelope, not even when the 429 carried `anthropic-ratelimit-unified-reset`.
- **Dead proxy (CLI 2.1.340, T15):** `api_error_status` null, `api_error` `connection_failed`, exit 1, empty stderr; the result
  names `ECONNREFUSED` (`ENOTFOUND` for a host that does not resolve). The CLI gave up after about 19 s. The stand-in's
  `connection-failed` mode replays it.

## Environment and login

- **Linux:** `HOME`, `TMPDIR` and `PATH=/usr/bin:/bin` are enough. The login is `$HOME/.claude/.credentials.json` with
  `$HOME/.claude.json`; `CLAUDE_CONFIG_DIR` moves the whole folder, the login included.
- **Windows:** `HOME` plus `SYSTEMROOT`, or `USERPROFILE` plus `SYSTEMROOT`, each answered; the login is
  `%USERPROFILE%\.claude\.credentials.json`. With neither `HOME` nor `USERPROFILE` set the CLI still found it; both pointing to
  another folder override it. The names the MSYS runtime adds to a native child: [the CLI runner](llm-scan.md#the-cli-runner).
- **macOS:** the interactive login is a keychain item, not a file. From ssh the keychain is locked ("User interaction is not
  allowed") and the CLI answers `no_credential`; with `CLAUDE_CODE_OAUTH_TOKEN` (from `claude setup-token`), `HOME`, `TMPDIR`
  and the token answered. On a desktop session (the maintainer's run) the keychain login works under the allow-list only when
  `USER` is set.
- `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` was honoured on all three platforms and versions.

## Install forms and the child `PATH`

- **Native installer, Linux:** `~/.local/bin/claude` links to `~/.local/share/claude/versions/<version>`, one ELF executable needing
  nothing on `PATH`. A system-call trace showed it starting only `/bin/sh -c "/usr/bin/ps -o command= -p <parent pid>"` and itself as
  `rg --files --hidden <cwd>`, which lists the file names in the cwd: the cwd must be empty. No child was left after it exited.
- **Native installer, macOS:** the same layout, Mach-O, answered with no `PATH`; a 0.1 s `ps` poll saw no child.
- **Native installer, Windows:** `%USERPROFILE%\.local\bin\claude.exe`, no `.cmd` or `.ps1` shim; `--version` runs under
  `env -i PATH=/usr/bin`.
- **npm** (package `@anthropic-ai/claude-code` 2.1.339, read, not run): `bin/claude.exe` is a 500-byte placeholder the postinstall
  script replaces with the native binary. Without it (`--ignore-scripts`, `--omit=optional`) the placeholder prints an error and
  exits 1 under a shell (the stand-in's `broken-install` mode).

## Isolation

A control is the same canary repository run without the isolating flags.

| Mechanism | Control | Isolated run |
|---|---|---|
| project hooks (`.claude/settings.json`), all three | ran | none ran: empty cwd, cwd = the repository, on Linux and Windows also with inherited `GIT_DIR`/`GIT_WORK_TREE` |
| project MCP server (`.mcp.json`, `enableAllProjectMcpServers`), all three | started | not started |
| project `CLAUDE.md`, Linux | followed | not followed |
| project skill, Linux and Windows | discovered | not discovered (bundled skills still are); whether one can start with `--tools ""` was not tested |
| user `~/.claude/settings.json` hooks, Linux | no control | the file is opened; the trace shows no process besides `ps` and `rg` |
| user `~/.claude/CLAUDE.md`, Linux | no control | never opened |
| **auto-memory** from an empty cwd, all three | — | **followed** (Linux 3 of 3); not followed with `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` |

- **The flags do not stop auto-memory.** The CLI loads `~/.claude/projects/<cwd>/memory/MEMORY.md`, the cwd with every character
  outside `A-Za-z0-9` turned into `-`. The evidence is the canary in the answer; the debug log does not record it.
- **Managed settings:** the CLI probes `/etc/claude-code/managed-settings.json`, `managed-settings.d/`, `/etc/claude-code/CLAUDE.md`
  and `/etc/claude-code/.claude/{rules,skills}`. A populated one was not tested; the CLI's help says managed settings still apply.
  They belong to the machine's administrator, like the CLI.

## What the CLI writes

Linux 2.1.339, an isolated run, from a trace of files opened for writing:

- `~/.claude/sessions/<pid>.json`, `<pid>.<hash>.key` and `~/.local/state/claude/locks/<version>#<pid>.lock`: removed at exit.
- `~/.claude/plugins/store/cc-plugin-agents-md_builtin-<hash>.json` every run (Windows and macOS too); `~/.claude.json` in some runs,
  without the run's folder name.
- `$TMPDIR/cc-socks/<pid>.sock`, removed at exit (a SIGKILL leaves it).
- macOS with the token also wrote `~/.claude/remote-settings.json*` and `~/.claude/policy-limits.json*`.
- No transcript under `~/.claude/projects/`; without `--no-session-persistence` the CLI writes one, even when not logged in (macOS).

**Persistence:** a random token placed in the prompt and stdin, and repeated by the model, was not found as plain text in any file
newer than the run under the home folder and the temporary folders, outside the run's private folder (Linux 2.1.339 and 2.1.336,
Windows and macOS 2.1.339); a Linux trace of the write calls showed it only in the CLI's stdout file. Not searched: unreadable
files, files removed before the search, encoded or partial copies, memory-mapped writes and other file systems.

## Version check

`<cli> --version` printed `<x.y.z> (Claude Code)` and a newline with exit 0 on all three, under `env -i PATH=/usr/bin`. On Linux it
took about 45 ms, made no network connection, started no process, wrote nothing under `HOME` and worked with a `HOME` that does not
exist. Isolation and effort were observed only on the versions above: a later version that changes them is a known risk.
