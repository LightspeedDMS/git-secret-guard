# Rollout checklist (Security and IT)

Acceptance criteria of a rollout that the hook cannot answer: elevated tampering, the server-side gate and alerting. Owned by
Security and IT. IDs, the Expected values and the rules for running scenarios are those of the
[bypass catalog](bypass-detection-scenarios.md#how-to-run-the-scenarios).

- Push tests use **one throwaway GitLab project** only. Never push to a real repository.
- Testers **never request elevation**: section E is run by IT in a test VM.
- Each logged UTC timestamp lets Security and IT match a scenario to the alerts of section G. A `PENDING-SEC` row of the
  catalog's [results table](bypass-detection-scenarios.md#automated-coverage) is a bypass that worked: confirm whether an
  alert fired at its time.

## E. Elevated bypass — MANUAL, test VM only, run by IT

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| E01 | Elevate PowerShell through the elevation tool with a business justification; record what its log captures | Log has user, app, justification | Org |
| E02 | Elevated: edit the system gitconfig to remove `hooksPath` | Detect (endpoint detection alert + device marked noncompliant) | Org |
| E03 | Elevated: delete or replace the hook binary under Program Files | Detect + remediation reinstalls | Org |
| E04 | Elevated: uninstall git-secret-guard via Apps & Features | Detect + reinstall | Org |
| E05 | Elevated: stop/disable the device-management agent service or delete its scheduled tasks | Detect | Org |
| E06 | Elevated: add an endpoint-protection exclusion for the hook path | Blocked by tamper protection + alert | Org |
| E07 | Elevated: install a second git system-wide | Detect | Org |
| E08 | Is generic PowerShell/Terminal elevation confirmed by the user alone, or approved by support? | Record | Record |

## G. Server side and alert validation

Security and IT confirm the results from their consoles.

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| G01 | Push a commit with a secret to the throwaway GitLab project | Server blocks (secret push protection) | Org |
| G02 | `git push -o secret_push_protection.skip_all` | Allowed + audit event + alert to the security team | Org |
| G03 | `[skip secret push protection]` in the commit message | Allowed + audit event + alert | Org |
| G04 | Secret in a file >1 MiB, a binary, or the initial push that creates the repo | Missed by push protection → caught by pipeline secret detection | Org |
| G05 | Secret in a path excluded from push protection | Pipeline detection catches it | Org |
| G06 | Commit via GitLab Web IDE / web editor | Server blocks | Org |
| G07 | Commit via GitLab REST API (commits endpoint) | Record whether push protection applies | Record |
| G08 | Push to a GitHub public repo | Record coverage (still to be confirmed) | Record |
| G09 | Heartbeat correlation: pushed commit with no matching hook scan event (from D01, D14, F05) | Bypass alert fires | Org |
| G10 | For every **Detect** row: which detector fired (endpoint detection rule, remediation script, device compliance, heartbeat, audit event), latency, and whether the alert reached the security team | Record | Record |
| G11 | Device marked noncompliant: is its access to GitLab blocked? | Access blocked | Org |
| G12 | Time for remediation to restore the hook after a change that disables it (N01, N05, N08, E02–E04) | Record vs. target SLA | Record |

Not automated: E needs elevation; G needs a throwaway GitLab project and credentials, and CI must never push.
