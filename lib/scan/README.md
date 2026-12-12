# lib/scan: what the hook runs on a commit

Loaded by the hook; the CLI also loads `exempt.sh` (doctor reuses its exemption readers) and, for the `scan` command of
`lib/audit/` ([docs/audit.md](../../docs/audit.md)), `extract.sh`, the two adapters and the LLM step's libraries (`llm-allow`, `llm-payload`, `llm-verdict`, `llm-run`, `llm-scan`,
`llm-cli/claude`), loaded only when that command runs
(`audit_scan_load`) and called as they are. Extraction of added lines and private-key frames (`extract.sh`, `extract.awk`), exemptions and staged path selection (`exempt.sh`), the report and the coverage
reminder (`report.sh`), the scanner runner (`run-scanner.sh`), the adapters (`scanners/trufflehog.sh`, `scanners/betterleaks.sh`)
and our betterleaks rule file (`betterleaks-rule.toml`).

The LLM scan step reads [llm-prompt.md](llm-prompt.md) for instructions, [llm-rules.tsv](llm-rules.tsv) for the rule catalogue and
[llm-schema.json](llm-schema.json) for the structured output schema.

- **LLM allow file:** `llm-allow.sh` reads HEAD's `.sensitive-info-allow` (through `exempt_head_blob`, so never the index or the work tree),
  validates it against the rule catalogue `llm-rules.tsv`, and holds the one glob matcher, the built-in settings and skip lists and the
  lookups the LLM step calls (allow entries, organization names, `~` descriptions). Tests: `tests/scan/test_llm_allow.sh`.
- **LLM payload** uses [llm-payload.sh](llm-payload.sh) and [llm-payload.awk](llm-payload.awk) to prepare the offline context scope
  from the staged snapshot and render the private C3 blocks and citation manifest from scanner results.
- **LLM answer checker** uses [llm-verdict.sh](llm-verdict.sh) and [llm-verdict.jq](llm-verdict.jq) for C4 validation, C2 filtering,
  and path masking. See the [maintainer interface](../../docs/llm-scan.md#answer-checker).
- **LLM CLI runner** [llm-run.sh](llm-run.sh) runs one chunk through a coding-agent CLI as an isolated job (own process group, empty
  private cwd and TMPDIR, an allow-listed environment, a deadline) and prints one class line; the execution adapters in `llm-cli/`
  (now [llm-cli/claude.sh](llm-cli/claude.sh)) give it the version gate, argv, environment, classification and answer extraction.
  Detail: [docs/llm-scan.md](../../docs/llm-scan.md#the-cli-runner). Tests: `tests/scan/test_llm_run.sh`,
  `tests/scan/test_llm_run_process.sh`, `tests/scan/test_llm_cli_claude.sh`.
- **LLM orchestration.** [llm-scan.sh](llm-scan.sh) checks eligibility, dispatches chunks and chooses the commit outcome.
  [llm-context.sh](llm-context.sh) manages the private context scanner scope. [report.sh](report.sh) merges validated findings,
  masks new paths and prints the availability warning. See the [orchestrator](../../docs/llm-scan.md#orchestrator).
- **May depend on:** `lib/core/` only.
- **Hook loading:** the libraries and files of this folder that the hook reads are listed in `GSG_HOOK_LIBS` and `GSG_HOOK_FILES`
  in `core/common.sh`, relative to `lib/` (for example `scan/extract.sh`). A new hook library goes into that list and nowhere else.
- **Not here:** anything only the CLI uses (install, doctor, upgrade); those live in the other context folders and the hook never
  loads them.
