# lib/audit: scanning a whole repository

CLI only: the `scan` command ([docs/audit.md](../../docs/audit.md)). `scan.sh` (options, checks, private work dir, the supervisor
that reruns the CLI as a worker unit through `lib/core/proc.sh` and prints its report only after a clean end, and the order of the
steps), `walk.sh` (every commit of every ref plus the staged and work-tree snapshots, extracted into one scan tree, and the gaps:
shallow, grafts, LFS), `policy.sh` (HEAD's exemptions, the excluded paths and the two scan variants with and without them),
`engines.sh` (one run of each scanner adapter over a variant, the values recovered from their results), `report.sh` (grouping by
value and place, the suppressing entry, the text and the versioned JSON) and `mask.sh` (the one value mask).

- **May depend on:** `lib/core/`, `lib/scan/` (extraction, the HEAD exemption readers and both adapters, called unchanged), and
  `install_git_is_new_enough` of `lib/install/install.sh`, as the CLI loads them.
- **Loading:** `bin/git-secret-guard` loads only `scan.sh` at start. `audit_scan_load` loads `lib/core/proc.sh`, `lib/scan/extract.sh`, both adapters and
  the other files of this folder when the `scan` command runs; a missing or unreadable one is named and the scan exits 3. A damaged
  share therefore never stops `status` or `doctor` from reporting it.
- **Never loaded by the hook.** Nothing in `lib/scan/` or `lib/core/` calls into this folder.
- **Values:** in memory only; raw scanner results stay in the private work dir. Nothing derived from a value but its mask is printed
  or written to the JSON ([maintainer notes](../../docs/audit.md#maintainer-notes)).
