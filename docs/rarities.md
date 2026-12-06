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
  accented letters that would have worked also gets the note and the `TMPDIR` fallback; when `TMPDIR` cannot run programs, that
  install fails although the state dir would have worked (plausible, so filed: #118).
- **Possible fix.** Pass short 8.3 names (`cygpath -s`) to `curl` and `tar.exe`, where the volume keeps them.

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

## A checkout with no git at all, with `--upgrade-git`

- **What.** `install --upgrade-git` run from a clone (a folder with `.git`) on a machine with no git on `PATH`. The release-tag
  check needs a git and runs before the git upgrade offers ([signed releases](auto-update.md#signed-releases)), so install
  refuses with the missing-git hint, and that hint itself suggests `install --upgrade-git`, the flag already given.
- **Why rare.** A folder with `.git` normally comes from a git: the one-line installer clones with git. A tag export (no `.git`)
  is not affected, and neither is an old git, which is checked first and then upgraded.
- **If hit.** Exit 1 before any change. Install any git (an old one is enough), then run `install --upgrade-git` again.
- **Possible fix.** Name this case in the hint, for example "the release check needs a git first; install any git, then run
  install --upgrade-git".
