# System install: `install --system` (Linux, macOS and Windows)

A machine-wide install for an administrator: root installs git-secret-guard once, and every account's commits made with a git of
2.54 or newer are scanned through the **system** git config, with no per-user install ([exceptions](#what-an-account-sees)). The hook, the scan and its output are the same as for a per-user install
([scan.md](scan.md)). This page is the admin's guide; the per-user install is in [install.md](install.md).

Supported: Linux, as root; macOS with Homebrew Git, as root; and Windows with Git for Windows installed for all users, as administrator.
What is different (the paths, the trust checks, the scheduled job, the audit) is on a page of its own:
[system-install-macos.md](system-install-macos.md) and [system-install-windows.md](system-install-windows.md). This page describes Linux.

```bash
# as root, from a root-owned copy of the source outside every account home
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system
/opt/src/git-secret-guard/bin/git-secret-guard status --system      # also as any account (fewer rows)
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard uninstall --system
```

## Requirements

- Linux, bash 4.4 or newer at `/usr/bin/bash` or `/bin/bash`, a git 2.54 or newer in one of the trusted folders below (the
  first protected one wins), and the tools of the per-user install (`jq`, `setsid`, `timeout`; `curl` unless the scanners come from
  [`--tools-from`](#offline-install---tools-from)). Also `setpriv` (util-linux, the package that ships `setsid`), `sha256sum`, `tar`,
  `gzip`, `ls`, `stat` and the other coreutils; `restorecon` when SELinux is enabled. Every one is looked up only in the trusted folders
  `/usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin`, and only a **protected** one is used (below).
- **Protected** means: owned by root, not writable by group or other, no ACL (an `ls -l` mode ending in `+`), and for the source tree,
  the machine folders and the tools, no link on the way. A trusted folder that is not protected is skipped with
  `note: <folder> is not searched: <reason>`; a git after the selected one that is too old or not protected is named with
  `note: <git> is not used: <reason>`.
- The source: a root-owned copy of a release (a checkout at a release tag, or its archive) outside every account home of the passwd
  database, started by its absolute, physical path. Root's own home is accepted ([decisions](#maintainer-decisions)).
- The system config is the file `git var GIT_CONFIG_SYSTEM` of the selected git names (usually `/etc/gitconfig`; a git built with
  `prefix=/usr/local` reads `/usr/local/etc/gitconfig`). Its folder must exist; the file may be missing (install creates it).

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
| Execution check | the new generation runs its own check as the account `nobody` (uid 65534 when the passwd database has none), through `setpriv` with no groups, no capabilities and `no_new_privs` (macOS: through `sudo`, [the execution check](system-install-macos.md#the-execution-check)), in a session of its own (`setsid`) with no descriptor of root's beyond its standard ones: every tool of `settings` is started and the rule file hash is checked, with the `GNUBIN_DIR` of `settings` first on `PATH` as the hook puts it (on macOS the coreutils folder of Homebrew, where `sha256sum` lives; on Linux none). A failure removes the generation and refuses, naming the program and the cause ([Hardened machines](#hardened-machines)); a rule file it cannot hash, or settings it cannot load, is named as such, without a cause about execution. |
| System config | three keys, each its own `git config --file` write, checked before and after (the file's mode, owner and group must stay, and while SELinux is active its SELinux role, type and level too, not the SELinux user; when a write changed only the type, as a write inside the update service does, `restorecon` puts the policy's type back and the check runs again; with SELinux off, as on Ubuntu or Debian, only mode, owner and group are compared): `hook.git-secret-guard.command`, then `hook.git-secret-guard.event` `pre-commit`, then `commit-msg`. Before the first write a dry run on a scratch copy proves Git can add and later remove them without changing another byte; otherwise `Git cannot write the managed keys into <file> without changing other bytes; tidy the file`. |
| Live probe | `git hook list pre-commit` and `commit-msg` in the system scope, with no global or local config: both must list the hook as effective and the winning command must be ours, or the run rolls back. |
| Records | the release keys (`allowed_signers`), the release record of this generation (`generations/<id>/release`), then the machine state (`state`), all in `/var/lib/git-secret-guard`, mode 0600. |
| Prune | the active and the previous generation and the one the live command names are kept, every other one is removed (`removed generation <id>`); a failed removal is a warning, retried by the next run. |

The output names the git, the system config, then `installed generation <id> (version <x.y.z>) for every account through <file>`,
`CLI: /opt/git-secret-guard/releases/<id>/share/bin/git-secret-guard`, one line per scanner with its source (`downloaded`,
`from --tools-from <dir>`, `kept from <id>`), and the release key lines. Exit 0 = installed, 1 = refused or failed, 2 = usage error.

Flags: `--tools-from DIR` and `--signing-key-fingerprint SHA256:...` work with `--system`; `--auto-update` sets up the machine's
auto-update and `--no-auto-update` turns it off ([below](#auto-update---auto-update-and-update---system)). `--with-timer`,
`--upgrade-git`, `--take-over-system-git`, `--replace-hooks-path`, `--configure-smartgit`, `--allow-smartgit-sandbox-removal` and
`--link-desktop-git` are refused (exit 2, each with its reason). `--dont-configure-smartgit`, `--dont-link-desktop-git` and
`--dont-change-path` print `<flag> has no effect with --system`. None of the per-user steps run: no `~/.local`, no `PATH` change, no
timers, no SmartGit or Desktop change, no re-enable pass, no LLM notice, no state of root's own account.

**Git:** install never upgrades git. Where the packaged git is older than 2.54, build one first (into `/usr/local`, for example;
the hard links of git's `make install` are accepted). An older git elsewhere on the machine still ignores the
hook: commits made with it are not scanned.

### Rerun and upgrade

- A rerun from the same source reuses the healthy generation: `already installed: generation <id> unchanged` (the system config
  stays byte for byte; recovery, pruning and the auto-update job steps still run).
- A source that differs in any shipped file (a new release, one changed byte) publishes a new generation, switches the command to it in
  one write (the events stay) and keeps the old one as `previous`. Scanners whose binary equals the pin are kept from the active
  generation, not downloaded again.
- A run that loses a race to another lifecycle run refuses with `the system install changed during this run; run install --system
  again`.

## Hardened machines

- **noexec or read-only `/opt`.** The execution check fails and says `the generation root <mount> is mounted noexec;
  /opt/git-secret-guard must allow execution`, or `... is on a read-only mount`. A noexec `/tmp` does not matter: staging happens
  below `/var/lib/git-secret-guard`, and commits use the committer's own temp folder as with a per-user install.
- **An execution check that fails for another reason.** The refusal shows the check's own first lines (at most three, each cut at 200
  characters, a TAB as a space, other control characters as `?`), for example an error of bash itself. The cause of a blocked program (noexec, SELinux, an
  application allowlist, AppLocker on Windows) is named only when a program of the check (a scanner, jq, timeout, setsid or
  taskkill) did not start or the check printed nothing. On Windows a check task that gave no result at all says the reason Windows
  gave (`the execution check did not run: ...`) and names no blocked program.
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

The [auto-update job](#the-job) runs as root; fapolicyd's default rule for root (`allow perm=any uid=0 trust=1 : all` in
fapolicyd 2.0.1) lets it run trusted programs only, as for any account. The install it starts checks the new generation as `nobody`
like a manual upgrade, so it needs the same `releases/` rule. A machine
that cannot reach its origin keeps its generation: each run ends `skipped (fetch-failed)` and the next tries again.

A git built from source must be trusted too, for root as well as for the accounts, or come from a trusted package: an untrusted git
fails for root with `cannot exec ...: Operation not permitted`. The same holds for the auto-update, which runs that git. Trust its
`bin` folder, `git --exec-path` and `share/git-core`, for example for a git under `/usr/local`:

```bash
fapolicyd-cli --file add /usr/local/bin/ && fapolicyd-cli --file add /usr/local/libexec/git-core/ &&
  fapolicyd-cli --file add /usr/local/share/git-core/ && fapolicyd-cli --update
```

`fapolicyd-cli --update` can return before the new trust applies (seen on the test VM): wait a moment before the next run.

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
inherited from another generation of the same version. Who signs releases does not change with this mode. On a machine with
[auto-update](#auto-update---auto-update-and-update---system) the line ends `update --system checks every release against the
recorded key`, and every release `update --system` installs is recorded as `verified` by `update`; its install says `tag v<x.y.z>
was checked by update against the recorded key, a verified release` (the per-user update's install keeps the line described in
[auto-update.md](auto-update.md#signed-releases)).

## Auto-update: `--auto-update` and `update --system`

Root can let the machine install every release signed by the recorded release key by itself: a systemd timer runs
`update --system` as root every hour. `update --system` can also be run by hand at any time.

```bash
# as root, from a root-owned checkout of a signed release tag whose origin is an https URL
cd / && env -i /usr/bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system --auto-update
# later, as root, with the CLI of the live generation (status --system names it)
cd / && env -i /usr/bin/bash /opt/git-secret-guard/releases/<id>/share/bin/git-secret-guard update --system
```

### Turning it on

`install --system --auto-update` makes the ordinary install plus two things. It refuses before any change (`...; nothing changed`):

- without ssh-keygen (OpenSSH 8.2 or newer);
- unless HEAD of the source is a release tag signed by the tree's key (`--auto-update needs a verified release: <reason>`);
- unless the source's `remote.origin.url` is an anonymous `https://` URL: host, optional port, a path of `A-Z a-z 0-9 . _ / ~ -`, no user,
  no query (`--auto-update needs an https origin; got <kind of URL>`; the URL itself is never printed);
- when the machine's recorded release key differs from the tree's and signs no release tag at HEAD (`--auto-update would keep the
  recorded release key ..., which signs no release tag at HEAD of <source> (its key is ...); every update would be refused`);
- when systemd does not answer `systemctl show` within 30 seconds (`the system manager cannot be reached (...)`);
- when a file of [the job](#the-job) exists and is not ours (`<file> exists and was not written by git-secret-guard`), was changed
  after install wrote it (`<file> was changed after git-secret-guard wrote it`), or a unit has a drop-in (`<unit>.d exists: a
  drop-in changes the unit`, or a drop-in systemd reports elsewhere), or a unit of the same name is loaded from another file.

Then, under the lock, it fetches `main` and the `v*` tags from that origin into a new root-owned checkout
`/opt/git-secret-guard/checkout` and refuses unless the fetched tag of this version is the very tag object checked at HEAD of the
source and is merged into `main`. After the generation is live, the checkout is moved into place,
`/var/lib/git-secret-guard/autoupdate` is written (origin, checkout, its identity, the hashes of the job's files, the system config's
folder, `job=pending`), the job's three files are written, then `systemctl daemon-reload` and `systemctl enable --now` of the timer,
and a check that both units load from our files with no drop-in and the timer is enabled. Only then the record says `job=enabled`
and the summary ends:

```
git-secret-guard: auto-update: git-secret-guard-system-update.timer enabled; root runs code from releases signed by the recorded key <fingerprint> on this machine every hour; checkout /opt/git-secret-guard/checkout
```

When a job step fails, the new generation stays live and scans, and install exits 1 with `scanning is active (generation <id>); the
auto-update job is not set up: <step>; run install --system --auto-update again to finish it`. Running `install --system
--auto-update` again redoes only what is missing and on a finished machine says `auto-update: already set up (...)`. Every later
`install --system` keeps the ssh-keygen requirement. A plain `install --system` (no flag) never writes or changes the job, and
neither does the install an update starts.

### The job

| File | What it is |
|---|---|
| `/opt/git-secret-guard/update-action` (mode 755) | bash builtins only: reads `generation=` from `/var/lib/git-secret-guard/state` (at most 20 lines, its first line the state's magic, the id checked), then runs that generation's CLI `update --system` from `/` |
| `/etc/systemd/system/git-secret-guard-system-update.service` | `Type=oneshot`, runs the action with the recorded bash, `TimeoutStartSec=5400`, `ProtectHome=yes`, `PrivateTmp=yes`, `ProtectSystem=strict` with `ReadWritePaths=` of `/opt/git-secret-guard`, `/var/lib/git-secret-guard` and the system config's folder, `NoNewPrivileges=yes` |
| `/etc/systemd/system/git-secret-guard-system-update.timer` | `OnActiveSec=5min`, `OnUnitActiveSec=1h`, `RandomizedDelaySec=10min`: the first run 5 to 15 minutes after the timer starts (at boot, or at enrolment; the `job` row of `status --system` gives the next run), then hourly |

Each file starts with the line `# generated by git-secret-guard install --system --auto-update; uninstall --system removes this file`.
Its SHA-256 is in the `autoupdate` record; a file that differs from it (and, when install writes, from the text it would write) is
never overwritten or removed. Output goes to the journal:
`journalctl -u git-secret-guard-system-update.service`. The outcome of the last run is in `/var/lib/git-secret-guard/update`;
[`status --system`](#status---system) and `doctor --system` show it with the job's state. On macOS the job is a LaunchDaemon:
[system-install-macos.md](system-install-macos.md#the-launchdaemon---auto-update); on Windows a Task Scheduler task:
[system-install-windows.md](system-install-windows.md#the-updater-task---auto-update).

### Turning it off, pausing

- **Off:** `install --system --no-auto-update` runs the ordinary install, then stops the timer, removes the units (and runs
  `daemon-reload`), the action, the checkout, the `update` and `update-auth` records, and the `autoupdate` record last:
  `auto-update: turned off; removed the job, the action and the checkout; generation <id> keeps scanning` (`removed the job and the
  action` after a `kept <path>` line, when the checkout is not the one the record names). It refuses, with nothing
  changed, on the same file checks as enrolment; a missing file of ours counts as removed, so an interrupted run is finished by
  running it again. On a machine without auto-update it says `auto-update is not set up; nothing to turn off`. It does not need
  ssh-keygen.
- **Pause:** `systemctl disable --now git-secret-guard-system-update.timer` stops the hourly runs and nothing else; the machine is
  still enrolled and `systemctl enable --now git-secret-guard-system-update.timer` resumes. To stop for good, turn it off.

### A run of `update --system`

One run, under the machine lock: it checks the checkout, fetches, picks the newest tag signed by the recorded key exactly as the
per-user update does ([auto-update.md#signed-releases](auto-update.md#signed-releases), rotation included), exports it, and starts
the export's own `install --system` as a child, which takes the lock over. Then it checks the result and writes
`/var/lib/git-secret-guard/update` (codes only: `checked_at`, `result`, `reason`, `from`, `to`, `generation`, `pending_seen`, and
`window_start`: the time of the last `current` or `updated` run, or of the first recorded run before any). It prints
one line, `git-secret-guard: update --system: <result>`:

| Result | Exit | Meaning |
|---|---|---|
| `updated <from> -> <to> (generation <id>)` | 0 | the child installed the release, its config names the new generation, nothing is pending |
| `current, <version> is installed (generation <id>)` | 0 | no newer signed release on the recorded origin |
| `skipped (<reason>): ...` | 0 | nothing was installed; the next run tries again |
| `failed (<reason>): ...` | 1 | an error; the generation the config names keeps scanning (an unfinished install is rolled back by the next run) |
| `auto-update is off (...)` | 0 | no `autoupdate` record; nothing is written |

Reasons: `locked` (another lifecycle command runs), `pending` (an unfinished uninstall, or an unfinished install with nothing newer, or
3 failed runs that started with one, a skip in between not breaking the count), `config-drift` (the stanza in the system config differs from the machine state),
`generation-changed` (the CLI run is not the live generation), `untrusted-checkout` (the checkout check refused), `fetch-failed`,
`bad-signature`, `bad-signing-key`, `no-signing-key`, `no-ssh-keygen`, `not-at-tag`, `bad-version`, `shallow`, `no-origin`,
`not-on-main`, `dirty`, `ahead-of-tag` (as in the per-user update), `install-failed` (the child or the check after it) and `tools`.

An unfinished install is handled before anything else: one whose state was written is finished by the run itself; any other is rolled
back by the child before it installs. A `config-drift` skip never writes the config: [restore it by hand](#restore-the-system-config-by-hand).

### Networks and mirrors

The fetch uses the recorded origin only, with no proxy: the clean start drops `https_proxy` and the checkout's config allows no
`http.proxy`. **A machine that reaches the internet only through a proxy is not supported**; enrol from a checkout whose origin is an
internal HTTPS mirror reachable without a proxy. A mirror must carry `main` and the signed `v*` tags unchanged; the tags are checked
with the recorded key, never trusted for coming from the mirror. `current` means current with the recorded origin: a mirror that
stops syncing keeps the machine on its last release ([rarities](rarities.md#system-auto-update-a-frozen-mirror)). A release that
changes a scanner pin downloads the scanner in the child; where only the mirror is reachable that fails `install-failed`: upgrade
by hand with `install --system --tools-from DIR`.

### Restore the system config by hand

After `skipped (config-drift)` every run skips until the stanza is back. `status --system` says so in a `PROBLEM system config: the
managed keys differ from the machine state; ...` row, and `doctor --system` prints the same row followed by these lines, ready to
paste: the git it selected and the state's command filled in, each in single quotes; the live value is never printed. No lines are
printed while an unfinished run is pending (recover it first) or when the state names another system config. By hand, as root,
with the git the install recorded (`status --system` names it) and the system config it names:

```bash
cmd="$(sed -n 's/^command=//p' /var/lib/git-secret-guard/state)"
git config --system --replace-all hook.git-secret-guard.command "$cmd"
git config --system --replace-all hook.git-secret-guard.event pre-commit
git config --system --add hook.git-secret-guard.event commit-msg
```

The three lines fit a missing, a partial and a changed stanza alike; the next `update --system` goes on by itself.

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
auto-update:
  ok       job: enabled, timer active, next run in about 42 min
  ok       job identity: ours (service, timer and action unchanged, no drop-in)
  ok       last update: updated <x.y.w> -> <x.y.z> at 2026-12-18T09:12:44Z (generation <x.y.z>.1, verified at update)
  info     checkout: /opt/git-secret-guard/checkout at v<x.y.z> (protected)
accounts:
  ...
summary: 0 problems, 0 warnings
```

- The `generation` row judges the share tree and `libexec/` with each scanner in it: a scanner writable by group or other is
  `PROBLEM generation: <id> (not protected: <reason>)`. Plain `status` and `doctor` recognise a generation only on the same check.

- The `git` row names the selected git alone; the other candidates get no row (install notes a later one it rejects, and an
  account's plain `doctor` warns about an older git on its `PATH`).
- The events come from git's own `git hook list` in the system scope; the command row says only its class (`ours, generation <id>`,
  `MISMATCH (ours, other generation ...)`, foreign, missing), never the value.
- As root also the machine state, an unfinished run (`PROBLEM pending: pending recovery: install stopped after <phase>; the live
  command names <id>; run install --system or uninstall --system`) and the release key. Any other account sees `unavailable (needs
  root): state, pending, release key, account audit, auto-update` instead.
- **`auto-update:`** comes after the tools and before the accounts. Without the `autoupdate` record root sees one row, `info
  auto-update: off (install --system --auto-update turns it on)`. On an enrolled machine:
  - `job`: one bounded `systemctl show` of the timer (`LoadState`, `UnitFileState`, `ActiveState`, `NextElapseUSecMonotonic` minus
    the uptime for the next run, rounded up to a minute). Missing, masked, disabled or inactive is a PROBLEM; `job=pending` in the
    record is `WARNING job: setup incomplete; run install --system --auto-update`.
  - `job identity`: the action and both units are ours (marker and the SHA-256 in the record), no `<unit>.d`, no drop-in systemd
    reports, each unit loaded from our file or not at all. Anything else is a PROBLEM naming the file or the unit; a drop-in's path is
    not printed (`systemctl show <unit>` lists it).
  - `last update`: the `update` record. `ok` for `updated` and `current`, `WARNING` for `failed` and for a skip for a signature reason
    (`bad-signature`, `bad-signing-key`, `no-signing-key`, `no-ssh-keygen`), `info` for any other skip. A record older than 7 days is a
    WARNING (`no run recorded for more than 7 days`); otherwise a `window_start` older than 7 days is one (`no current or updated run
    for more than 7 days`: runs happen but every one skips or fails). One row either way. A record of the first auto-update version,
    without `window_start`, is judged by its age alone until the next run rewrites it. `verified at update` only when the outcome's
    generation is the live one and its release record says verified by update; otherwise the row gives that release record's own
    verdict, or names the live generation when the outcome's is another.
  - `checkout`: the recorded checkout, its `VERSION` read as a file (no git runs) and whether it is a protected folder.
  - A system config whose managed keys differ from the state is `PROBLEM system config: ... skip (config-drift) until they are
    restored; run doctor --system for the lines to restore them`, also without auto-update; withheld while a pending record
    exists (the `pending` PROBLEM comes first)
    ([restore it by hand](#restore-the-system-config-by-hand)).

  Any other account gets the `job` row alone, at most `info`: it cannot read the record that says whether the machine is enrolled.
  Values are codes, versions, generation ids, timestamps and paths of ours: never the origin URL, git's output or a config value.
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
- **Auto-update:** after the accounts, before the summary, the `auto-update:` rows of [`status --system`](#status---system); a
  config drift row is followed by the three [restore lines](#restore-the-system-config-by-hand), filled in. They never change the
  exit status: a job PROBLEM is printed, coverage still decides 0, 1 or 2.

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
  an event changed by hand); nothing changed` (with auto-update the job is already paused then; on Linux `systemctl enable --now
  git-secret-guard-system-update.timer` resumes it). Keys that no system install recorded are never taken as ours.
- With [auto-update](#the-job): before any change it checks the job's files as [turning it off](#turning-it-off-pausing) does (a
  changed or foreign unit, a drop-in: refused, nothing stopped, exit 1). Then it stops the timer and takes the lock; while an update
  holds the lock it refuses (`another lifecycle command (pid N) holds ...` and `the auto-update timer is stopped; run uninstall
  --system again, or turn the timer back on with systemctl enable --now git-secret-guard-system-update.timer`). Under the lock it
  stops the service, removes the units (`daemon-reload`), the action and the checkout before the config keys, and the `autoupdate`,
  `update` and `update-auth` records with the other records. On macOS the LaunchDaemon's `update.log` and `update.log.1` go
  with them (only a regular file; a link there stays and keeps the folder).
- Nothing installed: `nothing to do: no system install found`, exit 0.
- `--remove-tools` is implied (`--remove-tools is implied with --system`): the scanners live in the generations. `--keep-system-git`
  works as for the per-user uninstall ([install.md#uninstall](install.md#uninstall)).
- `/var/lib/git-secret-guard` also holds the record of a [system git takeover](install.md#upgrading-an-old-git---upgrade-git-and---take-over-system-git)
  made by a per-user install. That folder then stays after a complete uninstall (`kept /var/lib/git-secret-guard: it holds files
  uninstall --system does not remove`), and the exit status is 0.
- Accounts' own installs are not touched. After the uninstall, an account with no install of its own is no longer scanned.
- If you added the [fapolicyd rule](#hardened-machines), remove `/etc/fapolicyd/rules.d/35-git-secret-guard.rules` and run `fagenrules --load`.

## Interrupted runs

Every lasting change is recorded first in `/var/lib/git-secret-guard/pending` (the operation, the generations, the completed
phases), and every later lifecycle run reads it under the lock:

- **An unfinished install is rolled back** (`rolling back the unfinished install of generation <id>`): the keys this run wrote are
  removed (an upgrade's command switched back), a system config it created is deleted while empty, and the new generation is removed.
  Each undo runs only while the live values are still the ones the run left; otherwise `kept the pending record: ...` and exit 1,
  changing nothing more. `install --system` then installs again; `uninstall --system` goes on to remove. On Windows the config also gets
  back the access list recorded before the install, or the run keeps the pending record and prints the command that restores it
  ([system-install-windows.md](system-install-windows.md#when-the-system-config-is-not-protected)).
- **An install killed after its machine state was written** is finished, not undone: `finishing the install of generation <id> (its
  state was written); nothing to roll back`.
- **An unfinished uninstall is finished** by `uninstall --system` (`finishing the pending uninstall`); `install --system` refuses until
  then: `finish the pending uninstall first: run uninstall --system`.
- While a run is pending, the live command always names a generation that is on disk, so the events the config still lists are
  scanned (a first install or an uninstall cut mid-way can list fewer than two). `status --system` shows the pending run as a PROBLEM.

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
  untrusted bash and an unprotected source tree. The libraries it sources are listed in `gsg_loaded`, and the main loop never
  sources them again: a second load ran their top-level defaults over what `sys_paths_init` set (`SYS_LS` back to `/usr/bin/ls`,
  missing on macOS; #189 D1; `test_a_system_run_sources_each_library_once`). Without `--system`
  every command behaves byte for byte as before.
- **Seams only for non-root** (`GSG_SYSTEM_TEST_ROOT`, `GSG_SYSTEM_TEST_PATH`, `GIT_CONFIG_SYSTEM`, `GSG_SYSTEM_TEST_FAIL_AT`): root that
  sees one of the three `GSG_SYSTEM_TEST_*` refuses, exit 2, before the re-exec, which drops an inherited `GIT_CONFIG_SYSTEM`; every seam run prints `TEST OVERRIDE active (...)`. They move the machine paths below a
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
  `planned [job-stopped job-gone action-gone checkout-gone] commit-msg-gone pre-commit-gone command-gone config-deleted` (the job
  phases only on an enrolled machine; the section goes with the command, there is no separate phase).
- **The config's SELinux label** (`sys_cfg_meta_verdict`, `sys_cfg_meta_kept`, `lib/install/install_system_config.sh`, #188 A4): Git
  writes by lock plus rename, so each write leaves a new file labelled by the writer's domain: an admin's root shell (`unconfined_t`)
  gives `unconfined_u:object_r:etc_t:s0`, the update service (`initrc_t`) `system_u:object_r:etc_runtime_t:s0` (manual test of
  2026-12-18, Rocky 9.8 enforcing). A plain comparison refused every write by one side after the other. The rule: mode, owner, group,
  SELinux role and level must stay; the SELinux user is not compared (it follows the writer, and access goes by type); when only the
  type changed, the protected `restorecon` (`sys_find_tool`, without `-F`: the type only) puts the policy's type back and the rule
  runs again, so a type set by hand that `restorecon` cannot keep (`chcon`, no `semanage fcontext` rule) still refuses. A machine
  never enrolled writes from one domain only, Git keeps the type, and the rule asks for no `restorecon`: no new tool runs and the label
  is Git's, as before; the one change there is that a file whose SELinux user alone differs (written last by another SELinux user) is
  accepted. Tests: `test_the_label_rule_ignores_the_selinux_user_and_asks_a_relabel_only_for_a_type_change` (the rule as a table, every
  host) and `test_a_changed_selinux_type_is_relabelled_and_one_restorecon_cannot_keep_refuses` (real `chcon` and `restorecon`; skipped
  without SELinux) in `tests/install/test_system_target.sh`. **Proven on the VM** (re-run of 2026-12-18; the suite has one domain): the
  service's sandbox (`ProtectSystem=strict`, `ReadWritePaths` with the config folder, `NoNewPrivileges=yes`) lets `restorecon` relabel
  the config, the first update after enrolment and an admin uninstall after an update pass at once, and each service write ends at
  `etc_t`. A stop between Git's rename and `restorecon` can still leave `etc_runtime_t`
  ([rarities.md](rarities.md#system-install-the-config-left-at-etc_runtime_t-by-a-stop-mid-step)).
- **Per-generation release record** (`generations/<id>/release`): written staged, promoted after the live probe, read by
  `status --system` for the generation the state names; the key record is `/var/lib/git-secret-guard/allowed_signers`, judged under the
  lock. `install_release_key*.sh` and `install_release_record.sh` are reused with machine paths in their globals, not changed.
- **The hook is unchanged.** A generation is a complete share, so `hooks/secret-scan` finds its `settings` and libraries two levels up;
  `lib/core/` and `hooks/` do not change for this mode. Plain `status`, `doctor` and `doctor --recheck` recognise a generation only
  through system-scope records of git's scoped listing (`sv_detect`), so under `GIT_CONFIG_NOSYSTEM=1`, which every other test sets, no
  new branch is reached. Each plain command runs that listing at most once (`sv_coexist_lines` reads its caller's detection; in doctor
  that is `sv_adopt_share`), and off Linux, macOS and Git for Windows not at all: `--system` refuses there, so `sv_detect` and
  `sv_adopt_share` return before any git lookup (`sv_platform_off`). On Windows this costs each plain `status` or `doctor` one git run.
- **One edit to `lib/install/install.sh`**: `system_coexist_note` on the existing summary line of `install_run`; it prints only when the scoped listing has a recognised system generation.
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
- **Machine auto-update** (#188). Tests: `tests/install/test_system_update.sh`
  (one enrolled machine per file, built once and copied per test with the checkout identity stamped again; a `file://` origin under
  the seam; a recording `systemctl` stand-in, `sys_job_standin` of `tests/support/system.sh`, in the seam's trusted folder),
  `tests/install/test_system_update_checks.sh` (functions loaded without an install).
  - **Enrolment** (`lib/autoupdate/sysupdate_enrol.sh`, called by `system_install_run`): `sys_autoupdate_load` reads the record before
    the release-key precheck of every `install --system` (`ST_AUTO_UPDATE=yes` when enrolled, so ssh-keygen stays required);
    `sys_enrol_check` refuses before the lock (keygen, `IRK_TAG`, the `IRK_HEAD_OBJS` entry of `v<VERSION>`, the origin read with
    `git config --file <src>/.git/config --get` and judged by `sys_record_value_ok origin`, the would-be `keep` of review F10), and
    reports a refused origin by its kind only (`sys_origin_class`), then `sys_job_probe write`.
    `sys_enrol_build` runs under the lock after the tools stage: `mktemp -d $SYS_OPT/.checkout.build.XXXXXX`, `git init --template=`,
    the four allowlisted keys by `config --file`, `autoupdate_fetch` (bounded), the fetched tag object equal to the verified one, its
    commit merged into `origin/main`, `checkout -B main`, then D9. `sys_enrol_place` (after `sys_finalize`, or the healthy rerun)
    renames the build to `checkout` before it writes the record, so a record never names a missing checkout; `sys_install_exit`
    removes an unplaced build.
  - **The job** (`lib/autoupdate/sysupdate_job.sh`, the platform contract `sys_job_{probe,write,enable,remove}` of design §9; units in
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
    (`SYS_UPDATE_CHILD = 1`, review F6) and without `--auto-update` or `--no-auto-update`, so a plain install never undoes an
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
    `pending_seen` 3 on the run skips, the count reset only by `updated` or a run without pending; a pending uninstall skips), drift only without pending, D9, the generation's `settings`
    protected, then `autoupdate_prepare`, `sys_checkout_git`, `autoupdate_owner_advance`, `sys_checkout_repack` and
    `autoupdate_install_ready` of the per-user updater, unchanged. `sys_update_finish` writes the record with codes only and
    `AU_TIMED_OUT` turns any outcome into `failed`. `window_start` is the run's own stamp for `current` and `updated` and when no
    previous value exists (no record, an unusable one, one of the first auto-update version), else the value `sys_update_seen_read`
    carried over; every reader goes through `sys_update_record_read` (`SYS_UPDATE_KEYS` plus `window_start`; a record without it is
    read with `window_start` empty, never refused).
  - **The handoff** (`sys_update_child`): `update-auth` is written under the lock (lock text, tag, commit, the physical export path,
    `sys_update_digest`), then the child runs as `(cd / && sys_close_fds && exec timeout -k 30 1800 env -i <seam> bash --norc
    --noprofile <export>/bin/git-secret-guard install --system) </dev/null`. The subshell keeps bash's script descriptor in the parent
    and the `exec` makes `timeout` the child's parent, so the updater is its grandparent (`autoupdate_is_ancestor`). Seam variables
    (`SYS_ENV_SEAM` without the coverage pair) pass only under `sys_test_mode`. After the child, `sys_update_reclaim` takes the lock
    back first: still naming the run (a child refused before its handover), it is kept as is (`sys_lock_take` is not re-entrant);
    lost to a third command (OQ5, R2-1), the run writes only a `failed` outcome and leaves that holder's lock and
    `update-auth` alone; held, `sys_update_verify` needs exit 0, a new generation of `AU_TO` in the state, no pending, the new
    generation's release record `verified` by `update` for `v<to>`, and the live command naming it (§3.6).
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
    (`sys_cfg_values` fails): the `system config: refused` row already reports it. Doctor's lines quote the state's command and the selected git with `sys_status_quote`. Doctor resets the
    `STATUS_*` counters before the rows and its exit status ignores them. Tests: the levels table
    `test_the_auto_update_rows_judge_the_job_the_last_outcome_and_the_drift_by_level` (`test_system_update_checks.sh`), the rows of an
    enrolled machine in test 1 and doctor's restore lines run verbatim in test 3 of `test_system_update.sh`, the `off` row and the
    ordinary account's view in `test_system_inspect.sh` (D1, D2, E1); the stand-in answers `LoadState` and `NextElapseUSecMonotonic`.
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
  update ...` (`install_release_key_report`, review F5; that line only with `SYS_UPDATE_CHILD = 1`, review D1: a per-user update
  child prints its line of before #188) come from it. The machine records `autoupdate`, `update` and `update-auth` have their magics and checked keys
    in `install_system_lock.sh` (`sys_record_value_ok`, one accept and one refuse row per key in the checks file); `generation` is never
    empty in them.
