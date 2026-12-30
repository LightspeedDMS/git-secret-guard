# tests/scan: what the hook runs on a commit

Tests of the hook and of `lib/scan/`: extraction of the added lines, exemptions, the two scanner adapters, the commit message scan,
the coverage reminder, Git LFS pointers, coexistence with other hooks, signals, the PII rules, the credential rules (with the AI vendor keys) and the bypass catalog. The `*_real.sh`
files run the pinned scanners. Hook tests without the pinned scanners use the stand-ins of `tests/stubs/`. `test_llm_allow.sh` is a library test of the
`.sensitive-info-allow` parser and glob matcher (`lib/scan/llm-allow.sh`), which it loads into a plain bash, using a sandboxed git
repository for the HEAD-only cases and no scanner or stand-in.
`test_llm_payload.sh` also runs without scanners or stand-ins. It builds C3 payloads from sandboxed Git trees and supplies
context hit coordinates directly to exercise withholding, citations, and chunk boundaries.
[test_llm_verdict.sh](test_llm_verdict.sh) runs the answer checker with real jq, including C4 citations and exceptions,
C2 filters over a sandboxed Git payload, and report masking.

- **Covers:** `hooks/secret-scan`, `lib/scan/`, and `lib/core/` as the hook loads it.
  [test_llm_catalogue.sh](test_llm_catalogue.sh) checks the shipped prompt, rule catalogue and output schema against contracts C1 and C4.
  [test_claude_stub.sh](test_claude_stub.sh) checks the `claude` stand-in (below) against the envelopes the real CLI printed.
  [test_llm_run.sh](test_llm_run.sh) (classification of each envelope), [test_llm_run_process.sh](test_llm_run_process.sh) (deadline
  kill, process cleanup, argv, environment, private cwd, registry) and [test_llm_cli_claude.sh](test_llm_cli_claude.sh) (version gate,
  credit-balance classification, vocabulary check, adapter dispatch) exercise `lib/scan/llm-run.sh` and `lib/scan/llm-cli/claude.sh`
  without the hook. The credit-balance case calls the adapter directly.
- **Helpers owned:** the stand-in's helper is [`claude_standin.sh`](../support/claude_standin.sh) in tests/support (installs, drives and runs the `claude` stand-in; shared with tests/inspect); owned here:
  `llm_run_helpers.sh` (runs the runner and the adapter in a fresh bash on one prepared chunk; loaded by the three runner files), `guidance_helpers.sh` (reads the marker and the fingerprint the hook printed, loaded by the real-scanner files that apply
  the block guidance of #3; `test_guidance.sh` pins its text with stand-ins) and `catalog_helpers.sh` (the catalog's results table, the
  real-tool setup and the block assertions, loaded by `test_bypass_catalog.sh` and `test_bypass_formats_real.sh`), `message_helpers.sh`
  (the commit-message scan driven by hand on a message file, loaded by `test_message.sh` and `test_message_third_block.sh`) and
  `report_helpers.sh` (`report_results` run alone on a work dir of empty scanner files, loaded by `test_cross_check.sh` and
  `test_report_collect.sh`). `test_exemptions_real.sh` and `test_ignore_and_markers_real.sh` load `tests/support/real_helpers.sh` (the
  real-tool setup, the fake-token line and the two scanner row checks; shared with `tests/audit/`). The tests load `tests/support/lib.sh`, and `tests/support/lifecycle.sh` or `tests/support/doctor.sh` where they install first.
- **Runs:** `tests/run.sh tests/scan`.

[test_llm_hook.sh](test_llm_hook.sh) drives `git commit` with the Claude and scanner stand-ins. The shared harness disables
the LLM check in both the hook sandbox and the installed lifecycle state fixture. This file enables it and exercises findings, answer failures, context withholding,
the HEAD allow-file order, and the dispatch deadline. Installed-hook cases cover the
first-use notice and the cooldown across commits. Direct context tests check the withholding list at the deadline and the
failed private scope after a scanner hit without a readable row. [test_llm_hook_signals.sh](test_llm_hook_signals.sh) holds the
signal cleanup cases: TERM during four jobs, during the version probe and during a slow launch. The supervisor relays HUP, INT
and TERM to the worker as one TERM, so INT and HUP add no LLM path; [test_hook_signals.sh](test_hook_signals.sh) pins each
supervisor trap. Each case points the hook's `TMPDIR` at its own folder under the sandbox `HOME` (`llm_hook_own_base`) and checks
only that folder for a leftover work dir; a foreign `git-secret-guard.*` dir it plants in the shared base must survive
(`llm_hook_foreign_kept`).
A test whose hook outlives its bound still fails, and stops the hook's whole process tree, worker included (`llm_hook_give_up`: a `ps`
walk off Windows, `proc_windows_tree` plus `taskkill` on Windows), and removes only its own leftover, so the next test starts clean (#160).
[test_llm_cooldown.sh](test_llm_cooldown.sh) commits through the hook
too: a refused connection (stand-in mode `connection-failed`) starts the 5-minute network cooldown and the next commit starts no CLI,
a cooldown ending on another day shows its date, and a repository with `gsg.llmScan false` (as install's self-checks set it) claims no
notice and starts no cooldown. [test_llm_block_output.sh](test_llm_block_output.sh) pins the lines of a commit the LLM check blocks
(#140): the pass line first, the header, the indented rows and count line, the "What to do" list, the bypass line last, terminal icons
only through the `ui_*` helpers, and no value or model text. [test_trufflehog_deferral.sh](test_trufflehog_deferral.sh) pins
[TruffleHog at commit-msg](../../docs/scan.md#trufflehog-at-commit-msg) (#161): the `git hook list commit-msg` outcomes, the
TruffleHog scan before any LLM dispatch, the dispatch deadline and a context scan that cannot start. The deferred pass line is in
`test_message.sh`, no context scan without a CLI in `test_llm_hook.sh`, and the real-scanner side (a TruffleHog-only line in a plain
commit and in a merge resolution) in `test_message_real.sh`. `test_llm_hook.sh`, `test_llm_hook_signals.sh`, `test_llm_cooldown.sh`,
`test_llm_block_output.sh` and `test_trufflehog_deferral.sh` load `llm_hook_helpers.sh` (owned here: the hook sandbox
with the stand-in, the base commit, CLI start counts, the cooldown assertion, the expected `retrying after` time, the large-file chunk
fixture, the stand-in wrapper and the check that no stand-in and no work dir is left).

## The `claude` stand-in

`tests/stubs/claude` emulates the Claude Code CLI's output for the LLM step (#132): exit status, stdout, stderr and timing, nothing
about what the hook should make of it. Shapes come from the T0 fact check of #132 (CLI 2.1.339) plus synthetic cases; its coded
comments name each capture and what was not seen (a real usage limit, an expired token, a usage limit with exit 0, the placeholder's text).

- **Install:** `claude_standin_install` copies it into a private 0755 folder (the locator refuses `tests/stubs/`), with the recorded bash
  as shebang; on Windows it writes `claude.cmd`, which runs the copy with that bash.
- **Scenario:** the hook passes the CLI an allow-list of variables (no test knob reaches it), so the stand-in reads `$HOME/.gsg-claude-standin/scenario`, `key=value` lines
  written by `claude_standin_scenario MODE [KEY=VALUE...]`: `mode`, `log_dir`, and as needed `answer` (a file holding the answer
  object), `exit` (0-255), `stdout` (a file copied byte for byte), `stderr` (one line), `delay` (seconds before any output: up to 6
  digits and 1 to 3 decimals; `0` or `0.0` means no wait and also cancels a mode's default), `hang=1`,
  `version` (default `2.1.339`), and together `switch_on=TEXT` and `switch_mode=MODE` (`findings`, `bad-citation`, `usage-limit` or
  `error-exit`): a call whose stdin holds TEXT plays MODE with no delay, so one chunk of a repository scan fails or stops the pass while
  the others play the scenario's mode (`tests/audit/test_audit_llm.sh`). No scenario, an unknown key or mode, or a bad value: exit 2 with one `claude stand-in:` line, before
  any output (`--version` included).
- **Log:** each call writes `<log_dir>/<pid>.log` (`argc=`, one `argv=` per argument with `\` and newlines escaped, `cwd=`, `env=` per
  variable name, `secret=<name> set|unset` for the login variables, never a value) and, unless it is `--version`,
  `<log_dir>/<pid>.stdin`. Nothing else is left.
- **Delay:** the stand-in waits in its own shell, with no child process (a Windows tree kill misses one), on a FIFO whose name it
  removes before the wait; a stop during the wait leaves only the two files above. The log then ends with `wait=start`, a test's sign
  that the wait has begun.
- **`--version`** alone prints `<version> (Claude Code)` without reading stdin.
- **Cited candidate:** the first `+` row of a `===` file; its value is the row's last word holding a letter or digit, taken before a
  `gsg:sensitive-ok` marker when the row has one (a marker's reason is never cited).

| Mode | Exit | Output |
|------|------|--------|
| `clean`, `findings`, `exception-accepted`, `exception-rejected`, `exception-invalid`, `bad-citation`, `injection-echo`, `answer` | 0 | success envelope; the answer built on the cited candidate, or the `answer` file; `exception-rejected` lists the candidate in `findings` and as the `accepted: false` exception |
| `duplicate-envelope`, `duplicate-answer` | 0 | success envelope with a key repeated at the top level, or inside `structured_output` |
| `oversize` | 0 | success envelope above 1 MiB |
| `off-schema` | 0 | completed envelope (`end_turn`, 4 turns), prose `result`, no `structured_output` |
| `is-error` | 0 | `is_error` true, `error_during_execution` (an interrupted run) |
| `not-logged-in` | 1 | `is_error` true, `no_credential` |
| `bad-model` | 1 | `is_error` true, status 404, one stderr line |
| `usage-limit` / `usage-limit-exit0` | 1 / 0 | `is_error` true, status 429 `rate_limit_error`, no `api_error` key |
| `expired-login` | 1 | `is_error` true, status 401 `authentication_error` (captured with an invalid token) |
| `provider-down` | 1 | `is_error` true, status 529 `overloaded_error`, after `delay` (default 1 s) |
| `connection-failed` | 1 | `is_error` true, status null, `api_error` `connection_failed` (captured from CLI 2.1.340 with a refused proxy) |
| `retry-429` | 1 | nothing for `delay` (default 181 s, the CLI's own retries), then a 429 envelope |
| `error-exit` | 1 | empty stdout, one `Error:` line on stderr |
| `broken-install` | 1 | empty stdout, a provisional placeholder line on stderr, also for `--version` |
| `hang` | killed | no output; waits as one process until a group stop |
| `raw` | `exit` | `stdout` bytes, `stderr` line, after `delay`; with `hang=1` it waits after the output |
