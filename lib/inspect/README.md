# lib/inspect: the report views

CLI only. `status.sh` (the status command) and `doctor.sh`, `doctor_repos.sh`, `doctor_findings.sh` (the doctor command and its
findings record), `llm_status.sh` (the `llm-scan` lines both commands print, from static facts only; no PROBLEM, the engine is never started; `status` locates the engine with the current repository's folders excluded as the commit does, doctor's machine lines exclude none and doctor adds one finding per repository only when the two verdicts differ).

- **May depend on:** `lib/core/`, `lib/scan/` (the exemption readers doctor reuses), and the other CLI contexts as
  `bin/git-secret-guard` loads them.
- **Never loaded by the hook.** The hook starts `doctor --recheck` as a separate process.
