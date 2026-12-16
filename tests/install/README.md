# tests/install: install, upgrade and uninstall

Tests of `lib/install/`: install and its adopt and network paths, uninstall, upgrade, the `core.hooksPath` handling, the tool
downloads, the prerequisites, the whole lifecycle end to end, the restore flows shown by the UI, the files install writes or leaves alone
(`test_install_written_files.sh`), its warning about other gits on the machine (`test_install_other_gits.sh`), the CLI folder on `PATH` (`test_install_path.sh`, and the Windows user `Path` adapter against a recording PowerShell stand-in in `test_winpath.sh`), where install runs the scanners it downloads (a staging folder in the state dir, the fallback to `TMPDIR` with a note, the refusal when neither runs programs, and what is removed after; `test_install_noexec_tmp.sh`, #101), the LLM check's first-use notice at install, which writes nothing, and the files uninstall removes for it (`test_llm_notice.sh`), what every install turns back on and what it lists or leaves with a WARNING (`test_install_reenable.sh`, #148), and the shared per-file install copy
`fresh_install` of `tests/support/lifecycle.sh` (`test_fresh_install.sh`). The machine-wide install of #87 runs unprivileged through its
test seam on a sandbox copy of the tree: the `--system` flag matrix (`test_system_flags.sh`), the clean start, the source tree and
trusted-folder checks (`test_system_start.sh`), the system config target with its includes (`test_system_target.sh`), the install
lifecycle (generation publish, rerun, switch, one write per key, umask, `--tools-from`, release check, execution check, lock,
`uninstall --system` with recovery from every install and uninstall phase, foreign drift, an existing config kept byte for byte, the
takeover refusal; `test_system_install.sh`) and commits through the system stanza with the real scanners (`test_system_commit.sh`).

- **Covers:** `lib/install/`.
- **Helpers owned:** none. The tests load `tests/support/lib.sh` and `tests/support/lifecycle.sh`; `test_ui_restore.sh` also loads the gitup, smartgit and Windows helpers of `tests/support/`, and the two files above load `gitup.sh` and `product_call.sh`; the `test_system_*.sh` files load `tests/support/system.sh`.
- **Runs:** `tests/run.sh tests/install`.
