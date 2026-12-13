# Adding a CLI adapter

The locator and runner share the prompt, payload, answer checker and commit policy. Add two adapter files and one
line in [the `GSG_LLM_CLIS` registry](../lib/core/llm-cli/registry.sh). The first entry is the default. Add arms to the
plain `case` dispatch in `llm_locate_describe` and `llm_run_call`. Load discovery in [the CLI entry point](../bin/git-secret-guard)
and add both files to `GSG_HOOK_LIBS` in [`lib/core/common.sh`](../lib/core/common.sh), and the execution file to the
library list of `audit_scan_load` in [`lib/audit/scan.sh`](../lib/audit/scan.sh).

1. **Discovery** goes in `lib/core/llm-cli/<name>.sh`. Define `llm_cli_<name>_describe` to set `LLM_CLI_DISPLAY`,
   `LLM_CLI_NAMES` in lookup order and `LLM_CLI_KNOWN_DIRS` for the platform, using `GSG_UNAME_S`. The function is data
   only. The [shared locator](../lib/core/llm-locate.sh) handles PATH, links, Windows path forms and ownership and mode checks.
2. **Execution** goes in `lib/scan/llm-cli/<name>.sh` and loads in the hook and in `scan` (`lib/audit/`, CLI only). Implement the six functions below.
   The [shared runner](llm-scan.md#the-cli-runner) handles process supervision, private files, capture, the deadline,
   output limits and duplicate keys. The [answer checker](llm-scan.md#answer-checker) validates the extracted object.
3. **Tests** use a stand-in in the shape of [the Claude stand-in](../tests/stubs/claude) and
   [its harness](../tests/support/claude_standin.sh). Record only synthetic input. Exercise discovery, version,
   arguments, environment, classification and extraction, then use the stand-in through the installed hook.
4. **Before shipping**, record a real CLI fact check like [the Claude investigation](llm-scan.md#claude-code-adapter)
   and a separate benchmark for the adapter's fixed model and effort. With the shared prompt and C4 answer schema,
   the adapter must meet the C5 gate as story #132 records it. Re-run the benchmark if the prompt, C3 payload or C4
   schema changes. Record the CLI and model versions, platform and install form, and distinguish observations from
   assumptions.

| C7 function | Contract | Claude fact check to repeat for a new adapter |
|---|---|---|
| `llm_cli_<name>_describe` | Report the display name, ordered binary names and known directories. | [Install forms and child PATH](llm-scan.md#install-forms-and-the-child-path), including native and package-manager layouts, links, what Windows shims need, and whether a package-manager placeholder resolves to a working executable. |
| `llm_cli_<name>_version_ok BIN JOB REG` | Use the bounded version runner. Return success or refuse with a fixed diagnostic for the caller. | [Version check](llm-scan.md#version-check) on each supported platform and [command-line compatibility](llm-scan.md#command-line), including flags that an older CLI may silently ignore, and the version probe’s exit, timing, network, child-process and home-directory behavior. |
| `llm_cli_<name>_argv PROMPT_FILE SCHEMA_FILE` | Fill `LLM_CLI_ARGV` with arguments after the binary. Keep model and effort fixed. Supply the shipped prompt and schema and take data from stdin. | [Command line](llm-scan.md#command-line), required stdin, schema as inline JSON, missing prompt files, model aliases, invalid models and flags, concurrent requests, [isolation canaries](llm-scan.md#isolation) and the persistence switch in [what the CLI writes](llm-scan.md#what-the-cli-writes). |
| `llm_cli_<name>_env` | Fill `LLM_CLI_ENV_PASS` with allowed variable names and `LLM_CLI_ENV_SET` with forced pairs. | [Environment and login](llm-scan.md#environment-and-login) on all platforms, including the [macOS keychain](llm-scan.md#macos), required variables, auto-memory, observed home and temp writes, and inherited or managed configuration in [isolation](llm-scan.md#isolation). |
| `llm_cli_<name>_classify OUT ERR RC` | Classify the exit and engine-owned envelope. Print exactly one runner vocabulary line: `valid`, `invalid-answer` or `unavailable <cause> [<reset epoch>]`. Keep model text out of health decisions. | [Envelope and signals](llm-scan.md#the-envelope), [missing credentials](llm-scan.md#not-logged-in), [limits and outages](llm-scan.md#engine-health-limits-outages-expired-login), reset evidence, empty or malformed output, and whether wrapper children survive the supervisor's cleanup. The runner owns deadline and signal cleanup. |
| `llm_cli_<name>_extract OUT ANSWER` | Write only the C4 answer object to `ANSWER`. | [Envelope](llm-scan.md#the-envelope), where Claude supplies `structured_output`, and output with no answer object or a prose answer. Use captures to confirm classification happens before extraction. Check duplicated result text against the runner’s raw-byte limit and repeated keys against its per-object duplicate check. |
| `llm_cli_<name>_estimate` | Print one line of seven positive integers: bytes per token x10, prompt tokens per call, passes x10, output tokens per call, cents per million input and output tokens, p95 seconds per call x10. Used only by `scan --dry-run`; an unreadable line makes the dry run exit 3. | [The estimate](#the-estimate): measure them on a real CLI. |

## The estimate

`git-secret-guard scan --dry-run` ([audit.md](audit.md#dry-run)) prints input tokens = passes x (prompt tokens + chunk bytes /
bytes per token) over the chunks still to send, output tokens = output per call x calls, a cost at list price with no cache discount
(an upper bound on the input side) and a time of p95 x rounds of 4 calls. The Claude adapter's numbers are constants in
[`lib/scan/llm-cli/claude.sh`](../lib/scan/llm-cli/claude.sh), each with a coded comment naming its source and date:

| Constant | Value | Source |
|---|---|---|
| bytes per token, prompt tokens per call | 2.1, 8,900 | CLI 2.1.346, 2026-12-12: 6 real calls of 2.7 to 42.6 KB chunks; tokens of one pass = 8,875 + bytes / 2.10 |
| passes | 1.5 | the same run: 3 of 6 calls took a third turn and read the input twice |
| output tokens per call | 100 | the same run: 78 to 96 without findings |
| price in, out | $2, $10 per million tokens | the provider's list price of the adapter's fixed model, read 2026-12-12 |
| p95 per call | 9.7 s | the #133 benchmark's p95 per commit ([llm-scan.md](llm-scan.md#limits-and-commit-outcomes)) |

The output figure assumes chunks without findings: a chunk with findings writes more (+31 % output over a 10-chunk run with findings,
#137's manual test), so the estimate is an upper bound for the input side only.

Re-measure when the model, the prompt, the CLI's turn behaviour or the price changes:

1. In a throwaway repository with made-up content, run a few chunks of different sizes through the real CLI with the adapter's
   argv (`llm_cli_claude_argv`), stdin from the payload file, and read `usage` from the JSON envelope (input, cache-creation and
   cache-read tokens, output tokens, `num_turns`).
2. Fit tokens of one pass = intercept + bytes / bytes-per-token over the calls; the passes are the mean of input tokens over one
   pass; output per call is the highest without findings, rounded up.
3. Read the list price of the fixed model on the provider's pricing page.
4. Update the constants and their dated comments, and the table above.
