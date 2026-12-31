# tests/support: the harness and the shared helpers

No test file lives here. The harness: `lib.sh` (sandbox, assertions, the runner of a file's tests), `lifecycle.sh` (an installed
machine in the sandbox, with recording stand-ins) and `apt.sh` (loaded by `lifecycle.sh`). The helpers that tests of more than one
folder load: `doctor.sh`, `gitup.sh`, `gitup_macos.sh`, `gitup_windows.sh`, `product_call.sh` (product functions in a bare shell),
`smartgit.sh`, `autoupdate_units.sh`, `claude_standin.sh` (the `claude` stand-in, `tests/stubs/claude`), `real_helpers.sh` and
`lfs_fixture.sh` (the `*_real.sh` files and LFS objects of `tests/scan/` and `tests/audit/`), `release_key.sh` (sandbox release keys
and signed tags, never the project key), `winpath.sh` (the Windows user `Path` stand-in), `system.sh` and `windows_system.sh` (the
`--system` test seam of #87 and #190, for `tests/install/` and `tests/inspect/`; `sys_begin` sets umask 022, so a contributor's 002
does not make the sandbox group-writable) and `noexec.sh` (a folder where no program can run, #101). What each function does is in
its header comment.

- **Rule:** a test file or helper loads test helpers only from this folder and from its own folder
  (`test_every_test_helper_source_resolves_to_tests_support_or_the_files_own_folder`).
- **A new helper:** it goes here when tests of two or more folders load it; otherwise it lives in the folder of the one context that does.
- **Not here:** `tests/stubs/` and `tests/fixtures/` stay where they are; they are data reached through the project root.
