# tests/support: the harness and the shared helpers

No test file lives here. The harness: `lib.sh` (sandbox, assertions, the runner of a file's tests), `lifecycle.sh` (an installed
machine in the sandbox, with recording stand-ins) and `apt.sh` (loaded by `lifecycle.sh`). The helpers that tests of more than one
folder load: `doctor.sh`, `gitup.sh`, `gitup_macos.sh`, `gitup_windows.sh`, `product_call.sh` (product functions in a bare shell, with bundled-git stand-ins), `smartgit.sh`, `autoupdate_units.sh`, `claude_standin.sh` (install, scenario and run helpers of the `claude` stand-in, `tests/stubs/claude`), `real_helpers.sh` (the pinned-scanner setup, the fake-token line and the two scanner row checks, for the `*_real.sh` files of `tests/scan/` and `tests/audit/`), `lfs_fixture.sh` (`lfs_store`: a Git LFS object in the repository's store and its pointer; `lfs_stage`: the same, staged; for `tests/scan/` and `tests/audit/`), `release_key.sh` (throwaway sandbox release keys and signed tags, never the project key; for
`tests/install/`, `tests/autoupdate/`, `tests/bootstrap/` and `tests/inspect/`), `winpath.sh` (the recording PowerShell stand-in for the Windows
user `Path`; for `tests/install/` and `tests/platform/`), `system.sh` (the `--system` test seam of #87: a protected sandbox copy of the
tree, a machine root, a farm of links to the real tools and the tool fixtures (both built once per test file), all below an optional
base folder of `sys_begin` (default `SANDBOX`; it sets umask 022 for the test, so a contributor's 002 (Ubuntu's private groups) does not
make the sandbox group-writable; `gsgsys_umask` tests other masks), `gsgsys`, `gsgsys_umask`,
`sys_lib_bash` (one install or uninstall --system step in one shell, no CLI start), `sys_machine_untouched`, `sys_reset_machine`,
`sys_cfg`, `sys_state_value` and the end markers `SYS_DONE` and `SYS_STOP_PLANNED`; for `tests/install/` and
`tests/inspect/`), `windows_system.sh` (the same install on Windows, #190: scratch machine folders and the libraries in one shell; for
`tests/install/` and `tests/inspect/`) and `noexec.sh` (a folder where no program can run, for the noexec `TMPDIR` tests, and `noexec_left`, a checked count of
what a run left in a folder, #101).

- **Rule:** a test file or helper loads test helpers only from this folder and from its own folder
  (`test_every_test_helper_source_resolves_to_tests_support_or_the_files_own_folder`).
- **A new helper:** it goes here when tests of two or more folders load it; otherwise it lives in the folder of the one context that does.
- **Not here:** `tests/stubs/` and `tests/fixtures/` stay where they are; they are data reached through the project root.
