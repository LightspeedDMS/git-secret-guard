# System install: `install --system` (Linux)

A machine-wide install for an administrator: root installs git-secret-guard once, and every account's commits are scanned through
the **system** git config, with no per-user install. The hook, the scan and its output are the same as for a per-user install
([scan.md](scan.md)). This page is the admin's guide; the per-user install is in [install.md](install.md).

Supported: Linux, as root. macOS (`--system is not supported on macOS yet (#189)`) and Windows (`... on Windows yet (#190)`) are
refused, exit 2. What this version does not do yet: [Not available yet](#not-available-yet).

```bash
# as root, from a root-owned copy of the source outside every account home
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system
/opt/src/git-secret-guard/bin/git-secret-guard status --system      # also as any account (fewer rows)
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard uninstall --system
```

## Requirements

- Linux, bash 4.4 or newer at `/usr/bin/bash` or `/bin/bash`, a git 2.54 or newer at `/usr/local/bin/git`, `/usr/bin/git` or
  `/bin/git`, and the tools of the per-user install (`jq`, `setsid`, `timeout`; `curl` unless the scanners come from
  [`--tools-from`](#offline-install---tools-from)). Also `setpriv` (util-linux, the package that ships `setsid`), `sha256sum`, `tar`,
  `gzip`, `ls`, `stat` and the other coreutils; `restorecon` when SELinux is enabled. Every one is looked up only in the trusted folders
  `/usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin`, and only a **protected** one is used (below).
- **Protected** means: owned by root, not writable by group or other, no ACL (an `ls -l` mode ending in `+`), and for the source tree,
  the machine folders and the tools, no link on the way. A trusted folder that is not protected is skipped with
  `note: <folder> is not searched: <reason>`; a git that is too old or not protected is named with `note: <git> is not used: <reason>`.
- The source: a root-owned copy of a release (a checkout at a release tag, or its archive) outside every account home of the passwd
  database, started by its absolute, physical path. Root's own home is accepted ([decisions](#maintainer-decisions)).
- The system config is the file `git var GIT_CONFIG_SYSTEM` of the selected git names (usually `/etc/gitconfig`; a git built from
  source with the default prefix reads `/usr/local/etc/gitconfig`). Its folder must exist; the file may be missing (install creates it).

## The clean start

`bin/git-secret-guard` with `--system`, run as root, starts over before it loads anything: it enters `/`, and re-executes itself under
`env -i` with `LC_ALL=C`, a fixed `PATH` of the trusted folders and an empty machine `HOME`, keeping only `TERM`, `NO_COLOR` and the
caller's `TMPDIR`. Then
it checks every folder and file of the source tree it is about to load (owner, write bits, ACL, links) and refuses with exit 1:
`the source tree is not protected at <path> (owner, group or other write, an ACL or a link); start it by its physical path from a
root-owned copy outside account homes`. A relative start is refused (`start it by the absolute path of bin/git-secret-guard
(--system)`, exit 2), and so is any variable or exported function that reaches the clean process by another route. Keep `env -i`
in the documented line (or let sudo's `env_reset` do it): it drops `BASH_ENV` and similar variables before the first bash reads them,
which the clean start cannot do afterwards.

A non-root account that passes `--system` gets `install --system must be run as root; nothing changed` (exit 1; the same for
`uninstall`), except `status --system`, which works for everyone ([status](#status---system)).

## What install does

| Step | Result |
|---|---|
| Checks | the flags, the clean start, the source tree and its `.git` (root runs git on it for the release check), the trusted tools, the git (the first protected 2.54+ candidate wins), the system config (protected, its folder protected), every `include.path` in it (an absolute literal path to a protected file, unconditional, at most 10 deep and 32 files), no `hook.git-secret-guard.*` key in an include and no foreign one in the target, no `hook.pre-commit.enabled`, `hook.commit-msg.enabled` or `hook.git-secret-guard.enabled` set to false there, the release key ([below](#release-trust)), the scanner archives. A refusal changes nothing. |
| Machine folders | `/opt/git-secret-guard` (0755) and `/var/lib/git-secret-guard` (0700, root's private state) are made when missing and refused when they exist but are not protected or are reached through a link (`a machine folder is not protected: <reason>; nothing changed`). |
| Lock | one machine lock, `/var/lib/git-secret-guard/lock`, for every lifecycle run. A second run waits about 30 s (31 tries one second apart) for a live holder, then refuses (`another lifecycle command (pid N) holds <lock>; nothing changed`); a dead holder's lock is broken. Under the lock, the staging folders a killed run left (`/var/lib/git-secret-guard/gsg-stage.*`) are removed (`removed the leftover stage folder <path>`). |
| Recovery | an unfinished install found under the lock is rolled back first ([Interrupted runs](#interrupted-runs)). |
| Generation | `/opt/git-secret-guard/releases/<x.y.z>.<serial>/` with `share/` (the hook, `lib/`, `bin/`, `tools.lock`, `VERSION`, `settings`) and `libexec/` (the two scanners), every folder 0755, every file 0644 or 0755, owned by root, whatever root's umask; labelled with `restorecon` when SELinux is on. It is built under a hidden name and renamed into place whole, and never changed afterwards: an upgrade publishes a new generation. |
| Execution check | the new generation runs its own check as the account `nobody` (uid 65534 when the passwd database has none), through `setpriv` with no groups, no capabilities and `no_new_privs`, in a session of its own (`setsid`) with no descriptor of root's beyond its standard ones: every tool of `settings` is started and the rule file hash is checked. A failure removes the generation and refuses, naming the program and the cause ([Hardened machines](#hardened-machines)). |
| System config | three keys, each its own `git config --file` write, checked before and after (the file's mode, owner and group must stay, and its SELinux label too while SELinux is active; with SELinux off, as on Ubuntu or Debian, only mode, owner and group are compared): `hook.git-secret-guard.command`, then `hook.git-secret-guard.event` `pre-commit`, then `commit-msg`. Before the first write a dry run on a scratch copy proves Git can add and later remove them without changing another byte; otherwise `Git cannot write the managed keys into <file> without changing other bytes; tidy the file`. |
| Live probe | `git hook list pre-commit` and `commit-msg` in the system scope, with no global or local config: both must list the hook as effective and the winning command must be ours, or the run rolls back. |
| Records | the release keys (`allowed_signers`), the release record of this generation (`generations/<id>/release`), then the machine state (`state`), all in `/var/lib/git-secret-guard`, mode 0600. |
| Prune | the active and the previous generation are kept, every other one is removed (`removed generation <id>`); a failed removal is a warning, retried by the next run. |

The output names the git, the system config, then `installed generation <id> (version <x.y.z>) for every account through <file>`,
`CLI: /opt/git-secret-guard/releases/<id>/share/bin/git-secret-guard`, one line per scanner with its source (`downloaded`,
`from --tools-from <dir>`, `kept from <id>`), and the release key lines. Exit 0 = installed, 1 = refused or failed, 2 = usage error.

Flags: `--tools-from DIR` and `--signing-key-fingerprint SHA256:...` work with `--system`. `--auto-update` (#188), `--with-timer`,
`--upgrade-git`, `--take-over-system-git`, `--replace-hooks-path`, `--configure-smartgit`, `--allow-smartgit-sandbox-removal` and
`--link-desktop-git` are refused (exit 2, each with its reason). `--dont-configure-smartgit`, `--dont-link-desktop-git` and
`--dont-change-path` print `<flag> has no effect with --system`. None of the per-user steps run: no `~/.local`, no `PATH` change, no
timers, no SmartGit or Desktop change, no re-enable pass, no LLM notice, no state of root's own account.

**Git:** install never upgrades git. Packaged git is older than 2.54 on most LTS distributions; build one first (git's default
`make install` puts it in `/usr/local/bin`, and its hard links are accepted). An older git elsewhere on the machine still ignores the
hook: commits made with it are not scanned.

### Rerun and upgrade

- A rerun from the same source changes nothing: `already installed: generation <id> unchanged` (the system config stays byte for byte).
- A source that differs in any shipped file (a new release, one changed byte) publishes a new generation, switches the command to it in
  one write (the events stay) and keeps the old one as `previous`. Scanners whose binary equals the pin are kept from the active
  generation, not downloaded again.
- A run that loses a race to another lifecycle run refuses with `the system install changed during this run; run install --system
  again`.

## Hardened machines

- **noexec or read-only `/opt`.** The execution check fails and says `the generation root <mount> is mounted noexec;
  /opt/git-secret-guard must allow execution`, or `... is on a read-only mount`. A noexec `/tmp` does not matter: staging happens
  below `/var/lib/git-secret-guard`, and commits use the committer's own temp folder as with a per-user install.
- **SELinux.** Each generation is relabelled with `restorecon -R -F` after it is renamed into place, and the execution check as `nobody`
  is the proof that an ordinary account can run it. Commits by a confined `user_u` account were tested
  ([platform-testing.md](platform-testing.md#system-install-rocky-vm)).
- **Accounts cannot touch it.** The generation, the system config and `/var/lib/git-secret-guard` are root's: an account cannot edit the
  scanners, the rule file, `settings`, the lock or the records.
- **fapolicyd.** Install never edits the allowlist. When fapolicyd is active and the check is denied, install prints the step below
  and refuses, with no change to the system config. Any other denial says `blocked: an application allowlist, a missing SELinux label
  or the binary is not for this machine`.

```
git-secret-guard: fapolicyd is active and denied the generation; allow the releases folder once, then run install --system again:
  echo 'allow perm=any all : dir=/opt/git-secret-guard/releases/' > /etc/fapolicyd/rules.d/35-git-secret-guard.rules
  fagenrules --load
```

On the Linux test VM with fapolicyd enforcing, an upgrade under this one rule passed (a new generation, checked as a first
install's is), and so did one account's commits; the run's first install had fapolicyd stopped
([platform-testing.md](platform-testing.md#system-install-rocky-vm)). Trusting one generation's files cannot work: the
rollback removes the refused generation before the step is shown, and every upgrade has a new id.

A git built from source must be trusted too (its `bin` folder, `git --exec-path` and `share/git-core`), or come from a trusted
package. Root passes fapolicyd's default `uid=0` rule, so install succeeds while no account can run that git (`Operation not
permitted`). `fapolicyd-cli --update` returns about 2 seconds before the new trust applies.

## Offline install: `--tools-from`

```bash
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system --tools-from /opt/src/gsg-tools
```

`DIR` holds the vendor's release archives under the names `tools.lock` gives them. It must be an absolute, protected folder; each
archive a protected regular file whose SHA-256 equals the lock's archive column, the same pin a download is checked against. A
missing or different archive refuses before any change (`--tools-from: <file> does not match the lock (want <sha>, got <sha>)`).
`curl` is not needed then. Without `--system`: `--tools-from needs --system` (exit 2).

## Narrow sudo

An admin account can run exactly these commands through sudo; sudo matches the arguments, so another `--tools-from` folder is refused by
sudo itself:

```
Cmnd_Alias GSG_SYS = /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system, \
                     /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system --tools-from /opt/src/gsg-tools, \
                     /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard uninstall --system, \
                     /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard status --system
Defaults!GSG_SYS env_reset
%gsg-admins ALL=(root) GSG_SYS
```

The clean start still runs under sudo. On the Linux test VM this entry ran `install --system`, `status --system` and `uninstall
--system` (the `--tools-from` line was not run), and sudo itself refused an extra flag,
another folder, other commands, shells, `sudo -E` and setting or keeping `BASH_ENV`, `ENV` or `SHELLOPTS`
([platform-testing.md](platform-testing.md#system-install-rocky-vm)). Where `/bin` is a link to `/usr/bin` (Rocky), `sudo /bin/bash
...` matches the same entry: it is the same file.

## Release trust

The same rules as a manual per-user install ([auto-update.md#signed-releases](auto-update.md#signed-releases)), with root's own record
`/var/lib/git-secret-guard/allowed_signers`: from a checkout at a release tag the tag is checked with the tree's release key before any
change and an unsigned or foreign tag is refused; `--signing-key-fingerprint` refuses a tree whose key has another fingerprint;
anything else installs and says `not a verified release (<reason>); a later install --system checks the release against the recorded
key`. Each generation has its own release record, so `status --system` reports the release of the generation that is live, never one
inherited from another generation of the same version. Who signs releases does not change with this mode.

## `status --system`

```
system:
  ok       git: /usr/local/bin/git
  ok       system config: /etc/gitconfig
  ok       event pre-commit: effective
  ok       event commit-msg: effective
  ok       command: ours, generation <x.y.z>.1
  ok       generation: <x.y.z>.1 (/opt/git-secret-guard/releases/<x.y.z>.1/share, protected)
  info     generations on disk: <x.y.z>.1
  info     CLI: /opt/git-secret-guard/releases/<x.y.z>.1/share/bin/git-secret-guard
  info     installed: version <x.y.z>, generation <x.y.z>.1
  ok       release key: SHA256:... (/var/lib/git-secret-guard/allowed_signers)
  info     installed release v<x.y.z>: ...
tools:
  ok       trufflehog: /opt/git-secret-guard/releases/<x.y.z>.1/libexec/trufflehog 3.99.2 (pinned 3.99.2)
  ...
summary: 0 problems, 0 warnings
```

- The `generation` row judges the share tree and `libexec/` with each scanner in it: a scanner writable by group or other is
  `PROBLEM generation: <id> (not protected: <reason>)`. Plain `status` and `doctor` recognise a generation only on the same check.

- The `git` row names the selected git alone; the other candidates get no row (install names each one it does not use in a `note:`
  line, and an account's plain `doctor` warns about an older git on its `PATH`).
- The events come from git's own `git hook list` in the system scope; the command row says only its class (`ours, generation <id>`,
  `MISMATCH (ours, other generation ...)`, foreign, missing), never the value.
- As root also the machine state, an unfinished run (`PROBLEM pending: pending recovery: install stopped after <phase>; the live
  command names <id>; run install --system or uninstall --system`) and the release key. Any other account sees `unavailable (needs
  root): state, pending, release key` instead.
- Exit 0 = no PROBLEM, 1 = a PROBLEM, 2 = this account cannot read the system config (`run status --system as root`) or the
  generation the command names (info rows `command: generation <id> (this account cannot read it)` and `generation: <id> (<share>
  cannot be read by this account)`; its commits then fail closed, the hook cannot start). It takes no
  lock and writes nothing. As root it ends with the accounts of the last [account audit](#the-account-audit-doctor---system); they never
  change the exit status.

## What an account sees

- **Commits** run the hook of the live generation, with the account's own temp folder, LLM settings and findings record, exactly as a
  per-user install would.
- **The CLI** of the generation is `/opt/git-secret-guard/releases/<id>/share/bin/git-secret-guard`; it is not put on any `PATH`. The
  hook's own texts (for example `run git-secret-guard doctor for the full report`, `git-secret-guard llm-scan disable`) keep the bare
  name: an account with no install of its own runs that path instead (or adds it to its `PATH`).
- **Plain `status` and `doctor`** of an account with no install of its own report `installed: system generation <id> (no per-user
  install)` and judge that generation's tools and settings; `doctor --recheck`, which the hook's reminder starts, judges the same.
  Their GitHub Desktop row names an unlinked Desktop git without the `run: git-secret-guard install` advice (the system install does
  not link Desktop).
  A system stanza that is overridden or malformed is a PROBLEM: `system install: not recognised (<reason>)`. `GIT_CONFIG_NOSYSTEM=1` in
  an account's environment turns the system config off for that account: its `status` says `not installed`, and its commits are not
  scanned.
- **An account's own settings win.** Git reads the global config after the system config, so an account's
  `hook.git-secret-guard.command` or a `hook.<event>.enabled=false` there replaces the system one for that account. Its `status` and
  `doctor` then report `MISMATCH (another hook.git-secret-guard.command wins over the system generation <id>; ...)` or the missing
  event as a PROBLEM; `doctor` names the fix for a second command: `remove the other value, then check with <generation CLI>
  doctor` (never a per-user install).

## Both installs on one machine

A per-user install and the system install can coexist. Both use the hook name `git-secret-guard`, so the account's global command
wins and its commits run the per-user copy. A per-user `install` then says `a system install (generation <id>) also covers this
account; the per-user command wins; to hand over: <CLI> uninstall, then check with <generation CLI> status`, and plain `status`
shows `system generation <id> also installed; the per-user command wins`.

- **Per-user to system:** the admin runs `install --system`; each account runs its own `git-secret-guard uninstall` when it wants to
  hand over, then checks with the generation CLI's `status` (`installed: system generation <id> ...`, the system command wins).
  `install --system` and `uninstall --system` never touch an account's files, state or config.
- **System to per-user:** the account runs a per-user `install` (its command wins at once); the admin can then run `uninstall --system`.

## The account audit: `doctor --system`

```bash
cd / && env -i /usr/bin/bash /opt/git-secret-guard/releases/<id>/share/bin/git-secret-guard doctor --system [--with-repos]
```

Root only (another account gets `doctor --system must be run as root; nothing changed`, exit 1), and only with a system install
(`no system install (no machine state at ...); nothing audited`, exit 2). It answers, account by account, whether commits are scanned:

```
machine baseline:
  ok       git /usr/local/bin/git: pre-commit effective, commit-msg effective, command ours (generation <x.y.z>.1)
  ok       generation <x.y.z>.1: runs as an ordinary account
account root (uid 0): privileged, machine baseline only
account alice (uid 1001): known gap
  info     git: /usr/local/bin/git
  ok       pre-commit: effective (/usr/local/bin/git)
  PROBLEM  commit-msg: absent (/usr/local/bin/git)
  info     hook.git-secret-guard.event in global config (/home/alice/.gitconfig): empty, clears the earlier values
  ok       command: the system generation wins (system config, /etc/gitconfig)
account bob (uid 1002): complete, no gap
  ...
summary: 3 accounts: 1 complete without a gap, 1 with a known gap, 0 incomplete, 1 privileged; snapshot saved
```

- **Machine baseline:** each git in the trusted folders (one per physical folder) with both events of the system scope and the
  command's class, then the generation's execution check again.
- **Accounts:** every account `getent passwd` lists (at most 500; more, or a line of no passwd shape, is incomplete). uid 0 is
  `privileged, machine baseline only`; a home that is not an absolute path is `incomplete`. Every other account gets a worker:
  `setpriv` drops to its uid, gid and groups (no capability, `no_new_privs`), `env -i` with its `HOME`, the trusted `PATH` and
  `LC_ALL=C`, from `/`, in a session of its own with no controlling terminal (`setsid`) and no descriptor of root's beyond its
  standard ones, at most 120 seconds, 4 at a time.
- **What a worker reports** (the generation's `doctor --account-report --frame`, run as that account): for each git on the trusted
  `PATH`, `git hook list` of both events in a neutral bare repository with the account's global and system config; where each
  `hook.git-secret-guard.*`, `hook.pre-commit.*`, `hook.commit-msg.*` and `core.hooksPath` key comes from (scope and file; an empty
  value is shown as clearing the earlier ones); which command wins (the system generation, the account's own per-user copy, an
  unrecognised one, none). A `git` in `~/.local/bin` or `~/bin` is named, never run. With `--with-repos` also the repositories under
  the home as plain `doctor` finds them, with each linked worktree, their verdicts and local and worktree keys. The repositories are
  judged with the first git of 2.54 or newer on the trusted `PATH`, the one the baseline selects; without one the search is skipped
  (`not searched: repositories: no git of 2.54 or newer on PATH`), as every git is already a known gap.
- **Search scope:** a home of `/` or one the account does not own (service accounts such as `nobody`, `dbus` or `polkitd`) is not
  searched: no `~/bin/git` candidate and no repository search. One row says why
  (`not searched: the account's own folders and repositories: the home is /`, or `... the home is not owned by the account`); it is
  neither a gap nor incomplete.
- **Results:** `complete, no gap`; `known gap` (a `PROBLEM` row: an event absent or disabled, an unrecognised command wins, a git
  older than 2.54, a folder that cannot be read); `incomplete` (the worker timed out or failed, gave no report, for example when git
  cannot read the account's config, its report broke the frame rules, a bound was hit). Exit 0 = every account complete, 1 = a known
  gap, 2 = an incomplete account or audit; never an all-clear for what was not inspected.
- **An older git on the trusted `PATH`** (a distribution git below 2.54 beside a newer one) is a baseline PROBLEM and a known gap of
  every account, as commits made with it are not scanned: upgrade or remove it, and the accounts' own gaps stand out again.
- **Limit per account:** a worker's report holds at most 64 KiB. Under `--with-repos` that is roughly 150 to 200 repositories
  (worktrees included) under one home; past it the account is `incomplete`. For such an account, run its own
  `<CLI> doctor --account-report`, and plain `doctor` for its repositories, as that account.
- **Nothing an account owns runs as root**, and the worker reads no LLM state, starts no Claude, runs no scanner and sources no
  account file (the per-user settings are read as data). Values are never printed: rows give a class, key, scope, file and event.
- **Snapshot:** `/var/lib/git-secret-guard/accounts` (mode 600), replaced under `accounts.lock` only when the generation and the system
  config are still the ones the audit started with; otherwise `snapshot not saved: the machine changed during the audit; ...`, exit 2.
- **An account's own view:** `<CLI> doctor --account-report` prints the same rows for the calling account (plain output, exit 0/1/2 as
  above, no repository search). A session started before a change is not seen by either.
- **Flags:** `--roots`, `--recheck` and `--account-report` cannot be used with `--system`; `--account-report` cannot be used with
  `--roots`, `--recheck` or `--with-repos` (usage errors, exit 2).

`status --system` as root then ends with the snapshot, never changing its exit status:

```
accounts:
  info     accounts: last audit 2026-12-16 09:30 UTC (generation <x.y.z>.1, accounts:3/500 repos:yes)
  ok       account bob (uid 1002): complete, no gap (audit 2026-12-16 09:30 UTC)
  WARNING  account alice (uid 1001): known gap (audit 2026-12-16 09:30 UTC)
  WARNING  account carol (uid 1003): unknown (not in the audit of 2026-12-16 09:30 UTC)
```

A snapshot of another generation or system config is `stale (another generation or system config; ...)`, one older than 24 hours
`stale (older than 24 hours; ...)`. The system config is compared by device and inode: git's own writes replace the file, so an edit
made in place that keeps the inode is not seen as a change; an account of `/etc/passwd` the audit did not list is `unknown`. Without an audit: `no audit yet; run <CLI> doctor --system`.

## Uninstall

```bash
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard uninstall --system
```

- First it prints `note: <CLI> doctor --system lists the accounts it covered; after this uninstall none of them is scanned by it`
  (run that [audit](#the-account-audit-doctor---system) before, to know who relies on the system install).
- Removes, each only while unchanged: `hook.git-secret-guard.event` `commit-msg`, then `pre-commit`, then the command together with
  its empty `[hook "git-secret-guard"]` section (each its own write, checked before and after); then the system config when this
  install created it and it is empty again (otherwise `kept <file>: it holds other settings now`); then every generation, the records
  (the account snapshot too), the state, and the machine folders when empty.
- A managed key changed by hand refuses, with nothing removed: `the managed keys in <file> differ from the machine state (a command or
  an event changed by hand); nothing changed`. Keys that no system install recorded are never taken as ours.
- Nothing installed: `nothing to do: no system install found`, exit 0.
- `--remove-tools` is implied (`--remove-tools is implied with --system`): the scanners live in the generations. `--keep-system-git`
  works as for the per-user uninstall ([install.md#uninstall](install.md#uninstall)).
- `/var/lib/git-secret-guard` also holds the record of a [system git takeover](install.md#upgrading-an-old-git---upgrade-git-and---take-over-system-git)
  made by a per-user install. That folder then stays after a complete uninstall (`kept /var/lib/git-secret-guard: it holds files the
  system install did not make`), and the exit status is 0.
- Accounts' own installs are not touched. After the uninstall, an account with no install of its own is no longer scanned.
- If you added the [fapolicyd rule](#hardened-machines), remove `/etc/fapolicyd/rules.d/35-git-secret-guard.rules` and run `fagenrules --load`.

## Interrupted runs

Every lasting change is recorded first in `/var/lib/git-secret-guard/pending` (the operation, the generations, the completed
phases), and every later lifecycle run reads it under the lock:

- **An unfinished install is rolled back** (`rolling back the unfinished install of generation <id>`): the keys this run wrote are
  removed (an upgrade's command switched back), a system config it created is deleted while empty, and the new generation is removed.
  Each undo runs only while the live values are still the ones the run left; otherwise `kept the pending record: ...` and exit 1,
  changing nothing more. `install --system` then installs again; `uninstall --system` goes on to remove.
- **An install killed after its machine state was written** is finished, not undone: `finishing the install of generation <id> (its
  state was written); nothing to roll back`.
- **An unfinished uninstall is finished** by `uninstall --system` (`finishing the pending uninstall`); `install --system` refuses until
  then: `finish the pending uninstall first: run uninstall --system`.
- While a run is pending, the live command always names a generation that is on disk, so commits are still scanned (by the old or the
  new generation). `status --system` shows the pending run as a PROBLEM.

## Not available yet

- `update --system` and `install --system --auto-update` (`... is not available with --system yet (#188)`, exit 2): upgrade by running
  `install --system` from a newer release.
- macOS (#189) and Windows (#190).

## Maintainer decisions

Both decided by the maintainer on 2026-12-15:

1. **A source tree in root's own home (`/root/<dir>`) is accepted.** The "outside account homes" rule exists against ordinary
   accounts; a home of uid 0 is writable by root alone. Every other protection check of the tree still applies.
2. **A hard-linked, source-built git is accepted.** git's default `make install` hard-links `bin/git` and the commands in its exec
   path, so a link count above 1 is not refused for git. The kernel default `fs.protected_hardlinks=1` already stops an account
   hard-linking a root file it cannot write; the owner, mode, ACL and folder checks stay.

## Maintainer notes

The design is in `lib/install/install_system*.sh` (lifecycle), `lib/cli/system_cli.sh` (flags), `lib/inspect/system_status.sh` and
`lib/inspect/system_view.sh` (inspection); each invariant below names its file. Tests: `tests/install/test_system_*.sh`,
`tests/inspect/test_system_inspect.sh`, helpers `tests/support/system.sh`.

- **Clean start** (`bin/git-secret-guard`, before the link walk; `lib/install/install_system_start.sh`): entered only when an argument is
  exactly `--system` for `install`, `uninstall`, `status`, `doctor` or `update`, and only as root or under the test seam. It uses
  builtins and fixed absolute paths, `exec`s once under `env -i` (`GSG_SYSTEM_CLEAN=1` grants nothing, it only skips the re-exec), and
  `system_start_verify` refuses any variable outside the clean set, an exported function, a working folder other than `/`, an
  untrusted bash and an unprotected source tree. Without `--system` every command behaves byte for byte as before.
- **Seams only for non-root** (`GSG_SYSTEM_TEST_ROOT`, `GSG_SYSTEM_TEST_PATH`, `GIT_CONFIG_SYSTEM`, `GSG_SYSTEM_TEST_FAIL_AT`): root that
  sees one refuses, exit 2, before the re-exec; every seam run prints `TEST OVERRIDE active (...)`. They move the machine paths below a
  root, let the current user count as root and run the execution check as the current user, so the whole lifecycle runs in
  `tests/run.sh` without root. Under the seam both protection walks (the clean start's in `bin/git-secret-guard` and
  `sys_path_protected`) judge from the seam's sandbox (the folder holding `GSG_SYSTEM_TEST_ROOT`) down and skip the folders above it
  (`sys_above_seam`): those belong to the host running the tests (the GitHub runner's `/home` has an ACL). A root run has no seam and
  judges every component from `/`.
- **Protected paths** (`sys_path_protected`, `lib/install/install_system_paths.sh`): one `ls -ldn` per component, owner in the trusted
  uids, no group or other write (no sticky exception), no ACL, links resolved at most 40 times. Machine folders, the source tree, every
  tool, the target and every include go through it. A file (not an executable) must have one link; git's hard links are accepted
  ([decision 2](#maintainer-decisions)). Root's home is skipped by the "outside homes" rule ([decision 1](#maintainer-decisions));
  `getent passwd` runs under `timeout` (30 s) and more than 500 accounts refuse.
- **Machine state is not the user state format** (`sys_record_read`, `sys_record_write`, `lib/install/install_system_lock.sh`): `state`
  and `pending` have their own magic line, at most 20 lines, every key once, values checked; `lib/core/state.sh` is not used for them
  and is unchanged.
- **Rollback-only recovery** (`sys_rollback_pending`, `lib/install/install_system_config.sh`): a pending install is rolled back, never
  rolled forward, deciding from the live keys and files read under the lock, with one exception: a state that already names the
  proposed generation finishes forward. A pending uninstall is finished. Each config change is one key per write, checked before and
  after, metadata kept; the pending record is rewritten after each phase and before the next lasting change. Phases: install
  `planned published checked command pre-commit commit-msg probed` (upgrade: `planned published checked switched probed`); uninstall
  `planned commit-msg-gone pre-commit-gone command-gone config-deleted` (the section goes with the command, there is no separate phase).
- **Per-generation release record** (`generations/<id>/release`): written staged, promoted after the live probe, read by
  `status --system` for the generation the state names; the key record is `/var/lib/git-secret-guard/allowed_signers`, judged under the
  lock. `install_release_key*.sh` and `install_release_record.sh` are reused with machine paths in their globals, not changed.
- **The hook is unchanged.** A generation is a complete share, so `hooks/secret-scan` finds its `settings` and libraries two levels up;
  `lib/core/` and `hooks/` do not change for this mode. Plain `status`, `doctor` and `doctor --recheck` recognise a generation only
  through system-scope records of git's scoped listing (`sv_detect`), so under `GIT_CONFIG_NOSYSTEM=1`, which every other test sets, no
  new branch is reached. Each plain command runs that listing at most once (`sv_coexist_lines` reads its caller's detection; in doctor
  that is `sv_adopt_share`), and off Linux not at all: `--system` refuses there (#189, #190), so `sv_detect` and `sv_adopt_share` return
  before any git lookup (`sv_platform_off`; one git run cost about 110 ms on Windows).
- **One edit to `lib/install/install.sh`**: `system_coexist_note` on the existing summary line of `install_run` (the file stays at 997
  lines); it prints only when the scoped listing has a recognised system generation.
- **Locks and leftovers**: the lock is a symlink naming `pid:starttime` (a reused pid is caught by its start time), 31 tries one second
  apart (about 30 s); `sys_stage_prune` removes `gsg-stage.*` folders other than the run's own, never through a link. Uninstall releases the lock
  before it removes the empty folders ([rarities](rarities.md#system-install-an-install-started-while-an-uninstall-removes-the-folders)).
- **Values never printed**: inspection rows give a class, key, file and event, never a raw command, config value or git stderr.
- **Generation ids**: `<x.y.z>.<serial>`, serial = 1 + the highest on disk or in the state; a serial whose generation a rollback removed
  can be given again ([rarities](rarities.md#system-install-a-generation-serial-given-again-after-a-rollback)).
- **Account audit** (`lib/inspect/system_audit.sh` parent, `lib/inspect/system_account.sh` worker and plain report): the parent runs as
  root and never runs what an account owns; each worker is the active generation's CLI started with `setpriv` (the groups from a
  bounded `id -G`), `env -i`, `timeout -k 5 120`, at most 4 in the background, the oldest collected first. The worker prints a frame:
  `gsg-account-report 1`, one `row TAB class TAB key TAB scope TAB file TAB event` per fact (`ACCT_CLASSES`; file printable, at most
  4096 bytes), `end TAB <rows>`. `sys_frame_validate` refuses an empty report (`the worker gave no report ...`), more than 64 KiB,
  a byte count that differs from what one bounded `read -N` (at most 64 KiB + 1 bytes; read drops a NUL) returns (a NUL, a missing
  last newline, a file grown after the size check), a missing header or trailer, a wrong count and any row off the schema; each
  makes the account incomplete. `sys_audit_launch` closes every descriptor above 2 (`sys_close_fds` of
  `lib/install/install_system_paths.sh`, one bounded glob of `/proc/self/fd`, `exec {n}>&-`) before the `exec`; the report file is the
  exec's own stdout, opened after. The chain starts with `setsid` (`SYS_EXEC_SETSID`, a protected tool), so a worker has no
  controlling terminal an account could inject into with `TIOCSTI`; the subshell is no group leader, so `setsid` does not fork and
  `SYS_AUDIT_PIDS` still names the worker's `timeout`, which `sys_audit_exit` TERMs. `sys_gen_exec_check` (the `nobody` execution
  check) shares both steps (#196): its subshell runs the same `sys_close_fds`, then the chain starts with `setsid`; a failed close
  (more than `SYS_FD_MAX` entries) fails the check. Its output file is the subshell's stdout, so it exists even then. Every `--system`
  command sets its HUP, INT and TERM traps through `sys_signal_traps` (`lib/install/install_system_paths.sh`, which loads
  `lib/core/proc.sh` and calls `worker_signal_traps`): each handler ignores the three signals first, so the second SIGHUP of a
  terminal hang-up cannot cut the EXIT trap short (workers left running, an `audit.*` dir left in `/var/lib/git-secret-guard`).
  Test: `sys_view_hangup` in `tests/inspect/test_system_inspect.sh`. A passwd uid or gid of
  4294967295 (`(uid_t)-1`, `setresuid` would keep root) is a bad line. The worker probes repositories with `ACCT_REPO_GIT`, the first
  git >= 2.54 it listed, and `acct_home_scope` leaves out the own-folder candidates and the repository search for a home of `/` or
  not owned by it (`-O`), as the info class `scope-skipped`. The worker's status and its rows both count; the worse wins. The worker uses doctor's helpers (`doctor_start` pins
  fsmonitor off; repositories through `doctor_discover` and `doctor_bound_git`) and reads the per-user `settings` as data
  (`ACCT_PLAIN_PATH_RE`: only an unquoted `BASH_BIN=/path` gives a per-user command, see [rarities](rarities.md#system-install-a-per-user-copy-reported-unrecognised)).
  Under the seam the passwd lines come from `$GSG_SYSTEM_TEST_ROOT/etc/passwd`, the worker runs as the caller without `setpriv` and
  gets the seam variables and `TMPDIR`. The snapshot (`git-secret-guard accounts 1`, `generation=`, `target_identity=`,
  `target_sha256=`, `time=`, `bounds=`, `result=`, then `acct` and `row` lines) is written to a temp file in the state folder and
  moved under `accounts.lock` (`sys_lock_take 2` with `SYS_LOCK` local) after the state and the target are read again; uninstall
  removes it with the records. `status --system` (`sys_snapshot_rows`) only reads it and compares accounts with the local passwd file
  (status runs no account lookup). Tests E1-E4: `sys_view_audit` and `sys_view_snapshot` of `tests/inspect/test_system_inspect.sh`
  (four accounts on the shared install: a gap from a repository and a worktree, a gap from an include that clears the event list, a
  per-user copy, a relative home); the frame faults, an inherited descriptor (of a worker and of the `nobody` check, whose check
  script is a probe there) and the uid bound are checked in one shell; direct
  worker runs check an old git after the new one and the homes `/` and `/usr`. E5 (`setpriv` as root) runs only on the Linux test VM.
