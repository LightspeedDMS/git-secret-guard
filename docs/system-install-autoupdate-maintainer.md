# Maintainer notes: machine auto-update (`update --system`)

Internals of the machine updater (#188); behaviour and the other `--system` notes: [system-install.md](system-install.md#maintainer-notes).

Tests: `tests/install/test_system_update.sh` (one enrolled machine per file, built once and copied per test with the checkout
identity stamped again; a `file://` origin under the seam; a recording `systemctl` stand-in, `sys_job_standin` of
`tests/support/system.sh`, in the seam's trusted folder), `tests/install/test_system_update_checks.sh` (functions loaded without an
install).

- **Enrolment** (`lib/autoupdate/sysupdate_enrol.sh`, called by `system_install_run`): `sys_autoupdate_load` reads the record before
  the release-key precheck of every `install --system` (`ST_AUTO_UPDATE=yes` when enrolled, so ssh-keygen stays required);
  `sys_enrol_check` refuses before the lock (keygen, `IRK_TAG`, the `IRK_HEAD_OBJS` entry of `v<VERSION>`, the origin read with
  `git config --file <src>/.git/config --get` and judged by `sys_record_value_ok origin`, the would-be `keep`), and
  reports a refused origin by its kind only (`sys_origin_class`), then `sys_job_probe write`.
  `sys_enrol_build` runs under the lock after the tools stage: `mktemp -d $SYS_OPT/.checkout.build.XXXXXX`, `git init --template=`,
  the four allowlisted keys by `config --file`, `autoupdate_fetch` (bounded), the fetched tag object equal to the verified one, its
  commit merged into `origin/main`, `checkout -B main`, then D9. `sys_enrol_place` (after `sys_finalize`, or the healthy rerun)
  renames the build to `checkout` before it writes the record, so a record never names a missing checkout; `sys_install_exit`
  removes an unplaced build.
- **The job** (`lib/autoupdate/sysupdate_job.sh`, the platform contract `sys_job_{probe,write,enable,remove}`; units in
  `SYS_UNIT_DIR`, `/etc/systemd/system`, under the seam root in tests). `systemctl`, `sha256sum` and `timeout` come from
  `sys_find_tool` (a protected program of the trusted folders); every `systemctl` call is bounded (`timeout --foreground -k 5`,
  30 s for the manager probe, 120 s for the others) and runs without `--user`. `sys_job_texts` builds the action, service and timer
  from `SYS_BASH`, the machine paths and the config folder, each checked against `SYS_JOB_PATH_RE` (no character a unit or bash
  reads as syntax); the timer text is `timer_unit_timer_text`, files go through `timer_write_unit` (temp file beside, then rename;
  a mode argument for the 755 action). Ownership (`sys_job_file_owned`): absent; or a regular file, no link, the marker as first
  line and the SHA-256 recorded in `autoupdate`; when writing, also exactly the text this install writes. The files are written
  before their hashes are recorded, so a kill in between leaves files the next run accepts by their text ([rarities](rarities.md#system-auto-update-a-job-file-left-between-a-release-change-and-its-record)).
  `sys_job_owned` adds `<unit>.d` and `systemctl show` (`FragmentPath` = our file or none, `DropInPaths` empty; at most
  `SYS_JOB_SHOW_MAX` lines). `sys_job_finish` (both success paths of `system_install_run`) returns at once in the update child
  (`SYS_UPDATE_CHILD = 1`) and without `--auto-update` or `--no-auto-update`, so a plain install never undoes an
  admin's pause. A consequence (maintainer decision): a release that changes the job text (the action, a unit line such as
  `TimeoutStartSec`) reaches an enrolled machine only through a manual `install --system --auto-update`, never through an update
  or a plain reinstall. `sys_job_phase` keeps the generation live on a failure; `job=pending` before the first write, `enabled` after
  the identity check (`FragmentPath`, `DropInPaths`, `UnitFileState=enabled`).
- **Off and uninstall** (`sys_job_unenrol`, `sys_job_remove`): every check runs before `sys_job_pause` (`disable --now` of an owned
  timer, which waits for no run), the pause before `sys_lock_take`, and `sys_job_lock_note` adds the timer line to a lock refusal.
  `sys_job_remove PEND` under the lock: `stop` of the service only when active and `ActiveState` inactive or failed after it, the
  units and `daemon-reload`, the action, then the checkout only while it is `$SYS_OPT/checkout`, no link, with the recorded
  `dev:ino` (otherwise `kept <path>` and nothing removed). With PEND = 1 (uninstall) each step is recorded once as a pending phase
  (`job-stopped`, `job-gone`, `action-gone`, `checkout-gone`), so `uninstall --system` finishes a cut run; `--no-auto-update` has
  no pending record and is repeated by the same command while `autoupdate` exists. `sys_uninstall_files` removes `update`,
  `update-auth` and `autoupdate` with the other records. `ST_AUTO_UPDATE` stays `no` under `--no-auto-update` (no keygen needed).
- **The cycle** (`system_update_run`, `lib/autoupdate/sysupdate.sh`): no record = one `off` line, no lock, no write. Otherwise
  the tools of `install --system`, `sys_signal_traps`, `sys_lock_take 1`, `sys_stage_prune`, then `sys_update_cycle`: the state
  and the running generation, the pending rules (`sys_rollback_pending` only for the finish-forward case: proposed = state
  generation, command = state command and the live keys equal it; any other pending install is left to the child, and from
  `pending_seen` 3 on the run skips, the count reset only by `updated` or a run without pending; a pending uninstall skips), drift
  only without pending, D9, the generation's `settings` protected, then `autoupdate_prepare`, `sys_checkout_git`,
  `autoupdate_owner_advance`, `sys_checkout_repack` and `autoupdate_install_ready` of the per-user updater, unchanged.
  `sys_update_finish` writes the record with codes only and `AU_TIMED_OUT` turns any outcome into `failed`. `window_start` is the
  run's own stamp for `current` and `updated` and when no previous value exists (no record, an unusable one, one of the first
  auto-update version), else the value `sys_update_seen_read` carried over; every reader goes through `sys_update_record_read`
  (`SYS_UPDATE_KEYS` plus `window_start`; a record without it is read with `window_start` empty, never refused).
- **The handoff** (`sys_update_child`): `update-auth` is written under the lock (lock text, tag, commit, the physical export path,
  `sys_update_digest`), then the child runs as `(cd / && sys_close_fds && exec timeout -k 30 1800 env -i <seam> bash --norc
  --noprofile <export>/bin/git-secret-guard install --system) </dev/null`. The subshell keeps bash's script descriptor in the parent
  and the `exec` makes `timeout` the child's parent, so the updater is its grandparent (`autoupdate_is_ancestor`). Seam variables
  (`SYS_ENV_SEAM` without the coverage pair) pass only under `sys_test_mode`. After the child, `sys_update_reclaim` takes the lock
  back first: still naming the run (a child refused before its handover), it is kept as is (`sys_lock_take` is not re-entrant);
  lost to a third command, the run writes only a `failed` outcome and leaves that holder's lock and `update-auth` alone; held,
  `sys_update_verify` needs exit 0, a new generation of `AU_TO` in the state, no pending, the new generation's release record
  `verified` by `update` for `v<to>`, and the live command naming it.
- **Leftovers**: `sys_stage_prune` (`sys_prune_left`) also removes `$SYS_OPT/.checkout.build.*` and, outside the update child,
  `update-work.*` and `update-auth` (the child would remove its own export and its parent's authorization).
- **Inspection** (`sys_status_update_rows ROOT MODE`, `lib/inspect/system_status.sh`, shared by `system_status_run` and
  `system_audit_run`; it stays in that file, as a new file in `lib/inspect/` would change the library list of
  `bin/git-secret-guard`, a RELEASE TRUST file). Root reads the enrolment with `sys_autoupdate_load` (`sys_status_au_load`,
  before the records rows, which pass `ST_AUTO_UPDATE` from it). The rows reuse `sys_job_tools` and `sys_job_owned remove` of
  `lib/autoupdate/sysupdate_job.sh`, unchanged; the timer's state comes from one `systemctl show` of its own (`sys_status_timer`,
  bounded by `SYS_JOB_PROBE_SECONDS`, at most `SYS_JOB_SHOW_MAX` lines), whose states are kept only when they match `[a-z-]`.
  `systemctl show` prints `NextElapseUSecMonotonic` as a timespan from boot (`2w 17h 17min 51.691619s`; systemd 252 and 259):
  `sys_status_span` turns at most 12 parts into seconds and the wait is that minus `/proc/uptime`, in bash. A failed
  `sys_job_owned` that names a drop-in or a fragment elsewhere is reworded without the path systemd gave. The outcome's age uses
  `sys_status_epoch` (days from civil, bash only). The drift row compares the live keys with `sys_cfg_is` exactly as
  `sys_update_drift` does. `sys_status_drift_rows` prints no drift row when the system config cannot be read
  (`sys_cfg_values` fails): the `system config: refused` row already reports it. Doctor's lines quote the state's command and the
  selected git with `sys_status_quote`. Doctor resets the `STATUS_*` counters before the rows and its exit status ignores them.
  Tests: the levels table `test_the_auto_update_rows_judge_the_job_the_last_outcome_and_the_drift_by_level`
  (`test_system_update_checks.sh`), the rows of an enrolled machine in test 1 and doctor's restore lines run verbatim in test 3 of
  `test_system_update.sh`, the `off` row and the ordinary account's view in `test_system_inspect.sh` (D1, D2, E1); the stand-in
  answers `LoadState` and `NextElapseUSecMonotonic`.
- **`sys_close_fds`** closes each descriptor inside `{ exec {n}>&-; } 2>/dev/null`: a bare `exec {n}>&- 2>/dev/null` keeps the
  `2>/dev/null` for the rest of the subshell and the child's stderr (rollback lines, refusals) was lost.
- **The checkout check, D9** (`sys_checkout_trusted CO URL IDENTITY`, `lib/autoupdate/sysupdate_checkout.sh`): before any git reads
  the root-owned checkout. The folder is a protected path reached without a link, with the `dev:ino` recorded at enrolment
  (`sys_target_identity`); `.git` is a folder; none of `commondir`, `objects/info/alternates`, `objects/info/http-alternates`,
  `info/grafts`, `shallow`, `worktrees`, `modules` exists; `info/attributes` is empty. The work tree and `.git` except `objects`
  go through the `ls -lnRA` walk of the share (`sys_items_protected`, shared with `sys_tree_protected`, same 2000-entry bound;
  the entries `git init` leaves pass, probe P8). A link anywhere in that walk refuses, work tree included. `.git/objects` is one
  `find -xdev ... -print -quit` under `timeout`: any entry not owned by a trusted uid, writable by group or other, a link or no
  regular file or folder refuses. `.git/config` is read by bash, never by git: at most 40 lines and 4096 bytes, sections `core`,
  `remote "origin"`, `branch "main"` only, and exactly the keys `core.repositoryformatversion=0`, `filemode=true`, `bare=false`,
  `logallrefupdates=true`, `remote.origin.url=<recorded origin>`, `remote.origin.fetch=+refs/heads/main:refs/remotes/origin/main`,
  `branch.main.remote=origin`, `branch.main.merge=refs/heads/main`, each once. On macOS `core.ignorecase=true` and
  `core.precomposeunicode=true`, which Homebrew's `git init` writes on APFS, may each appear once and are never required; they
  name no program, path, URL or ref, and Linux refuses them (#189 D2). A refusal names the line, never a value.
- **The isolated git** (`sys_checkout_git CO` sets `AU_GIT`): the judged `env` (`SYS_EXEC_ENV`) with no `-u` after a `NAME=VALUE`,
  `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_NO_REPLACE_OBJECTS=1`, `GIT_TERMINAL_PROMPT=0`, `GIT_ATTR_NOSYSTEM=1`,
  the trusted git, and the pins `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `protocol.allow=never`,
  `protocol.https.allow=always` (`protocol.file.allow=always` only under the seam), `credential.helper=`, `submodule.recurse=false`,
  `core.attributesFile=/dev/null`, `tar.umask=0022`, `fetch.unpackLimit=1`, `transfer.unpackLimit=1`, `gc.auto=0`,
  `gc.autoDetach=false`, `maintenance.auto=false`, `--no-optional-locks`. The unpack pins keep fetched objects in packs, so the
  objects folder holds `info` and `pack` only; above 20 packs `sys_checkout_repack` runs one foreground `repack -a -d -q` under
  the step limit, never `gc` (a detached gc would be killed with the service).
- **The update child's let-in** (`sys_update_letin`, `lib/install/install_system_update.sh`, called by `system_install_run`
  before `sys_lock_take`): the child install is let in only when the lock names a live parent or grandparent by pid and start time
  (`autoupdate_is_ancestor PID START`: the ppid from `/proc/<pid>/stat`, never `ps`, then the identity checked), and
  `/var/lib/git-secret-guard/update-auth` (protected, mode 600, magic `git-secret-guard system update-auth 1`) names that same lock text,
  the physical `GSG_ROOT` as `export`, the SHA-256 of `sys_tree_digest` of it as `digest` and `v<VERSION>` as `tag`. Let in, it
  takes the lock over the way `sys_lock_take` breaks a stale one: `mv -T` of the lock to `<lock>.handover.<pid>`; an aside that
  does not name the parent is put back with `ln -sT` and the child is refused; then `ln -sT` of its own identity, which fails
  when a third command took the lock after the move (the child is refused, the parent has lost the lock, two holders never
  exist); then the aside goes. A killed parent leaves a lock its child holds, never a lock nobody owns. A child killed between
  the move and the removal leaves an inert aside: `sys_stage_prune` (every `install --system` and `uninstall --system`, under
  the lock) removes an aside whose pid no longer runs.
- **Trust terms**: `SYS_UPDATE_CHILD` is set to 0 when `install_system_update.sh` loads and to 1 only by `sys_update_letin`; it
  is the system counterpart of `install_path_is_update_child` in `install_release_key_action` (a key record may be replaced) and
  `install_release_record_write` (the verdict `verified by=update` for `GSG_UPDATE_SIGNED_TAG`, from `update-auth`). The value from
  the environment grants nothing. Both predicates meet in `install_release_update_checked VERSION`
  (`lib/install/install_release_record.sh`): the record's `verified by=update` and the install's line `tag v<VERSION> was checked by
  update ...` (`install_release_key_report`; that line only with `SYS_UPDATE_CHILD = 1`: a per-user update child prints its line of
  before #188) come from it. The machine records `autoupdate`, `update` and `update-auth` have their magics and checked keys in
  `install_system_lock.sh` (`sys_record_value_ok`, one accept and one refuse row per key in the checks file); `generation` is never
  empty in them.
