# tests/audit: scanning a whole repository

Tests of `lib/audit/` and the `scan` command. `test_audit_walk.sh` holds the scanner-free unit tests in one sandbox. It loads
`lib/audit/mask.sh` into a plain bash (11, 12 and 13 characters, multibyte, newline and tab, masked names in a path), and it runs
the walker alone on what a real scan cannot show cheaply: a repository without commits, walked with a no-op `find` first on `PATH`,
and a partial clone, whose missing blob is an `extraction` gap and is never fetched. `test_audit_scan_real.sh` runs `git-secret-guard scan`
with the pinned scanners, one scan per test, each on a tiny synthetic repository seeded with several scenarios: the whole history and
work tree (roots, an orphan branch, a merge that adds only its own rows, an added line N at line N, staged, unstaged and untracked
changes), a commit hidden by a replace ref, every HEAD exemption kind and each inline marker alone and both in either order as
suppressed entries, a fingerprint muting one line of two (JSON); a clean bare repository (text, exit 0); a shallow SHA-256 clone
with grafts, Git LFS pointers, an invalid `.secret-scan-ignore` and betterleaks missing (text, exit 3). The usage errors and a
repository without commits and with nothing to scan run no scanner, nor does the sandbox share with `bin/` copied beside its `lib/`
(a missing and an unreadable library are named, exit 3). A new scenario joins one of these repositories rather than adding
a scan. Every scan asserts with `no_leak` that no value reaches stdout, stderr or the JSON.

- **Covers:** `lib/audit/` and the `scan` dispatch of `bin/git-secret-guard`.
- **Helpers owned:** none. The files load `tests/support/lib.sh`; `test_audit_scan_real.sh` also loads `tests/support/real_helpers.sh`
  and `tests/support/lfs_fixture.sh` (both shared with `tests/scan/`) and skips without the pinned scanners.
- **Runs:** `tests/run.sh tests/audit`.
