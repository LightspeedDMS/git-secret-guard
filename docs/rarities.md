# Rarities

Known oddities that are too rare to fix now and too rare for an issue. Each entry says what it is, why it is rare, what
happens if you hit it, and a possible fix. Anything that weakens security, lets a scan pass silently, loses data or breaks a
common setup is never listed here; it is a bug.

## A checkout with no git at all, with `--upgrade-git`

- **What it is:** `install --upgrade-git` run from a clone (a folder with `.git`) on a machine with no git on `PATH`. The
  release-tag check needs a git and runs before the git upgrade offers
  ([signed releases](auto-update.md#signed-releases)), so install refuses with the missing-git hint, and that hint itself
  suggests `install --upgrade-git`, the flag already given.
- **Why it is rare:** a folder with `.git` normally comes from a git: the one-line installer clones with git. A tag export
  (no `.git`) is not affected, and neither is an old git, which is checked first and then upgraded.
- **What happens if hit:** exit 1 before any change. Install any git (an old one is enough), then run
  `install --upgrade-git` again.
- **Possible fix:** name this case in the hint, for example "the release check needs a git first; install any git, then run
  install --upgrade-git".
