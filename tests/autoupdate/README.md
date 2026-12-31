# tests/autoupdate: the update cycle and the doctor timer

The update run on Linux, macOS and Windows, its probes and report, the systemd units, the Task Scheduler task, the doctor timer
(`test_timer_refusals.sh`: its refusals after a git upgrade changed something) and the UI's update output.

- **Covers:** `lib/autoupdate/`.
- **Helpers owned:** `autoupdate.sh` (a local bare origin with real tags, for the update tests); `test_timer_refusals.sh` loads `tests/support/gitup.sh` for its sandbox. `tests/support/autoupdate_units.sh` is shared with `tests/platform/`, so it lives in `tests/support/`.
- **Runs:** `tests/run.sh tests/autoupdate`.
