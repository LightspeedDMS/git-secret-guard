# tests/inspect: status and doctor

`status`, and `doctor` with its findings record, repositories, home handling, read-only mode, exemptions and betterleaks checks; the
doctor line for the git GitHub Desktop bundles (`test_doctor_bundled_git.sh`); the severity levels and the UI's status output; the
`llm-scan` lines of both (`test_llm_status.sh`, with a stand-in engine that must never start); `status --system` and the plain views
of an account the machine-wide install of #87 covers (`test_system_inspect.sh`, loads `tests/support/system.sh`); and the Windows
account audit of #190 (`test_system_windows_audit.sh`, Windows only, loads `tests/support/windows_system.sh`).

- **Covers:** `lib/inspect/`.
- **Helpers owned:** `findings_helpers.sh` (the path of the findings record and a writer of valid records, loaded by `test_doctor_findings.sh` and `test_doctor_record_refusals.sh`). `tests/support/doctor.sh` is shared with `tests/platform/` and `tests/scan/`, so it lives in `tests/support/`; `test_doctor_bundled_git.sh` loads `tests/support/product_call.sh`.
- **Runs:** `tests/run.sh tests/inspect`.
