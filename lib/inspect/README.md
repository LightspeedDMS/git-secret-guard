# lib/inspect: the report views

CLI only. `status.sh` (the status command) and `doctor.sh`, `doctor_repos.sh`, `doctor_findings.sh` (the doctor command and its
findings record), the `last install` lines both commands print come from the re-enable record of `lib/install/install_reenable.sh`; `llm_status.sh` (the `llm-scan` lines both commands print, from static facts only; no PROBLEM, the engine is never started; `status` locates the engine with the current repository's folders excluded as the commit does, doctor's machine lines exclude none and doctor adds one finding per repository only when the two verdicts differ). `system_view.sh` recognises the machine-wide stanza of
#87 (a protected generation's command and events in the system scope) for plain `status`, `doctor`, `doctor --recheck` and the coexistence
note of a plain install; `system_status.sh` is `status --system`, with the auto-update rows `doctor --system` prints too
(`sys_status_update_rows`, the job checks of `lib/autoupdate/sysupdate_job.sh`); `system_audit.sh` is `doctor --system` (the root parent: passwd,
workers, snapshot, and the account rows of `status --system`); `system_account.sh` is `doctor --account-report` (one account's report,
the frame the parent checks). They reuse the checks of `lib/install/install_system_*.sh`.

- **May depend on:** `lib/core/`, `lib/scan/` (the exemption readers doctor reuses), and the other CLI contexts as
  `bin/git-secret-guard` loads them.
- **Never loaded by the hook.** The hook starts `doctor --recheck` as a separate process.
