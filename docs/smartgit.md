# SmartGit

git-secret-guard scans a commit only when the git that makes the commit is **2.54 or newer** (an older git ignores config hooks without a word, see [the limits](../README.md#limits)). SmartGit runs its own git, so the git on your `PATH` does not decide anything there: **SmartGit has to be pointed at a git 2.54 or newer**, or its commits are not scanned.

SmartGit offers two settings (Preferences, Commands, *Git Executable*; the setup wizard asks the same on first start):

| Setting | Meaning |
|---|---|
| **Bundled Git** | the git shipped inside SmartGit. SmartGit 26.1 recommends it, and it can be older than 2.54 (the Flatpak of SmartGit 26.1 bundled 2.53.0; it is a different git from the one on your `PATH`). The Linux `.deb` of 26.1 ships none: it depends on the distribution's `git` and the wizard greys this choice out. |
| **Other Git Executable** | a git you installed yourself. SmartGit shows the git and Git LFS versions next to the field, and a red cross means it cannot use that executable. |

SmartGit 26.1 says some of its features may not work correctly without the bundled git. Nothing was found broken in the recorded runs, which cover only what [what was and was not checked](#what-was-and-was-not-checked) lists.

Install git-secret-guard first ([install.md](install.md)), then follow the section for your platform. `git-secret-guard status` must say that commits can be scanned.

## The automatic way: a plain `install`

`git-secret-guard install` looks for SmartGit and its settings directories, one `<major>` directory (such as `26.1`) per major version, only here:

| Platform | Install looked for | Settings directories |
|---|---|---|
| macOS | `SmartGit*.app` in `/Applications` and `~/Applications` (its version from `Info.plist`) | `~/Library/Preferences/SmartGit/<major>` |
| Linux tarball or package | a directory holding `bin/smartgit.sh`: `~/smartgit`, `/opt/smartgit`, `/usr/share/smartgit`, or the one an `Exec=` line of a `*smartgit*.desktop` launcher in `${XDG_DATA_HOME:-~/.local/share}/applications` names (no version is read) | `${XDG_CONFIG_HOME:-~/.config}/smartgit/<major>` |
| Linux Flatpak | `flatpak info com.syntevo.SmartGit` (user or system installation; its `Version:` line) | `~/.var/app/com.syntevo.SmartGit/config/smartgit/<major>` |
| Linux Snap | `snap list smartgit` (only listed by `status`; set it by hand) | none searched |
| Windows | a directory holding `bin\smartgit.exe`: `C:\Program Files\SmartGit` and `%LOCALAPPDATA%\Programs\SmartGit` (no version is read) | `%APPDATA%\syntevo\SmartGit\<major>` |

The portable Windows archive is **not** detected: see [Windows, portable SmartGit](#windows-portable-smartgit-not-detected). `status` and `doctor` report each settings directory with the git it is set to and its version. One on a git older than 2.54 is a `MISMATCH` line in `status` (exit 1) and a PROBLEM in `doctor`, both with the command to run; when no SmartGit installation was found at all (for example one in a directory not listed above) it is a `doctor` WARNING and `status` does not exit 1. A Git Executable whose version cannot be read, and a settings directory this tool cannot judge (a symbolic link, not yours, or `preferences.yml` not of the recorded shape: `cannot tell whether SmartGit's commits are scanned`, with the check by hand), are `doctor` WARNINGs and leave the exit status of `status` alone.

A plain `install` sets SmartGit up by itself, with no flag and no question, with or without a terminal: when a settings directory commits with a git older than 2.54, it prints the plan and runs the steps below. A refusal is a printed notice with the reason, not a failed install: install ends with the exit status it would have had without SmartGit, and `status` keeps its `MISMATCH`. A change that failed and was undone is exit status 0 too; only an undo that did not finish (`SmartGit was NOT fully restored`, or the Flatpak steps not fully undone) is exit status 1. `--dont-configure-smartgit` turns this off for one run and prints the hint with the command. `--configure-smartgit` does what a plain install does, except that a refusal, a failure, no SmartGit found or no settings directory it can change is exit status 1, and it also installs Git LFS where that needs root or there is no terminal.

```bash
git-secret-guard install                             # plan, then the change (only the Flatpak sandbox removal asks)
git-secret-guard install --dont-configure-smartgit   # this run leaves SmartGit as it is and prints the hint
git-secret-guard restore-smartgit                    # undo; uninstall does the same
```

- **Plan first.** Every file it will write and every command it will run (privileged ones with their full path) is printed before anything runs.
- **Edits only two lines.** In `preferences.yml` of the settings directory it replaces the `executable:` line (and `executable.absolute:` when the file has one) inside the `git:` block, by a line edit through a temporary file in the same directory. Every other byte stays; the YAML is never re-serialised. The original is copied first to `smartgit/` of the state dir (`~/.local/state/git-secret-guard/` by default) with a manifest (hash, old and new values).
- **Which SmartGit is edited (SmartGit 26.1 only).** The macOS app, a Linux tarball or distribution package and a [Windows](#windows) install get the two-line edit, pointing at the git `status` reports. On Windows the value is written in the form SmartGit writes itself, a plain scalar with backslashes such as `C:\Program Files\Git\cmd\git.exe`: the `cmd\git.exe` of the Git for Windows that `status` reports when that file exists and reports the same version, else that git's own path. Only a drive letter and backslash-separated names of letters, digits, `._()+@%-` and inner spaces are written; anything else is refused (a quote, `#`, a colon after the drive, a leading or trailing space in a name, `..`, a `\\server\share` path). The Linux Flatpak gets the [four steps](#linux-flatpak) as one unit, each one written to a record before it runs, so `restore-smartgit` undoes exactly what was done: the `--user` override, the marked wrapper, the `smartgit.vmoptions` line with its temp directory, and the two-line edit pointing at the wrapper. Step 1 removes the SmartGit sandbox, so it keeps **its own yes**, the one question install still asks about SmartGit: at a terminal (default No), or `--allow-smartgit-sandbox-removal` (a usage error, exit 2, together with `--dont-configure-smartgit`). Without a terminal and without that flag the Flatpak is refused before the plan with the manual steps and nothing of it is changed; a No at the terminal leaves it unchanged too (`the SmartGit Flatpak was not changed (the sandbox removal was declined)`). Either is exit status 0 for a plain install, and the other settings directories of the run are still changed. A Snap install is never edited.
- **Refuses, changing nothing,** while SmartGit is running (checked again immediately before the file is replaced; exit it with *Repository, Exit*), when the target git is older than 2.54 or does not run, when `preferences.yml` or the settings directory is a symbolic link or not yours, or the file is not of the recorded shape, on Linux and Windows until SmartGit's setup wizard has reached *Finish* once (it writes the `startup` file then; start SmartGit, finish the wizard and exit it), and for any SmartGit version not recorded (only 26.1 was). For the Flatpak also, all checked before step 1 removes the sandbox: no `flatpak` command, no `flatpak-spawn` inside the sandbox, a wrapper at the same path that this tool did not write, a `smartgit.vmoptions` that is a symbolic link, not yours or lacks a final newline, and a `~/.cache/smartgit-tmp` that is a symbolic link, not a directory or not yours. Then it prints the manual steps below instead.
- **Git LFS** is installed for the target git only when `git lfs version` fails through it, checked with the `PATH` SmartGit gives git: a `git-lfs` your shell finds but SmartGit would not does not count (on macOS the refusal names SmartGit's own advice, absolute paths in the `filter.lfs.*` settings, which this tool does not write for you). A plain install installs it only where that runs as you at a terminal (`brew install git-lfs` on macOS, after the plan). Where it needs root or there is no terminal (the unattended install of `update` too), it prints the command to run (`run as root: <command>, then run install again; SmartGit was not changed`), starts no package manager and leaves SmartGit unchanged (exit status 0). The root routes, in the plan with their full paths and run through `sudo` (or directly as root): `dnf install -y git-lfs` only when an enabled repository offers it, `apt-get install -y git-lfs` only when apt has a release version to install; otherwise, or when that query fails, the run is refused and no repository is enabled for you. Any other Linux is refused: install `git-lfs` yourself as in [Git LFS](#git-lfs). On Windows nothing is installed: Git for Windows ships Git LFS, so a failing `git lfs version` is a refusal (`repair Git for Windows (it ships Git LFS)`). Then `git lfs install --skip-repo` runs only when no `filter.lfs.*` is set; a `filter.lfs` section the tool cannot prove it added is kept, with `git config --global --remove-section filter.lfs` printed for you to run if you did not add it either.
- **Verifies.** The configured git must run and be 2.54 or newer, `git lfs version` must work, a commit of a fake token (made up at run time, never printed) in a scratch repository must be blocked, and a clean commit must print the summary line, all with the environment SmartGit gives git (for the Flatpak, through the wrapper inside the sandbox). Any failure restores the backup and, for the Flatpak, undoes every step from its record.
- **Interrupted runs.** If a run is stopped midway, `restore-smartgit` or a rerun of the same command completes it; a backup of a different file is never overwritten, and a manifest never claims an edit that did not happen.
- **Undo.** `restore-smartgit` puts the two lines back only while they are still the ones this tool wrote; a value you changed since is left alone and reported, and a backup that does not match its manifest stops the restore with the by-hand step. Git LFS packages are never removed; the `filter.lfs.*` settings only when this tool added them. For the Flatpak each step is undone only while it is exactly what this tool did: the `--user` override only when it held nothing before this tool's line and holds nothing else now (else the by-hand step for that one line is printed), the wrapper only while it carries the tool's marker line, exactly the added `smartgit.vmoptions` line, and the temp directory only when it is empty and that line is gone. `uninstall` restores SmartGit first, before it touches `core.hooksPath`, the CLI link or the share directory. Every refusal (SmartGit running, for instance) is decided before the first restore, so it changes nothing: fix what it names and run the command again. A write that fails midway (a full disk, for example) is reported, the records are kept and a rerun finishes the rest.
- **After a SmartGit update** within a major version the setting stays. A new major version has a new settings directory, into which SmartGit copies the previous major's Git Executable on its first start, so an old git carries over: `status` and `doctor` show the new directory as not scanned, with the command to rerun (for a major this tool has not recorded, anything but 26.1, the by-hand step instead, as `install` would refuse it). Within one settings root the newest major is the one SmartGit uses, and an older major counts only when a detected install has exactly that major (read on macOS and for the Flatpak). Any other older major is **left over**: one informational line in `status` and `doctor` (the directory can be deleted once the older SmartGit is no longer used), no exit status, never edited, never named by the commit reminder. Someone who still runs an older SmartGit from a tarball, package or Windows install beside a newer one gets only that line for the old one, because those installs have no version to read. A newer directory whose `preferences.yml` cannot be read (it has a `startup` file, so SmartGit uses it) is a `doctor` WARNING with the check by hand, and the older directory counts as left over. After an upgrade, run `git-secret-guard doctor` once: a findings record written before it may still list a left-over directory, and the commit reminder names it until a doctor run replaces the record.

## How to tell that SmartGit's commits are scanned

A scanned commit prints the summary line of [the README](../README.md#usage) in SmartGit's command output (the log pane or the commit error dialog):

```
git-secret-guard: scanned 3 files, 244 added lines (betterleaks 1.9.0; trufflehog 3.99.2 at commit-msg): no findings, 3s
```

When the LLM check sends the added lines, the brackets read `(trufflehog 3.99.2, betterleaks 1.9.0)` ([TruffleHog at commit-msg](scan.md#trufflehog-at-commit-msg)). No line of git-secret-guard at all means the hook did not run: the git SmartGit uses is too old, or it is not the one you configured. Check the path in Preferences, Commands.

## Git LFS

SmartGit shows the Git LFS version next to the git executable. LFS is a separate program (`git-lfs`) that the configured git must find. Install it for the git you point SmartGit at, then run `git lfs install` once per user (a package may do the system-wide equivalent for you: `git config --system --get-regexp filter.lfs` shows it):

| Platform | Install |
|---|---|
| Fedora, RHEL, Rocky, AlmaLinux | `sudo dnf install git-lfs` (checked with `dnf repoquery git-lfs` in container images of Rocky 9.7, Rocky 8.10 and Fedora 44: git-lfs 3.7.1 and 3.4.1 sit in the AppStream repository of Rocky and in the Fedora repositories, so no EPEL is needed there; other RHEL-compatible systems were not checked) |
| Ubuntu, Debian | `sudo apt install git-lfs` |
| macOS | `brew install git-lfs` |
| Windows | nothing to install: Git for Windows includes Git LFS |

```bash
git lfs version        # git-lfs/3.x
git lfs install        # per user; writes the filter.lfs.* settings to ~/.gitconfig
```

**The content of a file tracked by Git LFS is scanned, or the commit is blocked**, through SmartGit or any other client: git commits the 3-line pointer, and the hook scans the object that pointer names in the local LFS storage instead. The commit is blocked when the object is missing, unreadable or a symlink, when its size or SHA-256 does not match the pointer, or when the pointer uses a Git LFS extension (an `ext-` line). The rules and the exact messages: [Files tracked by Git LFS](scan.md#limits). The Git LFS GUI runs of 2026-11-12 ([SmartGit runs](platform-testing.md#smartgit-runs)) predate the scan of LFS content: there the LFS content was not scanned.

## Linux, Flatpak

A plain `install` runs these four steps for you, as one unit with its own consent for step 1 (see [the automatic way](#the-automatic-way-a-plain-install)); a refusal prints them. Below is the same setup done by hand.

The Flatpak of SmartGit (`com.syntevo.SmartGit`) runs in a sandbox that cannot see the host's `/usr/bin`. Picking `/usr/bin/git` in the file chooser does not work: Flatpak hands SmartGit a copy through its document portal (`/run/user/<uid>/doc/<id>/git`), and the sandbox has no `git-lfs` either. The way that worked is a small wrapper that runs the **host** git, so the host's git 2.54 or newer, `git-lfs` and the global hook are all used.

**1. Allow SmartGit to run host commands.** `flatpak override --user --talk-name=org.freedesktop.Flatpak com.syntevo.SmartGit` (no root; a `--system` override works too, and the tool leaves one it finds alone). This lets the app call `flatpak-spawn --host`, which **removes the sandbox for SmartGit**: it can then run any command on the host as you. Decide that on purpose. It applies from the next start of SmartGit; a running instance keeps the old permissions, and SmartGit then reports `Git executable is not valid` because the wrapper prints nothing.
**2. Create the wrapper** at `~/.local/share/smartgit/host-bin/git` (`chmod 755`). Your home directory is shared with the sandbox under the same path, which is why the wrapper can live there:

```sh
#!/bin/sh
# run the HOST git from the SmartGit Flatpak.
# SmartGit passes credential.helper=/app/bin/smartgit.sh ..., a path that only exists
# inside the sandbox, so rewrite it to launch that helper through the host's flatpak.
n=$#
while [ "$n" -gt 0 ]; do
    a=$1; shift
    case "$a" in
        "credential.helper=/app/bin/smartgit.sh "*)
            a="credential.helper=!flatpak run --command=/app/bin/smartgit.sh com.syntevo.SmartGit ${a#credential.helper=/app/bin/smartgit.sh }"
            ;;
    esac
    set -- "$@" "$a"
    n=$((n - 1))
done
exec flatpak-spawn --host /usr/bin/git "$@"
```

Use the absolute path of the git that `git-secret-guard status` reports (here `/usr/bin/git`): a bare `git` is looked up on the `PATH` of the host process, which may find an older git. The tool's wrapper carries one more line, a marker (`# git-secret-guard: written by install --configure-smartgit; undone by restore-smartgit`); a wrapper without it is yours and is never replaced or removed. Without the rewrite, a commit works and a push that needs credentials fails, because the host cannot run `/app/bin/smartgit.sh`.

**3. Move SmartGit's temporary directory into your home.** SmartGit writes the commit message to a file in its Java temp directory and passes the path to git; the sandbox's `/tmp` does not exist on the host, so the host git fails with `could not read log file '/tmp/smartgit.../commit....tmp': No such file or directory`. Add one line to the file `~/.var/app/com.syntevo.SmartGit/config/smartgit/smartgit.vmoptions`, creating the directory first:

```
-Djava.io.tmpdir=/home/<you>/.cache/smartgit-tmp
```

Use your real home path (no `~`, no variables), and `mkdir -p ~/.cache/smartgit-tmp`. SmartGit reads that file at start, so restart it.

**4. Point SmartGit at the wrapper.** In the setup wizard or Preferences, Commands, choose *Other Git Executable* and **type** `/home/<you>/.local/share/smartgit/host-bin/git` (the file chooser is what produced the portal path above). `git --version` through the wrapper must say 2.54 or newer, and `git lfs version` must work; run from inside the sandbox like this, the wrapper shows what SmartGit will see:

```bash
flatpak run --command=sh com.syntevo.SmartGit -c '~/.local/share/smartgit/host-bin/git --version'
```

Not affected: your scanners and the hook stay in `~/.local/bin` and `~/.local/share/git-secret-guard`, which the host git uses; nothing of git-secret-guard is installed inside the Flatpak.

## Linux, tarball or distribution package

No sandbox is involved, and `install` makes the same two-line edit as on macOS in `${XDG_CONFIG_HOME:-~/.config}/smartgit/<major>/preferences.yml` (refused until SmartGit's setup wizard has reached *Finish* once). By hand: in Preferences, Commands, choose *Other Git Executable* and give the path of the git that [`git-secret-guard status`](install.md#status-and-version) reports as the one in use (`command -v git`, for example `/usr/local/bin/git` after a source build on RHEL-compatible systems). The [git upgrade](platforms.md) that `install` offers is what produces a git of 2.54 or newer there. Install `git-lfs` as in the table above.

The `.deb` package (checked on Ubuntu 26.04) has no bundled git: it depends on the distribution's `git` and `git-lfs`, and its wizard sets *Other Git Executable* `/usr/bin/git`. On Ubuntu the git upgrade of `install --upgrade-git` replaces that same `/usr/bin/git` (the git-core PPA), so SmartGit commits with the new git and `install` has nothing to change for SmartGit. Where the upgrade puts git elsewhere (the source build in `/usr/local/bin`, on Debian for example), SmartGit still points at the old `/usr/bin/git` and the two-line edit is needed; on Debian 13 one install run did both.

## macOS

A plain `install` does this for you. The standard SmartGit disk image includes a bundled git. Use a git from Homebrew, which git-secret-guard needs on macOS anyway:

```bash
brew install git git-lfs          # git-secret-guard's install offers the git part: install --upgrade-git
git lfs install
which -a git                       # Apple Git (/usr/bin/git) and Homebrew's are different files
```

The Homebrew git is `/opt/homebrew/bin/git` on Apple Silicon and `/usr/local/bin/git` on an Intel Mac (SmartGit on Intel was not run). Run `<that path> --version` and check for 2.54 or newer.

In SmartGit open *Preferences* (the *SmartGit* menu on macOS), Commands, choose *Other Git Executable* and select that path. Apple Git in `/usr/bin` cannot be upgraded in place (SIP), so SmartGit has to be told the Homebrew path: a GUI client started from the Dock does not use your shell's `PATH`, so it does not find the Homebrew git by itself.

## Windows

SmartGit for Windows has its own git too: the standard installer and the portable archive include a bundled git (2.53.0 in 26.1.057, older than 2.54, so not scanned). It is separate from the Git for Windows on your `PATH`, so installing or upgrading Git for Windows does not change what SmartGit commits with.

A plain `install` does the following for you (see [the automatic way](#the-automatic-way-a-plain-install)): it finds the install in `C:\Program Files\SmartGit` or `%LOCALAPPDATA%\Programs\SmartGit` (no other directory) and the settings in `%APPDATA%\syntevo\SmartGit\26.1`, refuses while a `smartgit.exe` or `smartgitc.exe` of any user on the machine runs and until the setup wizard has reached *Finish* (the `startup` file), and writes the `cmd\git.exe` of your Git for Windows (else, as above, that git's own path) into the `executable:` line and, only when the file has an `executable.absolute:` line (the wizard's bundled state does), into that line too; a file without it gets no new line. Use *Repository, Exit* before running it. The SmartGit install version is not read on Windows (`status` says `version unknown`); the settings directory name gates the edit. By hand, as the fallback for everything it refuses:

1. Install [Git for Windows](https://git-scm.com/download/win) 2.54 or newer (git-secret-guard needs it anyway; `install --upgrade-git` offers the upgrade, see [Upgrading Git for Windows](platforms.md#upgrading-git-for-windows)). It includes Git LFS; check with `git lfs version` in a new terminal, and run `git lfs install` once if `git config --global --get-regexp filter.lfs` shows nothing.
2. In SmartGit open *Edit*, *Preferences*, Commands, choose *Other Git Executable* and browse to `C:\Program Files\Git\cmd\git.exe` (the default location; `where git` shows yours).
3. Watch the version and LFS indicators: green means SmartGit accepts it.

After an upgrade of Git for Windows the path normally stays the same. After a reinstall to a different folder, set it again.

**Install location.** The SmartGit installer requires an administrator ("You must be logged in as an administrator when installing this program."), so a per-user install by a non-administrator is not possible, and `/CURRENTUSER` was ignored (it installed for the machine). An elevated install with `/DIR=%LOCALAPPDATA%\Programs\SmartGit` works and is found: `status` lists both installs, and both use the same settings directory, `%APPDATA%\syntevo\SmartGit\26.1`, shared by every install of a major version, so one edit covers both. A copy there on *Bundled Git* runs its own `git\bin\git.exe` while `executable.absolute:` names the one in `C:\Program Files\SmartGit`, and the tool reports the git that line names: with two different SmartGit builds installed, that version can be the wrong one. An install in any other directory (for example `/DIR=D:\SmartGit`) is not looked for: its settings directory is still reported and can be configured, but when no install is found at all, a git older than 2.54 there is only a WARNING in `doctor` and `status` does not exit 1 for it (read from the code, not run).

**Before you uninstall SmartGit**, export `HKLM\SOFTWARE\RegisteredApplications` (`reg export HKLM\SOFTWARE\RegisteredApplications <file>.reg`). SmartGit 26.1.057's own uninstaller deleted that whole key, which removed the entries of ten other applications (File Explorer and Chrome among them); `reg import <file>.reg` of the export put them back. This is a SmartGit bug, not one of git-secret-guard. The uninstall of a copy in `%LOCALAPPDATA%\Programs\SmartGit` also removed the whole `%LOCALAPPDATA%\Programs` directory and the shared `HKLM\SOFTWARE\SmartGit` key.

### Windows, portable SmartGit: not detected

The portable archive (`smartgit-<version>-win-portable.7z`) keeps its settings in `<unpack dir>\.settings\`, with no `<major>` directory below it, and writes nothing to `%APPDATA%`. `install`, `status` and `doctor` do not look there: **`status` can say that commits are scanned while a portable SmartGit commits with its bundled git 2.53.0, unscanned** (measured with 26.1.057). `install` leaves it untouched; its running check does see a running portable SmartGit (any `smartgit.exe`) and refuses. Point a portable SmartGit at Git for Windows by hand:

1. In the portable SmartGit open *Edit*, *Preferences*, Commands, choose *Other Git Executable* and browse to `C:\Program Files\Git\cmd\git.exe` (`where git` shows yours).
2. Or, with that SmartGit closed (*Repository, Exit*), edit `<unpack dir>\.settings\preferences.yml`: in its `git:` block set `executable:` and `executable.absolute:` to that path in the form the tool writes, a plain scalar with backslashes (`executable: C:\Program Files\Git\cmd\git.exe`).

Then a commit from that SmartGit must print the summary line of [How to tell](#how-to-tell-that-smartgits-commits-are-scanned); `status` cannot tell you.

## What was and was not checked

The real-machine runs ran `install --configure-smartgit` as it was before a plain install set SmartGit up by itself; a plain install runs the same steps, and its automatic mode is covered by tests against stand-ins (`tests/integrations/smartgit/test_smartgit_auto.sh`). Each run is recorded in [SmartGit runs](platform-testing.md#smartgit-runs).

| SmartGit | Checked | Not checked | Record |
|---|---|---|---|
| Linux Flatpak 26.1, Fedora | By hand (host git 2.55.0): the wrapper from inside the sandbox, a GUI commit scanned. With the tool (2026-11-11, 26.1.057): the four steps with their consent, the verify, a rerun, `status`, `doctor`, a byte-for-byte restore; GUI commits scanned and a fake key refused. Through the GUI (2026-11-12): an authenticated push through the rewritten credential helper, a Git LFS commit and push. | A stop at each step, an existing override, a hand-made wrapper, the question at a real terminal (tests against stand-ins only) | [Linux spike](platform-testing.md#the-linux-spike-smartgit-261), [container runs](platform-testing.md#the-linux-container-runs-2026-11-12) |
| Linux tarball 26.1.057, Fedora | By hand: settings, bundled state, an outside edit accepted. With the tool (2026-11-12, container): `MISMATCH` and PROBLEM, the two-line edit, GUI commits scanned and a fake key refused, a rerun, the restore | The `PATH` the launcher gives git in a desktop session | [Linux spike](platform-testing.md#the-linux-spike-smartgit-261), [container runs](platform-testing.md#the-linux-container-runs-2026-11-12) |
| Linux `.deb` 26.1.057, Ubuntu 26.04 | With the tool (2026-11-12, VM): the PPA upgrade left nothing to change; pointed at a git 2.53.0, the one-line edit, GUI commits scanned and a fake key refused, restore and uninstall | The launcher `PATH` in a desktop session | [Ubuntu run](platform-testing.md#the-ubuntu-deb-run-2026-11-12) |
| Linux `.deb` 26.1.057, Debian 13 | With the tool (2026-11-12, container): one install built git 2.56.0 from source and made the edit, GUI commits scanned and a fake key refused, restore and uninstall | | [Debian run](platform-testing.md#the-debian-deb-run-2026-11-12) |
| Linux `.rpm` | None found: Syntevo's download page for 26.1 offered no `.rpm`. One made by someone else is found through the install directories. | Not run | |
| Updates | Within 26.1 the setting stays (Ubuntu, Windows); 25.1 to 26.1 carries the old git into the new directory, which is reported and then configured (before the left-over rule) | A GUI commit of a fake key after the major update | [update runs](platform-testing.md#the-update-runs-2026-11-12), [Windows runs](platform-testing.md#the-windows-update-lfs-per-user-portable-and-prompt-runs-2026-11-12) |
| Snap | Only detected | Not run | |
| macOS 26.1.056, arm64 | Where the Git Executable is stored, an outside edit accepted, an edit while running survives a clean quit, the `PATH` SmartGit gives git | A GUI commit, other versions, an Intel Mac, `git lfs` with a Homebrew `git-lfs` | [macOS spike](platform-testing.md#the-macos-spike-smartgit-261) |
| Windows 26.1.057, Windows Server 2019, Git for Windows 2.56.0 | By hand: settings, the edit from outside, the running process, the `PATH` git sees. With the tool (2026-11-12): install, rerun, restore, uninstall, GUI commits scanned and a fake key refused; Git LFS through the GUI; the 26.1.056 and 25.1.100 updates; an install in `%LOCALAPPDATA%\Programs\SmartGit`; the consent prompt in mintty | A GUI commit of a fake key in the per-user copy, the interactive 25.1 installer, winpty, other versions | [Windows spike](platform-testing.md#the-windows-spike-smartgit-261), [Windows runs](platform-testing.md#the-windows-update-lfs-per-user-portable-and-prompt-runs-2026-11-12) |
| Windows portable 26.1.057 | Not detected: a GUI commit landed unscanned while `status` said commits are scanned | | [Windows runs](platform-testing.md#the-windows-update-lfs-per-user-portable-and-prompt-runs-2026-11-12) |
| Other SmartGit features with an external git | | Not tested beyond commit and the checks above | |

## Maintainer notes: code

Files: `lib/integrations/smartgit/smartgit{,_report,_offer,_lfs,_apply,_flatpak}.sh`. Only the `executable:` lines of the `git:` block of a recorded `preferences.yml`
are edited; YAML is never re-serialised. `smartgit_find_snap` only detects a Snap (a `status` line), no Snap settings location is searched;
`smartgit_flatpak_call` runs under `timeout --foreground`. The seams are `GSG_SMARTGIT_INSTALL_DIRS` (`:`-separated, `;` on Windows),
`GSG_SMARTGIT_SETTINGS_BASE`, `GSG_SMARTGIT_FLATPAK_BASE`, `GSG_SMARTGIT_TOOL_DIR` and `GSG_SMARTGIT_LAUNCH_PATH` (`tests/support/smartgit.sh`;
`tests/support/lib.sh` sets the install directories and the tool directory into the sandbox for every suite); any of them set prints one
`TEST OVERRIDE active (...)` line naming all five (`smartgit_announce_overrides`). The flows are `tests/integrations/smartgit/{,test_}smartgit_linux.sh` and `tests/integrations/smartgit/{,test_}smartgit_windows.sh`.
The Windows running check pipes `ps -W` into `smartgit_windows_ps_scan`: the listing of a busy host can reach 64 KiB, and Git for Windows
bash never returns on a here-string of 65,537 to 65,664 bytes ([platforms.md#maintainer-notes](platforms.md#maintainer-notes)). A match wins
over the status of `ps`, which may die of SIGPIPE once the scan stops reading.

The internals of the steps above (the order of backup, manifest and edit, the Git LFS record, the environment and `PATH` of each check, the
running checks per platform, the restore's refusals) are the coded comments of `smartgit_apply.sh`, `smartgit_lfs.sh` and
`smartgit_flatpak.sh`. The measurements those comments cite are the [SmartGit runs](platform-testing.md#smartgit-runs).

Sources: SmartGit's manual, [Preferences, Commands](https://docs.smartgit.dev/24.1/Manual/GUI/Preferences/Commands) (the *Git Executable* settings, the LFS and version indicators, the warning about not using the bundled git), and its [download page](https://www.smartgit.dev/download/) (the packages offered).

## Maintainer notes: the Linux spike (SmartGit 26.1)

Moved to [platform-testing.md#the-linux-spike-smartgit-261](platform-testing.md#the-linux-spike-smartgit-261).
