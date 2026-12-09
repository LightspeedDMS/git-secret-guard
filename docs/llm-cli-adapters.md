# Adding a CLI adapter

The locator and runner share the prompt, payload, answer checker and commit policy. Add two adapter files and one
line in [the `GSG_LLM_CLIS` registry](../lib/core/llm-cli/registry.sh). The first entry is the default. Add arms to the
plain `case` dispatch in `llm_locate_describe` and `llm_run_call`. Load discovery in [the CLI entry point](../bin/git-secret-guard)
and add both files to `GSG_HOOK_LIBS` in [`lib/core/common.sh`](../lib/core/common.sh).

1. **Discovery** goes in `lib/core/llm-cli/<name>.sh`. Define `llm_cli_<name>_describe` to set `LLM_CLI_DISPLAY`,
   `LLM_CLI_NAMES` in lookup order and `LLM_CLI_KNOWN_DIRS` for the platform, using `GSG_UNAME_S`. The function is data
   only. The [shared locator](../lib/core/llm-locate.sh) handles PATH, links, Windows path forms and ownership and mode checks.
2. **Execution** goes in `lib/scan/llm-cli/<name>.sh` and loads only in the hook. Implement the five functions below.
   The [shared runner](llm-scan.md#the-cli-runner) handles process supervision, private files, capture, the deadline,
   output limits and duplicate keys. The [answer checker](llm-scan.md#answer-checker) validates the extracted object.
3. **Tests** use a stand-in in the shape of [the Claude stand-in](../tests/stubs/claude) and
   [its harness](../tests/support/claude_standin.sh). Record only synthetic input. Exercise discovery, version,
   arguments, environment, classification and extraction, then use the stand-in through the installed hook.
4. **Before shipping**, record a real CLI fact check like [the Claude investigation](llm-scan.md#claude-code-adapter)
   and a separate benchmark for the adapter's fixed model and effort. The adapter must meet the C5 benchmark
   gate in story #132 with the shared prompt and C4 answer schema. Every must-block commit in the held-out corpus
   must block. Re-run the benchmark if the prompt, C3 payload or C4 schema changes. Record the CLI and model versions,
   platform and install form, and distinguish observations from assumptions.

| C7 function | Contract | Claude fact check to repeat for a new adapter |
|---|---|---|
| `llm_cli_<name>_describe` | Report the display name, ordered binary names and known directories. | [Install forms and child PATH](llm-scan.md#install-forms-and-the-child-path), including native and package-manager layouts, links, what Windows shims need, and whether a package-manager placeholder resolves to a working executable. |
| `llm_cli_<name>_version_ok BIN JOB REG` | Use the bounded version runner. Return success or refuse with a fixed diagnostic for the caller. | [Version check](llm-scan.md#version-check) on each supported platform and [command-line compatibility](llm-scan.md#command-line), including flags that an older CLI may silently ignore, and the version probe’s exit, timing, network, child-process and home-directory behavior. |
| `llm_cli_<name>_argv PROMPT_FILE SCHEMA_FILE` | Fill `LLM_CLI_ARGV` with arguments after the binary. Keep model and effort fixed. Supply the shipped prompt and schema and take data from stdin. | [Command line](llm-scan.md#command-line), required stdin, schema as inline JSON, missing prompt files, model aliases, invalid models and flags, concurrent requests, [isolation canaries](llm-scan.md#isolation) and the persistence switch in [what the CLI writes](llm-scan.md#what-the-cli-writes). |
| `llm_cli_<name>_env` | Fill `LLM_CLI_ENV_PASS` with allowed variable names and `LLM_CLI_ENV_SET` with forced pairs. | [Environment and login](llm-scan.md#environment-and-login) on all platforms, including the [macOS keychain](llm-scan.md#macos), required variables, auto-memory, observed home and temp writes, and inherited or managed configuration in [isolation](llm-scan.md#isolation). |
| `llm_cli_<name>_classify OUT ERR RC` | Classify the exit and engine-owned envelope. Print exactly one runner vocabulary line, either `valid` or `unavailable <cause> [<reset epoch>]`. Keep model text out of health decisions. | [Envelope and signals](llm-scan.md#the-envelope), [missing credentials](llm-scan.md#not-logged-in), [limits and outages](llm-scan.md#engine-health-limits-outages-expired-login), reset evidence, empty or malformed output, and whether wrapper children survive the supervisor's cleanup. The runner owns deadline and signal cleanup. |
| `llm_cli_<name>_extract OUT ANSWER` | Write only the C4 answer object to `ANSWER`. | [Envelope](llm-scan.md#the-envelope), where Claude supplies `structured_output`, and output with no answer object or a prose answer. Use captures to confirm classification happens before extraction. Check duplicated result text against the runner’s raw-byte limit and repeated keys against its per-object duplicate check. |
