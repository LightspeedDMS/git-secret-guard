# System install on macOS: `install --system` with Homebrew Git

On macOS, `--system` installs git-secret-guard machine-wide on top of **Homebrew Git**. Root installs it once, and every
account's commits made with Homebrew's `git` are scanned through Homebrew's system git config. This page covers only what is
different from Linux. Everything else (the generations, the rollback, the release trust, `status --system`, the uninstall) is
in [system-install.md](system-install.md).

```bash
# as root (sudo -i), from a root-owned copy of the source outside every account home
cd / && env -i /bin/bash /opt/src/git-secret-guard/bin/git-secret-guard install --system --trust-homebrew-owner <account>
/opt/src/git-secret-guard/bin/git-secret-guard status --system
cd / && env -i /bin/bash /opt/src/git-secret-guard/bin/git-secret-guard uninstall --system
```

## Trust: the Homebrew owner

Homebrew belongs to one account, not to root. A system install runs Homebrew's bash, git and GNU tools as root. Whoever owns
the Homebrew prefix can therefore **act as root** through them.

- The first `install --system` needs `--trust-homebrew-owner <account>`, naming the account that owns `<prefix>/bin`. The
  account must exist in the local directory (`dscl .`) and must be that owner. Otherwise the install refuses with
  `nothing changed`.
- The choice is recorded in `/private/var/db/git-secret-guard/brew-owner` (root, mode 600): the uid, name, prefix and time.
  Reruns, `uninstall --system` and the hourly update use the record. `uninstall --system` removes it, also after a first
  install that was rolled back (`removed the Homebrew owner record <path>`), so the next install needs the flag again.
- If the prefix changes hands, every `--system` command refuses until the flag names the new owner again (`update --system` takes
  no flag: run `install --system --trust-homebrew-owner <account>`):
  `--system on macOS needs --trust-homebrew-owner <account>: <prefix> belongs to <name> (uid N), and the record names ...`.
- `uninstall`, `status` and `doctor --system` take the flag for one run, and do not record it. As root, without a record and
  without the flag, every `--system` command exits 2 at the start, before it reads anything else, when every formula is
  present (a missing formula exits 1 first and names it).
- An ordinary account cannot read the record (mode 600) and needs no flag: its `status --system` shows the owner of
  `<prefix>/bin` as `not acknowledged by this account (a read-only view)`.
- On Linux the flag is refused: `--trust-homebrew-owner is for macOS`, exit 2.

`status --system` shows the acknowledged owner as an info row. Admin-group write (gid 80) is accepted at or below the prefix
and shown as an info row, because members of `admin` can already use `sudo`.

## Requirements

- Homebrew at `/opt/homebrew` (Apple silicon) or `/usr/local` (Intel). On Apple silicon, an Intel (Rosetta) Homebrew at
  `/usr/local` refuses.
- These formulae, named in this order when missing:
  `bash coreutils util-linux jq findutils git`, as `--system needs Homebrew formulae: ...; as <owner>: brew install ...`.
  git-secret-guard never runs `brew`.
- Homebrew's `bash` 4.4 or newer and `git` 2.54 or newer.
- The Homebrew tree must be protected up to the prefix: owned by root or the acknowledged owner, not writable by others,
  and with no ACL. The admin group is the exception above.

## The start in three stages

- **Stage 0.** `/bin/bash` (bash 3.2, protected by SIP) restarts the CLI under `env -i` with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`.
- **Stage 1.** Still under bash 3.2, `lib/platform/brew_system.sh` judges the Homebrew chain with SIP tools only (`/bin/ls`,
  `/usr/bin/stat`, `/usr/bin/dscl`). It checks the owner and the record, then starts Homebrew's bash.
- **Stage 2.** Homebrew's bash runs the usual checks of [the clean start](system-install.md#the-clean-start). Its trusted `PATH` starts with
   the GNU tools of the formulae, then `<prefix>/bin`, then the system folders.

## Machine paths

| What | Linux | macOS |
|---|---|---|
| state, records, lock | `/var/lib/git-secret-guard` | `/private/var/db/git-secret-guard` (plus `brew-owner`) |
| generations, checkout | `/opt/git-secret-guard` | `/opt/git-secret-guard` (install creates `/opt` when it is missing) |
| system config | `git var GIT_CONFIG_SYSTEM` | the same: Homebrew's `<prefix>/etc/gitconfig` |
| updater | systemd timer | LaunchDaemon `/Library/LaunchDaemons/com.lightspeeddms.git-secret-guard.system-update.plist` |

**The system config stays Homebrew's.** `<prefix>/etc/gitconfig` belongs to the Homebrew owner. After each root write,
install gives the file back to its planned owner and group with `/usr/sbin/chown`. That is the file's earlier owner, or the
Homebrew owner for a new file. `status --system` warns when the file is owned by someone else:
`<target> is owned by uid U, not the Homebrew owner (uid N); Homebrew cannot update it: sudo chown N <target>`.
A file root rewrote before the install (`sudo git lfs install --system` does, as GitHub's macOS images run it) is already
root-owned. Install keeps that owner, and the warning shows the fix.

## The execution check

The new generation's [execution check](system-install.md#what-install-does) runs as `nobody` (uid 4294967294, shown as
`-2` by `dscl`) through `/usr/bin/sudo -n -u '#uid' -g '#gid' --`, in a session of its own (`setsid`), with the `GNUBIN_DIR` of
the generation's `settings` first on `PATH`. macOS has no `setpriv`, so there is no capability or `no_new_privs` step.

## Apple Git

`/usr/bin/git` (the Xcode or Command Line Tools git) is a separate git. Install and `status --system` say which case holds: not
installed; older than 2.54, so commits made with it, from Xcode or from tools that call it, are **not scanned** (`... ignores config
hooks: its commits are not scanned; use <prefix>/bin/git`); or new enough, and then whether it reads the same system config.

## The LaunchDaemon (`--auto-update`)

`install --system --auto-update` writes two files:

- the plist (root:wheel 0644), with the label `com.lightspeeddms.git-secret-guard.system-update` and a run every hour;
- the action `/opt/git-secret-guard/update-action`, which `/bin/bash` runs. It reads the live generation from the state and
  starts that generation's `update --system`.

Output goes to `/private/var/db/git-secret-guard/update.log`: a first line names the version installed when the run started,
and every line carries its UTC time. A log over 1 MiB moves to `update.log.1` before the run, the same as the per-user LaunchAgent. `uninstall --system` removes
both.

- **Loading.** The install runs `launchctl enable`, then `bootstrap`, then checks that the label is loaded from our plist.
  A plist without our marker, or our label loaded from another file, is refused and never replaced.
- **Off and uninstall.** Before `--no-auto-update` and `uninstall --system` take the lock, the daemon is disabled, the same as the
  systemd pause; an update never stops its own job. A run in progress is not killed: they print `waiting for a running update of
  <label>` once and wait for it to end (at most 120 checks, 1 s apart); a run still going then makes the command refuse with
  `nothing changed`, and the job is enabled again unless it was disabled before the command. Under the lock they boot the job out
  and wait for it to be gone (at most 20 polls 0.5 s apart), and only then remove the plist, the action and the checkout; a job
  still loaded is a named failure, and nothing is removed.
- **Status.** The job row reads `LaunchDaemon <label>, every hour; last exit N (R runs)`, from `launchctl print`. Other rows:
  - `missing`: not loaded;
  - `disabled`: listed by `launchctl print-disabled system`;
  - `loaded from another file`: the file's path is not printed.

  The row gives no next-run time.

## The account audit: `doctor --system`

The audit has the same classes and exit codes as on Linux ([the account audit](system-install.md#the-account-audit-doctor---system)),
with these differences:

- **Accounts.** They come from the local directory, through `dscl . -readall /Users` read as `plutil` JSON. Accounts from other
  directory services (Active Directory, LDAP) are not listed, so they make the audit incomplete (exit 2).
- **Running as the account.** Each account's worker runs as that account through `/usr/bin/sudo -n -u '#uid' -g '#gid' --`.
- **`--with-repos`.** The search never enters the privacy-protected folders (`Desktop Documents Downloads Library Movies Music
  Pictures`). Each existing one is a `not searched: <home>/<folder> (macOS privacy protection)` row (info). A home under
  `/Network` or `/net` is not searched (`a network home`), so the walk triggers no automount.

## Maintainer notes

- **Files:**
  - `lib/platform/brew_system.sh`: stage 1 (bash 3.2 syntax only), the owner record and the prefix verdict;
  - `lib/platform/dscl.sh`: the local accounts as passwd lines;
  - `lib/autoupdate/sysupdate_launchd.sh`: the LaunchDaemon. `sysupdate_job.sh` dispatches each `sys_job_*` to it on macOS,
    and the Linux bodies are unchanged;
  - `lib/inspect/system_status.sh`: `sys_status_ld_row`, `sys_status_mac_rows`;
  - `lib/inspect/system_account.sh`: `acct_tcc_scope`, which fills `DR_TCC_SKIP` of `doctor_repos.sh`. Per-user doctor
    leaves that list empty.
- **The platform test.** `sys_is_darwin` reads `BASH_VERSINFO[5]`, which is read-only and never taken from the environment.
  So the macOS branch of a dispatch cannot be faked on Linux. Units therefore call the macOS functions directly (`sys_ld_*`,
  `sys_status_ld_row`, `acct_tcc_scope` with `GSG_UNAME_S=Darwin`), and they run on both platforms.
- **Pending record.** On macOS it also holds `cfg_owner=uid:gid`, read through `sys_pending_load` and checked by
  `sys_record_value_ok`.
- **The hook's tools under a GUI `PATH`.** A commit from a GUI app can run the hook with a minimal `PATH`
  (`/usr/bin:/bin:/usr/sbin:/sbin`), which holds no GNU `timeout` or `setsid` and, on older macOS, no `sha256sum`. Each generation's `settings` records `GNUBIN_DIR` = the protected
  coreutils `gnubin` of the prefix (`sys_gnubin_dir`); the hook and the generation check put it first on `PATH`. jq, the
  scanners, `setsid` and `timeout` are recorded absolute paths. The update checkout's git runs with `GIT_CONFIG_NOSYSTEM=1` and
  `credential.helper=`, so Homebrew's `osxkeychain` helper in `<prefix>/etc/gitconfig` is never asked (#189 D3).
- **Tests:**
  - `tests/install/test_system_macos_units.sh`: Linux and Mac; the stage-1 tests are Mac only;
  - `tests/install/test_system_install.sh`: the chown stand-in.

  The full-install tests (`test_system_install`, `_update`, `_inspect`) run on Linux. A real macOS run needs root:
  [platform-testing.md](platform-testing.md).
