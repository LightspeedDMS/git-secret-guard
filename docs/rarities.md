# Rarities

Known oddities that few real users can hit. Each one is written down here instead of being filed as an issue: what it is, why
it is rare, what happens when it is hit, and a possible fix. Likely or plausible problems are fixed or filed, not listed here.

## Windows: a state dir over 231 characters with long paths on

- **What.** On Windows, install does not run programs from a state dir longer than 231 characters resolved: it stages in `TMPDIR`
  with a note ([which folder](install.md#what-install-does)). The limit comes from System32 `tar.exe`, measured with Windows
  long paths off. With long paths on, `tar.exe` might work there, so the fallback might not be needed. That was not probed, and
  install does not read the `LongPathsEnabled` setting.
- **Why rare.** The default state dir, `C:/Users/<name>/.local/state/git-secret-guard`, is far shorter. Only a deliberately deep
  `XDG_STATE_HOME` gets there.
- **If hit.** A note, then staging in `TMPDIR`, as install did before #101. The install still works.
- **Possible fix.** Run a real `tar.exe` extraction in the folder instead of comparing lengths.

## Windows: the 231-character limit also applies to a jq-only install

- **What.** The limit is checked for every install, also one where only jq is new. jq is copied, not extracted by `tar.exe`, so
  it would work in a longer state dir.
- **Why rare.** It needs a state dir over 231 characters and an install that needs jq alone.
- **If hit.** The same note and `TMPDIR` fallback as above. The install still works.
- **Possible fix.** Check the limit only when a tarball is extracted.

## Windows: a path with characters outside the system code page

- **What.** Git for Windows `curl` and System32 `tar.exe` take their path arguments through the Windows ANSI code page. A
  character outside it arrives as `?` or a best-fit letter, and the download fails with curl exit 23. Install never stages in a
  state dir with any non-ASCII character: it takes `TMPDIR` with a note. `TMPDIR` is not checked this way. So when `TMPDIR` holds
  such a character too, the download still fails, as it did before #101.
- **Why rare.** Common user names work. Accented letters (code page 1252), Cyrillic (1251) or Han (936) are in the code page of
  a Windows set up for that language, and they reach the programs intact. A character fails only when it is outside the machine's
  code page: an `XDG_STATE_HOME` or `TMPDIR` set by hand to such a folder, or a user name in another script than the system
  language (a Han user name on a Windows set to English, for example). The probe:
  [maintainer notes](install.md#maintainer-notes-git-upgrade), "Folders install runs programs from".
- **If hit.** With such a state dir and an ASCII `TMPDIR`: a note and the install works. With such a `TMPDIR`: install refuses at
  the first download (`curl exit 23`), nothing changed. Set `TMPDIR` or `XDG_STATE_HOME` to an ASCII folder. A state dir with
  characters the code page does have gets the same fallback: [the next entry](#windows-an-accented-state-dir-falls-back-to-a-tmpdir-that-cannot-run-programs).
- **Possible fix.** Pass short 8.3 names (`cygpath -s`) to `curl` and `tar.exe`, where the volume keeps them.

## Windows: an accented state dir falls back to a TMPDIR that cannot run programs

- **What.** The non-ASCII rule above is broader than the tools need: a character inside the code page (an accented letter on
  code page 1252) reaches `curl` and `tar.exe` intact, yet such a state dir also gets the note and the `TMPDIR` fallback. When
  `TMPDIR` cannot run programs (an execute deny or an AppLocker rule on the temp folder, the setup of #101), the program check
  there fails (exit 126) and install stops before the download, although the state dir would have worked (#118).
- **Why rare.** It needs two uncommon settings at once: an accented user name or a hand-set `XDG_STATE_HOME`, and a temp folder
  where programs cannot run. With an executable `TMPDIR`, the default, the same install works.
- **If hit.** Install announces the fallback and returns 1 before the download. Set `XDG_STATE_HOME` to an ASCII folder where
  programs run, or point `TMPDIR` at one.
- **Possible fix.** Decide by what the native tools can do, not by ASCII: run a real `curl --output` and `tar.exe -C` in the
  candidate state dir (or check that every character maps through the ANSI code page) and stage there when they work; the note
  then names the capability that failed.

## Windows: `cygpath` under `LC_ALL=C` drops such characters

- **What.** Under `LC_ALL=C`, Git for Windows `cygpath -m -l` leaves a Han character out of its output (probed). A non-ASCII
  state dir is refused before any comparison (the check also reads the path as given), but the comparison of an ASCII state dir
  with `TMPDIR` and `/tmp` uses that output: a non-ASCII `TMPDIR` whose shortened form equals the state dir, or a folder above
  it, reads as a match.
- **Why rare.** Git Bash sets `LANG` to a UTF-8 locale. It needs `LC_ALL=C` set by hand and a `TMPDIR` whose name, without its
  non-ASCII characters, is the state dir's path.
- **If hit.** A state dir is wrongly called "inside the temp folder": a note, and the step runs in `TMPDIR`.
- **Possible fix.** Run `cygpath` with a UTF-8 `LC_ALL` in `gsg_exec_where`.

## Windows: staging folders inherit the NTFS permissions of their parent

- **What.** On Windows the per-run staging folder is made under `umask 077`, but NTFS ignores the POSIX mode: the folder takes
  the inheritable permissions of its parent, as the `mktemp -d` folder did before #101. Under a parent that grants another local
  account write access by inheritance, that account could change the staged files before they run.
- **Why rare.** The default parents (`C:/Users/<name>/.local/state`, `C:/Users/<name>/AppData/Local/Temp`) are private to the
  user. It needs a `TMPDIR` or `XDG_STATE_HOME` set by hand to a shared folder with an inheritable write grant.
- **If hit.** Another local account with write access there could swap a staged scanner between its download check and its run.
- **Possible fix.** Keep `TMPDIR` and `XDG_STATE_HOME` private; install could check the folder's effective ACL (`icacls`) before
  running staged files.

## Windows: uninstall while the hourly update task is running

- **What.** `schtasks_uninstall` (`lib/platform/schtasks.sh`) deletes the auto-update task with `schtasks /Delete /F`, which
  removes the task but does not end an instance already running. An update the task started just before uninstall can reach the
  update lock and write its record (`skipped/locked`, for example) after uninstall removed the state, so the state dir is left
  behind although uninstall said it removed the state (#117). Found by reading the code, not reproduced on Windows; the macOS
  LaunchAgent path (`lib/platform/launchd.sh`) was not checked.
- **Why rare.** The task runs once an hour and an update run takes seconds; uninstall must start inside that window, on a
  machine with auto-update on.
- **If hit.** A leftover state dir holding one update record. Nothing runs from it any more (the task and the wrapper are gone).
  Run uninstall again, or remove the state dir by hand.
- **Possible fix.** Before the record and the state are removed, end the running instance (`schtasks /End`), then wait, with a
  bound, for the update lock's holder to exit, as #104 does for the systemd service with `systemctl --user stop`; add a race test
  like `test_uninstall_stops_a_service_run_the_timer_just_started`.

## macOS: a staged name contains invalid UTF-8 bytes

- **What.** Git can store a path with invalid UTF-8 in a tree. The LLM payload's offline context uses the staged name for the
  scanner input file, and APFS can refuse to create that file. See [LLM payload preparation](scan.md#maintainer-notes).
- **Why rare.** The bytes cannot be staged from a regular file on the affected volume. The tree has to come from another
  filesystem or be made directly with Git plumbing.
- **If hit.** On macOS the payload withholds context for the path before opening a scope file. Its added rows are still sent.

## Doctor: a failed config comparison silences the hook's reminder

- **What.** Before a `--recheck`, doctor compares the current global git config selection (`GIT_CONFIG_GLOBAL`) with the one
  install recorded ([the findings record](doctor.md#the-findings-record-and---recheck)). Any failure inside that comparison (a
  `cygpath` failure on Windows, for example) counts as "a different selection": the recheck exits 0 and the hook prints no
  coverage reminder for that commit.
- **Why rare.** The comparison is a settings read and one path conversion; neither fails on a working install.
- **If hit.** No coverage reminder for that commit. The scan itself is unaffected, and a full `git-secret-guard doctor` still
  prints the report.
- **Possible fix.** Give "could not compare" its own status in `doctor_rec_config_matches` and let the recheck exit 2.

## Install with a relative `GIT_CONFIG_GLOBAL`

- **What.** Install records `GIT_CONFIG_GLOBAL` as given. Doctor shares findings only under an absolute selection, so after an
  install run with a relative value, rechecks never run and full runs never update the shared findings record.
- **Why rare.** Git resolves a relative `GIT_CONFIG_GLOBAL` against each command's working directory, so such a setup already
  points different repositories at different files; `install --auto-update` refuses it.
- **If hit.** No coverage reminder. A full doctor run prints its report and a note that the shared findings were not updated.
- **Possible fix.** Refuse a relative `GIT_CONFIG_GLOBAL` in every install, as the auto-update setup does.

## Doctor: a staging folder left by a killed run

- **What.** Doctor stages its git wrapper in a `gsg-doctor.<hex>` folder inside an existing state dir (else in `TMPDIR`) and removes it on exit, HUP,
  INT and TERM. A `SIGKILL` or a power loss during the run leaves the folder behind.
- **Why rare.** It needs doctor to be killed without a signal it can catch while it runs.
- **If hit.** An empty or one-file folder stays in the state dir; nothing reads it. Remove it by hand.
- **Possible fix.** Let install's cleanup remove `gsg-doctor.*` folders older than a day.

## Betterleaks: another error that starts like a config refusal

- **What.** The hook skips a HEAD `.gitleaks.toml` when betterleaks' first error line starts with `unable to load config`
  ([how](exemptions.md)). It accepts that wording on an `ERR` or an `FTL` line with any failing exit status other than a timeout,
  so an unrelated betterleaks error worded that way would also take the skip path.
- **Why rare.** The pinned betterleaks prints that wording only for a config it refuses (`FTL`, exit status 1), and no file a
  commit stages can make it print a different first error.
- **If hit.** The warning is printed and the commit is scanned as for a refused config: betterleaks' built-in rules and ours,
  without the repository's `.gitleaks.toml` (neither its exemptions nor the detectors it defines) and `.gitleaksignore`;
  `.secret-scan-ignore` still applies ([what runs](exemptions.md#the-repositorys-own-betterleaks-configuration)).
- **Possible fix.** Require exit status 1 and the exact `FTL unable to load config, err:` prefix, and test that a lookalike blocks.

## A checkout with no git at all, with `--upgrade-git`

- **What.** `install --upgrade-git` run from a clone (a folder with `.git`) on a machine with no git on `PATH`. The release-tag
  check needs a git and runs before the git upgrade offers ([signed releases](auto-update.md#signed-releases)), so install
  refuses with the missing-git hint, and that hint itself suggests `install --upgrade-git`, the flag already given.
- **Why rare.** A folder with `.git` normally comes from a git: the one-line installer clones with git. A tag export (no `.git`)
  is not affected, and neither is an old git, which is checked first and then upgraded.
- **If hit.** Exit 1 before any change. Install any git (an old one is enough), then run `install --upgrade-git` again.
- **Possible fix.** Name this case in the hint, for example "the release check needs a git first; install any git, then run
  install --upgrade-git".

## Linux without linger: the update timer runs when a login starts the user manager

- **What.** Without linger, the systemd user manager starts at a login when no other session of the user keeps it running.
  When more than five minutes have passed since boot, the auto-update timer's `OnBootSec=5min` has passed by then, so its run
  starts at once. An `update` or `uninstall` typed in the first seconds after that login finds the
  update lock taken: `update` says `skipped (locked)` (exit 0), and uninstall says `uninstall changed nothing: it did not get
  the update lock ...; run git-secret-guard uninstall again once no other run is active` (exit 1, nothing changed).
- **Why rare.** It needs auto-update on, no linger, no other session of the user open, more than five minutes since boot,
  and the command typed within the few seconds an update run takes after logging in. Seen twice in the 1.6.0 pre-release QA, each time right after an SSH login.
- **If hit.** Nothing is lost. Run the command again a few seconds later.
- **Possible fix.** Uninstall never waits for the update lock (`uninstall_run`) and stops the service only once it holds the
  lock. It could wait, with a bound, when the holder is the timer's own service run, or the timer could get
  `RandomizedDelaySec` so its first run does not start at the login itself.

## One-line installer after a refused release tag

- **What.** When the newest tag of the release remote is unsigned or signed by a key that is not the recorded one, install
  refuses (`... is not signed by the release key ...; install refused, nothing was changed`). The one-liner then says
  `install stopped with exit 1 (the reason is above); once you have read it, run: <clone>/bin/git-secret-guard install`, and
  that command refuses the same way. Its clone stays at the refused tag, and the installed copy stays at the previous release.
- **Why rare.** It needs a bad tag on the release remote (a mistake in a release, or an attacker who can push tags there).
  Auto-update refuses the same tag on its own, so only a person who runs the one-liner meets it.
- **If hit.** Nothing unsigned is installed. Wait for the next signed release, then run the one-liner again.
- **Possible fix.** When install's refusal is a release-tag check, have the one-liner say so and not suggest a rerun.

## Windows: a pack warning during a clone over dumb HTTP

- **What.** On Windows, a bootstrap clone from a dumb-HTTP git server made Git for Windows warn once:
  `unable to unlink ... tmp_pack_*.idx: Invalid argument`.
- **Why rare.** Seen only on a private test transport (a dumb-HTTP server through an SSH tunnel). The release remote is served
  over smart HTTP, which does not take that path.
- **If hit.** A warning only. The clone and the install succeed.
- **Possible fix.** None in this project; it is Git for Windows' own temp file handling. Test over smart HTTP.

## LLM answer checker: a literal in a quoted new name

- **What.** A `:paths` allow literal containing a backslash, double quote or invalid UTF-8 never drops a finding. The
  checker compares the literal with the Git-quoted name sent on the wire, where those bytes are escaped.
- **Why rare.** It takes both a new name with those bytes and an allow literal containing them.
- **If hit.** The checker errs toward reporting. The literal filter leaves the finding in place.
- **Possible fix.** Compare against the decoded name for this filter after verifying the citation against the wire row.

## LLM answer checker: a control character in a model value

- **What.** The wire text keeps U+0080–U+009F. A model value containing one of them makes the answer invalid. A tab no
  longer does: the checker accepts it like the wire text (#155).
- **Why rare.** The model has to include the character in the reported value itself.
- **If hit.** The checker errs toward blocking. The commit is blocked as an invalid answer even when the value occurs in
  the cited row.
- **Possible fix.** Align the wire encoding and the answer check for these characters, as #155 did for the tab.

## Windows: a child left by an LLM CLI wrapper that exits early

- **What.** The LLM scan's runner stops each job's whole process tree after the job ends. On Windows there are no process
  groups: a CLI wrapper that starts a background child and exits leaves that child outside the tree the stop walks, so it keeps
  running (seen on the Windows test machine, `test_a_wrapper_that_exits_early_leaves_no_child_behind`). Linux and macOS stop it
  through the job's process group.
- **Why rare.** The supported installs do not do this: the native `claude.exe` starts only `ps`, and a `.cmd` shim waits for
  the program it starts. It needs a hand-written wrapper that backgrounds a child.
- **If hit.** The scan result is unaffected (the job's output is complete when it ends). The leftover child runs until it exits
  by itself.
- **Possible fix.** A Windows job object around each job, which bash cannot create without a helper program.

## LLM CLI: a wrapper that exits early with a child holding its output

- **What.** The runner captures the CLI's stdout and stderr through pipes, and a job ends only when every writer of those pipes
  has closed them. A CLI wrapper that prints a complete answer and exits while a background child still holds stdout or stderr
  keeps the job open until its deadline: the chunk ends as `unavailable timeout`, and the child is stopped with the job's group
  on Linux and macOS (seen in review on Linux); on Windows it can escape the stop
  ([Windows: a child left by an LLM CLI wrapper that exits early](#windows-a-child-left-by-an-llm-cli-wrapper-that-exits-early)). The same wrapper with the child's streams redirected ends at once as `valid`.
- **Why rare.** The supported installs do not do this: the native `claude` and `claude.exe` and the `.cmd` shim leave no child
  on those streams. It needs a hand-written wrapper that backgrounds a helper without redirecting its output.
- **If hit.** The chunk is unavailable, never a pass, and the scan reports it like any other timeout. Redirect the helper's
  streams in the wrapper (`helper >/dev/null 2>&1 &`).
- **Possible fix.** Observe the CLI's own exit apart from the end of its output, and keep what was captured during a bounded
  cleanup of the leftover writers.

## Windows: an LLM job stopped within its first second

- **What.** On Windows the runner stops a job by walking its process tree once (no process groups). A job's tree takes about a
  second to form (each fork of the launcher, its pipeline and the CLI's bash is slow under Cygwin). A stop in that window misses
  the processes forked after the walk; they keep running with the job folder as their cwd (seen on the Windows test machine,
  `test_a_failing_poll_sleep_stops_the_job_as_unavailable_local`, whose `sleep` fails on the first tick). Linux and macOS stop
  them through the job's process group.
- **Why rare.** The hook holds the launcher until the worker records its PID. The remaining window begins when the worker
  releases it. A failing poll `sleep` or a stop before the tree settles can still fall in that window. A normal deadline stop
  occurs after the tree has formed.
- **If hit.** The job's line is still right (`unavailable local` or `unavailable timeout`). The leftover processes run until the
  CLI exits by itself, and the job folder stays busy until then.
- **Possible fix.** The caller dispatches no chunk with less than about 2 s left; or a Windows job object around each job.

## Windows: an interrupted scan can leave its work dir

- **What.** On Windows an interrupted commit (Ctrl-C, a closed terminal, TERM) stops the scan by walking the process tree once,
  from the supervisor and from the worker's cleanup (no process groups). A process started or exec'd while the scanners are still
  starting can escape that walk. Two outcomes were seen on the Windows test machine. A survivor can keep a handle in the work dir
  (the betterleaks branch runs with the scan tree as its cwd): both removal attempts fail and the hook prints its
  `could not remove the temporary scan directory ... delete it by hand` line. Or the folder stays and nothing is printed; a 19 s
  stop points to the worker being force-killed after the supervisor's 15 s grace, before its cleanup. Linux and macOS stop
  process groups.
- **Why rare.** It needs an interrupt on Windows in the sub-second window while a scanner starts: 2 in about 100 deliberately
  timed or loaded tries on the Windows test machine, and 1 failure of
  `test_windows_only_an_interrupted_scan_leaves_no_native_process_and_no_work_dir` in about 150 Windows CI suite runs.
- **If hit.** The commit is blocked either way, never made. A folder `git-secret-guard.XXXXXXXX` holding a copy of the staged
  added lines stays in the hook's temp base: `TMPDIR` when it lies inside your home folder, else `%USERPROFILE%\.tmp`
  (`$HOME/.tmp`; Git for Windows sets `TMPDIR=/tmp`, so usually this one). It is readable only through your profile's
  permissions. Delete it by hand once no scanner is running.
- **Possible fix.** Repeat the tree stop until a walk finds no descendant, also stop any process whose command line names the
  work dir, then retry the removal within the worker grace; or a Windows job object around the scan, which bash cannot create
  without a helper program.

## A kill during an LLM check settings save leaves a lock folder or a temp file

- **What.** `git-secret-guard llm-scan ...` and the hook's notice claim save the settings under a `mkdir` lock (`llm-scan.lock` in the state dir) and a temp file
  (`llm-scan.tmp.*`, `llm-scan.last.tmp.*`). A signal that lands between the `mkdir` and the moment the process notes it holds the lock, or a KILL at any point,
  leaves the folder or the temp file behind. Uninstall removes only `llm-scan` and `llm-scan.last`: a name alone does not prove a folder or file ours or idle.
- **Why rare.** The save takes milliseconds, and the window between `mkdir` and the held flag is a few instructions.
- **If hit.** Later saves exit 1 with the lock held until the folder is removed; the check itself keeps running with the settings as they were. A leftover temp file does no harm.
- **Possible fix.** Remove `llm-scan.lock` (a folder) and any `llm-scan*.tmp.*` from the state dir by hand when no `git-secret-guard` process is running.

## An unwritable state folder is reported as a held LLM check lock

- **What.** The lock is a `mkdir` of `llm-scan.lock`, and any failed `mkdir` counts as a held lock. In a state folder the user cannot write, `git-secret-guard llm-scan ...`
  waits the whole lock bound (about 5 s), exits 1 with "not saved" and names `llm-scan.lock` as held, though no such folder exists.
- **Why rare.** The state folder is the user's own and install creates it writable; it takes a manual `chmod` or a read-only mount.
- **If hit.** Nothing is saved and the exit status is right; only the cause named is wrong. A hook write under the same lock waits the same bound.
- **Possible fix.** Make the state folder writable again. In code: when `mkdir` fails and no lock folder exists, report "cannot write in" at once instead of waiting.

## A hand-edited LLM check settings file read while it is being written

- **What.** The reader takes one bounded snapshot of `llm-scan` (at most 13,065 bytes, counted as bytes, one open) and validates and parses that snapshot. A NUL byte,
  a size at the bound or an unreadable file is reported as unclear. Our own saves rename a finished temp file over it, so only an editor writing the file in place can
  be caught half-written: the snapshot then holds a prefix of the new text.
- **Why rare.** It needs an in-place hand edit that overlaps a commit by milliseconds.
- **If hit.** A prefix that is valid by itself is used for that one commit; a cut line or a missing `=` is unclear, so the commit shows the WARNING that names
  `git-secret-guard llm-scan enable` or `disable` and nothing is sent. The next commit reads the finished file.
- **Possible fix.** None needed; save through the CLI, or an editor that writes a temp file and renames it.

## LLM deadline: a forward clock jump

- **What.** The hook and CLI runner share Bash's `$SECONDS` for the per-commit deadline. A forward wall-clock adjustment
  during the step can make it expire early.
- **Why rare.** It takes a clock jump large enough to use up the remaining budget while the LLM step is active.
- **If hit.** The hook warns that work was unscanned and passes unless a finished chunk already produced a blocking verdict.
  See [LLM orchestrator](llm-scan.md#orchestrator).
- **Possible fix.** Use a monotonic time source shared by the hook and runner on every supported platform.

## Claude Code: another invalid request matches the credit-balance error

- **What.** The observed HTTP 400 credit-balance response uses engine fields also available to other invalid-request errors.
  The adapter maps that field combination to quota and leaves the response text private.
- **Why rare.** The adapter uses fixed request options and schema. A separate failure must produce the same HTTP status,
  error type and terminal reason.
- **If hit.** The hook warns that the usage limit was reached and applies the quota cooldown.
  See [engine health](llm-scan.md#engine-health-limits-outages-expired-login).
- **Possible fix.** Match a dedicated engine-written credit-balance code if Claude Code exposes one.

## Claude Code: a plan usage limit reads as a rate limit

- **What.** Claude Code reports a usage limit of the plan and a short-term rate limit with the same engine-written fields
  (HTTP 429, `rate_limit_error`, terminal reason `api_error`, empty stderr); only the model-facing `result` text differs, and
  the adapter never reads it. Both map to `rate-limit`. This was observed with a local stand-in API; a real plan-limit
  envelope was not seen.
- **Why rare.** It takes a plan whose usage limit runs out during commits; most commits never reach it.
- **If hit.** The WARNING says `rate limited` and the 5-minute cooldown applies instead of the 30-minute quota cooldown, so the
  hook tries again every 5 minutes until the limit resets. The commit itself is unaffected.
  See [engine health](llm-scan.md#engine-health-limits-outages-expired-login).
- **Possible fix.** Map a dedicated engine-written field to `quota` if Claude Code adds one.

## An installed LLM asset is missing or unreadable

- **What.** The hook checks that shipped LLM assets are readable before it reads the LLM settings or repository opt-out.
- **Why rare.** Install copies the assets with the rest of the hook. A missing or unreadable asset indicates a damaged share.
- **If hit.** The hook blocks the commit even if LLM scanning is off or the repository has opted out.
- **Possible fix.** Run `git-secret-guard doctor` to diagnose the share and reinstall to restore the shipped files.

## LLM locator: an inaccessible PATH directory

- **What.** An absolute PATH entry that exists but cannot be entered stops the locator before later candidates are tried.
- **Why rare.** Interactive sessions normally contain directories the current user can enter, even when the directory is empty.
- **If hit.** The LLM check reports the locator's refusal. Remove the inaccessible directory from PATH or correct its permissions.
- **Possible fix.** Skip an inaccessible directory and keep walking PATH, at the cost of a candidate the locator never judged.

## LLM locator: a host without the fixed system utilities

- **What.** The locator reads ownership and mode bits with `/bin/ls` on Linux and macOS, and follows a link with
  `/usr/bin/readlink` on every platform. It never takes them from PATH, which a candidate's folder could plant. A host
  without these paths, such as some NixOS setups, refuses a CLI even when equivalent utilities are on PATH.
- **Why rare.** Every mainstream Linux distribution, macOS and Git for Windows ship both paths.
- **If hit.** The LLM check warns with the locator's refusal and skips dispatch; the pattern scan is unaffected.
- **Possible fix.** A fixed list of further trusted system paths per platform, such as `/run/current-system/sw/bin`.

## LLM locator: Linux ACLs are not inspected

- **What.** The locator checks ownership and Unix mode bits. It does not inspect ACL entries separately, so an ACL that
  lets another user write the CLI or its folder is not refused.
- **Why rare.** The supported install forms put the CLI in a folder owned by the user or by root without extra ACL entries.
- **If hit.** A CLI another user can replace is run. Keep the CLI and its folders under permissions you or the system
  administrator control.
- **Possible fix.** Read the ACL with `getfacl` from a fixed path and refuse any entry granting write to another user.

## LLM locator: Apple Silicon Homebrew layout not exercised

- **What.** The descriptor includes `/opt/homebrew/bin`. The locator's ownership and mode checks for that installation
  layout were not exercised on an Apple Silicon machine in the original locator tests.
- **Why rare.** The checks are the same as for `/usr/local/bin`, exercised on an Intel Mac; only the folder differs.
- **If hit.** A Homebrew folder with unusual ownership or group-write bits is refused with the locator's reason, never run.
- **Possible fix.** Run the locator tests on an Apple Silicon machine.

## JDBC: a credential under an unusual property name

- **What.** A trufflehog `JDBC` match counts as credential-free when it is a plain `host[:port][/db]` URL whose property names hold
  none of `user`, `pass`, `pwd`, `secret`, `token`, `key`, `cred`, `auth`, `login` ([Credential rules](scan.md#credential-rules), #151).
  A driver property with another name that carries a secret value is dropped with it.
- **Why rare.** JDBC drivers name their credential properties with those words (`user`, `password`, `pwd`, `sslpassword`,
  `accessToken`, `apiKey`, `authenticationScheme`); a secret under another name is not a driver convention.
- **If hit.** The trufflehog row is not shown; betterleaks' verdict on the same line is unchanged.
- **Possible fix.** Add the property name to the word list in `GSG_TRUFFLEHOG_JQ_NO_CREDENTIAL`.

## An LLM block before the late TruffleHog prints the deferred pass line

- **What.** With TruffleHog [left to `commit-msg`](scan.md#trufflehog-at-commit-msg), an LLM block that comes before its late scan
  (a bad HEAD `.sensitive-info-allow`, for example) prints `(betterleaks X; trufflehog Y at commit-msg)`, although the blocked commit
  never reaches `commit-msg` and TruffleHog never runs (#161).
- **Why rare.** It needs the LLM check on (a CLI is not needed: these checks run before the CLI lookup) and a bad HEAD
  `.sensitive-info-allow` or an internal failure in the steps before dispatch.
- **If hit.** The commit is blocked; only the pass line names a scan that did not happen.
- **Possible fix.** Print the plain tool list, or none, when the LLM step blocks before `trufflehog_before_dispatch`.

## A client that runs pre-commit itself and commits with --no-verify skips TruffleHog

- **What.** A Git client that runs the `pre-commit` hook on its own and then commits with `--no-verify` never runs `commit-msg`, so
  TruffleHog [left to `commit-msg`](scan.md#trufflehog-at-commit-msg) does not scan the added lines, as that client already skipped
  our message and identity scans (#161). Betterleaks still runs at `pre-commit`.
- **Why rare.** Git runs both events itself; such a client must bypass `commit-msg` on purpose, and `git hook list` still lists our hook.
- **If hit.** Only Betterleaks judges the added lines.
- **Possible fix.** A setting that keeps TruffleHog at `pre-commit` for such clients.

## A release record with one huge line keeps status and doctor busy

- **What.** The reader of `<state dir>/release` (#128) bounds the number of lines, not the length of one, like the readers of the
  state, findings and `reenabled` records. A 50 MB one-line record kept `status` busy for minutes before it would call it not valid.
- **Why rare.** Only someone who can write your own state dir (mode 700) can plant it; install writes a few short lines.
- **If hit.** `status` and `doctor` are slow; nothing is trusted or changed. Remove the file, or run `install`.
- **Possible fix.** Refuse a record over a few KiB by its size before reading it, in all four readers.

## A release record with a C1 control under LC_ALL=C

- **What.** The release record reader refuses control characters with `[[:cntrl:]]`. Under `LC_ALL=C` the UTF-8 form of a C1
  control (U+0080 to U+009F, such as CSI) is two ordinary bytes to bash, passes, and reaches the terminal in the verdict line.
  Under a UTF-8 locale it is refused.
- **Why rare.** It needs a hand-written record in your own state dir (mode 700), as above.
- **If hit.** A terminal may act on the control sequence in `status` or `doctor` output.
- **Possible fix.** Accept only printable ASCII in the record's values.

## The update verdict after a KILL that left the state ahead of the share

- **What.** An update's child install records `verified at update` for an updater of 1.6.0 to 1.9.0, which name no checked tag,
  judging the updater by the state's `version`. A `KILL` of an install after it wrote the state and before it moved the new share
  in leaves the state ahead of the share; with a share of 1.5.1 or older and a state of 1.6.0 to 1.9.0, the next update (by
  the old updater, which checks nothing) is recorded as verified.
- **Why rare.** It needs that `KILL` window during an install from 1.5.1 or older to 1.6.0 to 1.9.0, then an update before any
  other install. Updaters after 1.9.0 name the tag they checked and are never judged by version.
- **If hit.** `status` says `verified at update` for one release that was not checked; the next release is checked with the record.
- **Possible fix.** None planned: the window closes as installs move past 1.9.0.

## `scan`: a built-in Betterleaks path rule anchored at the start of the path

- **What.** Without HEAD Betterleaks files, [`scan`](audit.md) runs Betterleaks once over all commits, each file under a per-commit
  folder (`u<k>/<path>`). A built-in path allowlist written as `^dir/...` does not match there, so `scan` can report a value the hook
  would let through.
- **Why rare.** The built-in path allowlists match at any depth (`(?:^|/)`); HEAD files run per layer with the real paths.
- **If hit.** One more finding than the hook gives, never one fewer.
- **Possible fix.** Run the layered layout for every repository, at the cost of one Betterleaks run per layer.

## `scan`: a path that is a file in one commit and a folder in another

- **What.** `scan` matches `.secret-scan-ignore` patterns with `git ls-files` over one index of every scanned path. A path that is a
  file in one commit and a folder in another cannot be in one index, so it is never excluded.
- **Why rare.** A file replaced by a folder of the same name (or the reverse), under an ignore pattern.
- **If hit.** Findings the hook would exclude are reported, never fewer.
- **Possible fix.** One probe index per conflicting path.

## `scan`: a value past the first 32 MiB of a work-tree file

- **What.** `in work tree` reads each work-tree file up to 32 MiB (`AUDIT_WORKTREE_READ_MAX`), and up to its first NUL byte.
- **Why rare.** A text file over 32 MiB, or a file with a NUL byte before the line, that holds a flagged value.
- **If hit.** `in work tree: no` (`false`) although the file holds the value; the finding itself is reported.
- **Possible fix.** Search the file with `grep -F` instead of reading it into the shell.

## `scan`: a `.gitleaksignore` fingerprint for a message or a file name

- **What.** The hook scans the message as `COMMIT_EDITMSG` and new names in its own path list, so a fingerprint written for one of
  those does not match the names `scan` uses (`m<k>`, `p<k>`).
- **Why rare.** Fingerprints are written for files; a message or a name finding is usually fixed, not fingerprinted.
- **If hit.** `scan` reports it as a finding, never fewer.
- **Possible fix.** Scan messages and names under the hook's names, one Betterleaks run per commit.

## `scan`: a clean filter set in `.git/info/attributes`

- **What.** The work-tree snapshot is a private `git add -A` with an empty attribute source, which does not switch off `$GIT_DIR/info/attributes`; a clean filter named there and defined in the repository's config runs.
- **Why rare.** It needs a filter configured by hand in both places; it is the owner's own program, which `git add` would run too.
- **If hit.** The filter runs once over the work tree; the scan reads what it produced.
- **Possible fix.** Pass `-c filter.<name>.clean=` for each filter git lists, or an empty `core.attributesFile` plus a private info dir.

## `scan`: a value in a file name shown unmasked in a path

- **What.** `scan` masks a flagged value inside a shown path by its literal text; a name holding a control character, or one where TruffleHog's `Raw` differs from the name's text, keeps the value; LFS gap texts name paths unmasked.
- **Why rare.** A secret as a file name is uncommon, and one with a control character or a decoded form even more so.
- **If hit.** Part of the value can appear in the shown path or a gap text.
- **Possible fix.** Show such a path fully masked when the value is not found in it literally.

## `scan`: a fingerprint that mutes a match opening with the previous newline is not named

- **What.** Betterleaks 1.9.0 numbers a match that opens with the newline before it (our `*-bare` rules) by the previous line, and so
  does its fingerprint (`file:rule:N-1`). `scan` reports such a finding on its own line N ([#179](audit.md#maintainer-notes)), so when
  HEAD's `.gitleaksignore` mutes it, the lookup of the entry that hid it (`file:rule:N`) finds none.
- **Why rare.** A `*-bare` match below another line is common; a `.gitleaksignore` entry for exactly that match is not.
- **If hit.** The entry is still suppressed; `suppressed_by` reads `allowlist` (with a HEAD `.gitleaks.toml`) or `other` instead of
  `gitleaksignore` with the fingerprint's line.
- **Possible fix.** Keep Betterleaks' own start line beside the reported one and look the fingerprint up with it.

## `scan` or the hook running longer than an hour

- **What.** The supervisor (`proc_supervise` in `lib/core/proc.sh`) polls its worker for at most `GSG_PROC_SUPERVISE_MAX_TICKS`
  ticks (about an hour), then falls back to a blocking `wait`. There a second trapped signal can make bash abort (the hazard noted
  in `proc.sh`).
- **Why rare.** A commit never gets near an hour. A whole-history `scan` of a large repository on Windows can: 545 commits took
  about 9 minutes.
- **If hit.** A Ctrl-C after the hour still stops the scan. Only a second signal during that `wait` can abort the supervisor's bash.
- **Possible fix.** Raise the cap for `scan` only, or keep polling past it at a slower tick.

## `scan` on Windows: a slow exit and a bash left for a while after Ctrl-C

- **What.** On Windows, a Ctrl-C while a scanner runs or while the worker writes its report (just after Betterleaks has ended)
  usually exits 130 in a few seconds with nothing printed. Now and then, though, one bash.exe of the scan (its command line names the
  `git-secret-guard` CLI) stays alive for a while after the exit: 2 of 7 report-step runs (36 s and 126 s) in the first check, and
  in the rerun 1 of 3 report-step runs (gone within 4.5 minutes) and 1 of 3 runs during TruffleHog (gone within about a minute).
  The exit itself can be late too: that TruffleHog run exited 130 after 25 s instead of about 4 s. Cygwin may print fork-failure
  lines on stderr, such as `child_copy: cygheap read copy failed ... Win32 error 299` and
  `*** fatal error in forked process - WFSO timed out after longjmp`. The captures showed a process created at the signal, not known
  to MSYS, whose parent was gone: most likely a fork child of the worker whose parent `taskkill` ended while the child was still
  being copied.
- **Why rare.** It takes a fork at the exact moment of the signal, on Windows only: 2 of 11 Ctrl-C runs in the rerun; Ctrl-C during
  the history walk, and every run on Linux and macOS, left nothing ([#179](audit.md#maintainer-notes)).
- **If hit.** Nothing is printed, no scanner starts after the signal and no work dir is left; the stuck process was gone within
  minutes, at the latest when its login session ended. The fork-failure lines are Cygwin's, not the scan's, and mean no finding.
- **Possible fix.** After `taskkill`, look once more for processes created since the walk under the worker's name and end them.

## `scan`: two LLM passes over the same repository at once

- **What.** Two `git-secret-guard scan` runs of the same repository at the same time both send every chunk neither has saved yet,
  so those calls are paid twice. Both append to the one checkpoint under its lock and the first line of a key wins, so the report
  stays right. A `--fresh` run started meanwhile removes the other run's saved lines; that run then names those chunks as gaps
  (`its saved answer is no longer in the checkpoint`, [audit.md](audit.md#checkpoint-and-resume)) and exits 3, never a silent pass.
- **Why rare.** It takes two scans of one repository started by hand within minutes of each other; nothing starts `scan` on its own.
- **If hit.** Run the scan once more: it resumes from the checkpoint and sends only what is still missing.
- **Possible fix.** A per-repository run lock in the checkpoint folder that makes a second scan wait or refuse.

## `scan`: two units with the same chunk bytes share one LLM answer

- **What.** The checkpoint key of a chunk covers its bytes, not its unit, so two units whose chunks are byte for byte the same (the
  staged changes and the work tree when everything is staged, or two commits with the same diff and the same message) get one key.
  Both chunks are sent, so that call is paid twice, and a finding in them is reported under one of the units only
  (`AUDIT_LLM_KEYLOC` in `lib/audit/llm.sh` keeps the last). The finding is still reported and the exit status is the same, so
  nothing is lost.
- **Why rare.** It needs identical material in two units of one scan; a real history seldom repeats a diff with its message.
- **If hit.** Nothing to do: the finding's text names what to fix, and fixing it fixes both units.
- **Possible fix.** Queue one job per key and keep a list of units per key in `AUDIT_LLM_KEYLOC`, so each unit reports the finding.

## System install: a commit still running on a generation that a prune removes

- **What.** `install --system` keeps the active and the previous generation and removes older ones
  ([system-install.md](system-install.md#what-install-does)). A commit that started on a generation two upgrades old, and is still
  running when the second upgrade prunes it, loses its files mid-run.
- **Why rare.** It needs two upgrades in a row while one commit is still being scanned.
- **If hit.** That commit fails with an error and is not made; committing again runs the live generation.
- **Possible fix.** Keep a generation until no process runs from it (a check of `/proc/*/cwd` and open files before the removal).

## System install: a Git package change moves the system config

- **What.** The machine state records the system config the selected git reported. If a git package or build installed later makes
  another candidate the selected git, and its `git var GIT_CONFIG_SYSTEM` names another file, `install --system` and `uninstall
  --system` refuse: `the machine state names the system config <a>, the selected git reads <b>; nothing changed`.
- **Why rare.** Distribution gits read `/etc/gitconfig`; it needs a source build with another prefix appearing, or one disappearing.
- **If hit.** Put the recorded git back as the first protected candidate, run `uninstall --system`, then install again with the new git.
- **Possible fix.** Let uninstall use the recorded `git=` and target of the state when it is still protected.

## System install: unusual formatting of the system config

- **What.** Before its first write, install proves on a scratch copy that Git can add the keys and remove them again without changing
  another byte. Some hand formatting (an unterminated comment line, a section header Git rewrites) fails that proof:
  `Git cannot write the managed keys into <file> without changing other bytes; tidy the file`.
- **Why rare.** Packaged and hand-written configs are almost always in the form Git writes.
- **If hit.** Nothing changes. Tidy the file (for example end the last line with a newline), then install again.
- **Possible fix.** None planned: writing the file other than through Git would be a second config writer.

## System install: no `/usr/bin/ls`

- **What.** Before it can load any library, the clean start judges the source tree with `/usr/bin/ls` at that fixed path. A system
  without it refuses with `the source tree is not protected at /`.
- **Why rare.** Every supported distribution, merged-`/usr` or not, ships coreutils' `ls` in `/usr/bin`.
- **If hit.** The refusal names `/`, which misleads. Nothing changes.
- **Possible fix.** Try `/bin/ls` as a second fixed path, or name the missing tool.

## System install: an ACL on a machine path

- **What.** Any ACL (an `ls -l` mode ending in `+`) on the source tree, a trusted folder, a tool, the system config, an include or a
  machine folder refuses that path, even an ACL that grants no write.
- **Why rare.** These are root-owned system paths; ACLs on them are unusual.
- **If hit.** The refusal names the path. Remove the ACL (`setfacl -b <path>`) and run the command again.
- **Possible fix.** Read the ACL with `getfacl` and refuse only write entries; it adds a dependency.

## System install: a passwd source slower than 30 seconds

- **What.** `install --system` lists the passwd database with `getent passwd` under a 30-second bound, to check the source tree is
  outside every account home. A directory service (LDAP, SSSD with enumeration) that does not answer in time refuses: `getent passwd
  failed or took longer than 30 s`. More than 500 accounts refuse too.
- **Why rare.** Local accounts answer at once; SSSD does not enumerate by default.
- **If hit.** Nothing changes. Run it again once the directory server answers.
- **Possible fix.** A bound the admin can raise for one run.

## System install: a lock that vanishes on every try

- **What.** A lifecycle command that finds the machine lock taken reads it to see who holds it. If the lock disappears between those
  two steps on all 31 tries, the refusal reads `another lifecycle command (pid ) holds <lock>; nothing changed`, with no pid.
- **Why rare.** It needs another root lifecycle command to release the lock in that instant 31 times in a row.
- **If hit.** Run the command again.
- **Possible fix.** Retry without counting a try when the lock vanished.

## System install: an install started while an uninstall removes the folders

- **What.** `uninstall --system` releases the machine lock (which lives in `/var/lib/git-secret-guard`) before it removes the empty
  machine folders. An `install --system` that takes the lock in that gap can find its folders gone and fails.
- **Why rare.** It needs two root lifecycle commands started within a fraction of a second.
- **If hit.** The install exits 1 with its pending record kept; the next `install --system` rolls it back and installs. Never silent.
- **Possible fix.** Keep the lock outside the folders the uninstall removes.

## System install: empty folders left by an install that lost a race

- **What.** An `install --system` that loses a race to a simultaneous `uninstall --system` refuses correctly, but can leave an empty
  `/var/lib/git-secret-guard/generations` and `/opt/git-secret-guard/releases`.
- **Why rare.** Two root lifecycle commands at once.
- **If hit.** Nothing to do: the next lifecycle command removes them.
- **Possible fix.** Remove the folders the run made before it exits, under the lock.

## System install: a system git takeover record accounts cannot read

- **What.** A per-user `install --take-over-system-git` writes its record to `/var/lib/git-secret-guard/system-git/`, readable by
  every account. `install --system` makes `/var/lib/git-secret-guard` mode 0700, so on a machine with both, an account's `status` and
  `doctor` can no longer name the takeover.
- **Why rare.** It needs a takeover (RPM systems, old packaged git) and a system install on one machine.
- **If hit.** Only the takeover line of an account's report is missing; root sees the record. Nothing is unscanned by it.
- **Possible fix.** Move the takeover record to its own folder outside root's private state.

## System install: a generation serial given again after a rollback

- **What.** A generation id is `<x.y.z>.<serial>`, the serial one above the highest on disk and in the state. A rollback removes the
  generation it published, so the next install can give that serial again.
- **Why rare.** It needs an interrupted install; the reused id never names two generations at once.
- **If hit.** Nothing to do: the folder was removed before the id is given again.
- **Possible fix.** Count the pending record's `proposed` generation among the serials seen.

## System install: repository coverage counted while an account's own command wins

- **What.** An account that a system install covers sets its own `hook.git-secret-guard.command` in its global config to something
  that does not scan. `doctor` still counts its repositories as covered (`1 repos, 1 covered`): the per-repository
  check reads the listed hook name, as it does for a per-user install.
- **Why rare.** The account has to replace the command itself.
- **If hit.** The machine section already reports the PROBLEM (`MISMATCH (another hook.git-secret-guard.command wins over the
  system generation <id>; ...)`) and doctor exits 1; remove the account's own value.
- **Possible fix.** Let the per-repository check compare the winning command, not only the hook name.

## System install: `status --system` from a working folder the account cannot read

- **What.** An account runs `status --system` from a folder it cannot read (for example after `runuser` from another user's home). It
  gets `the system config cannot be read or judged by this account; run status --system as root`, exit 2, though the system config
  is readable: git's repository discovery in the working folder fails, not the config.
- **Why rare.** It needs a working folder the account cannot read.
- **If hit.** Run it from a folder the account can read, for example its home. Plain `status` and `doctor` name the real cause
  (`cannot read the global git config ... error reading '<folder>/.git'`).
- **Possible fix.** Read the system config with `git -C /`, as the plain views do.

## System install: a per-user copy reported unrecognised

- **What.** The account audit reads an account's per-user `settings` as data and accepts only an unquoted `BASH_BIN=/path`. Install
  writes the path with `%q`, so a bash whose path holds a space or another special character is quoted, and the audit then reports
  the account's working per-user copy as `command: an unrecognised command wins` (a known gap).
- **Why rare.** Linux bash lives at `/usr/bin/bash` or `/bin/bash`; a per-user install records the bash it ran under.
- **If hit.** Check the account's commits with its own `git-secret-guard status`; the audit's gap is a false alarm for that account.
- **Possible fix.** Decode the `%q` form without sourcing the file.

## System install: an LDAP account missing from `status --system`

- **What.** `status --system` compares the last audit with the local `/etc/passwd` only. A directory (LDAP, SSSD) account added after
  the audit is not listed as `unknown`. `doctor --system` itself reads `getent passwd` and lists it.
- **Why rare.** It needs a directory account created between two audits, and the snapshot turns stale after 24 hours anyway.
- **If hit.** Run `doctor --system` again.
- **Possible fix.** Let status read `getent passwd` under `timeout`, as the audit does.

## System install: an account whose home it does not own reads complete

- **What.** `doctor --system --with-repos` skips the repositories and the own-folder git of an account whose home it does not own,
  for example after an NFS or SSSD id-mapping failure that shows the home as `nobody`'s, or an admin-made shared home. The account
  then reads `complete, no gap` with the info row `not searched: the account's own folders and repositories: the home is not owned
  by the account`.
- **Why rare.** It needs a broken id mapping or a home owned by someone else; the row says what was left out.
- **If hit.** Fix the ownership or the id mapping, or run plain `doctor` as that account for its repositories.
- **Possible fix.** Report such a home as a known gap instead of an info row.

## System install: audit leftovers after a KILL

- **What.** A `doctor --system` ended by SIGKILL, the OOM killer, a power loss or a second Ctrl-C during its own cleanup can leave
  its work folder `/var/lib/git-secret-guard/audit.XXXXXX` (the passwd copy and the workers' reports, root, mode 700) or a snapshot
  temp file `accounts.tmp.XXXXXX`. Later audits do not remove them, and `uninstall --system` then keeps `/var/lib/git-secret-guard`
  (`it holds files uninstall --system does not remove`). Workers still running end within their 120-second bound.
- **Why rare.** It needs an untrappable stop in the seconds an audit runs; Ctrl-C and TERM are trapped and clean up. Nothing leaks
  (root only) and no verdict changes; the kept folder fails safe.
- **If hit.** As root, remove the `audit.*` and `accounts.tmp.*` entries of `/var/lib/git-secret-guard`, then the folder if it is
  empty.
- **Possible fix.** Let the next audit and uninstall remove `audit.*` and `accounts.tmp.*` entries older than the audit bound.

## System auto-update: an older CLI over an enrolled machine

- **What.** `install --system` from a release older than machine auto-update (#188), run on an enrolled machine, makes its own
  generation live and knows nothing of the `autoupdate` record. `update --system` then runs that generation's CLI, which has no
  `update --system` (`update is not available with --system yet (#188)`, exit 2): the machine stops updating.
- **Why rare.** It needs an admin to install an older release by hand over a machine that updates itself.
- **If hit.** Visible: every run exits 2 with that line. Run `install --system --auto-update` from a current release.
- **Possible fix.** None in this code; an older release cannot be changed.

## System auto-update: a passwd home of `/var/lib` or `/var`

- **What.** The update child is the export's own CLI in `/var/lib/git-secret-guard/update-work.*/tree`, and the clean start refuses a
  source inside any account's home. An account whose passwd home is `/var/lib`, `/var` or `/var/lib/git-secret-guard` makes every
  child refuse: `failed (install-failed)` on each run, the live generation kept.
- **Why rare.** Service accounts have homes like `/var/lib/<service>`, which do not hold the export; a home of `/var/lib` itself is a
  misconfiguration.
- **If hit.** Visible as `failed (install-failed)` with the child's refusal naming the home. Give that account its own home folder.
- **Possible fix.** Stage the export in a root-owned folder outside `/var`, such as under `/opt/git-secret-guard`.

## System auto-update: a frozen mirror

- **What.** `update --system` fetches only from the origin recorded at enrolment. An internal mirror that stops syncing keeps
  answering, so every run says `current` with the last release it carries.
- **Why rare.** It needs a mirror that is reachable but no longer updated, unnoticed by whoever runs it.
- **If hit.** `current` means current with the recorded origin. Fix the mirror; the next run installs what it then carries.
- **Possible fix.** Warn when the newest tag on the origin is older than a set age.

## System auto-update: two lifecycle commands inside a dead parent's handover

- **What.** When the lock changes between an update child's first read and its move aside (the parent died and a third command
  broke and took the lock), the child puts that lock back with `ln -sT`. A fourth command that takes the lock in the microseconds
  between the move and the put-back leaves the third command's identity in the aside, and both believe they hold the lock.
- **Why rare.** A dead update parent plus two other root lifecycle commands within microseconds. `sys_lock_take`'s stale break has
  the same window.
- **If hit.** Both runs work under the pending record's rules; a run that finds the live values unexpected keeps the pending record
  and exits 1, and the next run recovers.
- **Possible fix.** A lock held through an open file (`flock`) instead of a link.

## System auto-update: a job file left between a release change and its record

- **What.** `install --system --auto-update` writes the action and the units before it records their SHA-256. Killed in between, the
  next run accepts a file equal to the text it would write. If the next run comes from a release whose job text differs, the file
  matches neither the record nor the new text, and the run refuses with `<file> was changed after git-secret-guard wrote it`.
- **Why rare.** A KILL in the few milliseconds between the writes and the record, followed by a run from another release.
- **If hit.** Check the file is ours (its first line is the git-secret-guard marker), remove it, and run the command again.
- **Possible fix.** Record the new hashes in a pending entry before the write.

## System auto-update: a refusal after the timer was stopped

- **What.** `uninstall --system` and `install --system --no-auto-update` stop the timer before they take the lock. When an update
  holds the lock, the refusal's first line ends `nothing changed`, and the next line says `the auto-update timer is stopped`. A
  refusal under the lock (an `uninstall --system` refused for a changed system config, an unusable pending record, a failed install
  step of `--no-auto-update`) leaves the timer stopped too, and says nothing of it.
- **Why rare.** It needs the command to start during the few minutes an hourly update runs, or a machine already refused by
  another check. Scanning is not affected; only the hourly updates pause.
- **If hit.** Run the command again once the cause is fixed, or turn the timer back on with `systemctl enable --now
  git-secret-guard-system-update.timer`.
- **Possible fix.** Print `sys_job_lock_note` on every refusal after the pause, not only on the lock's.

## System auto-update: an uninstall without the state leaves the job

- **What.** When the machine state is missing but the `autoupdate` record exists, `uninstall --system` takes the orphan path: it
  removes the records, `autoupdate` among them, but not the units, the action or the checkout. The timer was paused before, so
  nothing runs; a later `install --system --auto-update` refuses the files left, since no record holds their SHA-256.
- **Why rare.** It needs the state file lost on an enrolled machine, which only a hand edit or a damaged disk does.
- **If hit.** As root, check that the first line of each unit and the action is the git-secret-guard marker, then remove
  `/etc/systemd/system/git-secret-guard-system-update.service`, its `.timer`, `/opt/git-secret-guard/update-action` and
  `/opt/git-secret-guard/checkout`, and run `systemctl daemon-reload`.
- **Possible fix.** Run `sys_job_remove 0` in the orphan branch when the record is enrolled.

## System auto-update: a locked manual run hides a fresh success

- **What.** `update --system` reads `pending_seen` and `window_start` from the `update` record before it takes the lock. A manual
  run that ends `skipped (locked)` while the timer's run holds the lock writes its record after that run: the holder's fresh
  `current` or `updated` record is replaced by `skipped (locked)` with the older `window_start`. When that start is more than 7
  days old, `status --system` and `doctor --system` show `no current or updated run for more than 7 days` though a run just
  succeeded.
- **Why rare.** A manual run inside the minutes the hourly run holds the lock, on a machine whose last success is already a
  week old. The warning is noise, never a silent pass, and the next `current` or `updated` run clears it.
- **If hit.** Run `update --system` again once the timer's run is over (`journalctl -u git-secret-guard-system-update.service`).
- **Possible fix.** Leave the record alone on a `locked` skip, or read the record again under the lock.

## System install: a refused install does not keep a hand-set type on the system config

- **What.** An admin gives the system config a custom SELinux type with `chcon` (no `semanage fcontext` rule). An install, upgrade or
  uninstall `--system` then refuses as designed (`Git did not preserve the mode, owner or label ...`), and its rollback puts the
  bytes back. The type does not come back: Git replaced the file on the forward write and again on the rollback's write, so the file
  ends at the policy's type (`etc_t`), as `restorecon` would give. The check runs after Git's write, so it can refuse but cannot keep
  the old type. This was the same before #188.
- **Why rare.** A hand-set type on `/etc/gitconfig` is unusual, and one set the lasting way (`semanage fcontext`) is kept by
  `restorecon` and accepted.
- **If hit.** Set the type the lasting way: `semanage fcontext -a -t <type> /etc/gitconfig`, then `restorecon /etc/gitconfig`, then
  run the command again.
- **Possible fix.** None planned; keeping a `chcon` type would mean `chcon` back to the old label, against the policy.

## System install: the config left at `etc_runtime_t` by a stop mid-step

- **What.** Inside the update service each config write is relabelled from `etc_runtime_t` to `etc_t` in the same step. A stop
  between Git's rename and that `restorecon` (a `systemctl stop` or a power loss in those few milliseconds) leaves the file at
  `etc_runtime_t`. Later service writes keep it, since the type then does not change. The next admin `install`, upgrade or
  `uninstall --system` refuses once (`Git did not preserve the mode, owner or label ...`): its write and relabel end at `etc_t`,
  which differs from the `etc_runtime_t` before. That run leaves the file at `etc_t`. It fails closed, and accounts stay scanned.
- **Why rare.** The window is a few milliseconds per write, and the stop must land in it.
- **If hit.** Run the command again, or first run `restorecon /etc/gitconfig` as root.
- **Possible fix.** Accept a step whose before type is the one `restorecon` gives anyway (compare against `matchpathcon`).

## System install on macOS: a disabled-services entry stays after uninstall

- **What.** `uninstall --system` and `--no-auto-update` clear the LaunchDaemon's disabled override with `launchctl enable`.
  launchd then lists `"com.lightspeeddms.git-secret-guard.system-update" => false` in `launchctl print-disabled system` forever.
- **Why rare.** Only someone reading that list sees it, and it has no effect: no plist of that label remains.
- **If hit.** Nothing to do; a later `install --system --auto-update` reuses the entry.
- **Possible fix.** None; launchd offers no command to forget an entry.

## System install on macOS: a lock holder's pid reused within the same second

- **What.** On macOS the machine lock knows its holder by pid and `ps -o lstart` (start time to the second; there is no `/proc`).
  If the holder dies and a new process gets the same pid within that second, the lock reads that process as its holder.
  The next `--system` command waits for it at most 30 seconds, then refuses with nothing written.
- **Why rare.** It needs a pid reused inside one second of the holder's start, for a holder that died without releasing.
- **If hit.** Run the command again once that process has ended; the lock is then taken as a dead holder's.
- **Possible fix.** A finer start time (`proc_pidinfo` through a helper program), not available to bash.

## System install: a refused fresh install leaves the empty machine folders

- **What.** `install --system` creates the machine folders (`sys_machine_dirs`) after every check it can make without them,
  but a few refusals still come later (the machine lock, a pending record, the generation check). A first install refused there
  prints `nothing changed` and leaves the folders empty: `releases/` under the generation root (`/opt/git-secret-guard` on
  macOS) and `generations/` under the machine state (`/private/var/db/git-secret-guard` on macOS). Linux behaves the same.
- **Why rare.** It needs a first install that fails after its checks passed. The folders are root's, empty, and hold no
  record, so `status --system` still reports no system install.
- **If hit.** `uninstall --system` removes them (it says `nothing to do: no system install found`), or the next install uses them.
- **Possible fix.** Remove each folder the run created, only when it is still empty, in the exit path of a refused fresh install.

## System install on macOS: a failed `launchctl enable` after a refused pause

- **What.** `--no-auto-update` and `uninstall --system` disable the LaunchDaemon before they stop it. If the stop is refused (an
  update still running, or a bootout without effect), the job is enabled again. If that `launchctl enable` fails too, the
  message still ends in `nothing changed`, but the job stays disabled.
- **Why rare.** It needs launchd to refuse `enable` right after it accepted `disable` for the same label, within one command.
- **If hit.** The hourly update does not run. `status --system` reports `the identity check: <label> is disabled (launchctl
  print-disabled system)`; `install --system --auto-update` enables it again.
- **Possible fix.** Name the failed `enable` in the refusal message instead of `nothing changed`.

## System install on macOS: a bootout that lands after the quiesce window

- **What.** When `launchctl bootout` takes longer than the quiesce window (20 polls, 0.5 s apart), the pause is refused and the
  job is enabled again. If the bootout completes after that, the job is enabled but no longer loaded until the next boot.
- **Why rare.** launchd normally unloads an idle job within a second; the pause has already waited for a running update to end.
- **If hit.** No hourly update until the machine restarts. `status --system` reports `the identity check: <label> is not
  loaded`; `install --system --auto-update` loads it again.
- **Possible fix.** Load the job again after a refused pause when it was loaded before.

## System install on Windows: Git for Windows reinstalled into another folder

- **What.** The machine state names the system config of the Git it was made for. When that Git is removed and installed again in another
  folder, the new Git reads another `etc\gitconfig`, and `install --system` and `uninstall --system` refuse:
  `the machine state names the system config ..., the selected git reads ...; nothing changed`. `--git ROOT` accepts a changed Git in the
  same folder only. Commits made with the new Git are not scanned; `status --system` shows the missing keys.
- **Why rare.** Setup keeps its folder on every upgrade. A change of folder needs an uninstall or another choice in Setup.
- **If hit.** Install Git for Windows into the earlier folder again, run `uninstall --system`, then move Git and install again.
- **Possible fix.** Let `uninstall --system` finish when the recorded system config no longer exists.

## System install on Windows: a profile folder with characters outside ASCII

- **What.** `doctor --system` reports an account whose profile path holds a character outside ASCII as `incomplete`
  (`a path holds characters outside ASCII`). The commits of that account are scanned like any other.
- **Why rare.** Windows names the profile folder after the account when it is created; most account names are plain ASCII.
- **If hit.** The person runs `doctor --account-report` for the account.
- **Possible fix.** Carry the paths as UTF-8 between bash and `bin/gsg-system.ps1`.

## System install on Windows: a check task left by a power loss

- **What.** The execution check and the account audit start one-time tasks named `git-secret-guard-run-*`, each with a folder of the
  same name in `C:\ProgramData\git-secret-guard`. If the machine stops while one exists, both stay.
- **Why rare.** A task lives a few seconds, at most two minutes, and only during these two commands.
- **If hit.** Nothing runs: the task has no trigger. The next command that starts such a task removes the ones older than an hour.
- **Possible fix.** Give each task an expiry date, so that Windows deletes it.

## System install on Windows: a task of the updater's name made by another account first

- **What.** Any account may register a task in the root folder of Task Scheduler. One named `git-secret-guard-system-update`, made before
  `install --system --auto-update`, is not ours, so the install refuses and changes nothing: `the task ... exists and was not created by
  git-secret-guard` or `... is not protected: ...`, followed by the two commands to look at it and to delete it.
- **Why rare.** It needs an account that knows the name and makes the task on purpose before the administrator turns auto-update on.
- **If hit.** No auto-update until an administrator looks at the task (`schtasks /Query /TN git-secret-guard-system-update /V /FO LIST`),
  deletes it (`schtasks /Delete /TN git-secret-guard-system-update`) and runs the install again. Scanning is not affected.
- **Possible fix.** Register the task in a folder of Task Scheduler that only administrators can write.

## System install on Windows: a profile record with an empty path

- **What.** `doctor --system` joins the accounts to the profile records of the registry. A record whose `ProfileImagePath` is empty is
  read as an account without a profile, which has no config of its own and is reported `complete [no-profile]`.
- **Why rare.** Windows writes the path when it creates the profile; an empty one comes from a damaged or hand-edited registry.
- **If hit.** The account is reported complete, but it may still have a folder with a git config. Its commits are scanned like any other.
- **Possible fix.** Report such a record as `incomplete`.

## System install on Windows: a percent sign in a profile path

- **What.** The audit worker of an account runs as a one-time task, and Task Scheduler expands `%NAME%` in its arguments. A profile path
  holding `%` is therefore refused before any task exists, and the account is `incomplete`.
- **Why rare.** Windows names the profile folder after the account; account names with `%` are unusual.
- **If hit.** `doctor --system` ends with exit 2. The person runs `doctor --account-report` for the account.
- **Possible fix.** Hand the path to the worker in a file instead of an argument.

## System install on Windows: a killed first install leaves its temporary folder

- **What.** Before the state folder exists, a privileged command keeps its temporary files in a private
  `C:\ProgramData\git-secret-guard-tmp.<numbers>` and removes it when it ends. A command ended by Task Manager or a power loss leaves it.
- **Why rare.** It needs a hard stop in the seconds before the first install made its folders; Ctrl-C and a closed window still remove it.
- **If hit.** An empty or half-filled folder that only SYSTEM and administrators can open. Nothing reads it again; delete it by hand.
- **Possible fix.** Remove such folders older than an hour at the next start.

## System install on Windows: a state folder made by a standard account first

- **What.** Any account may create folders in `C:\ProgramData`. A `C:\ProgramData\git-secret-guard` made by a standard account before the first
  `install --system` is owned by or open to that account, so every `--system` command refuses before it writes a file:
  `no private folder for temporary files: ... is owned by / open to ...; look at it with: icacls "..."; if no install --system made it, delete it with:
  rmdir /S /Q "..."; nothing changed`.
- **Why rare.** It needs a folder of exactly that name before the first install, made by hand or by another program; an install makes it
  private itself.
- **If hit.** An administrator looks at the folder with the `icacls` command the message names. If no `install --system` made it (no `releases`
  below `C:\Program Files\git-secret-guard`), they delete it with the `rmdir` command and start the install again. When an install did make
  it, the folder holds the machine state and is not deleted: no `--system` command runs while it is open, so an administrator gives it back to
  SYSTEM and Administrators only ([machine paths](system-install-windows.md#machine-paths), protected as in
  [what protected means](system-install-windows.md#what-protected-means)) and runs `status --system` again.
- **Possible fix.** Let the first install take such a folder over when it is empty.
