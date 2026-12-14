# tests/audit: scanning a whole repository

Tests of `lib/audit/` and the `scan` command. `test_audit_walk.sh` holds the scanner-free unit tests in one sandbox. It loads
`lib/audit/mask.sh` and `lib/audit/engines.sh` into a plain bash (the mask: 11, 12 and 13 characters, multibyte, newline and tab,
masked names in a path; the cut of a Betterleaks match from crafted positions, one opening with the newline before it included, LF and
CRLF; and, with `lib/audit/scan.sh`, that the worker accepts only a private `gsg-scan.*` work dir holding at most `report`, the mode
and link cases off Windows), and it runs the walker alone on what a real scan cannot show cheaply: a repository without commits, walked with a no-op `find`
first on `PATH`, and a partial clone, whose missing blob is an `extraction` gap and is never fetched. `test_audit_scan_real.sh` runs
`git-secret-guard scan` with the pinned scanners, one scan per test, each on a tiny synthetic repository seeded with several scenarios:
the whole history and work tree (roots, an orphan branch, a merge that adds only its own rows, an added line N at line N, staged,
unstaged and untracked changes, a `pw=` value on two adjacent lines, an AWS key pair whose secret is on the line after its key ID
and a base64-encoded token: each file's whole section is withheld from the LLM), a commit hidden by a replace ref, every HEAD exemption kind and
each inline marker alone and both in either order as suppressed entries, a fingerprint muting one line of two (JSON); a clean bare
repository (text, exit 0); a shallow SHA-256 clone with grafts, Git LFS pointers, an invalid `.secret-scan-ignore` and betterleaks
missing (text, exit 3, then the same repository again as SARIF: each finding at its path and line with its masked value, one
notification per gap and for the missing engine, a failed run). The usage errors and a repository without commits and with nothing to scan run no scanner, nor does the
sandbox share with `bin/` copied beside its `lib/` (a missing and an unreadable library are named, exit 3). Ctrl-C sent to the scan's
group while the TruffleHog stand-in sleeps (`tests/stubs/`, `STUB_TF_INT_EXIT` makes it exit normally on SIGINT like the real one),
after a TERM to the worker's pid alone that it must outlive while its child runs (the Windows stop sends one before `taskkill`),
must exit 130 with nothing on stdout, no Betterleaks start, no process and no work dir left; it is skipped on Windows like the hook's
own group Ctrl-C test (no process groups there). A new scenario joins one of these repositories rather than adding a scan. Every scan
asserts with `no_leak` that no value reaches stdout, stderr or the JSON.

`test_audit_llm.sh` runs the LLM pass with the stand-in CLI (never a real LLM), one repository per scenario group: the first-run
notice; a finding without its value, the private checkpoint, a resume and the first line of a key winning; a failed chunk between
findings (a gap, the other chunks still checked) and a quota stop (the running chunks finish, the unsent ones are gaps, exit 3); Ctrl-C
during the pass (exit 130, nothing on stdout, no CLI left, the checkpoint kept) with the dry runs and the resume after it, during which
one saved checkpoint line is removed and another gets a bad disposition (each a gap of its own unit, never a silent pass, the other
units' findings kept; skipped on Windows like the other group Ctrl-C tests); the opt-out by
a scan, the disable by a dry run and an estimate basis that cannot be read; an invalid then a valid HEAD `.sensitive-info-allow` and a
finding in a commit message (the valid file's scan prints SARIF, a jq rewrite of the same JSON document: the message finding's
commit and logical location, the allow entry as the suppression's justification, each LLM rule and result by its catalogue code
and name only). `--no-llm` runs in every scan of `test_audit_scan_real.sh`. `llm_no_leak` checks that no forbidden value reached the CLI's stdin.

- **Covers:** `lib/audit/` and the `scan` dispatch of `bin/git-secret-guard`.
- **Helpers owned:** `audit_scan_helpers.sh` (`scan_share`, `scan_cli`, `llm_on`, `llm_no_leak`, `llm_ckpt_file`, `sarif_shape`: every
  field the SARIF 2.1.0 schema requires and no fingerprint, checked with jq), loaded by both scan
  files. The files load `tests/support/lib.sh`; `test_audit_scan_real.sh` also loads `tests/support/real_helpers.sh`
  and `tests/support/lfs_fixture.sh` (both shared with `tests/scan/`) and skips without the pinned scanners; `test_audit_llm.sh`
  loads `tests/support/claude_standin.sh`.
- **Runs:** `tests/run.sh tests/audit`.
