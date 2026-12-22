# System install on Windows: `install --system` with Git for Windows

On Windows, `--system` installs git-secret-guard machine-wide on top of the **Git for Windows that is installed for all users**.
An administrator installs it once, and every account's commits made with that Git are scanned through its system git config.
This page covers only what is different from Linux. Everything else (the generations, the rollback, the release trust,
`status --system`, the uninstall) is in [system-install.md](system-install.md).

## First install

In **PowerShell opened with "Run as administrator"**, with the release you want for `<x.y.z>`:

```powershell
$top = "C:\Program Files\gsg-src"
$src = "$top\git-secret-guard"
# 1. the copy, made by the elevated terminal
git clone https://github.com/LightspeedDMS/git-secret-guard.git $src
git -C $src checkout v<x.y.z>
# 2. the access list of the copy and the folder holding it: owner Administrators, only the entries Program Files gives
icacls $top /setowner *S-1-5-32-544 /T /Q
icacls $top /reset /T /Q
# 3. the release: "Good "git" signature" with a fingerprint you know
git -C $src -c gpg.format=ssh -c gpg.ssh.allowedSignersFile=lib/install/allowed_signers verify-tag v<x.y.z>
# 4. the install
& "$src\bin\git-secret-guard.cmd" install --system
& "$src\bin\git-secret-guard.cmd" status --system
```

- **Step 2** gives the copy, and the `gsg-src` folder `git clone` made above it, the Administrators group as owner and only the
  entries Program Files gives. Program Files' `CREATOR OWNER` entry gives the owner of each new file and folder full control.
  In an elevated PowerShell the owner is the Administrators group, and step 2 changes nothing. A copy made from Git Bash (its
  `mkdir`, `cp` or `tar`, or `git clone` typed there, elevated or not) belongs to the account, so the account gets full control
  of every file; a copy unpacked without elevation and then moved belongs to the person in the same way. `/setowner` comes
  first, so that `/reset` gives the `CREATOR OWNER` entry to the Administrators group; in the other order the account keeps it.
  With either one left out, the account's programs could change the source from a terminal that is not elevated, so the install
  refuses it: `the source tree is not protected: ...`.
- **Step 3.** Compare the fingerprint it prints with the ones [published for the release key](auto-update.md#signed-releases), read
  somewhere else than in this copy. Stop if it is another one.

`uninstall --system` with the same command removes the install. After an update, use the command the install and `status --system` print (`CLI: "C:\Program Files\git-secret-guard\releases\<id>\share\bin\git-secret-guard.cmd"`).

## Requirements

- **Git for Windows 2.54 or newer, installed for all users.** A portable or per-user Git, Cygwin and MSYS2 are refused:
  `<folder> is not a machine-wide Git for Windows (a portable, per-user, Cygwin or MSYS2 one)`.
- **An administrator with an elevated terminal.** Any other account gets `install --system needs an administrator: open the terminal with
  "Run as administrator"; nothing changed` (exit 1). `status --system` works for everyone, with fewer rows.
- **Windows PowerShell 5.1**, which Windows ships. It reads access lists and talks to Task Scheduler.
- **A protected source tree** on a local NTFS volume. Program Files is a good parent.

Every other tool comes from Git for Windows, and `jq` and the scanners from `tools.lock` or [`--tools-from`](system-install.md#offline-install---tools-from).

### What protected means

An access list decides, not a mode. A file or folder is protected when:

- its owner is SYSTEM, Administrators or TrustedInstaller;
- no other account has a right to write, delete, or change its owner or access list. On the folders *above* the item, adding new
  entries is allowed, as Windows allows it on `C:\` and `C:\ProgramData`; replacing the item is not;
- no part of the path is a link, junction or mount point, and the drive letter is a real local volume, not a `subst` one.

## The start

`git-secret-guard.cmd` with `--system` searches no `PATH`: it takes the Git that Setup recorded in
`HKLM\SOFTWARE\GitForWindows` (`InstallPath`, 64-bit view; without that value it refuses and names it, never an environment value such as
`%ProgramFiles%`) and starts its bash in an empty environment. `bin/git-secret-guard` then asks
`bin/gsg-system.ps1` who is running and whether the source tree is protected, before it loads any library, and starts over once
under `env -i`. From Git Bash, start it by its absolute path. A `GSG_SYSTEM_TEST_*` variable is refused, exit 2.

## Machine paths

| What | Windows |
|---|---|
| generations, checkout, the job's action | `C:\Program Files\git-secret-guard`, readable by every account |
| state, records, lock, update log | `C:\ProgramData\git-secret-guard`, SYSTEM and Administrators only |
| system config | `git var GIT_CONFIG_SYSTEM`, normally `C:\Program Files\Git\etc\gitconfig` |
| updater | the Task Scheduler task `git-secret-guard-system-update`, run by SYSTEM |

The two folders come from Windows' own settings, not from the environment. **The access list of the system config is kept**: after each
write, install compares it with the one from before and puts it back when Git changed it. An install that fails half way gives the config
back the access list it had before the install began, or says that it could not and prints the command that does. An `include.path` in
that file must have the form `C:/...`.

### When the system config is not protected

Every `--system` command refuses a system config that another account may change: `the system config is not protected: <path> is writable
by <SID>`. It never repairs it itself, since it cannot tell a weakening of its own from somebody else's. If the file was protected before,
an administrator's Command Prompt gives it back the owner Administrators and the access list its folder hands down (as Git's Setup left
it), and the refusal prints the line with its path:

```bat
icacls "C:\Program Files\Git\etc\gitconfig" /setowner *S-1-5-32-544 && icacls "C:\Program Files\Git\etc\gitconfig" /reset
```

`/reset` drops the entries somebody added to the file by hand. A failed install that cannot restore the list prints a PowerShell line
instead, with the exact list it recorded before the install.

The execution check of a new generation runs as `LOCAL SERVICE`, through a short-lived task. What a failed check says:
[Hardened machines](system-install.md#hardened-machines).

## When Git for Windows changes

Git's Setup replaces its own files. The state records which Git the install was made for (version and file ids). After an upgrade the hook keeps
scanning, and `status --system` warns: `changed since the install (git ... then, git ... now)`. `install --system` and
`update --system` refuse until an administrator accepts the change:

```powershell
& "<CLI>" install --system --git "C:\Program Files\Git"
```

`--git ROOT` names the Git to use and works on Windows only. git-secret-guard never upgrades Git machine-wide. If Setup replaced
`etc\gitconfig` too, the managed keys are gone: `status --system` shows the PROBLEM.

## The updater task (`--auto-update`)

`install --system --auto-update` creates the task `git-secret-guard-system-update`:

- **Schedule.** The first run 5 to 15 minutes after the install, then every hour. A missed run is made up; two runs never overlap; a run ends after 90 minutes.
- **What runs.** The task runs `C:\ProgramData\git-secret-guard\update-task.cmd`, which runs `C:\Program Files\git-secret-guard\update-action`. The action
  reads the live generation from the state and starts its `update --system`. Only SYSTEM and Administrators can change the task or either file.
- **Log.** `C:\ProgramData\git-secret-guard\update.log`, every line with its UTC time. A log over 1 MiB moves to `update.log.1`.
- **Ownership.** The task's definition and both files are recorded by hash. A task or file of that name that git-secret-guard did not
  make, or one changed afterwards, is refused and never replaced or removed. For a task the refusal names the commands to look at it and to
  delete it ([rarities.md](rarities.md#system-install-on-windows-a-task-of-the-updaters-name-made-by-another-account-first)).
- **Off and uninstall.** `--no-auto-update` and `uninstall --system` turn the task off, wait up to 90 seconds for a running
  update, then delete the task before any file. If the update is still running they refuse with `nothing changed` and turn the task on again.
- **Status.** The job row reads `task git-secret-guard-system-update, every hour; last result 0x00000000, next run <time>`. `0x00000000` means the last
  run ended well.

## A file in use

Windows does not remove a file that a program has open. When a commit or an editor holds an old generation, `uninstall --system` stops
with `cannot remove ...; kept the pending record`: the generation stays whole, the task is already gone, and the same command finishes
later. An update that cannot drop an old generation says so and the next one tries again.

## The account audit: `doctor --system`

The results and exit codes are those of [the account audit](system-install.md#the-account-audit-doctor---system). Different here:

- **Accounts** are the local ones and every account with a profile on the machine, each shown with its SID. An account without a profile is
  `complete`: it has no config of its own. SYSTEM is `privileged, machine baseline only`.
- **Running as the account.** Each report runs as that account, in a one-time task without a password (S4U) and without
  elevation. Nothing is asked for, and **no user right is granted**. The task and its folder are removed afterwards. Only SYSTEM and
  Administrators can change the task.
- **An account Windows does not start** is `incomplete`, so the audit ends with exit 2. No result is made up. The reasons:
  - `Windows lets an administrator register a task of another account only with that account's password, and none is asked for`.
    **Known limit (#211):** Task Scheduler
    lets an administrator register such a task for another account only with that account's password
    ([Security Contexts for Tasks](https://learn.microsoft.com/en-us/windows/win32/taskschd/security-contexts-for-running-tasks)), so
    today every standard account ends here;
  - `the account has no right to log on as a batch job`. By default only some groups, such as Administrators, have it;
  - the account is disabled, or belongs to a service;
  - `the account ran with full administrator rights`: the built-in Administrator;
  - its profile folder does not exist, or its path holds characters outside ASCII.
- **What to do then.** The person runs the account's own report, without elevation: `"<CLI>" doctor --account-report`, and plain
  `"<CLI>" doctor` for the repositories.
- A per-user Git in `AppData\Local\Programs\Git` is named, never run: its commits do not read this system config.

## Not covered

Portable and per-user Git, Cygwin, MSYS2, and WSL (use the [Linux install](system-install.md) inside the distribution). `--system`
changes no `PATH`, no SmartGit and no GitHub Desktop settings.

## Maintainer notes

- **Files:**
  - `bin/gsg-system.ps1`: the only PowerShell of this mode, one verb per call. Requests are tab-separated lines on stdin; the
    last answer line is `ok` or `fail`, and an answer without `ok` is a refusal;
  - `lib/platform/win_system.sh`: the `win_*` bodies behind the `sys_*` functions (paths, protection, access lists, Git binding, process identity,
    `win_run_as`);
  - `lib/platform/win_accounts.sh`: the account list and the audit workers;
  - `lib/platform/win_task_worker.sh`: what a one-time task starts, a frame with a nonce around the program's output;
  - `lib/autoupdate/sysupdate_schtasks.sh`: the updater task, dispatched by `sysupdate_job.sh`.
- **The platform test.** `sys_is_windows` reads `BASH_VERSINFO[5]`, read-only, as `sys_is_darwin` does. Each shared function has one dispatch line; the
  Linux and macOS bodies are unchanged.
- **Path forms.** Every machine path is `C:/...` (`win_canon`). Two places need `/c/...`: the generation's `settings`, because the hook takes only
  paths starting with `/`, and `GSG_STATE_DIR` of the logged update.
- **One helper call costs a PowerShell start**, so paths are judged in batches (`win_prime`) and the answers kept for the run. A path below the
  two machine folders is judged again each time.
- **Files an elevated process creates** belong to the Administrators group (measured: the default owner of an elevated token).
  The machine folders do not rely on it: they carry an `OWNER RIGHTS` entry with read control only, so another owner could not change the
  access list. Such an owner is accepted only below a folder with this entry.
- **The system config's access list, owner first.** Git writes `etc/gitconfig` through a lock file and a rename, so the new file belongs to
  whoever ran git. Run from Git Bash or by the built-in Administrator, that is the account itself, and the file inherits Program Files'
  `CREATOR OWNER` entry as an entry for that account. Windows maps `CREATOR OWNER` to the owner the file has *when its access list is
  written*, so `acl-write` (`Invoke-AclWrite`) sets an untrusted owner to Administrators first and writes the list after it. The other
  order brought the account's entry back and failed the first runner install (#190 r9). It was measured on a file the account made under a
  folder with Git's `etc` list: account-made fails, then holds; SYSTEM- and Administrators-owned files are unchanged. The unit
  (`test_the_access_list_is_kept_on_a_config_git_rewrote_as_another_owner`) gives a file the owner Users with `icacls /setowner` plus `/reset`.
  Only the runner shows it on the real Program Files file, written by an account whose token makes itself the owner. `win_seal` sets owner and list in one call,
  which maps the entry to the new owner.
- **The pending record keeps the config's access list.** On Windows it holds `target_acl=<SDDL>` (`sys_cfg_owner_plan`, read back through
  `sys_pending_load`; letters, digits and `:;()-` only). Each undo step keeps the list it finds, which a failed step may already have changed,
  so `sys_rollback_pending` ends with `sys_cfg_acl_restore`, after its keys check: a run that keeps its pending record (a failed undo step,
  keys neither this install's nor the previous ones) writes no list, it only names the PowerShell line (`sys_cfg_acl_restore tell`). A restore
  is judged again like the start judged the config (`win_acl_keep` drops the verdict `win_protected` cached for that path). A recorded list the
  check refuses keeps the record, and its line is never printed; the `icacls /setowner` plus `/reset` line is printed instead, as in the
  protection refusal, which has no record of the list. A failed restore keeps the record and prints `win_acl_restore_text`'s PowerShell
  line. .NET writes an access list in canonical order (an Everyone entry first, measured), so a hand-written list in another order never
  reads back as the same key; a recorded list comes from a read-back and is canonical already.
- **The lock** names `<Windows pid>:<creation time>`. A holder the helper cannot read counts as alive.
- **Temporary files.** `/tmp` of an elevated Git Bash is the person's own Temp, where that person's other programs can swap a file. The start of
  every privileged command therefore sets `TMPDIR` before the first program that needs one (`win_private_tmp`): to the private state folder,
  or, while that does not exist, to a private `C:\ProgramData\git-secret-guard-tmp.*` made for this run and removed when it ends. `HOME` goes to the same
  folder then, because any account could make the missing state folder, and a git config in it. No private folder means a refusal. A state
  folder another account made or opened gets the `icacls` and `rmdir` commands in that refusal, only after the helper's verdict, never after a
  helper failure ([rarities.md](rarities.md#system-install-on-windows-a-state-folder-made-by-a-standard-account-first)).
- **The launcher's limit.** `git-secret-guard.cmd` reaches `reg.exe` through `%SystemRoot%`, a value of the person's environment. Whoever can set
  that environment for an elevated `cmd` (`HKCU\Environment`) already reaches it through `HKCU\Software\Microsoft\Command Processor\AutoRun`, which
  no launcher can defend: the elevated terminal itself is trusted. In its `for /f` command the redirection is a plain `2>nul` inside the quotes
  (a caret there reached `reg.exe` as an argument: `ERROR: Invalid syntax`).
- **A non-MSYS flavour.** `env.exe` started without a Git Bash parent and without `MSYSTEM` runs as MSYS: `uname -s` says `MSYS_NT-...`,
  `gsg_is_windows` is false, and the execution check of the first runner install probed `setsid`. Git sets `MSYSTEM` for the hooks it starts, and
  a Git Bash parent hands its flavour to every child, `env -i` included. Every start without such a parent therefore names `MSYSTEM=MINGW64`
  (`WIN_FLAVOUR` of `lib/platform/win_system.sh`; any value but `MSYS` makes `uname` say `MINGW64_NT`, and it changes nothing else, measured): the run-as task line (execution check, account audit), the SYSTEM update task's wrapper, the
  `:system` part of `git-secret-guard.cmd` and the printed `--git` command. Tests start these from PowerShell with `MSYSTEM` removed: MSYS
  gives a `cmd.exe` it starts its flavour back.
- **The helper runs before it is judged**, as `bin/git-secret-guard` does: both lie in the tree the administrator chose to start.
- **The task's hash** is taken from the definition as Windows gives it back, without its date and its on/off switch. A changed hash of a task that is
  otherwise ours is accepted only while the record says `job=pending`.
- **A one-time task is waited for until it has a result of its own** (`Wait-Run` of `bin/gsg-system.ps1`): neither queued nor running, and
  `LastTaskResult` no longer `0x41303` (not run yet), `0x41301` (running) or `0x41325` (queued). The limit is the request's seconds plus
  `WIN_RUN_GRACE`; a slow start on a busy machine is no failure. A launch failure is a result too and ends the wait at once.
- **A one-time task runs the worker of a share** (`win_run_as SID KIND SECONDS ROOT ...`): the generation under check, or the live one for
  the audit, never `GSG_ROOT`. In the update child `GSG_ROOT` is its export below the private state folder, which the account cannot read:
  bash ended with 126, shown as `0x0000007E` (#211). The task's access list names SYSTEM and Administrators only, no entry for its account.
  A failure names its stage (`Get-TaskFault`): `Windows refused the task`, `the task could not be started`, or, without a result, the
  program's exit status for 1 to 255 and the code otherwise. A check that did not run says that reason alone, never the AppLocker hint.
- **An S4U task of another account is refused at registration** with `0x80070005` when an administrator gives no password: the rule of
  [Security Contexts for Tasks](https://learn.microsoft.com/en-us/windows/win32/taskschd/security-contexts-for-running-tasks) and of
  [MS-TSCH 3.2.5.1.1](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-tsch/d90eccec-83e9-450c-b144-17633c47be9a).
  Runner run 8 of #211 measured it for both test accounts, the one without the batch right too; an entry of the account on the task
  (round 1) changed nothing. `Get-TaskFault` names it for the kind `s4u` only. The e2e's `s4u_probe` records each registration variant
  (flags, access list, user forms, the caller's own S4U, `schtasks /NP`, and the same variants from a SYSTEM task) in `s4u-probe.txt`,
  each row as its variant ends. `schtasks /NP` may ask for a password, so it runs with stdin closed and is killed after 20 s (`timeout`);
  a last sweep deletes every `gsg-e2e-s4u-probe-*` task, those of a SYSTEM task stopped at its limit too.
  Run 9 (`windows-2025`): each registration for the account with the batch right was refused with `0x80070005`, from the administrator and
  from SYSTEM, and `schtasks` asked for its password. The e2e therefore expects `incomplete` with this reason for both accounts.
- **Tests:**
  - `tests/install/test_system_windows_units.sh` and `test_system_windows_update.sh`, `tests/inspect/test_system_windows_audit.sh`: Windows only,
    on scratch folders, without a task, an account or a write to a machine folder;
  - the whole flow with real accounts and tasks is `tests/platform/windows-system-e2e.sh`, on a disposable runner only
    ([platform-testing.md](platform-testing.md#ci-on-real-platforms)).
