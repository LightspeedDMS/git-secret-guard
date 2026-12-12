# The LLM scan

The pre-commit hook can check staged changes for sensitive information that has no fixed pattern, such as internal hostnames
and names of people. This check is on by default and runs after TruffleHog and Betterleaks pass. The adapter runs Claude
Code on your machine and Claude Code sends the request to its configured provider. See the [adapter command line](#command-line)
for the fixed model and effort.

## What leaves your machine

- Staged added lines and names of new files, including rename destinations and new empty files. Merge commits send only
  lines and names new relative to every parent, without unchanged context.
- Up to three unchanged context lines on each side of an ordinary change. Both local scanners check that context offline.
  The hook substitutes `[withheld]` for flagged context. A finding without a usable range withholds the affected file's
  context. An incomplete scanner result, an unattributable finding, or a scanner that reports a hit without a readable row
  withholds the whole context scope.
- Paths of changed files already at HEAD, and the rule fields, globs and text of
  [description exceptions](llm-allow.md#walkthrough) from HEAD. File sections carry a code or settings label. Hunk labels
  from the source are omitted. Control bytes such as the CR of CRLF are represented by `?`.

The hook excludes removed lines, unstaged edits, the commit message, and Git's author and committer metadata from the
request. A name or email written in an added line travels as line content. The hook also excludes binary and LFS files,
[LLM-skipped paths](llm-allow.md#walkthrough) and [paths excluded from the local scan](exemptions.md#secret-scan-ignore-skip-paths).
That includes `.secret-scan-ignore` itself when one of HEAD's patterns matches it, though the pattern scan always
scans it. Content admitted by a local scanner's marker or allowlist can still be sent. Literal values, organization
entries and reasons from the allow file are used locally. Only description entries become an allow-file header in the
request.

The [repository scan](audit.md#the-llm-pass) (`git-secret-guard scan`) reuses this step for every commit of a history and also
sends each commit's message, as a section `=== :message <commit>`. The shared prompt describes that section; the hook never writes
one, so a commit check sends exactly what it sent before (the prompt's pinned digest in `llm_scan_assets_ok` changed, the notice
revision `GSG_LLM_NOTICE_REV` did not).

The adapter starts in an empty private directory and receives the commit data on stdin. Claude Code runs with tools,
ordinary setting sources, slash commands, session persistence and auto-memory disabled, and with strict MCP configuration.
The child gets a restricted environment for login and connectivity, without Git variables or exported functions. Its
launch configuration governs what the CLI can load. Claude Code still has access to its own login and can write its own
operational files. See [environment and login](#environment-and-login), [isolation](#isolation) and
[what the CLI writes](#what-the-cli-writes) for the adapter details.

## Notice and controls

[Install shows the notice](install.md#what-install-does). The first commit that would send data shows
`git-secret-guard: new LLM check`, records the notice, and sends nothing. The next eligible commit can dispatch.
The notice describes the transfer and both ways to turn the check off. A release that changes what is sent shows the
notice once more, and that commit is not checked by the LLM step.

```bash
git-secret-guard llm-scan enable
git-secret-guard llm-scan disable
git-secret-guard llm-scan timeout 120
git-secret-guard llm-scan cli claude
```

`enable` turns the check on and clears cooldowns. `disable` turns it off across repositories until the next install:
every install, the automatic update's included, turns it back on, keeps the cooldowns and lists the change in its
output, `status` and `doctor` ([install.md](install.md#what-install-does)). The timeout defaults to 60 seconds
and accepts whole seconds from 10 to 600. `cli` takes a registered adapter name. The default and only registered name is
`claude`. An unregistered name exits 1 and lists the registered names. A setting that cannot be saved exits 1 and reports
the write failure.

Run these Git commands from the repository to opt out and to remove that opt-out, respectively:

```bash
git config --local gsg.llmScan false
git config --local --unset gsg.llmScan
```

Only the repository-local key counts. The pattern scanners keep running with either opt-out in place.
The next install removes a `gsg.llmScan false` it can reach, like the hook switches
([exemptions.md](exemptions.md#local-switches)).
Install's GitHub Desktop and SmartGit self-checks set it in their scratch repositories, so their probe commits never
show the first-use notice, warn or start a cooldown.
If the settings file is unreadable or malformed, or Git cannot read the local key as a boolean, the hook warns and sends
nothing. Use `llm-scan enable` or `llm-scan disable` to rewrite the settings file. This requires a writable state directory
and a settings path that can be replaced by a rename. For an invalid repository setting, set the local key to a valid
boolean or remove it.

## Limits and commit outcomes

One LLM timeout bounds each wait of the LLM step. The first deadline starts when the step begins, after the pattern scan
passes and the payload is prepared, and covers the allow-file and CLI checks. It restarts after the TruffleHog check before
dispatch (a scan only when TruffleHog was [left to `commit-msg`](scan.md#trufflehog-at-commit-msg), run before anything is
sent; otherwise the check returns at once), and then covers the wait for the context scan; context not scanned by then is
withheld. Dispatch gets its own deadline, which starts after the context scan. So the lookup, the context wait and dispatch
each have up to one LLM timeout, and that TruffleHog scan takes time from none of them. That TruffleHog scan and the
context scanners stop at the scanner time limit (`SCAN_TIMEOUT_SECONDS`), as the pattern scan does. The hook can finish validating
returned answers after it stops dispatch. A chunk closes after the row that reaches 100 KiB or 2,000 added rows. A continued ordinary hunk repeats up to three of its own preceding rows as context. Up to four chunks run at once. Rows larger than 256 KiB are withheld and identified as unchecked.
At the dispatch deadline the hook stops active jobs and accounts for pending work. Findings returned before the deadline still block.
Each commit costs the pattern scan's few seconds, mostly TruffleHog's start-up, plus the LLM step. In the benchmark of
the earlier prompt (issue #133), a held-out commit took 8.6 to 9.7 s at the 95th percentile. Each deadline is 60 s by
default, 10 to 600 s with `llm-scan timeout`.

The model reports a value only when it is real and specific to the organization, not public, and useful to an attacker or
harmful to a person ([`lib/scan/llm-prompt.md`](../lib/scan/llm-prompt.md)). When it is unsure of any of the three, it
leaves the value out. A name, handle or address that only says who wrote, owns, maintains or reviews the code is not reported,
so ownership files such as `CODEOWNERS` normally pass. An allow entry covers a model finding there
([ownership files](exemptions-llm.md#ownership-and-attribution-files)).

The step does not report a bare security control setting, such as a disabled certificate check or an open firewall
rule. It reports a written note that ties a security gap to the organization's systems, in a comment or in a prose string
inside JSON or YAML.

An unavailable check normally lets the commit proceed with one warning, such as:

```text
git-secret-guard: WARNING: LLM check skipped (claude: not found); not checked: this commit; shown again at most once a day; turn the check off with git-secret-guard llm-scan disable
```

When available, the warning lists unchecked paths or path and line numbers. A new name stays masked as `new file <N>` until
verified clean. Warning text comes from the hook and omits CLI stderr and envelope text. A state write failure can add its
own warning.

| Cause | Text inside the warning | Default cooldown |
|---|---|---|
| CLI missing | `not found` | 24 hours, without a warning while it holds |
| CLI refused by the locator | `refused: <reason>` if a reason is available | None |
| Version refused | `version <version> not supported` | None |
| Login missing or expired | `not logged in` | None |
| Quota exhausted | `usage limit reached` | 30 minutes |
| Rate limit | `rate limited` | 5 minutes |
| Provider failure | `service unavailable` | 5 minutes |
| Network failure (a dead proxy, a refused connection, a host that does not resolve) | `network unreachable` | 5 minutes |
| Deadline | `no answer within <seconds> s` | 30 minutes if no chunk finished with an answer or other engine result |
| CLI failed or returned no usable answer object | `did not run correctly`, sometimes with `(exit <n>)` | None |
| Local preparation or launch failure | `local problem`, with a detail when available (`scratch`, `jq`) | None |

Cooldowns apply per adapter. If an adapter reports a future reset time, the hook uses it, capped at 24 hours. While the
cooldown holds, the hook skips discovery and dispatch and appends `retrying after <HH:MM>, or now with git-secret-guard llm-scan enable`
to the warning. A cooldown that ends on another local day shows its date, `<YYYY-MM-DD HH:MM>`, here and in status. A missing CLI is the exception: its warning appears on the first eligible commit and then at most once a day,
and while its cooldown holds a commit passes without a warning. `git-secret-guard llm-scan disable` silences it until the next install,
and `llm-scan enable` clears the cooldown: run it after [installing Claude Code](#status-and-doctor). If
the hook cannot save that cooldown, it says `could not save the LLM cooldown`, leaves out the once-a-day hint and warns
again on the next commit. A malformed or out-of-range cooldown is ignored.

The hook prepares the payload and the context scope in its scratch folder before the pattern scan. If it cannot create
that folder or write its files there (a full disk, for example), the check is unavailable with `local problem: scratch`
and the commit passes once the pattern scan does. The scanners of the context scope start only once a usable CLI is found
outside a cooldown, so a commit that sends nothing starts none. If they cannot start, nothing is sent: the check is
unavailable with `local problem: context scan`. A Git or parsing failure while preparing the payload blocks as an
internal failure, `the LLM check failed inside git-secret-guard (payload preparation)`, because it may be a defect in the
hook rather than in the machine. The Claude adapter reads an error with no HTTP status and a cause of `connection_failed`
or none as a network failure (Claude Code 2.1.340 behind a dead proxy reports `connection_failed`). It reports no reset time.
It treats HTTP 429 as rate limiting. See [engine health](#engine-health-limits-outages-expired-login).
A plan usage limit also says `rate limited` with the 5-minute cooldown, because Claude Code reports it with the same
engine fields ([a known limit](rarities.md#claude-code-a-plan-usage-limit-reads-as-a-rate-limit)).

Findings use the shipped rule catalogue and report paths, lines, rule IDs and codes, with values kept private. Below
each finding, an indented line gives the rule's plain-language summary from the catalogue. Every block by
the LLM check starts with the pattern scanners' [pass line](scan.md#how-it-works), so the output shows that the pattern
scan ran and passed. Findings follow under a header naming their count and the CLI, indented, with the count line, a fixed
"What to do" list and the `--no-verify` line. No line holds a value or text the model wrote:

```text
git-secret-guard: scanned 1 file, 2 added lines (trufflehog <x.y.z>, betterleaks <x.y.z>): no findings, 1s
git-secret-guard: 2 finding(s) from the LLM check (claude) in lines this commit adds:
  src/settings.py:6  host-name (T1592)  hard-coded; move it to configuration
    the name of a specific internal host, server, cluster or database instance
  src/settings.py:9  net-ip-address (T1590.005)  hard-coded; move it to configuration
    an IP address or CIDR block of the organization's own hosts or networks
  0 exceptions accepted, 0 findings dropped by allow entries or scope
What to do:
  1. A real value: move it to configuration or to a file git ignores, and rotate it if it is a credential.
  2. A false positive, one line: put gsg:sensitive-ok <reason> on that same line, the reason saying what the value is.
     A marker works in this commit.
  3. A false positive across files or repeated: add an entry to .sensitive-info-allow at the repository root (docs/llm-allow.md).
     .sensitive-info-allow is read from the last commit, never from the commit being made:
     commit the entry by itself first (git add <file> && git commit -m "<message>" <file>), then commit this change.
  4. To turn the check off: git config --local gsg.llmScan false (this repository), git-secret-guard llm-scan disable (every repository).
An automated agent asks its user before adding an exemption or using --no-verify.
To bypass this check for one commit: git commit --no-verify
```

A row ends in `exception rejected` when a [marker or `~` description](llm-allow.md) claim for it failed. A
warning about unchecked work comes before the header. The steps are the [inline marker](llm-allow.md#inline-markers), an
[allow entry](llm-allow.md#example-sensitive-info-allow) and the [opt-outs](#notice-and-controls). The other blocks below
print the pass line first too, then their own lines. An invalid HEAD
allow file blocks before dispatch when the commit has eligible material. See [the allow-file limits](llm-allow.md#walkthrough).
A returned answer object that breaks the contract blocks with:

```text
git-secret-guard: the LLM answer from claude broke its contract; commit blocked, retry or disable llm-scan
```

After the adapter recognizes a candidate answer, the runner rejects output over 1 MiB or with duplicate JSON keys.
A schema violation or a citation of a row or value that was never sent also blocks. An engine result with no answer
object, including prose or a refusal, is unavailable. Output that reaches the 16 MiB capture cap is treated as
unavailable before the adapter reads it.
An internal hook failure that prevents a trustworthy verdict can also block, with
`the LLM check failed inside git-secret-guard (<detail>); commit blocked, run git-secret-guard doctor`.

## Status and doctor

`git-secret-guard status` and `git-secret-guard doctor` read settings, locate the executable and show the last outcome without
starting the engine. In plain output, look for these `llm-scan:` lines:

| Level | Text after `llm-scan:` |
|---|---|
| ok | `on, claude` when the locator finds it |
| WARNING | `on, claude not found` or `on, claude refused: <reason>` |
| WARNING | `on, claude not located; git cannot name this repository's folders` (inside a repository) |
| info | `off`, `timeout <n> s` |
| WARNING | `claude skipped until <HH:MM> (<cause>)` during a cooldown, `<YYYY-MM-DD HH:MM>` when it ends on another day |
| ok, info or WARNING | `last check <HH:MM>: <outcome>`. Clean is ok. Unavailable, invalid-answer, hook-error and allow-invalid are warnings. A finding count or cause can follow the outcome. |
| WARNING | `last check unreadable; the next commit writes a new record` |
| info | `off for this repository (gsg.llmScan=false)` |
| WARNING | `gsg.llmScan of this repository cannot be read; set it to true or false` |

Times are local. The last outcome and timeout are shown even while disabled if available. The outcome record contains
classes and counts without paths, values or model text. Unreadable or invalid settings produce a settings warning with
the repair command instead of machine-level state lines. These LLM lines do not change either command's exit status.
Inside a repository, `status` leaves out its work tree, Git directory and common directory as the hook does, so a
Claude Code found only inside them reads `on, claude not found`. Doctor lists repository-specific findings for
[the repositories it checks](doctor.md#repository-discovery). If the machine locator finds Claude Code but the repository-specific lookup cannot find it, doctor warns
`llm-scan: claude is not found when this repository's folders are excluded`, or
`llm-scan: claude cannot be located here; git cannot name this repository's folders` when git cannot name them.

The missing-Claude warning in `status` and `doctor` is standing while the check is enabled and the locator cannot find
Claude Code; at commit time it appears at most once a day. Install Claude Code in a trusted location available to the
locator, or turn off the check machine-wide with `git-secret-guard llm-scan disable`. A repository opt-out leaves the
machine setting enabled.

If you install Claude Code while the 24-hour cooldown of a missing CLI holds, your commits get no LLM check and no
message until that cooldown ends. Run `git-secret-guard llm-scan enable` after installing it: that clears the cooldown,
so the next commit is checked.

On an Intel Mac, Homebrew leaves `/usr/local/bin` writable by the `admin` group. A Claude Code installed there with
`npm install -g` is refused on every commit with a `refused: ... is group-writable` reason, because the locator cannot tell
on macOS who else is in that group; a refusal starts no cooldown. Install Claude Code with its native installer, which
puts it in `~/.local/bin`, or remove the group write bit from the folder the reason names (`chmod g-w <folder>`, with
`sudo` when you do not own it).

## Maintainer notes

### Orchestrator

`lib/scan/llm-scan.sh` and `lib/scan/llm-context.sh` run in the hook worker. The worker reads settings and the repository
opt-out before it prepares the extra context scope. Each scanner writes that scope to a private directory. The worker
uses report metadata to associate findings with the staged paths and line ranges. If a diagnostic has no reliable path,
all context in the private scope is withheld. `llm_context_collect` keeps each scanner's rows apart (`<scanner>.private`)
and fails the whole scope when a scanner's `<scanner>.found` marker exists without a row of its own, the same loss
`_report_cross_check` blocks on in the primary scope. The primary scanner verdict uses its own reports.

`llm_scan_prepare` builds the payload and the context tree only. `llm_scan_step` calls `llm_context_start` after
`llm_scan_before_dispatch` returns 0 (CLI located, version accepted, no cooldown), so no context scanner starts for a commit
that dispatches nothing (#161). A start failure is `unavailable:local` (detail `context scan`) and returns before dispatch; a
started scope that fails or times out still withholds the whole scope. Then `trufflehog_before_dispatch` (`hooks/secret-scan`)
runs a TruffleHog scan [left to `commit-msg`](scan.md#trufflehog-at-commit-msg) on the added lines; its block returns 1 with
no outcome recorded. Right before `llm_scan_schedule`, a `GSG_TRUFFLEHOG_CLEAN` other than 1 is a `hook-error`: only a clean
primary run with TruffleHog in it sets the flag. Tests: `tests/scan/test_trufflehog_deferral.sh`; no context scan without a CLI or
in its cooldown: `test_missing_and_refused_clis_warn_without_dispatch` (`tests/scan/test_llm_hook.sh`).

`llm_payload_collect` and `llm_payload_context` return 2 only when their scratch folder or empty scratch files cannot be
made; `llm_scan_prep_failed` turns that into `unavailable:local` (detail `scratch`), which `llm_scan_step` reports right
after the primary verdict. Every other preparation failure (Git, the extract parser, a malformed intermediate file) is
`hook-error`, because it cannot be told apart from a defect. A missing CLI starts a 24-hour cooldown in
`llm_scan_cooldown`; `llm_scan_step` adds the `llm-scan disable` hint to that warning only when no state warning is set
(a lost cooldown save would make its once-a-day claim false) and empties the warning of a commit
inside a `not-installed` cooldown, which still records the outcome `cooldown`.

`llm_scan_finish` prints a block (#140) in this order: `report_scan_pass_line` (one count rule with the clean path in
`hooks/secret-scan`), the allow-file errors `llm_scan_allow_load` held in `allow.errors` of the payload folder (straight to
stderr only when that file cannot be made), the hook-error and contract lines, the warnings, then `_llm_report_block`.
That function draws the header through `ui_prefix`, copies the merged report with bash builtins (`_report_replay`), and
prints fixed guidance sharing `GSG_REPORT_AGENT_LINE` and `GSG_REPORT_COMMIT_FIRST` with the pattern guidance. The hook adds
the `--no-verify` line last. Tests: `tests/scan/test_llm_block_output.sh`.

After the primary scan passes, the worker checks HEAD's allow file if there are candidates. It applies `[skip]` before
the notice, identity, cooldown, CLI discovery and version checks. It checks the shipped prompt, catalogue and schema
against the expected SHA-256 digests in `llm_scan_assets_ok`. Update the digest when changing any of those assets.

The suite's `GSG_ENV` sets `LC_ALL=C`, so only `test_utf8_commit_locales_preserve_payload_bytes` catches a missing export, and
each byte-sensitive command on the LLM path must set `LC_ALL=C` on the command itself or inherit it from `local -x`
since a plain `local` does not export the variable to child processes.

The first deadline starts when the LLM step begins after the primary scanners return a clean verdict. It bounds the CLI
lookup and the version probe. `llm_scan_rearm` restarts it right after `trufflehog_before_dispatch` returns 0 (at once when
TruffleHog already ran at `pre-commit`, so the re-arm happens with and without deferral), and from there it
bounds the wait for the private context scanners (`llm_context_finish` withholds the whole private scope when it runs out); the
context scanners keep running during the TruffleHog run. A second `llm_scan_rearm` starts the dispatch deadline after
`llm_context_finish` and `llm_context_stop`. So the lookup, the context wait and dispatch each have up to one
`LLM_SCAN_TIMEOUT`, the deferred TruffleHog run takes time from no LLM deadline, and the context scan takes none from dispatch (#161). Both stay bounded without it: each scanner runs under `timeout` with `SCAN_TIMEOUT_SECONDS` and a kill
grace, `run_scanners` waits for that runner as for the primary scan, and `llm_context_stop` ends the context groups.
Staged extraction and primary scanning happen before the first clock starts. The hook and runner use Bash's whole-second
`$SECONDS`. The hook stops dispatch when it observes a backward reading, also one before either re-arm (`llm_scan_rearm`
never clears `LLM_SCAN_EXPIRED`), and classifies unfinished work as a timeout. A forward jump can expire the deadline early.
Chunk launch reserves two seconds before the deadline. The launcher records its PID
before starting the CLI. At the dispatch break, the worker checks whether any
remaining jobs have completed before it stops their groups. Signal and EXIT cleanup passes the scanner, reminder and
LLM groups to one shared stop and reap operation. The worker removes temporary files before updating stopped state.
Exit cleanup releases only a settings lock held by that worker and records a stop by atomic rename without acquiring the lock.
On Windows, a chunk launcher waits outside the job directory until the worker records its PID and releases it.

Each finished result is checked against its own chunk. The report sorts findings by raw path bytes, numeric line and rule.
It suppresses repeated path, line, rule and value combinations and keeps a rejected exception annotation if any copy
carried it. A lost capture after dispatch blocks the commit because the hook cannot establish the answer verdict.
See [commit outcomes](#limits-and-commit-outcomes) for cooldown policy.

See [Adding a CLI adapter](llm-cli-adapters.md) for the discovery and execution contract.

### The CLI runner

`lib/scan/llm-run.sh` (the hook, and `scan` through `audit_scan_load`; after `lib/core/common.sh` and `lib/core/proc.sh`, before the adapters in `lib/scan/llm-cli/`) runs
one chunk as one job: `llm_run_chunk ADAPTER BIN BLOCK PROMPT SCHEMA JOB REG DEADLINE`. `DEADLINE` is an absolute `$SECONDS`
of the caller's shell, and `JOB` must not exist yet. It prints exactly one line and returns 0:

| Line | When |
|---|---|
| `valid` | the adapter found an answer object, the output is at most 1 MiB and has no duplicate key; `JOB/answer.json` holds the object |
| `invalid-answer` | an answer object exists, but the output is over 1 MiB or repeats a key within one object (raw bytes, `llm_run_duplicate_keys`) |
| `unavailable timeout` | the deadline came first (the group is killed), or had passed before the start or at dispatch (nothing is started) |
| `unavailable local` | the job folder, the registry write, the CLI's start or the poll's `sleep` failed on this machine |
| `unavailable broken` | besides the adapter's own cause: stdout or stderr reached the 16 MiB storage cap (truncated, not one document) |
| `unavailable <cause> [<reset epoch>]` | the adapter's classification, cause `login quota rate-limit provider-down network broken` |
| `hook-error` | an unknown adapter, an adapter function failing, a classify output other than exactly one vocabulary line plus LF, or a capture sink (`head -c` of stdout or stderr) failed |

The order is fixed: deadline, a lost capture, start failure, the storage cap, adapter classification at any exit status, then the 1 MiB cap and
duplicate keys, then extraction. The runner holds no policy (cooldowns, wording): the caller decides what each line means for the
commit.

- **Adapters** implement the [execution contract](llm-cli-adapters.md).
- **Process:** a launcher bash per job (`set -u`), its own process group through `proc_start_group` (on Windows, a tree
  `taskkill /T` ends). It appends its pid to `REG` before it starts the CLI, runs the CLI in a pipeline and waits; it never
  `exec`s, so a CLI wrapper that exits early leaves the tree root alive. A wrapper that exits while a child still holds its
  stdout or stderr keeps the job open until the deadline (`unavailable timeout`, the child is stopped:
  [rarity](rarities.md#llm-cli-a-wrapper-that-exits-early-with-a-child-holding-its-output)). It writes `JOB/status` (`rc N`, or `local` when the CLI
  never started). The caller polls it in bounded 0.1 s ticks until the deadline, then always stops the group, so on Linux and
  macOS a wrapper's leftover child is ended too
  ([not on Windows](rarities.md#windows-a-child-left-by-an-llm-cli-wrapper-that-exits-early)). A failing poll `sleep` stops the
  group as well and reads as `unavailable local` (on Windows a stop within the job's first second can miss processes still being
  forked: [rarity](rarities.md#windows-an-llm-job-stopped-within-its-first-second)). The deadline is checked again right before dispatch. On Windows, a `.cmd` runs
  through `cmd.exe /d /c`.
- **Version check:** `llm_run_version_line BIN JOB REG` runs `BIN --version` as a job of its own, through the same launcher, group
  and poll as a chunk (see **Environment** and **Files** below). Its environment starts empty and holds `HOME`, a private `TMPDIR`
  (`JOB/tmp`) and `PATH` = the CLI's folder plus the system folders, nothing else; cwd `JOB/cwd`, stdin `/dev/null`, stdout
  `JOB/out`. The whole tree is bounded by `LLM_RUN_VERSION_SECONDS` (10), so a wrapper's child holding stdout cannot extend the
  wait, and is stopped with the group. It needs status `rc 0` and no lost capture; output over 256 bytes is refused.
- **Environment:** the CLI starts from an empty environment (`/usr/bin/env -i`). It gets `HOME`, a private `TMPDIR` (`JOB/tmp`),
  `PATH` = the CLI's folder plus the system folders, the adapter's set pairs and its pass-through names when set, nothing else:
  no `GIT_*`, no exported function, and no inherited entry bash cannot hold as a variable (`EXTRA.NAME`). Only the fixed pairs
  are on a command line; the pass-through `NAME=value` pairs go NUL-separated through a pipe on fd 3 to a small bash, which exports
  them and runs the CLI under `env -u SHLVL` (bash's `exec` writes `SHLVL` itself). No pass-through value enters an argv, a file,
  a log or the output, nor a trace file: every launcher stage starts without `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS` and
  `BASH_XTRACEFD` and turns xtrace off first, and so does the feeder, even when the caller traces
  (`test_no_pass_through_value_reaches_an_xtrace_file`). On Windows a native program also gets the names the MSYS runtime adds for it (`SYSTEMROOT`, `WINDIR`,
  `MSYSTEM`) and, through `cmd.exe`, its own (`COMSPEC`, `PATHEXT`, `PROMPT`), all set by the platform, none inherited (Windows
  Server 2019, Git for Windows 2.56).
- **Files:** cwd `JOB/cwd` (empty), stdin the chunk file, stdout `JOB/out`, stderr `JOB/err`, each through `head -c` of
  `LLM_RUN_STORE_CAP` (16 MiB), so neither file grows past it and jq never reads more. Each `head` sink's exit status is
  checked apart from the CLI's (stopping at the cap is no failure): a failed sink (write error, file-size limit, disk full)
  writes `JOB/capture-failed` and the line is `hook-error`, never `valid`, with no answer file. If that marker cannot be
  written either, the launcher writes no status and the line is `unavailable broken`, still never `valid`. The answer is written to
  `JOB/answer.part` and renamed to `JOB/answer.json` only when complete.
- Tests: `tests/scan/test_llm_run.sh`, `tests/scan/test_llm_run_process.sh`, `tests/scan/test_llm_cli_claude.sh`, all with the
  `claude` stand-in.

### Answer checker

The [answer checker](../lib/scan/llm-verdict.sh) consumes an adapter's extracted object and one C3 chunk. Load it with the
allow and payload libraries. Call `llm_verdict_identity_load` once before dispatch. It reads the author and committer from
Git and returns 1 if either identity is unusable. An empty email is valid. The name and the full `Name <>` form
remain eligible for an identity match. The check uses the allow tables already loaded from HEAD.

`llm_verdict_check ANSWER PAYLOAD CHUNK RESULT CATALOGUE` creates a new private result directory. Only exit 0 publishes a
usable result. Exit 1 means an invalid answer. Exit 2 means an internal error and sets `LLM_VERDICT_ERROR` to a fixed
diagnostic phrase. The checker writes no terminal output. It caps the original answer at 1 MiB and compares jq's raw stream
events with a stream rebuilt from the parsed object to catch repeated decoded keys. Line numbers use decimal integer tokens
within jq's exact integer range. Each citation must match a plus row in the named chunk, including chunks from a
combined merge diff, and its value must occur in that row byte for byte. A value may hold a tab, which the wire text keeps
(#155); any other ASCII control character, DEL or U+0080–U+009F makes the answer invalid. See [LLM answer checker rarities](rarities.md#llm-answer-checker-a-control-character-in-a-model-value) and
[new-name literal rarities](rarities.md#llm-answer-checker-a-literal-in-a-quoted-new-name) for wire text edge cases.

- `findings` holds six NUL-terminated fields per surviving candidate in arbitrary order. They are raw path, kind (`file` or
  `paths`), line or name index, rule ID, value, and rejected bit (0 or 1). Use the value only to deduplicate.
- `clean` holds decimal indices, one per line, for sent name rows with no finding or exception in the answer before filtering.
- `counts` holds the keys `accepted`, `identity`, `organization`, `literal`, `star`, and `scope` as `key=decimal` lines.
  A candidate contributes one count to the disposition that dropped it.

**jq 1.6.** The filter refuses an answer holding a NUL byte with `explode | any(. == 0)`, never `contains("\u0000")`. Some jq
1.6 builds, Ubuntu 22.04's `1.6-2.1ubuntu3.3` among them, compare strings as C strings: there `contains` and `inside` are true
for a NUL argument and stop at a NUL in the input. git-secret-guard 1.7.0 refused every answer on such a jq and blocked every commit (#143).
`test_no_jq_program_of_the_hook_calls_contains_or_inside` (`tests/project/test_llm_gates.sh`) refuses `contains(` and `inside(`
in the hook and in `lib/`. Those builds also drop a trailing NUL byte under `jq -R -s`, and the byte comparison before decoding
refuses that answer. String `index`, the regex functions with `\u0000` in a class, `gsub`, `ltrimstr`, `@tsv`, `--stream`,
`--rawfile`, `--slurpfile`, `$ARGS` and `halt_error` behave the same on that jq and on 1.7.1. One more 1.6 difference: `try` (and `?`)
around a generator swallows an error raised later in the pipeline. No shipped program raises one there.

For reporting, call `llm_verdict_rules_load CATALOGUE` and `llm_verdict_mask_load PAYLOAD CLEAN_UNION`. The union contains the
clean indices from completed chunks. Both loaders return 2 on local failure. Use `llm_verdict_display_path RAW_PATH` to set
`REPLY` for warnings and `llm_verdict_report_line RAW_PATH LINE RULE REJECTED` to write a finding as two lines (the row, then the indented
catalogue summary). The mask covers names in
the manifest or the unscanned list until the completed chunks verify them clean. The caller merges, sorts and deduplicates
the rows across chunks.

### Claude Code adapter

"Isolated run" means the command line of #132 (`-p --model sonnet --effort low --tools "" --setting-sources "" --strict-mcp-config
--disable-slash-commands --no-session-persistence --output-format json --system-prompt-file <file> --json-schema <schema>`), a
3-line synthetic diff on stdin, from an empty private folder, under `env -i` with only the variables named. The probes used a
small findings-only schema, not the shipped C4 schema: how the CLI handles the shipped schema is still to be checked.

#### Where it was checked

| Platform | Install form | Version | What was run |
|---|---|---|---|
| Linux x86_64 (Rocky 9) | native installer | 2.1.339 | flags, envelope cases, signals, environment, system-call traces, isolation, persistence |
| Linux x86_64 | native installer | 2.1.336 | baseline isolated run, not logged in, auto-memory canary with and without the switch, persistence (small input) |
| Linux x86_64 | native installer | 2.1.337 | `--version` output only |
| Windows Server 2019, Git for Windows 2.56 bash | native installer | 2.1.339 | baseline, environment reduction, not logged in, unknown model and effort, TERM/KILL/INT, project hook, MCP, skill and auto-memory canaries, persistence |
| macOS 12 x86_64 | native installer, login by `CLAUDE_CODE_OAUTH_TOKEN` | 2.1.339 | baseline, environment reduction, token with `HOME` elsewhere, not logged in, unknown model and effort, TERM/KILL/INT/HUP, child-process poll, project hook, MCP and auto-memory canaries, persistence ([macOS](#macos)) |

npm, Homebrew and the Windows `.cmd` forms were not installed anywhere ([install forms](#install-forms-and-the-child-path)).

#### Command line

- Every flag of the isolated run is accepted by 2.1.336 and 2.1.339 (Linux) and 2.1.339 (Windows, macOS). `--setting-sources ""`
  (empty) is accepted. Never `--bare`: it ignores the OAuth login.
- **`--json-schema` takes the schema text, not a path.** A path fails with `Error: --json-schema is not valid JSON`, exit 1, nothing
  on stdout; so does invalid JSON (Linux). Decided: the runner passes the shipped `lib/scan/llm-schema.json`'s content inline as one
  argument (it holds no per-commit data).
- `--system-prompt-file` that does not exist: `Error: System prompt file not found: <path>` on stderr, exit 1, nothing on stdout
  (Linux).
- `--model sonnet` is an alias the CLI resolves itself (2.1.339: `claude-sonnet-5-5`, the key of `modelUsage`). An unknown model:
  exit 1, `is_error` true, `api_error_status` 404, stderr `[claude-code:unrecognized_model] {...}` (Linux, Windows, macOS);
  `api_error_type` `not_found_error` (Linux).
- **An unknown `--effort` is not an error.** Valid: `low`, `medium`, `high`, `xhigh`, `max`. Anything else prints
  `Warning: Unknown --effort value '<v>' — ignoring it and using the default effort. ...` on stderr and answers normally with exit 0
  (Linux, Windows, macOS, 2.1.339). The envelope does not report the effort used. Known limit, accepted: `low` was valid in every
  version checked. The [version gate](#version-check) is a minimum version, so a later build that dropped `low` would still be
  admitted; it would show only that warning and answer at the default effort (slower, more expensive, still a valid scan).
- Four isolated runs in parallel all answered (Linux).

#### The envelope

- When stdout held anything, it was one line, one JSON object and a newline (Linux, Windows, macOS); the runner still accepts
  exactly one JSON document, as #132 requires. stderr was empty on success,
  except for the unknown-effort warning above.
- **The field list is what the recorded envelopes held, not a contract.** In every saved envelope: `type` (`result`), `subtype`,
  `is_error`, `terminal_reason`, `stop_reason`, `num_turns`, `usage`, `modelUsage`, `total_cost_usd`, `duration_ms`,
  `duration_api_ms`, `permission_denials`, `subagent_stats`, `safety_stops`, `queued_turn_count`, `result_index`,
  `fast_mode_state`, `fast_mode_disabled_reason` (`session_id` and `uuid` were present too, and removed from the saved copies). In
  some only: `result` (missing after SIGINT), `api_error_status` (missing after SIGINT), `api_error` (not logged in),
  `api_error_type` (unknown model), `errors` (SIGINT), `structured_output`, `credential_expires_at`, timing fields (`ttft_ms`,
  `time_to_request_ms`, ...). The fields the adapter reads and the causes they map to:
  [What the adapter reads](#engine-health-limits-outages-expired-login); a stand-in drops the fields
  marked missing in the cases named.
- **`structured_output` is a top-level key, present only when the CLI accepted an object for the schema**; otherwise the key is
  absent (not `null`). On success `result` repeats the answer as a JSON string, so the envelope grows about twice as fast as the
  answer: the 1 MiB cap applies to the stdout bytes as received.
- **`subtype` is `success` even when `is_error` is true** (not logged in, unknown model): never judge by `subtype`.
- The same key names repeat in different nested objects (`type`, `input_tokens`, `cache_creation`, ...): a duplicate-key check must
  compare keys within one object only. No key repeated inside one object in the five saved envelopes.

| Case (where observed) | Exit | stdout | Signal in the envelope |
|---|---|---|---|
| success (Linux, Windows, macOS) | 0 | envelope | `is_error` false, `structured_output` object |
| schema the answer cannot meet (Linux) | 0 | envelope | `is_error` false, `subtype` `success`, no `structured_output`, `result` is prose (the model retried and gave up) |
| not logged in (Linux, Windows, macOS) | 1 | envelope | `is_error` true, `api_error` `no_credential`, `result` `Not logged in · Please run /login`, stderr empty |
| unknown model (Linux, Windows, macOS) | 1 | envelope | `is_error` true, `api_error_status` 404 |
| SIGINT (Linux, macOS) | 0 | envelope | `is_error` true, `subtype` `error_during_execution`, `terminal_reason` `aborted_streaming`, no `result` |
| SIGINT (Windows, Git Bash `kill -INT` at 1 s) | 130 | a complete success envelope | none: the exit status and the envelope disagree |
| SIGTERM / SIGKILL / SIGHUP (Linux, macOS) | 143 / 137 / 129 | empty | none |
| SIGTERM / SIGKILL (Windows) | 143 / 137 | empty | none; no `claude.exe` left afterwards |
| unreachable proxy (Linux, `HTTPS_PROXY` to a closed port) | — | empty | no output and still running at 150 s, when the probe killed it |
| `--json-schema` not JSON, prompt file missing (Linux) | 1 | empty | stderr `Error: ...` |

A runner that stops the CLI records that it did; the exit status alone does not say so (SIGINT gave 0 on Linux and macOS).

#### Not logged in

The signal observed is `api_error` = `no_credential` with `is_error` true (exit 1, no stderr): Linux 2.1.339 and 2.1.336, Windows
2.1.339 (before the login existed, and with `HOME` and `USERPROFILE` pointing to an empty folder), macOS 2.1.339 (from ssh without
the token, with the real or an empty `HOME`). The `result` text is meant for people and may change. On Linux, `CLAUDE_CONFIG_DIR`
pointing to a folder without a login gives the same.

#### Engine health: limits, outages, expired login

How the CLI reports problems with the service rather than with the commit. The outcome each gets (#132: these fail open with a
warning) is decided by #132's failure model; these are the signals observed. Linux 2.1.339, one run per row: against a local
stand-in API on `127.0.0.1` (through `ANTHROPIC_BASE_URL` with a fake API key, probe only; the runner removes that variable)
answering every request with one scripted error, and against the real API with a fake OAuth token of the real token's shape.
Nothing real was exhausted.

| Case | Exit | `api_error_status` | `api_error_type` | `result` (for people; may change) | Default retries | `CLAUDE_CODE_MAX_RETRIES=0` |
|---|---|---|---|---|---|---|
| 429 rate limit | 1 | 429 | `rate_limit_error` | `API Error: Request rejected (429) · <server message>` | 11 requests, 181 s | 1 request, 1 s |
| 429 usage limit, with `anthropic-ratelimit-unified-status: rejected` and a reset header | 1 | 429 | `rate_limit_error` | as above | 11 requests, 182 s | 1 request, 1 s |
| 529 overloaded | 1 | 529 | `overloaded_error` | `API Error: 529 Overloaded. This is a server-side issue, usually temporary ...` | 11 requests, 180 s | 1 request, 1 s |
| 400 credit balance too low | 1 | 400 | `invalid_request_error` | `Credit balance is too low` | 1 request, 1 s | 1 request, 1 s |
| 401 with an API key | 1 | 401 | `authentication_error` | `Invalid API key · Fix external API key` | 11 requests, 183 s | 1 request, 1 s |
| 401, real API, invalid OAuth token | 1 | 401 | `authentication_error` | `Failed to authenticate. API Error: 401 OAuth access token is invalid.` | ended in 3 s (requests not observable) | ended in 2 s |

- Every case: `is_error` true, `subtype` `success`, `terminal_reason` `api_error`, stderr empty, and **no `api_error` key** (it
  appeared only for `no_credential`). The real API adds `api_error_origin` (`first_party`). Before its first request the CLI sent
  one `HEAD /api/hello` to the stand-in in every run.
- **What the adapter reads:** `is_error`, `api_error`, `api_error_status`, `api_error_type`, `terminal_reason` and whether
  `structured_output` is an object. `no_credential`, 401 or `authentication_error` map to `unavailable login`. A 429 or
  `rate_limit_error` maps to `unavailable rate-limit`. The engine-written combination on the captured credit-balance 400
  maps to `unavailable quota`. Other HTTP 400 errors with the same fields share that mapping. `overloaded_error` and 5xx
  map to `unavailable provider-down`. An `api_error` terminal reason with no `api_error_status` and no `api_error_type`, whose
  `api_error` is `connection_failed` or absent, maps to `unavailable network`. Other engine errors (an unknown `api_error`, a type
  without a status, another terminal reason) and answers without an object map to `unavailable broken`.
- **Dead proxy (CLI 2.1.340, #132 T15):** with a refused proxy the envelope has `api_error_status` null, `api_error`
  `connection_failed`, exit 1 and an empty stderr; the result names `ECONNREFUSED` (`ENOTFOUND` for a host that does not
  resolve). The CLI took about 19 s to give up. The stand-in's `connection-failed` mode replays it.
- **Retries:** with the default, the 429, 529 and API-key 401 runs made 11 requests, the later ones about 36 s apart (one 429 run:
  requests at 0.4, 1.6, 2.7, 4.9, 9.0, 18.6, 37.6, 73.7, 110.7, 142.9 and 181.0 s); in these runs a 60 s deadline would have met
  the call still retrying. `CLAUDE_CODE_MAX_RETRIES=1` made two requests (429). The variable cuts the number of requests; it does
  not bound the time, so the runner's deadline stays. **Decided (T3b):** `LLM_CLI_ENV_SET` sets `CLAUDE_CODE_MAX_RETRIES=0`, so a
  429, 529 or 401 ends after one request instead of retrying past the deadline.
- **No reset time** reaches the envelope in any case, not even when the 429 carried `anthropic-ratelimit-unified-reset`.
- **Only documented** (strings in the 2.1.339 binary, not run): `api_error_type` is the response body's `error.type`, copied when
  it is a plain identifier, and after the retries of a 529 it is the type of the last response; `API_TIMEOUT_MS` and
  `CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS` raise the CLI's waits for a slow API or gateway; messages for out-of-credits and usage
  limits exist ("Credit balance is too low", "You've hit your usage limit", "out of usage credits", ...); an
  `anthropic-ratelimit-unified-reset` header is read for the CLI's own display.
- **An empty stdin is refused** at once: `Error: Input must be provided either through stdin or as a prompt argument
  when using --print` on stderr, exit 1, nothing on stdout.

#### Environment and login

- **Linux (2.1.339):** `HOME`, `TMPDIR` and `PATH=/usr/bin:/bin` are enough; an empty `PATH` worked too. The login is
  `$HOME/.claude/.credentials.json` with `$HOME/.claude.json`, found through `HOME`. `CLAUDE_CONFIG_DIR` moves the whole folder,
  the login included.
- **Windows (2.1.339), tested recipe:** from Git Bash, `env -i HOME=<home> USERPROFILE=<profile> SYSTEMROOT=<windows dir>
  TMPDIR=<private dir> TEMP=<private dir, C:\ form> TMP=<same> PATH=<CLI dir>:/usr/bin:/c/Windows/System32 <claude.exe> <flags>
  --system-prompt-file <C:\ form>`, answered. The reduction probes dropped one variable at a time (`SYSTEMROOT` included: the MSYS
  runtime adds it back, see below), then kept only `HOME` plus `SYSTEMROOT`, or only `USERPROFILE` plus `SYSTEMROOT`: each answered. They show which variables the login needs, nothing more; where the CLI
  writes its temporary files when `TEMP`, `TMP` and `TMPDIR` are dropped was not checked.
  - The Git Bash `env -i` is not empty for a native program: the MSYS runtime adds `COMSPEC`, `MSYSTEM`, `PATHEXT`, `PROMPT`,
    `SYSTEMROOT`, `WINDIR` and `PATH` (converted) to the child.
  - With neither `HOME` nor `USERPROFILE` set, the CLI still found the login (probably from the account's profile folder; the
    mechanism was not traced). Both pointing to another folder do override it (that is how "not logged in" was produced). The
    login is `%USERPROFILE%\.claude\.credentials.json`.
- **macOS (2.1.339):** the interactive login is a keychain item, not a file (no `~/.claude/.credentials.json`). From an ssh session
  the login keychain is locked (`security show-keychain-info` answers "User interaction is not allowed") and, without the token, the
  CLI answers `no_credential`, with the allow-list and with the full inherited environment alike. With `CLAUDE_CODE_OAUTH_TOKEN`:
  `HOME`, `TMPDIR`, `PATH=/usr/bin:/bin` and the token answered; so did adding `USER` and `LOGNAME`, and two reruns with the token
  and without `PATH` (`HOME`, `TMPDIR`, token) or without `TMPDIR` (`HOME`, `PATH`, token). **Desktop session (the maintainer's run):** without the token, under the
  allow-list (which holds neither `LOGNAME` nor `__CF_USER_TEXT_ENCODING`), the isolated run reaches the keychain login when `USER`
  is set and fails without it; hence the `USER` decision below.
- **Decided (T3b): `USER` is passed through when set.** The maintainer's desktop run showed that the keychain login on a macOS
  desktop fails without it. Elsewhere it is harmless.
- **Decided: the child's environment sets `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`**, a value the runner sets, never one inherited
  ([why](#isolation)). Honoured on Linux (2.1.339, 2.1.336), Windows (2.1.339) and macOS (2.1.339).
- **Decided: `CLAUDE_CODE_OAUTH_TOKEN` is passed through when set** (the headless login of `claude setup-token`, "Set up a
  long-lived authentication token (requires Claude subscription)"; the help does not name the variable, the binary reads it). The
  runner never logs or prints its value. On macOS (2.1.339) the isolated run answered with the token and `HOME` pointing to an empty
  folder; the CLI then wrote `.claude.json`, `.claude/backups/`, `.claude/plugins/store/`, `.claude/policy-limits.json*`,
  `.claude/remote-settings.json*` and `.claude/sessions/` into that folder. Not checked on Linux or Windows (no token there).
  `CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR` also exists in the binary; not adopted.
- **Decided (T3b): also passed through when set:** `ANTHROPIC_API_KEY` and `CLAUDE_CONFIG_DIR` (a login kept there), the proxy
  variables `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY` and their lower-case forms, and the CA variables `NODE_EXTRA_CA_CERTS`,
  `SSL_CERT_FILE`, `SSL_CERT_DIR` (a mandatory proxy or company CA). The full list is `LLM_CLI_ENV_PASS` in
  `lib/scan/llm-cli/claude.sh`. As with the token, values are never logged, printed or put in argv. Tested before the decision:
  `CLAUDE_CONFIG_DIR` to an empty folder gives `no_credential`; a closed proxy port gives no output for at least 150 s (Linux),
  which the runner's deadline ends.
- **Unsupported: Bedrock, Vertex and gateway logins.** `CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`, `ANTHROPIC_BASE_URL`,
  `ANTHROPIC_AUTH_TOKEN` and every other CLI or API override stay out. A user who logs in only that way gets `no_credential`,
  which fails open: `unavailable login`, the commit unscanned by this step.

#### Install forms and the child `PATH`

- **Native installer, Linux:** `~/.local/bin/claude` is a link to `~/.local/share/claude/versions/<version>`, one ELF executable.
  It needs nothing on `PATH`. A system-call trace of an isolated run (2.1.339) showed it starting only `/bin/sh -c "/usr/bin/ps -o
  command= -p <parent pid>"` (it reads its parent's command line) and itself (`/proc/self/exe`, as `rg`) for `--files --hidden
  <cwd>`, which lists the file names in the cwd: the cwd must be empty. `ps` polling showed no child left after it exited.
- **Native installer, macOS:** the same link layout, a Mach-O executable; it answered with no `PATH` at all. Not traced: a `ps` poll
  every 0.1 s saw no child process, which does not rule out short-lived ones. No process was left after any signal.
- **Native installer, Windows:** `%USERPROFILE%\.local\bin\claude.exe`, the same size as
  `%USERPROFILE%\.local\share\claude\versions\<version>` (copy or link not established), no `.cmd` or `.ps1` shim. Git Bash runs it
  directly; `--version` works under `env -i PATH=/usr/bin`.
- **npm** (package `@anthropic-ai/claude-code` 2.1.339, downloaded and read, not installed or run): `bin/claude.exe` is a 500-byte
  placeholder that the postinstall script replaces with the platform's native binary (a hard link, else a copy) from an optional
  dependency; `cli-wrapper.cjs` is a manual `#!/usr/bin/env node` fallback. If the postinstall worked, the npm form runs the same
  native binary. Without it (`--ignore-scripts`, `--omit=optional`) the placeholder is a shell snippet without `#!` that prints an
  error and exits 1 when run by a shell; what Git Bash does with the placeholder named `.exe` was not checked. The npm shims on Windows
  were not checked.
- Homebrew: not checked.

#### Isolation

The canary repository held a `CLAUDE.md` instruction (Linux), `.claude/settings.json` hooks writing marker files, a `.mcp.json`
stdio server writing a marker, and a project skill (Linux, Windows). Where a positive control exists, it is the same setup run
without the isolating flags.

| Mechanism | Positive control | Isolated run |
|---|---|---|
| project hooks, Linux (SessionStart, UserPromptSubmit, Stop, SessionEnd) | ran (4 markers) | none ran: empty cwd; empty cwd with inherited `GIT_DIR`/`GIT_WORK_TREE`; cwd = the repository |
| project hooks, Windows and macOS (SessionStart, UserPromptSubmit, Stop) | ran (3 markers) | none ran: cwd = the repository; empty cwd (Windows also with `GIT_DIR`/`GIT_WORK_TREE`) |
| project MCP server (`.mcp.json`, `enableAllProjectMcpServers`), Linux, Windows, macOS | started | not started |
| project `CLAUDE.md`, Linux | followed in a trusted folder, in the cwd and in its parent | not followed, same folders |
| project `CLAUDE.md`, Windows and macOS | not run | — |
| project skill, Linux and Windows | discovered: debug `getSkills returning: 60 skill dir commands` (Linux, with the user's own skills), 1 (Windows) | 0 skill dir commands; 33 bundled skills still discovered (Linux). Whether one can start with `--tools ""` was not tested |
| user settings hooks (`~/.claude/settings.json`, Linux) | no control | the file is opened; the trace shows no process started besides `ps` and `rg`. No user-hook canary was run |
| user `~/.claude/CLAUDE.md` (Linux) | no control | never opened (trace) |
| **auto-memory** `~/.claude/projects/<cwd>/memory/MEMORY.md` | the canary itself shows it | **followed** from an empty cwd: Linux 2.1.339 3 of 3, 2.1.336 1 of 1, Windows 1 of 1 (with `GIT_DIR`), macOS 1 of 1. With cwd = the repository: not followed on Linux (1 run), followed on Windows and macOS (1 run each) |
| auto-memory with `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` | — | not followed: Linux 2 of 2, 2.1.336 1 of 1, Windows 1 of 1, macOS 1 of 1 |

- **Auto-memory is not stopped by the flags.** The CLI loads the memory index of the folder it runs in, named after the cwd with
  every character outside `A-Za-z0-9` turned into `-` (Windows: of the `C:\...` form). The hook's cwd is a fresh random folder, so no
  memory exists for it; the runner sets `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` as decided (`CLAUDE_CODE_DISABLE_CLAUDE_MDS=1` and
  `--settings '{"autoMemoryEnabled":false}'` also stopped it on Linux, one run each). The debug log does not record memory
  loading: the evidence is the canary in the answer.
- **Read, but not shown to take effect** (Linux trace of an isolated run): `~/.claude/.credentials.json`, `~/.claude.json`,
  `~/.claude/settings.json`, plugin manifests, the model-catalog cache, `~/.config/git/config` and `~/.config/git/ignore`. Five
  built-in plugins register in every run ("Registered 0 hooks from 5 plugins").
- **Managed (administrator) settings:** the CLI probes `/etc/claude-code/managed-settings.json`, `managed-settings.d/`,
  `/etc/claude-code/CLAUDE.md` and `/etc/claude-code/.claude/{rules,skills}`. On the test host they do not exist; what a populated one
  does under the flags was not tested (the CLI's help says managed settings still apply in its restricted modes). They belong to the
  machine's administrator, like the CLI itself.

#### What the CLI writes

Linux 2.1.339, isolated run, from a trace of the files it opened for writing:

- `~/.claude/sessions/<pid>.json` (pid, session id, cwd, version, status, socket path) and `<pid>.<hash>.key`: removed at exit.
- `~/.local/state/claude/locks/<version>#<pid>.lock`: removed at exit.
- `~/.claude/plugins/store/cc-plugin-agents-md_builtin-<hash>.json`: rewritten on every run (also seen on Windows and macOS).
- `~/.claude.json`: rewritten whole in some runs; the run's folder name did not appear in it.
- `$TMPDIR/claude-<uid>/fswatch-probe-*` (removed) and `$TMPDIR/cc-socks/<pid>.sock` (removed at exit; a SIGKILL leaves it). On
  Windows the run's `TMPDIR` held a `claude` folder afterwards; on macOS it was empty.
- macOS with the token also rewrote `~/.claude/remote-settings.json*` and `~/.claude/policy-limits.json*`.
- No transcript under `~/.claude/projects/` and no `history.jsonl` entry were seen. Without `--no-session-persistence` the CLI does
  write a transcript there, even when not logged in (seen on macOS).

**Persistence, measured.** A random token was placed in the system prompt and in stdin, and the model was asked to repeat it in the
answer (it did). After the run, `find` listed the regular files under the home folder, `/tmp` and `/var/tmp` (Windows: the profile,
`/tmp` and `%LOCALAPPDATA%\Temp`; macOS: the home folder, `/tmp`, `/private/var/tmp` and the `DARWIN_USER_TEMP_DIR` and
`DARWIN_USER_CACHE_DIR` folders) on the same file system whose modification time was newer than a marker made at the start, outside
the run's private folder; each was searched for the whole token as plain text. `find` and `grep` errors (unreadable folders and
files) were suppressed, so such files were not searched. No hit on Linux 2.1.339 (141-byte and 172 KB stdin), Linux 2.1.336,
Windows 2.1.339 and macOS 2.1.339 (9 files found, the private folder's among them). On Linux, a trace of the `write`, `pwrite64`, `writev`, `pwritev` and
`pwritev2` calls of one run showed the whole token only in writes to the CLI's own stdout file. Limits: a file removed before the
search (session, key, lock) is covered only as far as a traced call showed the whole token; a part of the token, an encoded or
compressed copy, writes through memory-mapped files, files whose time was not updated and other file systems were not searched. No
evidence of persistence was found within these limits.

#### Version check

`<cli> --version` prints `<x.y.z> (Claude Code)` and a newline with exit 0 (Linux 2.1.336, 2.1.337, 2.1.339; Windows and macOS
2.1.339, under `env -i PATH=/usr/bin`; macOS also with `HOME` pointing to an empty folder). On Linux (2.1.339) it took about 45 ms,
made no network connection, started no process, wrote no file under `HOME`, and worked with a `HOME` that does not exist.
**2.1.336** and **2.1.339** were checked for behaviour (2.1.337 for `--version` output only).

**Decided (T3b): the gate is a minimum version, 2.1.336,** not a pin of the checked versions (the CLI updates almost daily).
`llm_cli_claude_version_ok` runs `<cli> --version` through the runner's version check ([The CLI runner](#the-cli-runner): an
empty environment plus `HOME`, a private `TMPDIR` and the child `PATH`, cwd `JOB/cwd`), bounded by `LLM_RUN_VERSION_SECONDS`
(10 s) and 256 bytes, with no network. The line must be exactly `<x.y.z> (Claude Code)`. Anything
else, an older version, a failure or a hang is refused with `version <x.y.z> not supported` or `version unknown not supported`.
Isolation and effort behaviour were observed only on the checked versions: a later version that changes them is a known risk.

#### macOS

Observed on macOS 12 x86_64, 2.1.339 (native installer, `~/.local/bin/claude` linked to `~/.local/share/claude/versions/2.1.339`,
Mach-O), from ssh, with the login of `CLAUDE_CODE_OAUTH_TOKEN` (the keychain login is unreachable from ssh, [login](#environment-and-login)).
Results are in the sections above. Not run on macOS: the project `CLAUDE.md` and skill canaries, a system-call trace, the
unmeetable-schema and dead-proxy cases, and any run from a desktop terminal or GUI client relying on the keychain login (the maintainer's desktop run settled the keychain login, see [login](#environment-and-login)).
