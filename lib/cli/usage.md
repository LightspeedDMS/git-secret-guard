usage: git-secret-guard <command> [options]

Machine-wide secret scanning of every commit (added lines, new paths, the commit message and identity) with trufflehog and betterleaks,
through a git config hook (git >= 2.54, events pre-commit and commit-msg).

commands:
  install [--replace-hooks-path] [--with-timer] [--auto-update] [--upgrade-git] [--take-over-system-git]
          [--dont-configure-smartgit] [--allow-smartgit-sandbox-removal] [--dont-link-desktop-git]
          [--configure-smartgit] [--link-desktop-git] [--dont-change-path] [--signing-key-fingerprint SHA256:...]
        Install, or upgrade when already installed. Needs git >= 2.54 first on PATH, jq, setsid, timeout and (Linux) awk
        (on Windows taskkill replaces setsid and a missing jq is downloaded; on macOS missing Homebrew tools are
        installed with brew after the other checks), and curl when something has to be downloaded. Puts the pinned
        scanners in ~/.local/bin (checksum-verified against tools.lock), copies the hook to
        ${XDG_DATA_HOME:-~/.local/share}/git-secret-guard, and sets the global hook.git-secret-guard.* config.
        Every install then turns disabled scanning back on: llm-scan disable, and a hook.git-secret-guard.enabled,
        hook.pre-commit.enabled, hook.commit-msg.enabled or gsg.llmScan set to false in the global config or a
        repository doctor knows (doctor's skip list does not keep a folder out of this). Each change, and each
        switch it may not change (a WARNING), is one line of its
        output, listed by status and doctor until the next install; it never changes the exit status.
        Exit 0 = installed, 1 = refused or failed, 2 = usage error, 3 = a git upgrade was handed off (below).
        --replace-hooks-path: a global core.hooksPath is refused without it; with it the value is recorded
        verbatim, the directory is backed up as a tarball, and the setting is unset.
        --with-timer also installs and enables a systemd user timer that runs doctor weekly
        (output in the journal), or on macOS a LaunchAgent (output in doctor.log in the state
        directory); without it nothing is installed. Uninstall removes the timer. Refused on Windows,
        where docs/doctor.md has a Task Scheduler recipe.
        --auto-update (Linux, macOS and Windows) also installs and enables an hourly job of your own user
        that runs git-secret-guard update: a systemd user timer of its own on Linux (five minutes after
        boot, then every hour; output in the journal), a LaunchAgent of its own on macOS (every hour;
        output in update.log in the state directory), a Task Scheduler task on Windows (every hour while
        you are logged on; output in update.log of the state directory). On both, update.log keeps the
        runs, each line stamped with its UTC time, and one earlier file (update.log.1) once it passes
        1 MiB. It follows the git checkout
        install was run from; every install run from a checkout records it, and a later plain install
        keeps auto-update on. On Linux the timer runs only while you have a session unless linger is on
        (install prints the loginctl enable-linger command and does not run it). Refused before any
        change without systemctl (launchctl on macOS, schtasks on Windows), when your systemd user
        manager cannot be reached, on WSL without systemd, and when no checkout is known. Independent of
        --with-timer. Uninstall removes it.
        --upgrade-git lets install upgrade or rebuild git where its module can (RHEL, Rocky, AlmaLinux, CentOS,
        Fedora, Ubuntu, Debian, those inside WSL, Windows; macOS through Homebrew, as your user): it prints the
        plan with each privileged command, then runs it. In a terminal install asks first (default No); without a
        terminal the flag is the only way to say yes. Exit 3 = a module hands the upgrade off to finish outside
        install; nothing else changed. On Windows git-secret-guard.cmd runs the hand-off itself and then runs the
        command again; from Git Bash the printed PowerShell command does.
        --take-over-system-git (RPM systems) points the old package /usr/bin/git and its siblings at the new
        /usr/local build, keeps the originals, and makes dnf skip the git packages; undo with restore-system-git.
        On macOS it only reports that /usr/bin/git cannot be replaced (SIP), changes nothing, and install goes on;
        on any other system it is refused.
        SmartGit is set up by a plain install, with no flag and no question: when a SmartGit settings directory
        commits with a git older than 2.54, install points its Git Executable at the git in use (>= 2.54) and installs
        Git LFS for it when missing (not on Windows, which refuses with repair advice; SmartGit 26.1: macOS, Linux
        tarball or package, Linux Flatpak, Windows). It prints the plan, backs up preferences.yml with a manifest,
        edits only the executable lines, then checks a fake-token commit is blocked; any failure restores the backup.
        For the Flatpak it also adds a --user flatpak override, a wrapper running the host git and a
        smartgit.vmoptions line, each recorded first and undone exactly. That override removes the SmartGit sandbox,
        so it keeps its own yes: a question at a terminal, or --allow-smartgit-sandbox-removal; without either the
        Flatpak is refused. Git LFS is installed without a question only where it runs as your user at a terminal
        (brew on macOS); where it needs root (dnf, apt-get) or there is no terminal (also the unattended update),
        install names the command to run and leaves SmartGit as it is. A refusal (SmartGit running, a wizard not
        finished, a version not recorded, a file that is not of the recorded shape) is a printed notice with the
        manual steps, not a failed install; status and doctor keep reporting it. A Snap is only listed.
        --dont-configure-smartgit changes nothing of SmartGit and prints the hint. --configure-smartgit is still
        accepted and differs from a plain install in two ways: a refusal or a failure is exit status 1, and a
        missing Git LFS is installed as before (dnf or apt-get as root, brew also without a terminal).
        GitHub Desktop on Linux is linked by a plain install too (no flag, no question): its bundled git is older than
        2.54 and ignores the hook. install writes ${XDG_DATA_HOME:-~/.local/share}/git-secret-guard/desktop-hooks
        (a wrapper for every git hook but reference-transaction, whose repository hook does not run; the
        wrappers run the scan for pre-commit and commit-msg, then the repository's own hook) and a user launcher
        entry applications/github-desktop.desktop that starts Desktop with core.hooksPath set for it alone. It
        checks the result with Desktop's own git first; any failure removes the files of the link. A launcher
        file or hooks directory file that is not ours, an unreadable system launcher entry or a path that is not
        UTF-8 is a printed notice (the file is named and kept, nothing of the link is written), not a failed
        install. Restart Desktop from the menu afterwards; Desktop started any other way is not covered. On macOS
        and Windows nothing is linked; install, status and doctor only recommend updating Desktop when it is found.
        --dont-link-desktop-git writes no link (an existing link is still refreshed) and prints the note.
        --link-desktop-git is still accepted and differs from a plain install in three ways: a refusal is exit
        status 1 before any change, a failed self-check is exit status 1, and on macOS and Windows it is refused.
        Install says where the CLI is and whether its folder is on PATH. On macOS it adds one marked block to
        ~/.zprofile (zsh) or ~/.bash_profile (bash), the startup file of the account's login shell, and on Windows the
        folder to the user Path; on Linux no file is changed and the line to add is printed. Nothing is changed when the
        folder is already on PATH, or when the file is a link, not yours, or the shell is not zsh or bash (the line to
        add is printed). --dont-change-path leaves PATH alone for that run and prints the line. The unattended install
        of update never changes PATH. A change that fails is reported with the step to do by hand and does not fail
        install. uninstall takes out exactly what install added and names what the user changed.
        Install records the release signing key of its tree (lib/install/allowed_signers) and prints its fingerprint.
        From a checkout at a release tag vX.Y.Z it first checks that tag with that key (ssh-keygen, OpenSSH 8.2 or
        newer) and refuses an unsigned tag or one signed by another key before any change; anything else installs and
        says it is not a verified release. --signing-key-fingerprint refuses a tree whose key has another fingerprint
        (the README has the project's). update installs only tags signed by the recorded key; a failed check is a skip.
  install --system [--auto-update | --no-auto-update] [--tools-from DIR] [--signing-key-fingerprint SHA256:...]
                   [--trust-homebrew-owner ACCOUNT] [--git ROOT]
        Machine-wide install (Linux, and macOS with Homebrew Git, as root; Windows with Git for Windows installed for all users, as
        administrator: docs/system-install-windows.md has its paths and checks). Start it by the absolute, physical path
        of bin/git-secret-guard in a root-owned copy outside every account home; it starts over in a clean environment
        (env -i, a fixed PATH of root-owned folders) and refuses a source tree, folder or tool that is not root-owned,
        is writable by group or other, carries an ACL or is reached through a link. It checks the machine (a root-owned
        git >= 2.54, the system config git var GIT_CONFIG_SYSTEM names and its includes, the tools, the release key),
        publishes a generation under /opt/git-secret-guard/releases, checks it runs as an ordinary account, then writes
        the hook keys to the system config one at a time; it keeps the active and the previous generation, rolls back
        a run that did not finish, and says "already installed" when nothing would change.
        --tools-from DIR takes the scanner archives from a root-owned folder (it needs --system).
        --trust-homebrew-owner ACCOUNT (macOS) names the account that owns the Homebrew prefix: it can act as root
        through it. The first install --system needs it and records it; a changed owner refuses until it is given
        again. uninstall, status and doctor --system take it for one run. Refused on Linux.
        --git ROOT (Windows, with --system) names the Git for Windows folder and accepts the Git now installed there: an
        upgraded Git for Windows is refused until it is given.
        --auto-update (with --system) lets root install every release signed by the recorded key: it needs ssh-keygen,
        a release tag at HEAD signed by the tree's key and an https origin, makes the root-owned checkout
        /opt/git-secret-guard/checkout from that origin, records it and enables an hourly job of root (a systemd timer
        on Linux, a LaunchDaemon on macOS, a task of SYSTEM on Windows) that runs update --system. --no-auto-update (with --system) removes that job, the checkout and the auto-update
        records; the generation keeps scanning. Refused with --system: --with-timer, --upgrade-git,
        --take-over-system-git, --replace-hooks-path, --configure-smartgit, --allow-smartgit-sandbox-removal, --link-desktop-git. No effect: --dont-configure-smartgit,
        --dont-link-desktop-git, --dont-change-path.
        Its summary names the generation CLI and the account audit: doctor --system [--with-repos].
  uninstall [--remove-tools] [--keep-system-git]
        Remove what install added and restore the recorded core.hooksPath (SmartGit and the Desktop link are
        undone first), with the records in the state directory, the checkpoints of scan included. Says
        "nothing to do" and exits 0 when nothing is installed.
        --remove-tools also removes the scanners that install itself downloaded.
        Stops, changing nothing, while a system git takeover is active or half done; --keep-system-git lets it
        finish and prints the undo by hand.
  uninstall --system [--keep-system-git] [--trust-homebrew-owner ACCOUNT]
        --system (as root, on Windows as administrator) removes the machine-wide install: its keys in the system config, every
        generation and its private records, each only while unchanged. It first rolls back an unfinished install
        or finishes an unfinished uninstall. A managed key changed by hand refuses with nothing removed; a config
        it created goes only while empty. --remove-tools is implied. Accounts' own installs are not touched.
  restore-system-git
        Undo a system git takeover: puts the saved RPM files back (hash checked), removes the dnf excludepkgs entry
        and the backup directory. Needs no network. Says "nothing to restore" and exits 0 when there is no takeover.
  restore-smartgit
        Undo what install did to SmartGit: the Git Executable lines from the backup (only while they are
        still the ones this tool wrote), the filter.lfs.* settings that git lfs install added and, for the
        Flatpak, the recorded override, wrapper and smartgit.vmoptions line. Git LFS packages are kept.
        Says "nothing to restore" when SmartGit was never changed.
  unlink-desktop-git
        Undo the GitHub Desktop link install wrote: removes the launcher entry, the wrappers and the hooks directory, only files carrying
        the marker line (anything else is named and kept). Never touches Desktop's own files or /usr. Says "nothing to unlink"
        when there is nothing of ours. uninstall does the same.
  status
        Show the installed version, hook command, the git in use, tool versions and the recorded core.hooksPath, in the
        sections install, git, tools, clients, auto-update (ending with the release key and whether the installed
        release was verified) and llm-scan. Every line has a level: PROBLEM (exit 1), WARNING (look at
        it, no effect on the exit status), ok or info. The last line is "summary: N problems, M warnings".
        Exit 0 only when installed, the global config matches, git runs the hook (git hook list pre-commit and commit-msg), the
        first git on PATH is >= 2.54 and no line says MISMATCH or MISSING (tools, hook libraries, a system git takeover,
        the GitHub Desktop link, and a SmartGit settings directory while SmartGit itself is found).
        On a terminal with a UTF-8 locale the level is an icon instead of its word (red x, yellow triangle, green check,
        dim dot); doctor, the commit hook and the command outcome lines use the same icons. NO_COLOR (any value) turns
        them off, CLICOLOR_FORCE (any value) turns them on for a pipe, and TERM=dumb or a non-UTF-8 locale keeps plain text.
        Pipes, logs and the text of this help stay plain.
        An account the machine-wide install alone covers sees "installed: system generation <id>" and the checks of
        that generation; with a per-user install as well, one line says which hook command wins.
  status --system [--trust-homebrew-owner ACCOUNT]
        The machine-wide install: the git and system config it uses, git hook list pre-commit and commit-msg
        of the system scope, the class of the winning hook command (ours, another generation, foreign, missing), the
        generation and its tools. As root also the machine state, an unfinished run (pending recovery) and the
        release key; any other account gets one line "unavailable (needs root)" instead ("needs an administrator" on Windows).
        auto-update: as root the timer's job (enabled, active, next run), that its files are ours with no drop-in,
        the last update --system outcome (WARNING for a failure, a signature skip or no current or updated run for 7 days), the checkout,
        or "off"; a system config the state no longer matches is a PROBLEM (doctor --system prints the fix).
        Any other account sees the job row alone, at most info.
        As root it ends with the accounts of the last doctor --system (WARNING at most, never the exit status).
        Exit 0 = no PROBLEM, 1 = a PROBLEM, 2 = this account cannot read the system config.
  doctor [--roots DIR...]
        Coverage report: the machine (install, hook config, tools, core.hooksPath, old git)
        and every repository under the roots (default: your home directory, on macOS without ~/Library;
        at most 31 levels deep, node_modules and hidden directories below a root skipped; on Linux also network
        and FUSE mounts, and the folders listed in ~/.config/git-secret-guard/doctor-skip).
        Lists only the repositories with findings. Exit 0 = no PROBLEM, 1 = a PROBLEM, 2 = doctor error
        (a CLI startup failure exits 1 with no report).
        Changes nothing except its findings record (plus its lock and the state dir if missing),
        ${XDG_STATE_HOME:-~/.local/state}/git-secret-guard/findings
        (PROBLEMs only: the machine and every repository this run checked are replaced, other records are
        kept until their repository is proven gone).
        --with-repos needs --system.
  doctor --system [--with-repos] [--trust-homebrew-owner ACCOUNT]
        Root (Windows: administrator), machine-wide install: the machine baseline, then every account of
        getent passwd (macOS: the local directory; directory-service accounts make the audit incomplete; Windows: the local
        accounts and every profile) audited as itself (setpriv, on macOS sudo -u, on Windows a one-time task, an account
        without the right for it is incomplete; env -i, 120 seconds each): each git on the trusted PATH, where each hook key
        comes from and which command wins; --with-repos also the repositories under its home (not for a home of / or
        one the account does not own; on macOS not a network home nor the privacy-protected folders such as Desktop
        and Documents, each named as not searched). Exit 0 = every account complete,
        1 = a known gap, 2 = an account or the audit incomplete. Saves a private snapshot status --system reads.
        Then the auto-update rows of status --system, with the three git config lines that restore a drifted
        system config; they never change the exit status.
  doctor --account-report
        The calling account's own part of that audit, the same rows. Exit 0 = complete, 1 = a known gap,
        2 = incomplete. Not with --roots, --recheck or --with-repos.
  doctor --recheck
        Re-check only what the findings record holds (the machine and each recorded repository), no search.
        Prints what is still a PROBLEM, drops what was fixed or no longer exists (said on stderr), rewrites the record.
        A recorded repository in a folder doctor skips under your home is kept, not checked (said on stderr).
        No record or an empty one: prints nothing, exit 0. Exit 0 = nothing remains, 1 = a PROBLEM remains,
        2 = could not run (also an invalid record: run doctor to replace it). Takes no --roots.
  update
        One auto-update cycle, the command the timer of install --auto-update runs: the owner of the recorded
        checkout fetches origin and fast-forwards it to the newest released tag vX.Y.Z on origin/main, any
        other user only reads it; the install is then renewed from an export of that tag. Says "auto-update
        is off" (exit 0, nothing written) unless install --auto-update turned it on. Every other run writes its result to
        ${XDG_STATE_HOME:-~/.local/state}/git-secret-guard/update. Exit 0 = current, updated or skipped
        (a doubtful case changes nothing and records its reason), 1 = failed.
  update --system
        One machine auto-update cycle (Linux, and macOS with Homebrew Git, as root; Windows with Git for Windows installed for all users, as
        administrator or as the SYSTEM task; with the CLI of the live generation): under the machine lock it
        checks the checkout, fetches the recorded https origin, picks the newest tag signed by the recorded key and runs
        that release's install --system as a child. Says "auto-update is off" (exit 0, nothing written) unless
        install --system --auto-update turned it on; every other run writes its result as codes to
        /var/lib/git-secret-guard/update (macOS: /private/var/db/git-secret-guard/update; Windows: C:\ProgramData\git-secret-guard\update, its
        log update.log beside it). Exit 0 = current, updated or skipped, 1 = failed. Takes no other argument.
  llm-scan enable | disable | timeout <seconds> | cli <name>
        Settings of the LLM check that follows the two scanners, kept in ${XDG_STATE_HOME:-~/.local/state}/git-secret-guard/llm-scan.
        enable / disable switch it on or off for every repository (enable also forgets any engine cooldown;
        the next install turns a disable back on);
        timeout sets each per-commit LLM deadline, in seconds (lookup; the context scan; then building and every engine call), 10 to 600; cli names the engine adapter (only claude is registered).
        Each command rewrites that file under a lock and leaves the main state file alone. Exit 0 = saved, 1 = not saved
        (lock held, state directory not writable, file unclear: enable or disable repairs it) or an unregistered adapter,
        2 = usage error. One repository opts out with: git config --local gsg.llmScan false (until the next install)
  scan [<repo>] [--format text|json|sarif] [--dry-run] [--fresh] [--no-llm]
        Scan a whole repository (default: the current folder) with the installed scanners: every commit of every ref
        (added lines, message, author, committer, new file names), the staged changes and the unstaged and untracked
        files. HEAD's exemptions apply; what they hide is listed as suppressed with its entry. Each finding names the
        engine, rule, place, first commit, commits, refs and whether the work tree still holds it; values are masked
        (first 4 and last 2 characters, all * under 12). Writes nothing to the repository. --format json prints the
        versioned document of docs/audit.md, --format sarif a SARIF 2.1.0 log for code-scanning tools. Then an LLM pass sends what the scanners passed to the LLM of the
        commit check (the first run shows what is sent and sends nothing; a rerun resumes from its checkpoint).
        --dry-run sends nothing and estimates the pass; --fresh checks every chunk again; --no-llm skips the pass
        (a usage error with --dry-run or --fresh). Exit 0 = complete, no finding; 1 = complete, findings;
        2 = usage error; 3 = incomplete (a gap such as a shallow clone, grafts or a missing Git LFS object, an invalid
        .secret-scan-ignore, an engine that did not run, or an LLM pass that did not run or did not check every
        chunk; the findings found are still listed); 130 (Ctrl-C), 129 or 143 = interrupted, nothing is printed on stdout.
  version (also --version)
        Print the package version.
  help (also --help, -h)
        Print this text.

A missing or unknown command, an unknown option, or an argument a command does not take, prints this text on stderr and exits 2.
