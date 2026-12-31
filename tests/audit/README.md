# tests/audit: scanning a whole repository

Tests of `lib/audit/` and the `scan` command, by file:

- `test_audit_walk.sh`: scanner-free units in one sandbox: the mask, the Betterleaks column cut (LF, CRLF, a match opening with the
  newline before it), the worker's work-dir check, and the walker on a repository without commits (a no-op `find` first on `PATH`)
  and on a partial clone (a missing blob is an `extraction` gap, never fetched).
- `test_audit_scan_real.sh`: `git-secret-guard scan` with the pinned scanners, one scan per test on a tiny synthetic repository
  that holds several scenarios (a new scenario joins one of them rather than adding a scan): history, uncommitted changes and every
  HEAD exemption kind (with the LLM stand-in); a bare repository; a shallow SHA-256 clone with grafts, LFS, a broken exemption and
  Betterleaks missing (text, then SARIF); usage errors; Ctrl-C while the TruffleHog stand-in runs (`STUB_TF_INT_EXIT` exits normally
  on SIGINT like the real one), after a TERM to the worker's pid alone that it must outlive. Tests with a sample value assert it with `no_leak`.
- `test_audit_llm.sh`: the LLM pass with the stand-in CLI (never a real LLM); `llm_no_leak` checks the CLI's stdin.

The Ctrl-C tests are skipped on Windows like the hook's (no process groups there).

- **Covers:** `lib/audit/` and the `scan` dispatch of `bin/git-secret-guard`.
- **Helpers owned:** `audit_scan_helpers.sh` (`scan_share`, `scan_cli`: adds `--no-llm` unless the stand-in is installed, `llm_on`,
  `llm_no_leak`, `llm_ckpt_file`, `sarif_shape`: every field the SARIF 2.1.0 schema requires and no fingerprint, checked with jq),
  loaded by both scan files, which also load `tests/support/claude_standin.sh`; `test_audit_scan_real.sh` loads
  `tests/support/real_helpers.sh` and `tests/support/lfs_fixture.sh` and skips without the pinned scanners.
- **Runs:** `tests/run.sh tests/audit`.
