# tests/audit: scanning a whole repository

Tests of `lib/audit/` and the `scan` command, by file:

- `test_audit_walk.sh`: scanner-free unit tests in one sandbox, sourcing `lib/audit/` into a plain bash: the mask, the cut of a
  Betterleaks match from its reported columns (LF and CRLF, a match opening with the newline before it), the worker's check of its
  work dir, and the walker alone on a repository without commits (a no-op `find` first on `PATH`) and on a partial clone (a missing
  blob is an `extraction` gap, never fetched).
- `test_audit_scan_real.sh`: `git-secret-guard scan` with the pinned scanners, one scan per test, each on a tiny synthetic
  repository seeded with several scenarios: the whole history, the uncommitted changes and every HEAD exemption kind (with the LLM
  stand-in: each flagged file's section withheld); a clean bare repository; a shallow SHA-256 clone with grafts, LFS pointers, an
  invalid `.secret-scan-ignore` and Betterleaks missing (text, then SARIF); usage errors, a repository with nothing to scan and a
  missing library, which run no scanner; Ctrl-C while the TruffleHog stand-in runs (`STUB_TF_INT_EXIT` exits normally on SIGINT like
  the real one), after a TERM to the worker's pid alone that it must outlive: exit 130, no report, nothing left. A new scenario joins
  one of these repositories rather than adding a scan. Tests with a sample value assert with `no_leak` that it is never printed.
- `test_audit_llm.sh`: the LLM pass with the stand-in CLI (never a real LLM): the first-run notice, a finding without its value,
  the checkpoint and resume, a failed chunk and a quota stop, Ctrl-C during the pass and a resume over a damaged checkpoint, the
  switches and the dry run, HEAD's `.sensitive-info-allow` and the SARIF export of LLM results. `llm_no_leak` checks that no
  forbidden value reached the CLI's stdin.

The Ctrl-C tests are skipped on Windows like the hook's (no process groups there).

- **Covers:** `lib/audit/` and the `scan` dispatch of `bin/git-secret-guard`.
- **Helpers owned:** `audit_scan_helpers.sh` (`scan_share`, `scan_cli`: adds `--no-llm` unless the stand-in is installed, `llm_on`,
  `llm_no_leak`, `llm_ckpt_file`, `sarif_shape`: every field the SARIF 2.1.0 schema requires and no fingerprint, checked with jq),
  loaded by both scan files. The files load `tests/support/lib.sh`; `test_audit_scan_real.sh` also loads
  `tests/support/real_helpers.sh` and `tests/support/lfs_fixture.sh` (both shared with `tests/scan/`) and skips without the pinned
  scanners; both scan files load `tests/support/claude_standin.sh`.
- **Runs:** `tests/run.sh tests/audit`.
