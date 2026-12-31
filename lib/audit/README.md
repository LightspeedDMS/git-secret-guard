# lib/audit: scanning a whole repository

CLI only: the `scan` command ([docs/audit.md](../../docs/audit.md)). `scan.sh` (options, checks, private work dir, the supervisor
and its worker unit, the order of the steps), `walk.sh` (every commit of every ref plus the staged and work-tree snapshots,
extracted into one scan tree, and the gaps: shallow, grafts, LFS), `policy.sh` (HEAD's exemptions, the excluded paths and the two
scan variants with and without them), `engines.sh` (the scanner adapter runs over both variants, the values recovered from their
results), `report.sh` (grouping by value and place, the suppressing entry, the text and the versioned JSON), `sarif.sh` (the SARIF
2.1.0 log, a jq rewrite of that JSON document) and `mask.sh` (the one value mask). The LLM pass
([docs/audit.md](../../docs/audit.md#the-llm-pass)): `llm.sh` (switches, notice, build, dry-run estimate, merge, gaps), `llm_payload.sh`
(what is withheld, the `:message` section), `llm_dispatch.sh` (chunk key, checkpoint, parallel calls, the cause of every chunk not
checked) and `llm-notice.md` (the text of its first-run notice).

- **May depend on:** `lib/core/`, `lib/scan/` (extraction, the HEAD exemption readers, both adapters and the LLM step's
  `llm-*` files and CLI adapter, called unchanged), and `install_git_is_new_enough` of `lib/install/install.sh`, as the CLI loads them.
- **Loading:** `bin/git-secret-guard` loads only `scan.sh` at start; `audit_scan_load` loads the rest (`lib/core/proc.sh`,
  `lib/scan/extract.sh`, both adapters, the LLM step's files, this folder) when `scan` runs. A missing or unreadable one is named and
  the scan exits 3 (a damaged share never stops `status` or `doctor`).
- **Never loaded by the hook.** Nothing in `lib/scan/` or `lib/core/` calls into this folder.
- **Values:** where they are kept: [maintainer notes](../../docs/audit.md#maintainer-notes),
  [checkpoint](../../docs/audit.md#checkpoint-and-resume); what is printed: [the mask](../../docs/audit.md#the-value-mask).
