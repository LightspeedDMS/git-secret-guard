# tests/install: install, upgrade and uninstall

Tests of `lib/install/`: install and its adopt and network paths, uninstall, upgrade, the `core.hooksPath` handling, the tool
downloads, the prerequisites, the whole lifecycle end to end, the restore flows shown by the UI, the files install writes or leaves alone
(`test_install_written_files.sh`), its warning about other gits on the machine (`test_install_other_gits.sh`), the CLI folder on `PATH` (`test_install_path.sh`, and the Windows user `Path` adapter against a recording PowerShell stand-in in `test_winpath.sh`), where install runs the scanners it downloads (a staging folder in the state dir, the fallback to `TMPDIR` with a note, the refusal when neither runs programs, and what is removed after; `test_install_noexec_tmp.sh`, #101), the LLM check's first-use notice at install, which writes nothing, and the files uninstall removes for it (`test_llm_notice.sh`), what every install turns back on and what it lists or leaves with a WARNING (`test_install_reenable.sh`, #148), and the shared per-file install copy
`fresh_install` of `tests/support/lifecycle.sh` (`test_fresh_install.sh`). The machine-wide install of #87 runs unprivileged through its
test seam on a sandbox copy of the tree: the `--system` flag matrix (`test_system_flags.sh`), the clean start, the source tree and
trusted-folder checks (`test_system_start.sh`), the system config target with its includes and its SELinux label rule, a type change relabelled by `restorecon` (`test_system_target.sh`), the install
lifecycle (generation publish, rerun, switch, one write per key, umask, `--tools-from`, release check, execution check, lock,
`uninstall --system` with recovery from every install and uninstall phase, foreign drift, an existing config kept byte for byte, the
takeover refusal; `test_system_install.sh`), commits through the system stanza with the real scanners (`test_system_commit.sh`) and
the trusted core of the machine updater (#188) without an install: the checkout check, the update child's let-in, `SYS_UPDATE_CHILD`
from the environment and the update child's verdict line, a checkout aged by fetches, the record values, the enrolment refusals
(the system manager too), the job files' ownership, the action's refusals, the checkout removal, the update child's job guard, off
without the record, a lock lost after the child and the levels of the auto-update rows of `status --system` and `doctor --system`
(`test_system_update_checks.sh`), and the machine
updater end to end on one enrolled machine per file: the job's units and action, update, current and its `status --system` rows,
an unsigned tag, key rotation, a failed child, pending and drift with the restore lines `doctor --system` prints, a failed enable, `--no-auto-update` and `uninstall --system` with the job and its
refusals (`test_system_update.sh`). The macOS form of #189 has its units in `test_system_macos_units.sh` (run on Linux and on a Mac;
the stage-1 tests need the real `/bin/bash` 3.2 and skip elsewhere): the owner flag and record, the BSD and GNU `ls` judges, the
`dscl` accounts, the config owner, the LaunchDaemon against a recording `launchctl` stand-in, the macOS status rows and the audit's
network-home and privacy-folder scope. The Windows form of #190 runs on Windows only: `test_system_windows_units.sh` (the start, access lists,
Git binding, folders, config, lock, uninstall) and `test_system_windows_update.sh` (checkout, task, action, let-in and log), with
`tests/support/windows_system.sh`, on scratch folders and without a real task. Both Linux update files use the recording `systemctl` stand-in `sys_job_standin` of `tests/support/system.sh`.

- **Covers:** `lib/install/`.
- **Helpers owned:** none. The tests load `tests/support/lib.sh` and `tests/support/lifecycle.sh`; `test_ui_restore.sh` also loads the gitup, smartgit and Windows helpers of `tests/support/`, `test_install_written_files.sh` loads `gitup.sh` and `product_call.sh`, `test_install_other_gits.sh` only `product_call.sh`; the `test_system_*.sh` files load `tests/support/system.sh`.
- **Runs:** `tests/run.sh tests/install`.
