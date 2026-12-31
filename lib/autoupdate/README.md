# lib/autoupdate: the update cycle and the doctor timer

CLI only. `autoupdate.sh` (the update run), `autoupdate_report.sh` (its status lines), `install_timer.sh` (the install side of
the doctor timer and the update job: checks, refresh, enabling), `timer.sh` (the systemd unit texts and files of both timers, and their checks)
and the machine updater of #188 ([system-install-autoupdate-maintainer.md](../../docs/system-install-autoupdate-maintainer.md)): `sysupdate_checkout.sh` (the
checkout check D9, the isolated git, the repack rule), `sysupdate_enrol.sh` (`install --system --auto-update`: the checks, the
checkout build, the `autoupdate` record), `sysupdate_job.sh` (its systemd job: the action and unit texts, the manager and ownership
checks, enable, pause, removal for `--no-auto-update` and `uninstall --system`), `sysupdate_launchd.sh` (the same job as a
LaunchDaemon on macOS, #189; `sysupdate_job.sh` dispatches each `sys_job_*` to it there), `sysupdate_schtasks.sh` (the same on Windows, a
Task Scheduler task of SYSTEM, #190) and `sysupdate.sh` (`update --system`: the cycle, the
child install, the outcome record).

- **May depend on:** `lib/core/`, `lib/platform/` (launchd, schtasks, winupdate for the other operating systems), `lib/install/`,
  and the other CLI contexts as `bin/git-secret-guard` loads them.
- **Never loaded by the hook.**
