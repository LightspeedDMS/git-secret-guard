# tests/scan: what the hook runs on a commit

- **Covers:** `hooks/secret-scan`, `lib/scan/`, and `lib/core/` as the hook loads it. The `*_real.sh` files run the pinned
  scanners; the other hook tests use the stand-ins of `tests/stubs/`.
- **Helpers owned:** the stand-in's helper is [`claude_standin.sh`](../support/claude_standin.sh) in tests/support (installs, drives and runs the `claude` stand-in; shared with tests/inspect); owned here:
  `llm_run_helpers.sh` (runs the runner and the adapter in a fresh bash on one prepared chunk; loaded by the three runner files), `guidance_helpers.sh` (reads the marker and the fingerprint the hook printed, loaded by the real-scanner files that apply
  the block guidance of #3; `test_guidance.sh` pins its text with stand-ins) and `catalog_helpers.sh` (the catalog's results table, the
  real-tool setup and the block assertions, loaded by `test_bypass_catalog.sh` and `test_bypass_formats_real.sh`), `message_helpers.sh`
  (the commit-message scan driven by hand on a message file, loaded by `test_message.sh` and `test_message_third_block.sh`) and
  `report_helpers.sh` (`report_results` run alone on a work dir of empty scanner files, loaded by `test_cross_check.sh` and
  `test_report_collect.sh`). `test_exemptions_real.sh` and `test_ignore_and_markers_real.sh` load `tests/support/real_helpers.sh` (the
  real-tool setup, the fake-token line and the two scanner row checks; shared with `tests/audit/`). The tests load `tests/support/lib.sh`, and `tests/support/lifecycle.sh` or `tests/support/doctor.sh` where they install first.
- **Runs:** `tests/run.sh tests/scan`.

## The LLM step: where a behaviour is tested

| Behaviour | File |
|---|---|
| allow-file parser and glob matcher, loaded into a plain bash (HEAD-only cases in a sandbox repository) | [test_llm_allow.sh](test_llm_allow.sh) |
| C3 payloads: withholding, citations, chunk boundaries (no scanner, no stand-in) | [test_llm_payload.sh](test_llm_payload.sh) |
| answer checker with real jq: C4 citations and exceptions, C2 filters, report masking | [test_llm_verdict.sh](test_llm_verdict.sh) |
| shipped prompt, catalogue and schema against C1 and C4 | [test_llm_catalogue.sh](test_llm_catalogue.sh) |
| the `claude` stand-in against the captured envelopes | [test_claude_stub.sh](test_claude_stub.sh) |
| runner and adapter without the hook: classification, deadline kill, process cleanup, argv, environment, version gate | [test_llm_run.sh](test_llm_run.sh), [test_llm_run_process.sh](test_llm_run_process.sh), [test_llm_cli_claude.sh](test_llm_cli_claude.sh) |
| `git commit` with the check on: findings, answer failures, context withholding, allow-file order, deadline, first-use notice, cooldown | [test_llm_hook.sh](test_llm_hook.sh) |
| TERM during jobs, the version probe and a slow launch (the supervisor relays HUP and INT as TERM; its traps: `test_hook_signals.sh`) | [test_llm_hook_signals.sh](test_llm_hook_signals.sh) |
| network cooldown, a cooldown date, `gsg.llmScan false` | [test_llm_cooldown.sh](test_llm_cooldown.sh) |
| the lines of a block (#140) | [test_llm_block_output.sh](test_llm_block_output.sh) |
| [TruffleHog at commit-msg](../../docs/scan.md#trufflehog-at-commit-msg) (#161) | [test_trufflehog_deferral.sh](test_trufflehog_deferral.sh); pass line `test_message.sh`, real scanners `test_message_real.sh` |

The shared harness turns the LLM check off in every sandbox and installed fixture; these files turn it on with the stand-in. The
hook-driven ones load `llm_hook_helpers.sh` (owned here: the sandbox with the stand-in, CLI start counts, the cooldown assertion,
the leftover check). A case points the hook's `TMPDIR` at its own folder (`llm_hook_own_base`), checks only it for a leftover work
dir and keeps a planted foreign one (`llm_hook_foreign_kept`); a hook past its bound fails and its whole tree is stopped
(`llm_hook_give_up`, #160).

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
