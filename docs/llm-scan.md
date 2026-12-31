# The LLM scan

The pre-commit hook can check staged changes for sensitive information that has no fixed pattern, such as internal hostnames
and names of people. This check is on by default and runs after TruffleHog and Betterleaks pass. The adapter runs Claude
Code on your machine and Claude Code sends the request to its configured provider, with a fixed model and effort
([the adapter](#claude-code-adapter)).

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

What the [repository scan](audit.md#the-llm-pass) (`git-secret-guard scan`) sends, commit messages included, is in audit.md.

The adapter starts Claude Code in an empty private directory with the commit data on stdin, flags and variables that turn off
tools, ordinary setting sources, slash commands, session persistence and auto-memory, strict MCP configuration, and an
environment for login and connectivity only (no Git variables, no exported functions). Claude Code still uses its own login and
writes its own operational files ([what it loads](llm-claude-code.md#isolation), [what it writes](llm-claude-code.md#what-the-cli-writes)).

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
every install of your own (the automatic update's included) turns it back on, keeps the cooldowns and lists the change, or a
WARNING when it cannot, in its output, `status` and `doctor` ([install.md](install.md#what-install-does)). The timeout defaults
to 60 seconds and accepts whole seconds from 10 to 600. `cli` takes a registered adapter name. The default and only registered name is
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

The LLM timeout (60 s by default, 10 to 600 s with `llm-scan timeout`) bounds three waits, each up to one timeout: the
allow-file and CLI checks, the wait for the context scan (context not scanned by then is withheld) and dispatch. A TruffleHog
scan [left to `commit-msg`](scan.md#trufflehog-at-commit-msg) runs before anything is sent and takes time from none of them;
it and the context scanners stop at the scanner time limit (`SCAN_TIMEOUT_SECONDS`), as the pattern scan does
([the clocks](#orchestrator)). At the dispatch deadline the hook stops active jobs and reports the rest as not checked;
findings returned before the deadline still block. A chunk closes after the row that reaches 100 KiB or 2,000 added rows. A
continued ordinary hunk repeats up to three of its own preceding rows as context. Up to four chunks run at once. Rows larger
than 256 KiB are withheld and identified as unchecked. In the #133 benchmark of the earlier prompt, a held-out commit took
8.6 to 9.7 s at the 95th percentile.

The model is told to report a value only when it is real and specific to the organization, not public, and useful to an
attacker or harmful to a person ([`lib/scan/llm-prompt.md`](../lib/scan/llm-prompt.md)), and to leave it out when unsure of
any of the three. A name, handle or address that only says who wrote, owns, maintains or reviews the code is not to be
reported, so ownership files such as `CODEOWNERS` normally pass. An allow entry covers a model finding there
([ownership files](exemptions-llm.md#ownership-and-attribution-files)). A bare security control setting, such as a disabled
certificate check or an open firewall rule, is not to be reported; a written note that ties a security gap to the
organization's systems is, in a comment or in a prose string inside JSON or YAML.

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

Cooldowns apply per adapter. If an adapter reports a future reset time, the hook uses it, capped at 24 hours. While the cooldown
holds, the hook skips discovery and dispatch and appends `retrying after <HH:MM>, or now with git-secret-guard llm-scan enable` to
the warning. A cooldown that ends on another local day shows its date, `<YYYY-MM-DD HH:MM>`, here and in status. A missing CLI is
the exception: its warning appears on the first eligible commit and then at most once a day, and while its cooldown holds a commit
passes without a warning. `git-secret-guard llm-scan disable` silences it until the next install, and `llm-scan enable` clears the
cooldown: run it after [installing Claude Code](#status-and-doctor). If the hook cannot save that cooldown, it says
`could not save the LLM cooldown`, leaves out the once-a-day hint and warns again on the next commit. A malformed or out-of-range
cooldown is ignored.

If the hook cannot create its scratch folder or write its files there (a full disk, for example), the check is
unavailable with `local problem: scratch` and the commit passes once the pattern scan does. The context scanners start only
once a usable CLI is found outside a cooldown, so a commit without one starts none; if they cannot start, nothing is sent
(`local problem: context scan`). A Git or parsing failure while preparing the payload blocks as
`the LLM check failed inside git-secret-guard (payload preparation)`, because it may be a defect in the hook. How the Claude
adapter maps engine errors to these causes: [engine health](#engine-health-limits-outages-expired-login); a plan usage limit
can read as `rate limited` ([a known limit](rarities.md#claude-code-a-plan-usage-limit-reads-as-a-rate-limit)).

Findings use the shipped rule catalogue and report paths, lines, rule IDs and codes, with values kept private. Every block by
the LLM check starts with the pattern scanners' [pass line](scan.md#how-it-works). No line holds a value or text the model wrote:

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
warning about unchecked work comes before the header. An invalid HEAD
allow file blocks before dispatch when the commit has eligible material ([the allow-file limits](llm-allow.md#walkthrough)).
A returned answer object that breaks the contract blocks with:

```text
git-secret-guard: the LLM answer from claude broke its contract; commit blocked, retry or disable llm-scan
```

Output over 1 MiB, a repeated JSON key, a schema violation or a citation of a row or value never sent breaks the contract
([the runner](#the-cli-runner)). An engine result with no answer object, prose or a refusal included, is unavailable. An
internal hook failure that prevents a trustworthy verdict can also block, with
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

For `claude not found`, install Claude Code where the locator looks, then run `git-secret-guard llm-scan enable` to clear the
24-hour cooldown; or turn the check off machine-wide with `git-secret-guard llm-scan disable` (a repository opt-out leaves it enabled).

A Claude Code in a group-writable folder is refused on every commit with a `refused: ... is group-writable` reason (on macOS
the locator cannot tell who else is in the group); a refusal starts no cooldown. On an Intel Mac, an `npm install -g` into a
Homebrew `/usr/local/bin` writable by the `admin` group was seen to hit this. Install Claude Code with its native installer,
which puts it in `~/.local/bin`, or remove the group write bit from the folder the reason names (`chmod g-w <folder>`, with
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
`llm_scan_before_dispatch` returns 0 (CLI located, version accepted, no cooldown), so a commit without a usable CLI outside a
cooldown starts no context scanner (#161); a TruffleHog block after the start still ends a commit that sent nothing. A start
failure is `unavailable:local` (detail `context scan`) and returns before dispatch; a started scope that fails or times out still
withholds the whole scope. Then `trufflehog_before_dispatch` (`hooks/secret-scan`) runs a TruffleHog scan
[left to `commit-msg`](scan.md#trufflehog-at-commit-msg) on the added lines; its block returns 1 with no outcome recorded. Right
before `llm_scan_schedule`, a `GSG_TRUFFLEHOG_CLEAN` other than 1 is a `hook-error`: only a clean primary run with TruffleHog in it
sets the flag. Tests: `tests/scan/test_trufflehog_deferral.sh`; no context scan without a CLI or in its cooldown:
`test_missing_and_refused_clis_warn_without_dispatch` (`tests/scan/test_llm_hook.sh`).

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

Each byte-sensitive command on the LLM path sets `LC_ALL=C` on the command or inherits it from `local -x` (a plain `local` is
not exported). The suite's `GSG_ENV` sets `LC_ALL=C`, so only `test_utf8_commit_locales_preserve_payload_bytes` catches a miss.

The first deadline starts when the LLM step begins after the primary scanners return a clean verdict. It bounds the CLI lookup and
the version probe. `llm_scan_rearm` restarts it right after `trufflehog_before_dispatch` returns 0 (at once when TruffleHog already
ran at `pre-commit`, so the re-arm happens with and without deferral), and from there it bounds the wait for the private context
scanners (`llm_context_finish` withholds the whole private scope when it runs out); the context scanners keep running during the
TruffleHog run. A second `llm_scan_rearm` starts the dispatch deadline after `llm_context_finish` and `llm_context_stop` (#161).
The deferred TruffleHog run and the context scan stay bounded without an LLM clock: each scanner runs under `timeout`
with `SCAN_TIMEOUT_SECONDS` and a kill grace, `run_scanners` waits for that runner as for the primary scan, and `llm_context_stop`
ends the context groups. Staged extraction and primary scanning happen before the first clock starts. The hook and runner use
Bash's whole-second `$SECONDS`. The hook stops dispatch when it observes a backward reading, also one before either re-arm
(`llm_scan_rearm` never clears `LLM_SCAN_EXPIRED`), and classifies unfinished work as a timeout. A forward jump can expire the
deadline early. Chunk launch reserves two seconds before the deadline. The launcher records its PID before starting the CLI. At
the dispatch break, the worker checks whether any remaining jobs have completed before it stops their groups. Signal and EXIT
cleanup passes the scanner, reminder and LLM groups to one shared stop and reap operation. The worker removes temporary files
before updating stopped state. Exit cleanup releases only a settings lock held by that worker and records a stop by atomic rename
without acquiring the lock. On Windows, a chunk launcher waits outside the job directory until the worker records its PID and releases it.

Each finished result is checked against its own chunk. The report sorts findings by raw path bytes, numeric line and rule.
It suppresses repeated path, line, rule and value combinations and keeps a rejected exception annotation if any copy
carried it. A lost capture after dispatch blocks the commit because the hook cannot establish the answer verdict.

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
  them and runs the CLI under `env -u SHLVL` (bash's `exec` writes `SHLVL` itself). The launcher puts no pass-through value in an
  argv, a file, a log, the output or a trace file (what the CLI does with its environment is its own): every launcher stage
  starts without `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS` and `BASH_XTRACEFD` and turns xtrace off first, and so does the
  feeder, even when the caller traces (`test_no_pass_through_value_reaches_an_xtrace_file`). On Windows a native program also
  gets the names the MSYS runtime adds for it (`SYSTEMROOT`, `WINDIR`, `MSYSTEM`) and, through `cmd.exe`, its own (`COMSPEC`,
  `PATHEXT`, `PROMPT`), all set by the platform, none inherited (observed on Windows Server 2019, Git for Windows 2.56).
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
`--rawfile`, `--slurpfile`, `$ARGS` and `halt_error` behaved the same on that jq and on 1.7.1 (checked for #143, 2026-12-09).
One more 1.6 difference: `try` (and `?`) around a generator swallows an error raised later in the pipeline. No shipped program
raises one there.

For reporting, call `llm_verdict_rules_load CATALOGUE` and `llm_verdict_mask_load PAYLOAD CLEAN_UNION`. The union contains the
clean indices from completed chunks. Both loaders return 2 on local failure. Use `llm_verdict_display_path RAW_PATH` to set
`REPLY` for warnings and `llm_verdict_report_line RAW_PATH LINE RULE REJECTED` to write a finding as two lines (the row, then the indented
catalogue summary). The mask covers names in
the manifest or the unscanned list until the completed chunks verify them clean. The caller merges, sorts and deduplicates
the rows across chunks.

### Claude Code adapter

[`lib/scan/llm-cli/claude.sh`](../lib/scan/llm-cli/claude.sh) runs `claude -p --tools "" --setting-sources "" --strict-mcp-config
--disable-slash-commands --no-session-persistence --output-format json --model sonnet --effort low --system-prompt-file <prompt>
--json-schema <schema>` with the chunk on stdin. The schema goes inline as one line (`jq -c`): the CLI refuses a path, and a `.cmd`
shim ends an argument at a newline. Never `--bare`: it ignores the OAuth login.

- **Environment** (#132 T3b): `LLM_CLI_ENV_SET` forces `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` (the flags do not stop auto-memory) and
  `CLAUDE_CODE_MAX_RETRIES=0` (a 429, 529 or 401 ends after one request, not 11 over about 180 s). `LLM_CLI_ENV_PASS` passes, when
  set, `USER` (a macOS desktop keychain login fails without it), `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY`, `CLAUDE_CONFIG_DIR`
  and the proxy and CA variables; no value is logged, printed or put in argv. Bedrock, Vertex and gateway logins
  (`CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`) stay out: such a login is
  `unavailable login` when the CLI reports `no_credential`.
- **Version gate:** a minimum, 2.1.336, not a pin (the CLI updates almost daily). The [runner's version check](#the-cli-runner)
  line must be exactly `<x.y.z> (Claude Code)`; anything else, an older version, a failure or a hang is refused with
  `version <x.y.z> not supported` or `version unknown not supported`.
- **The observations behind each choice** (#132 fact check, CLI 2.1.336 to 2.1.340, 2026-12-08 and 09):
  [llm-claude-code.md](llm-claude-code.md).

#### Engine health: limits, outages, expired login

The adapter reads only engine-written fields, never `result` (model text) or `subtype` (`success` even on an error): `is_error`,
`api_error`, `api_error_status`, `api_error_type`, `terminal_reason` and whether `structured_output` is an object (#132 C7).
`no_credential`, 401 or `authentication_error` map to `unavailable login`. A 429 or `rate_limit_error` maps to `unavailable
rate-limit`. An error with status 400, `invalid_request_error` and terminal reason `api_error` (the captured credit-balance case)
maps to `unavailable quota`. `overloaded_error` and 5xx map to `unavailable provider-down`. An `api_error` terminal reason with no
`api_error_status` and no `api_error_type`, whose `api_error` is `connection_failed` or absent, maps to `unavailable network`
(#132 T15, a dead proxy). Other engine errors and answers without an object map to `unavailable broken`. No reset time reaches
the envelope, so the default cooldowns apply. The signals observed: [llm-claude-code.md](llm-claude-code.md#engine-health).
