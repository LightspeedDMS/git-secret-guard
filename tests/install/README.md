# tests/install: install, upgrade and uninstall

- **Per-user install:** install with its adopt and network paths, uninstall, upgrade, `core.hooksPath`, the tool downloads, the
  prerequisites, the lifecycle end to end, the restore flows of the UI; the files install writes or leaves alone
  (`test_install_written_files.sh`), its warning about other gits (`test_install_other_gits.sh`), the CLI folder on `PATH`
  (`test_install_path.sh`; the Windows user `Path` adapter against a recording PowerShell stand-in, `test_winpath.sh`), where install
  runs the scanners it downloads (`test_install_noexec_tmp.sh`, #101), the LLM first-use notice and its uninstall
  (`test_llm_notice.sh`), the re-enable pass (`test_install_reenable.sh`, #148) and the shared copy `fresh_install` of
  `tests/support/lifecycle.sh` (`test_fresh_install.sh`).
- **Machine-wide install (#87),** unprivileged through its test seam on a sandbox copy of the tree: the flag matrix
  (`test_system_flags.sh`), the clean start and source tree checks (`test_system_start.sh`), the system config target, its includes
  and SELinux label (`test_system_target.sh`), the install and uninstall lifecycle with recovery from every phase
  (`test_system_install.sh`) and commits through the system stanza with the real scanners (`test_system_commit.sh`).
- **Machine updater (#188):** its trusted core without an install (`test_system_update_checks.sh`) and the updater end to end on one
  enrolled machine per file (`test_system_update.sh`); both use the recording `systemctl` stand-in `sys_job_standin` of
  `tests/support/system.sh`.
- **macOS (#189):** `test_system_macos_units.sh`, on Linux and on a Mac; its stage-1 tests need the real `/bin/bash` 3.2 and skip
  elsewhere.
- **Windows (#190),** Windows only, on scratch folders and without a real task: `test_system_windows_units.sh` and
  `test_system_windows_update.sh`, with `tests/support/windows_system.sh`.

- **Covers:** `lib/install/`.
- **Helpers owned:** none. The tests load `tests/support/lib.sh` and `tests/support/lifecycle.sh`; `test_ui_restore.sh` also loads the gitup, smartgit and Windows helpers of `tests/support/`, `test_install_written_files.sh` loads `gitup.sh` and `product_call.sh`, `test_install_other_gits.sh` only `product_call.sh`; the `test_system_*.sh` files load `tests/support/system.sh`.
- **Runs:** `tests/run.sh tests/install`.
