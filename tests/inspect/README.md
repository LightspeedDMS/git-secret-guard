# tests/inspect: status and doctor

Tests of `lib/inspect/`: `status`, and `doctor` with its findings record, repositories, home handling, read-only mode, exemptions
and betterleaks checks, the doctor line for the git GitHub Desktop bundles (`test_doctor_bundled_git.sh`), plus the severity levels and the status output shown by the UI, and the `llm-scan` lines of status and doctor (`test_llm_status.sh`: the verdict from static facts with a stand-in engine that must never start, the unclear settings file, the last outcome, the cooldown, the repository opt-out, terminal mode), and `test_system_inspect.sh` (`status --system` with its `auto-update` off row and an account's job row, and the plain `status`, `doctor` and
install views of an account the machine-wide install of #87 covers; it loads `tests/support/system.sh`) and `test_system_windows_audit.sh` (Windows only, #190: the accounts, the skip reasons, a worker's
frame and the views; it loads `tests/support/windows_system.sh`).

- **Covers:** `lib/inspect/`.
- **Helpers owned:** `findings_helpers.sh` (the path of the findings record and a writer of valid records, loaded by `test_doctor_findings.sh` and `test_doctor_record_refusals.sh`). `tests/support/doctor.sh` is shared with `tests/platform/` and `tests/scan/`, so it lives in `tests/support/`; `test_doctor_bundled_git.sh` loads `tests/support/product_call.sh`.
- **Runs:** `tests/run.sh tests/inspect`.
