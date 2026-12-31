# tests/platform: operating-system code and the platform launchers

Two kinds of file live here. `test_*.sh` files are run by `tests/run.sh` like any other: `test_launchd.sh` and
`test_launchd_update.sh` (the macOS LaunchAgent), `test_macos.sh`, `test_macos_intel.sh` and `test_macos_path.sh` (the startup-file block for the CLI folder), `test_windows.sh`, `test_windows_path.sh` (Windows only: the real `bin/gsg-path.ps1` in Windows PowerShell 5.1 over a file-backed user `Path`) and `test_wsl.sh`,
and `test_ubuntu_container.sh` (the PPA wrapper of `ubuntu-container.sh` over the apt module, which loads the gitup helper of `tests/support/`).
The other scripts (`ubuntu-container.sh`, `rocky-container.sh`, `mac-linux.sh`, `wsl-ci.sh` and their phases) are the container and
VM launchers that CI calls by path; `run.sh` does not run them ([platform-testing.md](../../docs/platform-testing.md)).
`e2e-builddir.sh` is sourced by `apt-upgrade-e2e.sh` and `rpm-upgrade-e2e.sh`: a check for a leftover git build directory that fails
on a missing or unlistable folder (tested in `tests/project/test_platform_noexec.sh`).
`release-fixture.sh` is sourced by `ubuntu.sh` and `mac-linux.sh`: it puts the `git archive` of the release tag the signed-update tests
install into the container copy (tested in `tests/project/test_platform_release.sh`; rules in [platform-testing.md](../../docs/platform-testing.md)).
`macos-system-e2e.sh` is the root E2E that the `macos-system` job of `platforms.yml` runs on a disposable arm64 Mac, or by hand on a
test Mac whose baseline is checked before and after; it refuses when its accounts or a system install already exist. It uses the
report and check helpers of `autoupdate-e2e-lib.sh` and the sandbox signing helpers of `tests/support/release_key.sh`.
`windows-system-e2e.sh` with `windows-system-e2e.ps1` is the same for the `windows-system` job and refuses outside GitHub Actions
([platform-testing.md#ci-on-real-platforms](../../docs/platform-testing.md#ci-on-real-platforms)).

- **Covers:** `lib/platform/`.
- **Helpers owned:** none.
- **Runs:** `tests/run.sh tests/platform`.
