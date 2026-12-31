# Platform testing and CI

How each platform is tested: first the procedures that run today, then the dated [records](#records) of what real runs showed. User
setup and behavior are in [platforms.md](platforms.md).

## The test suite on Windows

```powershell
tests\run.cmd                      # the whole suite (tests/run.sh from Git Bash)
tests\run.cmd tests\scan\test_hook.sh   # one file
```

Git for Windows is all it needs: `tests/run.sh` fetches the pinned scanners and `jq.exe` into
`~/.cache/git-secret-guard-test-tools` the first time (SHA-256 checked against `tools.lock`). Test files run in parallel, one
per core (`GSG_TEST_JOBS=1` for one at a time), because starting a process costs far more than on Linux. Each file still
has its own sandbox, and `GSG_TEST_GIT` picks another git.

The suites run on the real Windows flow, not a fake Linux one: real `.exe` names, native git, `taskkill`. Two things keep
one set of tests working on every platform. `run_cap` turns the sandbox's `C:/` prefix and the `.exe` tool names back into
the POSIX spelling before assertions read them, and `git_path` gives a path in the form native git needs inside a config
file. A test that cannot apply is reported as `SKIPPED` with its reason: a whole file through `FILE_SKIP_REASON` (systemd,
launchd, the container launchers), a single test through [`tests/windows-skips.list`](../tests/windows-skips.list). Read that
list to see exactly what is not covered on Windows. Add to it only what truly cannot apply, with the reason; a failure
that could be a bug gets fixed.

The gitup tests that build the signed stand-in (a certificate with a key) skip with "user DPAPI unavailable in this logon session
(key-based SSH)" where user DPAPI is denied, because a key-based SSH logon has no password; they run in a credentialed session such as the hosted runner.

`tests/platform/test_windows.sh` tests the Windows branches through a faked `uname`, so a change that breaks them also fails on Linux.

**The Git for Windows upgrade.** `tests/gitup/test_gitup_windows.sh` (its safety nets, the path guards, the never-start guards and the
certificate hygiene, are tested in `tests/project/test_windows_harness_safety.sh`) drives the module with registry, `whoami` and `winget`
stand-ins (the sandbox stands for System32 through `GSG_GITUP_ROOT`), the runner with Windows PowerShell and a compiled stand-in installer
carrying a throw-away signature, `git-secret-guard.cmd` (checkout and installed copy) with real `cmd.exe`, and the real
`bin/git-secret-guard install --upgrade-git` with a fake old git. The module logic also runs on Linux through a faked `uname`; the runner
and `.cmd` tests skip there. The runner reads no variable for its checks: tests run a sandbox copy of it with its own `tools.lock` (and its
signer line), changed in one line for the untrusted test signature and for the elevation check, and wrap `Start-Process` to record, hold,
fail or skip the start. The self-signed test signer is built once into the tools cache and its key and store copies are deleted. No test
starts a real Git for Windows installer or winget. `test_real_the_pinned_installer_...` checks the real asset against the production pins
without starting it; it skips with a reason when the pinned file is not in the tools cache (`tests/run.sh` fetches it on Windows; a
failed fetch warns and the test skips, or fails with `CI` set).

## The test suite on a Mac

`tests/run.sh` puts the Homebrew bash and the GNU directory first on `PATH` itself (plain `bash` gets BSD tools). The real-scanner
suites use the pinned binaries: `tests/fetch-test-tools.sh` downloads them (SHA-256 checked against `tools.lock`) into
`~/.cache/git-secret-guard-test-tools`, never into `~/.local/bin`. The brew steps are tested with a recording `brew` stand-in and a
fake prefix (never a real `brew install`); the Linux-behaviour lifecycle suites run on a Mac under a fake Linux `uname`. Explained
skips: the podman suite (`test_platform.sh`: Linux only), systemd tests (no `systemctl`), `hook.<event>.enabled` (Apple Git has no
such key), the gawk and mawk cases when those awks are not installed. The `hook.pre-commit.enabled` halves of `test_status` and
`test_doctor` run only when `git_enabled_sections` (`tests/support/lib.sh`) finds that the git under test lists the hook as `event-disabled`
(a probe of behaviour, not of the version); the `hook.git-secret-guard.enabled` halves always run. A Mac whose only git is Apple Git
2.54.0 passes both files this way. `test_status_shows_the_installation`
strips the ` (Apple Git-N)` suffix, as `install_git_version` does.

## CI on a hosted Mac

The `macos-suite` job of `.github/workflows/tests.yml` runs the whole suite (`tests/run.sh`) on a GitHub-hosted arm64 Mac. It is a pull request check like `windows-suite`: it runs for pull requests and for `main`, not for every push to a feature branch.
It needs no secrets (`contents: read`) and is bounded by `timeout-minutes: 120`. Setup is the [macOS prerequisites](platforms.md#macos-homebrew) (`brew install bash coreutils util-linux jq`) and `tests/fetch-test-tools.sh` for the pinned scanners.
The Homebrew formulae are not pinned: they float with the image and with Homebrew, which is why each run prints the versions it used (step summary and artifact). The job does not install git; it uses the image's Homebrew git.
The scanner fetch is tried up to 4 times (sleeping 20, 40 and 80 seconds in between) and then fails the job with an error; a retry is safe because the script skips tools it already has and checks every download against `tools.lock`. `actions/cache` is not used: a restored file would be checked only for its version, not against the pin.

- **Which git.** The job tries `/usr/bin/git`, then Homebrew's, and exports the first one that is 2.54 or newer as `GSG_TEST_GIT`; it fails with an error when neither is.
- **The macOS-only tests must pass, not skip.** `tests/macos-only.list` names the tests that skip on every other system. After the suite, `.github/scripts/check-macos-tests.sh` reads that list and the log and fails the job when a listed test is skipped, failed, or not in the log at all, so a rename cannot make it pass quietly. The job `macos-list-complete` runs `.github/scripts/check-macos-unlisted.sh` on the Mac log and the Linux `log-head` artifact of `suite`: a test that PASSes on the Mac and is SKIPPED on Linux with a macOS-only reason (pattern `MAC_REASON` in that script) but is not in the list fails it (tests in `tests/project/test_macos_ci.sh`).
  A new test that can only run on a Mac belongs in the list (`test_the_checker_*` and `test_the_list_*` in `tests/project/test_macos_ci.sh` check the checker and that every listed name is a real test function).
- **The LLM locator on Apple Silicon.** The locator's first tests ran on an Intel Mac (`/usr/local/bin`) only.
  `test_llm_locate::test_known_locations_and_the_not_found_reason` walks `/opt/homebrew/bin` wherever it exists, as on this arm64 runner.
- **Reading a run.** Job logs can be read only when the whole run has ended; the job uploads its log and the version list as the artifact `macos-log` (`gh run download RUN -n macos-log`).

Not covered by this job: Intel Macs; a long-lived Mac with git-secret-guard already installed; GUI git clients; an Apple git that is 2.54 or
newer; macOS releases other than the image's. The [record](#hosted-mac-record) lists what a run skipped.

## What differs on Ubuntu, and what was checked

- **awk.** Ubuntu's default `awk` is **mawk**, RHEL's is **gawk**. The awk programs the portability test runs (`lib/scan/extract.awk`, the inline programs in
  `lib/scan/extract.sh`, `lib/install/install.sh`, `lib/scan/report.sh` and `lib/core/message.sh`, and `tests/comment-rules.awk`, `tests/coverage.awk`) are portable: they give
  identical results under both, so there is **no gawk dependency** there. The other inline programs (`lib/scan/scanners/betterleaks.sh`,
  `lib/integrations/smartgit/smartgit.sh`, `lib/gitup/gitup_apt.sh`, `gitup_source.sh`, `gitup_takeover.sh`, `lib/scan/llm-verdict.sh`, the short
  filters in `lib/scan/llm-payload.sh`, `lib/install/install_release_key.sh`, `lib/audit/policy.sh` and `lib/audit/llm_payload.sh`) are not run by it. `tests/scan/test_awk_portability.sh` runs the programs it covers under each interpreter that is
  installed and compares mawk with gawk when both are (the platform test installs both; on a machine with one of them the other tests skip with
  a reason). The corpus includes odd file names, `++`/`--`/`@@` lookalike lines, a 25000-line file, a 200000-character line, backslashes,
  malformed diffs, and numeric edge cases (9 against 10, a 3 GB file against a 2 GiB bound). Separate cases run payload mode in
  `lib/scan/extract.awk` and `lib/scan/llm-payload.awk` on each available gawk, mawk and macOS awk. They check file-only extraction, rows above 8 KiB
  and 100 KiB, and whole-row overlap after the chunk boundary. When gawk is available, they compare complete rendered chunks and
  wire literals byte for byte with the other interpreters. The fixtures include NUL in a staged row, tabs, other ASCII controls,
  invalid UTF-8 and valid multibyte characters.
- **The test git:** the suite drives `$GSG_TEST_GIT` (default `/usr/local/bin/git` on Linux, `/usr/bin/git` on macOS), because the
  PPA git lives in `/usr/bin/git`; the timer tests compute the unit `PATH` from the first git on the lifecycle `PATH`.

## `tests/platform/ubuntu.sh`: the repeatable container run

```bash
tests/platform/ubuntu.sh                 # PPA first, source build when the PPA has no git >= 2.54 (--git ppa|source|auto)
tests/platform/ubuntu.sh --phase upgrade  # the real install --upgrade-git on a stock git (--os ubuntu-22.04 or debian-13 pick the other pinned images)
tests/platform/ubuntu.sh --dry-run       # prints the exact podman command and the facts about the copy, runs nothing
```

It needs podman (5.x tested) and network access (apt, the PPA, GitHub, kernel.org). It pulls the image when it is absent and runs it with
`--rm --init`. The image is pinned by its manifest-list digest,
`docker.io/library/ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852`, so a moved tag cannot change the base.
**The container sees nothing of the host:**

- No `--env-host`, no `-e`, no mount of `$HOME`, `~/.gitconfig` or `~/.ssh`. Podman's forwarding of the host's proxy variables is switched off with `--http-proxy=false`.
- **Podman itself starts under `env -i`** with only `HOME`, `XDG_CONFIG_HOME` and `CONTAINERS_CONF` (all three point into a scratch directory),
  `PATH`, `XDG_RUNTIME_DIR`, `XDG_DATA_HOME` (the real image store, because `--pull=never` uses the image that is already there), `LANG` and the
  sentinel. Podman forwards any host variable that a `containers.conf` `env` entry names (by name or `PREFIX*` glob, from every configuration
  layer, also through `CONTAINERS_CONF` and `CONTAINERS_CONF_OVERRIDE` inherited from the caller); with this list there is no host variable left
  for such an entry to forward, so API keys in your shell never reach podman.
- **No `containers.conf` is read at all.** `containers.conf` can put host paths (`volumes`, `devices`), host namespaces (`netns`, `ipcns`) and OCI
  hooks (`hooks_dir`) into a container. containers.conf(5): "If the CONTAINERS_CONF environment variable is set, all system and user config files
  are ignored and only the specified config file will be loaded". The launcher therefore sets `CONTAINERS_CONF` to a file in the scratch `HOME`
  that holds one `[engine]` table with `hooks_dir` pointing at an **empty scratch directory**. `/etc/containers/containers.conf`, its
  `containers.conf.d` drop-ins, `/usr/share/containers/containers.conf` and `~/.config/containers/containers.conf` are never read (probed:
  `volumes` ignored, `ping_group_range` at podman's default, no OCI hook from the empty `hooks_dir`). `CONTAINERS_CONF_OVERRIDE`, which podman reads
  last even when `CONTAINERS_CONF` is set, is dropped by `env -i`; hostile `volumes`, `devices`, `ipcns` and `netns` fed through it are
  caught by the in-container check (below). The command-line `-v` of the copy wins over a config `volumes` entry onto `/src`.
- **`/run/secrets`.** On a RHEL-family host `/usr/share/containers/mounts.conf` mounts `/usr/share/rhel/secrets` (a subscribed host's
  entitlement keys) at `/run/secrets` in every container. The scratch `HOME` holds an **empty `.config/containers/mounts.conf`**, which
  rootless podman reads before the system file, so the mount is not made; `default_mounts_file` in the `CONTAINERS_CONF` file has no
  effect for rootless podman (probed), so the empty user file is needed.
- The only mount is a **fresh copy of the checkout**, made when the script starts, read-only at `/src` (`:ro,Z`); the container copies it to the
  test user's home. The copy holds exactly the files `git ls-files -co --exclude-standard` lists (tracked files plus untracked files that are not
  ignored, so no `.git`), except a top-level file or directory whose name starts with `.gsg-release-` (a directory with everything under it), plus the launcher's release tar (below). Note that **untracked files that are not ignored are copied**, whatever they hold. The project `.gitignore` lists
  the scratch paths of the knowledge-base standard, `.tmp/`, `.analysis/` and `reports/troubleshooting/`, plus `.env*` (and the local files of
  two developer tools, `.code-indexer/`, `.code-indexer-override.yaml` and `.ssh-mcp-server.port`), so those stay out
  (pinned by `test_the_project_gitignore_keeps_scratch_and_secret_paths_out_of_the_container_copy`). `reports/bugs/` (the bug tracker when
  there is no remote) and `reports/reviews/` are **not** ignored: they are committable, and while untracked they are copied. A secret file of
  another name that sits untracked in your checkout is copied unless you ignore it. Look at the `copy-file:` list that
  `tests/platform/ubuntu.sh --dry-run` prints before a first run.
  - **One release tree, no history.** `tests/autoupdate/test_signed_update.sh` installs the project's real v1.5.1, so
    `tests/platform/release-fixture.sh` (for `ubuntu.sh` and `mac-linux.sh`) adds `.gsg-release-v1.5.1.tar`, a `git archive` of that tag, to the
    copy, only onto a free name (an existing file or link stops the launcher, exit 2), and passes `--release-tag v1.5.1`. `stage_release_tag`
    makes it one parentless commit tagged `v1.5.1` with the same tree id; `stage_repository` then commits the copy's files as one parentless
    commit at HEAD, because `install` refuses an unborn HEAD (#203). No host history enters the container. A tar without the flag, the flag
    without a tar, two tars, another name or a link, a tag that is not `vX.Y.Z` or a tar that does not unpack fail the stage. Without the tag
    (a shallow clone) the launcher warns and runs on, and `test_signed_update.sh` fails, never skips. The dry run prints `copy-release:`.
    `openssh-client` is installed: without `ssh-keygen` the tests that need it skip.
- The cleanup `podman rm -f` runs under `timeout` (60 seconds), so a hung podman cannot keep the script from exiting.
- **The time limit fires.** Bash is PID 1 in the container and has no `TERM` trap, so the signal podman forwards used to be dropped. `podman run --init`
  puts an init process in front, and the outer call is `timeout --foreground -k 60 <limit>`.

Inside, as root: apt-install the prerequisites (jq, curl, pre-commit, systemd for `systemd-analyze`, dbus, gawk next to mawk), make **mawk** the default
awk, install **shellcheck 0.11.0** from its release tarball (SHA-256 pinned; apt's 0.9.0 reports other infos than the 0.11 the suite is clean on),
get git (PPA, else the SHA-256 verified tarball), create a **non-root user**, then as that user under `env -i`: the **install E2E**
(`tests/platform/ubuntu-e2e.sh`: install with real downloads, a runtime-built fake token blocked by trufflehog and betterleaks, upgrade, uninstall,
second uninstall, no value printed) and `tests/run.sh` (some tests use `chmod 000`, which root ignores). Every step runs under `timeout`; the
run ends with a summary, the list of skipped tests with their reasons, and exits nonzero on any failure. Tests that need something the container
lacks skip with a reason; none is faked. The service-environment tests emulate a systemd unit's `User=` and `PATH=` and run only when
`GSG_TEST_SERVICE_UNIT` names such a unit on the machine (and it runs as the current user); unset, they skip with `GSG_TEST_SERVICE_UNIT is not set`.

`tests/project/test_platform.sh` pins the command line (`--dry-run`), the checks, the abort and the copy rule. The run ends with
`UBUNTU PLATFORM TEST: PASS (image <reference with its digest>)`, and the container's summary names the same **image digest**.

### What the platform run enforces

The container checks itself before any apt or network step, and a failed check aborts the run. A check whose input cannot be read (a
source, a mount table without a root mount, launcher ids that never arrived) fails; none counts as an empty list. Only stray names, mount
points (with the observed fstype name when it is the wrong one), the `/dev` paths a config named and namespace names are printed, sanitized.
No value, no mountinfo root (field 4) and no source (field 10) is.

- **Variables and files.** The NAMES of its variables (read NUL-safely from `/proc/1/environ` and from the shell, never a value) must all be on an
  allow-list (`PATH HOME HOSTNAME container PWD SHLVL _ OLDPWD`). `/src` must be read-only, `/run/secrets` empty (a count, never a name), and
  there must be no `~/.ssh`, `~/.gitconfig` or `.git`.
- **Mount points.** Every mount point (field 5 of `/proc/self/mountinfo`) must be on an **exact list of mount points**, `ISOLATION_MOUNT_RULES` in
  `tests/platform/ubuntu-container.sh` (`MOUNTPOINT=FSTYPE`, `*` = any fstype): the 34 of an unmodified rootless podman 5 container under this
  launcher; three masked files that other kernels add (`/proc/latency_stats`, `/proc/sched_debug`, `/proc/timer_stats`; their names come from
  the podman 5.6.0 binary and their fstype is by analogy, not probed); the masked directories `/sys/devices/virtual/powercap` (hosts with a
  powercap driver) and `/sys/dev/block` (podman 4.9.3), both `tmpfs`. There are no `/proc`, `/dev` or `/sys` wildcards. For the targets podman
  creates itself the **fstype** (the word after the `-` separator) must be the expected one: `tmpfs` for `/etc/hosts`, `/etc/hostname`,
  `/etc/resolv.conf`, `/run/.containerenv` and `/dev/shm`, `mqueue` for `/dev/mqueue`, `devpts` for `/dev/pts`, `proc`, `sysfs`, `cgroup2` and
  so on. `/`, `/src` and `/run/podman-init` live on the host's filesystems and accept any fstype. The table is read to at most
  `ISOLATION_MAX_MOUNT_LINES` (500) lines and fails closed beyond that (a host of about 460 CPUs or more, with the masks below).
- **Each mount point once** (a second mount over `/src`, `/dev/shm`, ... is named `mounted more than once`), except two masks of podman 6,
  accepted only when the mount is the mask itself (`isolation_mask_gate`: read-only, `tmpfs`, the same device and root as the `/sys/firmware`
  mask of the same table, which must itself be a read-only `tmpfs` and which every podman version makes; podman 4.9.3 and 5 do not make
  these mounts, so a volume there fails):
  - one mount per CPU at a path matching `^/sys/devices/system/cpu/cpu(0|[1-9][0-9]*)/thermal_throttle$` (`isolation_mount_want`);
  - `/sys/devices/virtual/powercap` a second time, only on top of the first (its parent id is the first line's mount id;
    `ISOLATION_MOUNT_STACKABLE`). A third mount, one beside the first or another fstype still fails.
- **`/dev`.** The tree to depth 4 may hold only the 16 baseline entries (plus `pts/<digits>` for a pty), at most 500 entries are read, and a
  subdirectory that cannot be listed fails the check, except `/dev/mqueue`: `isolation_mqueue_check` requires `stat` to say `directory 1777`,
  lists it when it can (any entry is stray), and accepts an unreadable one only on the exact `find: '<dir>/mqueue': Permission denied` message
  (`LC_ALL=C`). Below `/dev/shm`, `/dev/mqueue` and `/dev/pts` a stray entry is only counted (`shm/* (count 2)`), because its name can be a host
  file name.
- **Namespaces.** The cgroup, ipc, net, pid and uts **namespaces** must differ from the launcher's: the launcher passes its own `/proc/self/ns`
  ids as `--host-ns` arguments (never as environment) and the container compares them with `/proc/1/ns`, naming only the namespace. Probed with
  `netns`, `ipcns`, `utsns` and `cgroupns` set to `host` (each named exactly); `pidns = host` is refused by podman itself under `--init`.
- The exact mount table is host-specific. On a new host a false abort names the mount point; confirm it is a podman mask
  ([deriving the mount table](#maintainer-notes)), then adjust `ISOLATION_MOUNT_RULES`. A cgroup v1 host aborts by design (`/sys/fs/cgroup` is not `cgroup2`).

The podman 6 sample is `tests/fixtures/podman/mountinfo-podman-6.1.3.txt` (host paths scrubbed; tests in
`tests/project/test_platform_podman6.sh`); podman 4.9.3 is proven by the `platforms.yml` run, not by a unit test.

### What the platform run trusts

- The software that starts the container: the podman found first on your `PATH` (the launcher passes your `PATH` on, so a podman earlier on it
  wins), its OCI runtime, the kernel, and the root-owned files `CONTAINERS_CONF` does not cover (`storage.conf`, `registries.conf`,
  `policy.json`, and the seccomp profile: `/etc/containers/seccomp.json` when it exists, else `/usr/share/containers/seccomp.json`). That the
  `/etc` file takes precedence is from the containers/common source, not probed. Capabilities and sysctls are podman's built-in defaults once
  the layers are ignored; the container does not inspect them. The image is run with `--pull=never` from the local store and pinned by digest.
- A host path mounted over a target podman fills with a `tmpfs` (`/etc/hosts`, `/dev/shm`, ...) from a host `tmpfs` shows the expected fstype, so
  the fstype check alone cannot tell it from podman's own mount. The route to put it there is a `containers.conf` layer or a command-line flag,
  and the launcher reads no layer and passes only its own flags; the content check of the `/dev` tree still counts entries below `/dev/shm`.
- The `user` namespace is **not compared** (rootless is assumed; rootful podman shares it), the `time` namespace is shared by default, and the
  children of `/proc` and `/sys` are not enumerated (only their mount points are).
- **Where SELinux makes `/dev/mqueue` unreadable** (podman 6.1.3 on Fedora 45), a host `/dev/mqueue` bound into the container looks the same as
  the container's own (fstype `mqueue`, mode 1777, the same error); the ipc namespace check only compares the launcher's ids. The host's mqueue
  device number cannot be known from inside the container. Where the directory is readable, a non-empty host mqueue is still caught.
- **The PPA signing key** is fetched from Launchpad over TLS by `add-apt-repository` the first time, so the channel is TLS plus Launchpad itself. The
  run calls `gitup_apt_ppa_apply` of the product (`lib/gitup/gitup_apt.sh`, no second copy): it adds the repository with
  `add-apt-repository -y -n` (which runs no apt update), compares the fingerprint of the key with the pinned
  `F911AB184317630C59970973E363C90F8F1B6217`, and only then runs `apt-get update`; a mismatch removes what it added
  ([platforms.md](platforms.md#ubuntu-and-debian-apt)), so the source build that follows in `auto` mode never runs apt as root with the
  unchecked PPA enabled.
- **apt packages are not version-pinned.** `jq`, `curl`, `gawk`, `mawk`, `pre-commit`, `dbus` and the others come from the Ubuntu archive (signed by
  apt's own keyring) and the PPA at whatever version they carry on the day; the summary prints the versions that were used.
- **Pinned by SHA-256:** the `git-2.56.0.tar.xz` source tarball from kernel.org and the shellcheck 0.11.0 release tarballs. **Pinned by digest:** the
  base image. **Pinned in `tools.lock`:** trufflehog and betterleaks, which the install E2E downloads for real.

## RPM containers: `tests/platform/rpm.sh`

`tests/platform/rpm.sh rocky|fedora [--dry-run]` starts a podman container the way `tests/platform/ubuntu.sh` does (private copy of the
tracked files, `env -i`, `CONTAINERS_CONF` with an empty `hooks_dir`, an empty `mounts.conf`, the host namespace ids as arguments, `--init`, a
kill-after timeout, no proxy variables) and runs the real E2E as a non-root user with sudo: `tests/platform/rpm-upgrade-e2e.sh`.
`rpm-phase.sh` runs the extra phases `upgrade-root|password|bump|old|takeover|offline` through `rpm-more-e2e.sh MODE`, which sources
`rpm-upgrade-e2e.sh`.

- Rocky 9.7 (`ROCKY_IMAGE`, the pin of `mac-linux.sh`): the stock RPM git 2.52, the refusal without the flag, `install --upgrade-git` with a
  real build, a blocked fake key, a rerun, the takeover offer and `--take-over-system-git`, a blocked key and `git-upload-pack` through
  `/usr/bin`, `dnf update` against a local repository holding git 2.99.0 packages (control run first), `status`, `uninstall`,
  `restore-system-git`, `rpm -V` clean, and a real rollback (the sixth rename fails after five links were swapped).
- Fedora 44 (`FEDORA_IMAGE`): the image has no git; `install --upgrade-git` takes the package route (dnf 5), a blocked fake key, a rerun, and
  the takeover has nothing to do.

The test suite sends its signals to the process group of the CLI, not through a terminal. SELinux (labels, `restorecon`, `sshd` serving
`git-upload-pack` through the taken-over path) is covered by the [Rocky VM](#rocky-vm-selinux-enforcing).

## Linux containers from a Mac (a regression run, not a trust boundary)

```
brew install podman coreutils            # then: podman machine init && podman machine start
PATH=/opt/homebrew/bin:$PATH tests/platform/mac-linux.sh ubuntu    # Ubuntu 24.04, same pinned image as ubuntu.sh
PATH=/opt/homebrew/bin:$PATH tests/platform/mac-linux.sh rocky     # Rocky Linux 9.7 image (RHEL 9 family)
```

Both run the whole suite and the install E2E as a non-root user, in a podman-machine container (aarch64 on an Apple Silicon Mac), with the same
`--phase` / `--suite-file` options as `ubuntu.sh`; `--dry-run` prints the podman command. `mac-linux.sh` has no `--os` and always starts the
24.04 image. They check the macOS changes against Linux, nothing more.

- **The isolation check is skipped, loudly.** `check_isolation` (variable names, mount table, `/dev`, namespaces) was derived for rootless podman on
  RHEL and does not describe podman machine. The runner passes `--skip-isolation` with a fixed reason; the container prints it at the start and in the
  summary. `ubuntu.sh` and its checks are unchanged. The VM is the boundary here, and nothing verifies it. The container still gets no `-e`, no host
  `HOME`, no `~/.gitconfig` or `~/.ssh`, `--http-proxy=false`, and a read-only copy of the files `git ls-files -co --exclude-standard` lists,
  without top-level `.gsg-release-*` entries, plus the v1.5.1 archive and `--release-tag`, as for `ubuntu.sh` (`tests/platform/release-fixture.sh`).
- **`--tmpfs /run/secrets`**: podman machine mounts `/run/secrets/rhsm` into every container, and the suite's isolation test expects an empty directory.
- **Rocky** has its own script, `tests/platform/rocky-container.sh`, which sources `ubuntu-container.sh` and redefines `usage`, `install_git_source`, `install_pre_commit` and `phase_prepare`: dnf
  prerequisites (with `--allowerasing`, the image's `libcurl-minimal` conflicts with `libcurl-devel`), shellcheck 0.11.0 (SHA-256), pre-commit from pip
  (unpinned), git 2.56.0 built from the SHA-256 verified tarball into `/usr/local` next to the stock `/usr/bin/git`. The image is `ROCKY_IMAGE`
  ([its bump](platforms.md#maintainer-notes)). Its repositories serve newer 9.x updates, so a run mixes 9.7 base packages with current updates.
- **Not covered:** x86_64 (the `linux_x64` and `linux_amd64` rows of `tools.lock` are not exercised on an arm64 VM; the x86_64 containers run in CI, see [Results](#results)), and macOS itself, which
  `tests/run.sh` covers natively.

## A temp folder mounted noexec

Hardened Linux hosts mount `/tmp` with `noexec`, and hardened Windows hosts block programs started from `%TEMP%` (AppLocker, SRP). Install must
not rely on running what it puts in `$TMPDIR` or `/tmp` ([#101](https://github.com/LightspeedDMS/git-secret-guard/issues/101)); it runs them from a new folder per step
in the state dir, checked by running a program there first. When the state dir cannot be used (inside a temp folder, or a temp folder itself
under another name such as a bind mount at the state dir, a control character in a path, nothing runs there) a note says why and a folder in `TMPDIR` gets the same check; when nothing runs there either,
the step refuses ([install.md](install.md#what-install-does)).

Where it is tested: `tests/install/test_install_noexec_tmp.sh`, `tests/core/test_state.sh`, `tests/inspect/test_doctor_noexec.sh`, the
noexec cases of `test_gitup_rpm`, `test_gitup_takeover` and `test_desktop_git_install`, and `tests/project/test_platform_noexec.sh`, all in
`tests/run.sh` (Linux `suite (head)` and `windows-suite`; why a test skips on Windows: `tests/windows-skips.list`). Real runs: the
`windows-noexec-temp` job (`%TEMP%` denied execute), the `platforms.yml` rows `rocky-noexec` (takeover probe, source build) and
`fedora-noexec` (package route, container only), and the `containers-upgrade` row `upgrade-noexec`.

- **The noexec folder of a unit test** comes from `noexec_dir_or_skip` in `tests/support/noexec.sh`. On Windows it is always a sandbox
  folder with `icacls <dir> /deny *S-1-1-0:(OI)(X)` (`GSG_TEST_NOEXEC_DIR` is not read there). Elsewhere, in this order:
  1. `GSG_TEST_NOEXEC_DIR`, a folder on a noexec mount. The Linux suite action mounts a tmpfs at `/mnt/gsg-noexec` and sets it.
  2. On Linux, the first writable, sticky mount marked `noexec` in `/proc/self/mountinfo` (`/run/lock` on systemd hosts), never `/tmp`
     or one below it: the tests put the state dir there, and install never runs from a state dir inside `/tmp`.

  Otherwise the test skips with the reason. A folder that still runs a copied `true` (`whoami.exe` on Windows) fails the test when it came from
  `GSG_TEST_NOEXEC_DIR`, and skips it otherwise, so a CI mount gone wrong never passes as covered.
- **On Windows** the deny blocks an `.exe` but not a `#!` script. Install's folder check runs a copy of `whoami.exe` there, so the
  state-dir tests run in `windows-suite` on the icacls folder. The test with a noexec `TMPDIR` stays skipped
  (`tests/windows-skips.list`): the fixture scanners are scripts the deny does not stop. The `windows-noexec-temp` job covers it with the
  real scanners: its first step checks that a copy of `whoami.exe` runs from the folder before the deny and fails with access denied after
  it, then a real `install` runs with that folder as `TMPDIR`. These two steps run only in CI.
- **Containers:** `tests/platform/ubuntu.sh --noexec-tmp` and `tests/platform/rpm.sh DISTRO --noexec-tmp` add
  `--tmpfs /tmp:rw,nosuid,nodev,noexec,mode=1777` to `podman run` and `--expect-noexec-tmp` to the container script, and nothing else
  (`test_platform`, `test_platform_rpm`). With `--expect-noexec-tmp` the isolation check accepts one tmpfs at `/tmp` mounted
  `rw,nosuid,nodev,noexec`, names any other `/tmp`, and fails when there is none (`test_platform_noexec`); without it a `/tmp`
  mount stays outside the allow-list.
- **On a machine without a noexec mount,** mount one outside `/tmp` (a state dir inside `/tmp` is never used) and point the tests at it:

```sh
sudo mkdir -p /mnt/gsg-noexec
sudo mount -t tmpfs -o rw,nosuid,nodev,noexec,mode=1777 tmpfs /mnt/gsg-noexec
GSG_TEST_NOEXEC_DIR=/mnt/gsg-noexec tests/run.sh FILE
```

## WSL test runs

**Tested where.** `tests/platform/test_wsl.sh` drives WSL detection, the plan and the timer rules through fixture kernel files (`GSG_WSL_OSRELEASE`,
`GSG_WSL_INTEROP`, `GSG_WSL_SYSTEMD_DIR`, announced on stderr like the other test seams, except that seams which look like plain Linux are
silent) and a faked `uname`, so it runs on Linux, macOS and Git for Windows alike. The real runs are `tests/platform/wsl-ci.sh`, started by
`.github/workflows/wsl.yml` on a GitHub-hosted `windows-2022` runner, where both WSL 1 and WSL 2 start with `Vampire/setup-wsl` (the image's
[readme](https://github.com/actions/runner-images/blob/main/images/windows/Windows2022-Readme.md) lists WSL 1 only; WSL 2 and its systemd
were shown by the first run). `tests/platform/wsl-ci.sh` refuses to run unless `GITHUB_ACTIONS` is `true`.

**Running it.** `gh workflow run wsl.yml --ref BRANCH -f distribution=Ubuntu-22.04|Ubuntu-24.04|Rocky-9|Fedora-44 -f consent=flag|typed` (the Actions tab has the same form). Ubuntu comes from `setup-wsl`.
Rocky 9.8 (`Rocky-9-WSL-Base-9.8-20260525.0.x86_64.wsl`, SHA-256 `58de2455cd47...3829221`) and Fedora 44 (`Fedora-WSL-Base-44-1.7.x86_64.wsl`, SHA-256 `2e5b153ba4b6...d319a`) are the vendors' own WSL tars, imported
with `wsl --import`; the digests are the ones in the vendors' CHECKSUM files, checked in the job (a mismatch stops it). To bump an image, read the new file name and digest from the vendor's
CHECKSUM file and change both in the `Import the RPM distribution` step. `consent=typed` types the answer at the real prompt on a pty instead of passing `--upgrade-git`; the harness types each answer only after its prompt shows in the log. Every phase runs through `tests/platform/wsl-phase.ps1`
in the distribution named by `WSL_TARGET`, which exports `SHELL=/bin/bash` (with the bare `SHELL=bash` of `wsl.exe -e bash`, `script -c` fails). Rocky and Fedora run the WSL 2 leg only (the matrix has no WSL 1 entry for them), because `wsl --import` of their vendor tars fails on WSL 1 ([records](#wsl-results)); a typed No is always run first, and on a stock git that is already new enough the flow checks that nothing is offered. An RPM image runs `dnf upgrade` first: `libcurl-devel` could not be installed against an image's older `libcurl`.

**Order of the real run.** The workflow runs `facts`, `upgrade`, `mount-for-user` (the runner mounts `/mnt/c` for root; this remounts it for the test user) and `mntc`, writes their results to the job summary and uploads the logs, and only then runs `tests`, the rename `probe` and the
`installed-cli` phase, because the probe is the kind of operation that coincided with the first [WSL 1 blue screen](platforms.md#wsl-windows-subsystem-for-linux) (no cause is claimed). `tests` comes after the first upload for the same reason:
`test_install` has an installed-copy test that renames the directory of a running script; it skips on WSL 1 with that reason while a second test runs the WSL 1 path through the fixture seams.

### Real scenarios and where each one runs

| Scenario | Fixture test (`tests/platform/test_wsl.sh`, runs anywhere) | Real run (`wsl.yml`, phase of `tests/platform/wsl-ci.sh`) |
|---|---|---|
| Detection on WSL 1 and WSL 2 | `test_the_wsl1_kernel_text_*`, `test_the_wsl2_kernel_text_*`, interop file, plain Linux, macOS and Windows | `facts` |
| Plan is the inner plan plus notes | `test_the_wsl_plan_is_the_inner_plan_plus_two_notes` | `upgrade` |
| Old git, accept the offer, blocked commit | (module dispatch only) | `upgrade` |
| Rerun does nothing to git | `test_a_wsl_refresh_with_nothing_stale_prints_nothing_at_all` | `upgrade` |
| Windows git never mistaken for the WSL git | `test_a_windows_git_is_never_taken_for_a_git_of_the_distribution` | `facts` (`git.exe` on PATH) |
| The two setups are explained | `test_a_reachable_windows_git_is_explained_as_a_separate_setup` | `upgrade`, checked when `git.exe` is on the PATH inside the distribution; otherwise recorded as not exercised |
| Timer without systemd, WSL 1 and WSL 2 | `test_with_timer_is_refused_on_wsl1_*`, `..._wsl2_*` | `upgrade` |
| Timer with systemd | `test_with_timer_goes_on_when_systemd_runs_*` | WSL 2 |
| Repository and checkout under `/mnt/c` | none possible | `mount-for-user` and `mntc` |
| `install` from the installed CLI | `test_an_install_from_the_installed_copy_on_wsl1_never_renames_*` | `probe`, `installed-cli` |
| Rocky or Fedora in WSL | `test_the_wsl_module_for_an_rpm_distribution_wraps_the_rpm_module` | WSL 2 only |
| A typed yes and a typed No at the prompt | none (`test_gitup` drives the prompt through `script` outside WSL) | `upgrade` with consent `typed` |
| A `metadata` mount of `/mnt/c` | none possible | `mount-for-user metadata` and `mntc metadata` |
| Not WSL: nothing changes | `test_the_class_outside_wsl_is_unchanged`, `test_with_timer_is_unchanged_outside_wsl` | the Linux suite |
| Test files that apply | | `tests`, `GSG_TEST_JOBS=1` |

## CI on real platforms

`.github/workflows/platforms.yml` runs what no unit test can: real containers, a real VM and real Windows installs, on disposable GitHub-hosted runners. It is not a pull request check
and not part of `tests.yml`. It runs only by `workflow_dispatch`.

- **Starting it.** By hand only: `gh workflow run platforms.yml --ref BRANCH` runs every job; `-f only=unit` runs only the `facts` job and `platform-unit` (the launcher and module unit tests), a quick check while iterating. There is no push, pull request or schedule
  trigger on purpose: a run costs hours of hosted runners and its answer changes only when the product or a pinned image does; run it before a release and when `lib/gitup/gitup*.sh`, the platform scripts or a pin change.
  A branch can iterate with a temporary `push:` trigger, which must not be merged. Third-party actions are pinned by full SHA; Dependabot proposes their updates ([agents.md](agents.md#dependabot-pull-requests)). The concurrency group names the commit.
  Job logs are readable through the API only when the whole run has ended; every job uploads its log as an artifact (`gh run download RUN -n NAME`).
- **The runners.** `ubuntu-24.04` with rootless podman and cgroups v2, `/dev/kvm` made usable by a udev rule, qemu from apt; the `facts` job
  records the versions of a run. `windows-2025` is elevated and has winget with `Git.Git`.
- **The macOS system job (#189).** `macos-system` runs on `macos-15` (arm64) and starts `tests/platform/macos-system-e2e.sh` as
  root, after installing the formulae of [system-install-macos.md#requirements](system-install-macos.md#requirements). A branch dispatch
  proves the LaunchDaemon from enrolment to teardown, the same way #188 proved the Linux timer: sandbox keys and a machine-local HTTPS
  origin, never the project key.
  - **Sandbox release.**
    - The checkout's files (tracked and untracked, never its `.git`) go into a throwaway repository under `/private/var/tmp`.
    - Its `lib/install/allowed_signers` holds a key made on the runner; the checkout's own file is never edited.
    - The tag `v<VERSION>` is signed with that key on `main`, with the helpers of `tests/support/release_key.sh`.
  - **Local origin.**
    - A bare copy is served read-only by `python3`'s `http.server` over TLS on `127.0.0.1`, as `https://localhost:<port>/gsg.git`.
    - Its throwaway CA is appended to the CA file Homebrew git reads. The script reads that file's name from
      `GIT_CURL_VERBOSE` (`/etc/ssl/cert.pem` on macOS 12: Homebrew git links the system libcurl), prints it, and puts the
      original bytes back.
  - **The run:**
    1. clone the source root-owned from that origin;
    2. `install --system --trust-homebrew-owner <owner> --auto-update`, then check the gitconfig keeps its owner from before
       install (the Homebrew owner for a new file; the arm64 image's file is root-owned, from its `sudo git lfs install --system`);
    3. two throwaway accounts: blocked commits, `status --system`, and `doctor --system --with-repos` (each account has a
       repository whose `commit-msg` event is off, and the audit must name it);
    4. publish `v<x.y.z+1>` with a marker file, `launchctl kickstart`, and wait (bounded) until the job has run and
       `launchctl print` says `state = not running` (right after the kickstart it says `xpcproxy`, a job still being spawned), then
       check it exited 0;
    5. `status --system` names the new generation, the update record says `updated`, and a hand `update --system` says
       current;
    6. `uninstall --system`.
  - **Teardown checks:** the plist and machine folders are gone and `launchctl print` fails; the Homebrew gitconfig and the CA file
    compare byte-identical to their copies from before the run; the server has stopped and the other LaunchDaemons are unchanged. The
    EXIT trap runs the teardown after a failure too.

  The same script serves the manual root run on the Intel Mac (prefix `/usr/local`). It refuses an account that already exists. Read the
  `macos-system` artifact: `launcher.log` (every PASS and FAIL line), `summary.txt`, `facts.txt` (prefix, owner, the gitconfig's owner before
  install, origin, the CA file), `exit-codes.txt`, `ld-update.log` (the LaunchDaemon's own log, copied before the uninstall removes it) and each
  step's output. The job fails on any FAIL. Pinned by `test_the_macos_system_job_runs_the_e2e_as_root_on_arm64_and_uploads_its_logs`.
- **The Windows system job (#190).** `windows-system` runs on `windows-2025` (elevated) and starts `tests/platform/windows-system-e2e.sh`, whose
  Windows half is `windows-system-e2e.ps1`. Both refuse outside GitHub Actions: they make accounts, change a user right and add a
  root certificate. The release is a sandbox one, as in the macOS job, served from `https://localhost` with a throwaway CA.
  - **The certificate.** The CA also signs an empty revocation list, served over plain HTTP, for the revocation check of Git for Windows
    without a system config. The CA goes into the machine's root store and is deleted at the end.
  - **Two standard accounts**, one with the batch logon right given by the test, one without.
  - **The run:** refusals (a source a person owns, a foreign task of our name, whose refusal must name the commands to look at it and delete
    it, a changed `SYSTEMROOT`), `install --system --auto-update`, clean and blocked commits of both accounts and their attempts to write machine
    files, an S4U registration probe (#211: each variant as administrator and from a SYSTEM task, one line each in `s4u-probe.txt`, one
    PASS line), `status --system`, `doctor --system --with-repos` with the profile loaded, then unloaded (exit 2; both accounts must be
    `incomplete` with the reason of the [known limit](system-install-windows.md#the-account-audit-doctor---system), with the batch right too, and
    no other row), `doctor --account-report` run as each of the two accounts, an audit stopped by TERM during its check task (started by its
    MSYS path with spaces; no task, folder or process of the account may be left), a release installed through the task, an uninstall blocked by an open file and its retry, and an install where Git has no system config.
  - **Compared before and after:** user rights, tasks outside `\Microsoft\`, group members, the machine `Path`, the bytes and access list of the
    system config, and each account's `.gitconfig` and git-secret-guard state across the update and the uninstall.

  A failed precondition is a `FAIL` and ends the run; every check prints `PASS` or `FAIL` with the measured value, and a `FAIL` the wanted one
  too. The teardown is checked as well (each step, then no folder, task, account, CA or private temporary folder left) before the verdict.
  Read `launcher.log` (every PASS and FAIL line), `summary.txt`, `facts.txt`, `update.log`, the task as XML (`task-installed.xml`, `task-updated.xml`), the access lists (`acl-*.txt`),
  `gitconfig.before`, `.installed`, `.updated`, `.uninstalled` and `.after`, `s4u-probe.txt`, and each step's output in the `windows-system`
  artifact. Pinned by `test_the_windows_system_job_runs_the_e2e_and_uploads_its_logs`.

### What the runner needs

- **`containers-suite` checks out with `fetch-depth: 0`** for the v1.5.1 tag ([the copy rule](#testsplatformubuntush-the-repeatable-container-run));
  `containers-upgrade` runs no suite and keeps the default depth (`test_the_container_suite_job_checks_out_all_tags_and_the_workflow_runs_on_dispatch_only`;
  the staged commit: `test_the_staged_checkout_is_one_commit_of_the_copys_files_that_install_can_read`).
- **The container suite runs one test file per core, at most 4 (`SUITE_MAX_JOBS`)**: one file at a time took about 53 of the 55 minutes
  `SUITE_TIMEOUT` allows.
- **Debian 13 prepare.** `software-properties-common` does not exist on Debian; the package list is per distribution (`apt_prerequisites`), the Debian default is the source build (no Launchpad PPA is tried), and the
  stock `git` is installed as on Rocky (a doctor test calls `/usr/bin/git`).
- **Rocky containers need `/etc/shadow` at mode 0400** (`rpm_fix_shadow`): at the image's 000 every non-root `sudo` fails with "PAM account
  management error" under the runner's rootless podman. A fixture, not a product change.
- **The Rocky VM guest runs with `/usr/local/bin` first on `PATH`** (`bash -l`), as the product tells a user to do; a Rocky 9 login shell lists `/usr/bin` first.

### Rocky VM (SELinux enforcing)

`tests/platform/rocky-vm.sh` boots the dated image `Rocky-9-GenericCloud-Base-9.8-20260525.0.x86_64.qcow2` (SHA-256 in the script, taken from the file's CHECKSUM) under qemu with KVM, cloud-init and an
ed25519 key; the ssh forward is bound to 127.0.0.1 and the guest has no display (`-display none`: `-nographic` cannot be combined with `-daemonize`); the guest script runs under `bash -l`. `tests/platform/rocky-vm-e2e.sh` runs inside it: `getenforce` must say `Enforcing`, then the Rocky E2E (source install, takeover,
dnf update control, restore), plus labels (`stat -c %C`, `matchpathcon`, `restorecon -n -v`), `ausearch -m AVC,USER_AVC` from the start of the run, and `sshd` serving a real push and clone over ssh through
`/usr/bin/git-receive-pack` and `/usr/bin/git-upload-pack` while the takeover is active (the server's `agent=git/...` shows which git serves).
Without a writable `/dev/kvm` the launcher exits 3, unless `GSG_VM_ACCEL=tcg` is set (TCG software emulation is much slower; not run).

**Why the source route installs symlinks.** git installs its siblings as hard links, so git and 150 other names were one inode that the policy labels `bin_t` under `/usr/local/bin` but `usr_t` under `/usr/local/libexec/git-core`:
a real `restorecon -R /usr/local` relabelled `/usr/local/bin/git` to `usr_t`. The source route passes `INSTALL_SYMLINKS=1` to `make`, so the installed names are symlinks to `git`, `git` has one name
and keeps `bin_t`. **The fix applies to new builds.** A build made before `INSTALL_SYMLINKS=1` has hard links, and at the same pin it is not rebuilt (the Rocky `bump` scenario runs `install --upgrade-git` again over such a build: no plan, the hard links stay).
Its first rebuild is the next pin bump: the copy uses `cp --remove-destination`, so each hard link is replaced by a symlink (the same scenario checks `stat -c %h /usr/local/bin/git` is 1 and `libexec/git-core/git-merge` is a symlink afterwards). Until then an administrator who runs `restorecon -R /usr/local`
on such a machine gets the old behaviour (`/usr/local/bin/git` becomes `usr_t`). Removing the files the MANIFEST lists and running `install --upgrade-git` again rebuilds at once.
The separate programs in `libexec/git-core` (`git-remote-https` and the like) are `usr_t`, as the policy says, from the day they are copied. The takeover judges the target of a symlinked sibling (`gitup_tk_check_owner`) instead of the 777 mode of the link.
What the VM and a real machine showed: [Rocky VM record](#rocky-vm-record).

### Windows

The `windows` job runs on `windows-2025` (elevated). `tests/platform/windows-gitup-e2e.ps1 -Scenario NAME` first installs Git for Windows 2.53.0.3 over the image's git
(`/ALLOWDOWNGRADE=1` is for this fixture only; the digest `bc88381e...` equals the release's own table), then drives `bin\git-secret-guard.cmd install --upgrade-git`. The installer route needs winget off `PATH`, so those scenarios remove it for the product only.
Scenarios: `winget`, `inuse-winget`, `inuse` (installer route), `killed`, `signature`, `rerun` ([results](#windows-upgrade-runs)).

**Which git counts as upgraded (#204).** The installer route installs the `tools.lock` pin, and the check expects that version. winget installs whatever its catalogue holds, so `winget` and `inuse-winget`
read the version winget lists for `Git.Git` before the upgrade and expect exactly that one (`2.56.1.2` is `git version 2.56.1.windows.2`, three parts are `.windows.1`). The check fails when winget lists no
version it can parse, when git stayed at the old version, and for any version below 2.54.

**Not possible on the runner:** a typed answer at a real prompt (a ConPTY there returns no text of any child, not even `cmd /c echo`) and a real UAC decline. A person at a console must do these.

## Maintainer notes

- **shellcheck digests.** koalaman publishes no digests for the release tarballs; `SHELLCHECK_SHA256_X86_64` and `SHELLCHECK_SHA256_AARCH64` in
  `tests/platform/ubuntu-container.sh` were computed once from the downloads.
- **Deriving the mount table.** Podman's default masked and read-only paths are strings in its binary:
  `strings "$(command -v podman)" | grep -oE '/(proc|sys)/[A-Za-z0-9_./-]+'` (the Go strings run together, so read them by name). Probing a
  mask needs a path that exists: crun skips an absent masked path (no mount, rc 0), and `--tmpfs` on sysfs fails with `Permission denied`.
  Use an existing directory, for example `--security-opt mask=/sys/devices/virtual/misc`; the mask then shows as a `tmpfs` mount at exactly that
  mount point, which the check reports as stray until it is added to `ISOLATION_MOUNT_RULES`. The mount and `/dev` baselines
  (`ISOLATION_MOUNT_RULES`, `ISOLATION_ALLOWED_DEV`) were derived on the 24.04 image; check them on each new image before trusting a run.
- **Entering the platform container from a shell.** `podman exec` needs the same `env -i` environment the script uses
  (`env -i HOME=<scratch> PATH XDG_RUNTIME_DIR XDG_DATA_HOME XDG_CONFIG_HOME LANG=C.UTF-8 podman exec ...`); a plain shell's podman falls back to
  cgroupfs and crun fails with `cgroup.procs: Permission denied` (rc 126). A container started with `sleep 7200` for iteration exits after two hours.
- **Container script chain.** `ubuntu.sh` (host launcher, the trust boundary) -> `ubuntu-container.sh` (root; sourceable, `main`
  runs only when executed) -> `ubuntu-e2e.sh` (`gsguser`), tested through `--dry-run` and sourced functions by `tests/project/test_platform.sh`
  (skipped on Darwin). Helpers there: `isolation_with`, `dev_baseline`, `ns_fixture`, `baseline_with`, `mountinfo_fixture MP[=FSTYPE]`,
  `gua_container_ppa` (`tests/gitup/test_gitup_apt_ppa.sh`). `ubuntu.sh` must never mention `--skip-isolation` (`tests/project/test_mac_runner.sh`). `install_git_ppa` is a
  wrapper over the product's `gitup_apt_ppa_apply`; a failed disable makes it return 2 and no source build runs (its root `apt-get install` would trust a PPA that may still be
  enabled). `--phase upgrade` (`tests/platform/apt-phase.sh`, then `apt-upgrade-e2e.sh` as `gsguser` with sudo) is the real `install --upgrade-git`; `ubuntu.sh --os`
  chooses the pinned image and passes `--expect-os ID:VERSION` for the isolation check.
- **Mac runner gotchas.** `stage_checkout` runs `git init` in the copy (`tests/project/test_quality.sh` uses `git ls-files`) and commits its files (`install` refuses an unborn HEAD); BSD `mktemp -t`
  appends a suffix; macOS bash rejects a regex repetition over 255.
- **Never draw a random secret in a real-scanner test:** betterleaks' `generic-api-key` skips a value holding a stopword, so a random draw
  passes now and then. Use seeded samples built from fragments (as `test_exemptions_real` does).

## Records

Dated results of real runs, kept as evidence; the procedures above are what runs today. "Before 2026-11-18" means a run of the previous
repository, before this one started over.

### WSL results

`wsl.yml` on hosted `windows-2022`, before 2026-11-18, read from each run's `results.txt` artifact. All passed unless said:

- **Ubuntu 22.04 (stock 2.34.1) and 24.04 (stock 2.43.0, PPA route), WSL 1 and 2:** detection, `install --upgrade-git` to 2.56.0, blocked and
  clean commits, nothing offered on a rerun, the separate-setups note with `git.exe` on the `PATH`. `--with-timer` works on WSL 2 (systemd is
  pid 1) and is refused on WSL 1 with nothing changed. Test files pass; WSL 1 skips the real-rename test and two tests that need systemd-analyze.
- **The installed CLI on WSL 1:** renaming the directory of a running script fails there (`Permission denied`) and works on WSL 2, hence the
  pin on WSL 1 only (`install_pins_running_script`). Build 20348 ran it without a crash; the 17763 host is not cleared by that.
- **`/mnt/c`:** without `metadata` every file shows mode 777 (install removes group and other write bits from its copy); with it `chmod` holds,
  except for files `cp -a` copied from a drive with no modes. With the drive mounted for the user, a repository and an install from a checkout
  there work and leave nothing group or other writable; mounted for root only, the user cannot prepare either.
- **Typed answers (Ubuntu 22.04, Rocky 9.8):** a typed No changes nothing (exit 1); a typed yes upgrades. On Rocky the second prompt
  (takeover) took a typed `n`. Answers typed before their prompt were lost (cause not established), hence the harness rule above; whether a
  real terminal loses type-ahead is untested.
- **Rocky 9.8 on WSL 2:** the RPM source route as outside WSL, plus the WSL notes; the takeover offer repeats on a rerun, as outside WSL.
- **Fedora 44 on WSL 2:** stock git is 2.56.0, nothing offered. The image has no `awk`, which `install` now names with its package `gawk`
  (`test_a_missing_awk_is_refused_by_install_with_its_package_not_found_out_at_the_first_commit`).
- **Rocky and Fedora on WSL 1:** `wsl --import` of the vendor tars fails (`Unspecified error`) in every form tried; cause unknown.

### Hosted Mac record

A `macos-suite` run before 2026-11-18 on `macos-26` (arm64, macOS 26.7.2, Homebrew git 2.56.0 and bash 5.3.20, `/usr/bin/awk` as `bwk`)
passed in about 22 minutes, every macOS-only test included. Most skips were the RPM source route tests, which need GNU `find`; Apple Git
2.50.1 on that image ignores `hook.<name>.command`. An Apple Git at the floor (2.54.0) was checked only by hand on a maintainer's Mac.
The first runs found a product bug: Homebrew bash 5.3.20 starts a process substitution child with SIGINT ignored, so Ctrl-C left `git hook
list` running after `status` ended. Hence the CLAUDE.md rule that a git Ctrl-C must stop never runs inside `< <(...)`
(`test_the_hook_list_call_runs_in_the_foreground_not_in_a_process_substitution`).

### Results

The final full `platforms.yml` run before 2026-11-18: all 24 jobs passed, the whole suite in each of the three suite containers. What it proved:

- **apt `--phase upgrade`:** Ubuntu 24.04 (PPA, `.sources`), 22.04 (PPA, `.list`) and Debian 13 (source build); the default phases (install
  E2E, whole suite) on all three.
- **RPM:** Rocky 9.7 (source route, takeover, dnf update control, restore, interrupts); Fedora 44 (package route); Fedora 44 with an old
  git-core installed (passed after a fix: dnf answered `already installed. Nothing to do.`); `sudo` with a real password prompt (a wrong
  password builds nothing); a takeover restore with the network off; a root run with no `sudo`; a real pin bump from a 2.55.0 build.
- **Rocky 9.8 VM**, SELinux enforcing, KVM: the [Rocky VM record](#rocky-vm-record). Windows: [Windows upgrade runs](#windows-upgrade-runs).
- **Desktop's bundled git** (2.45.3): finishes a commit with exit 0 and no output ([below](#github-desktops-bundled-git)).

On 2026-11-06 the 24.04 (PPA) and Debian 13 (source) `--phase upgrade` also passed from an arm64 Mac through podman machine.

**What the git-core PPA carried on 2026-11-04** and the route that gives: 20.04 2.50.1 (source; its add-apt-repository writes the key as
`git-core_ubuntu_ppa.gpg` with underscores, which the check also reads), 22.04 and 24.04 2.56.0 (PPA), 25.10 2.54.0 (at the floor), 26.04
and later 2.56.0 (package or PPA).

### Rocky VM record

From the VM job of the [Results](#results) run: no AVC record across the install, the takeover, an ssh push and clone through the taken-over
links (served by git 2.56.0, then 2.52.0 after the restore) and the restore. `/usr/local/bin/git` is `bin_t` with one link, the
`libexec/git-core` programs `usr_t` as the policy says; `restorecon -n -v` reports nothing, and after a real `restorecon -R /usr/local` `git`
stays `bin_t`. The policy lets `httpd_t`, `sshd_t` and `git_script_t` execute both `bin_t` and `usr_t` (`sesearch`); no confined process ran
in the VM.

On a real Rocky 9.7 machine, by hand, before 2026-11-18: a rebuild over a hard-link build gets symlinks and keeps `bin_t` through a real
`restorecon -R /usr/local` (whose only git change was `gitweb.cgi` to `httpd_sys_script_exec_t`), and a CGI script under httpd
(`httpd_sys_script_t`) ran both gits, the separate `usr_t` programs and `git ls-remote` over HTTP in both layouts with no execute denied.

### Windows upgrade runs

`platforms.yml` `windows` job on `windows-2025`, before 2026-11-18 (`winget` and `inuse-winget` predate #204's version check):

- `winget`: route `winget`, `--scope machine`; winget checked the installer hash and upgraded; a fake key blocked (scope kept: not asserted).
- `inuse-winget`, `inuse`: with Git Bash running, winget's installer failed at once and the silent installer hung (15 minutes until killed),
  git unchanged both times; hence exit 19, which now stops before either starts and names the programs.
- `killed`: an installer killed 12 seconds in left git half-installed (no `Git_is1`, no `bash.exe`); hence `gsg-bash.cmd` and the installed
  `.cmd` name that state (exit 127). Running the kept installer by hand repaired it.
- `signature`: a lock pinning another signer: exit 10, both subjects named, git unchanged; the real lock then upgraded.
- `rerun`: the `.cmd`'s second leg refused (dead proxy) and said the git upgrade was the only change; without the proxy it completed.

These runs also found that the runner's `Get-AuthenticodeSignature` failed under a PowerShell 7 parent; it now resets `PSModulePath`
(`bin/gsg-gitup.ps1`).

**By hand, before 2026-11-18** (Windows Server 2019, no winget, elevated): the upgrade from 2.53.0.3 to the pin kept the install directory,
components and options (`Git_is1` differed only in `InstallDate`), `etc/gitconfig` byte for byte and the file set; the runner's `-Wait`
followed the installer's helpers. The 2.53 installer under `/VERYSILENT` without `/ALLOWDOWNGRADE=1` stopped on a "really downgrade?" box
(hence exit 17). A CAPI2 trace showed revocation read from the cache only, status still `Valid`. Install, rerun, `status`, `doctor`,
`--replace-hooks-path`, uninstall, and blocked and clean commits worked from Git Bash and PowerShell with no jq on the machine; also checked:
`doctor --recheck`, the reminder, doctor on a worktree and on a repository with the hook disabled, the restore on uninstall, a foreign
scanner moved aside and restored, the user's `jq` left alone, `.secret-scan-ignore`, `--no-verify`, and a broken probe repository blocking
(Git Bash only).

**Not yet run:** a real UAC decline by a person, a typed yes at a real prompt, a Windows client, and an invalid signature (the
`signature` scenario has a valid one by another signer).

### GitHub Desktop's bundled git

A git older than 2.54 ignores `hook.<name>.*` configuration without a word. `tests/platform/old-git-e2e.sh` installs the hook with a current
git, then commits a fake key with the current and with an old git under the same home. Before 2026-11-18, git 2.45.3 built from source and
the git of the Desktop 3.4.13 `.deb` both finished the commit with exit 0 and **no output at all**. **Commits made by Desktop's bundled git
binary alone are not scanned**; on Linux the [Desktop link](platforms.md#github-desktop-on-linux) runs the hook through `core.hooksPath` wrappers instead.

**The link, measured on Fedora 45 (2026-11-13)** with Desktop 3.4.13.linux1 and its real git 2.45.3 in scratch repositories:

- `renderer.js` resets `LOCAL_GIT_DIRECTORY` and deletes `GIT_EXEC_PATH` before any git call, so a replacement git directory (the first design) cannot work.
- `core.hooksPath` in `GIT_CONFIG_PARAMETERS` (scope `command`) is honoured and beats a repository's own (scope `local`); it survives both of
  Desktop's network branches (`credential.helper=desktop`; the preview branch with `GITHUB_DESKTOP_PREVIEW_FEATURES=1`), and the install check
  runs both with a fake token. Our hook runs unchanged under 2.45.3, and the repository's own hooks keep their arguments, stdin and status.
- **Cost:** one bash and one git per wrapped hook, about 7 to 10 ms a run (a 30-commit rebase 0.03 s to about 0.5 s). The suite counts
  processes, never time
  (`test_a_checkout_through_the_wrappers_starts_one_bash_and_one_git_per_hook_run`): a time ceiling failed on macOS CI.
- The `.desktop` entry survives GLib's parser for awkward directory names
  (`test_the_launcher_exec_survives_desktop_entry_parsing_and_git_parameter_parsing_for_awkward_paths`). The link sets no `GIT_SSL_CAINFO`, as Desktop does not when `LOCAL_GIT_DIRECTORY` is set.

**Not measured:** a real Desktop GUI run, Desktop started other than from the menu, a Desktop built differently from 3.4.13, the Flatpak and
Snap builds, a slow disk or a repository with many more hook events.

**Owner's check in the real GUI, still to do** (record the result here):

1. `git-secret-guard install`, then quit Desktop completely and start it from the applications menu.
2. In a scratch repository add a file with a fake token and commit it in Desktop: the commit must be blocked and the message shown. A clean commit must pass.
3. Sign in, fetch, push and an LFS action must still work (the credential helper and the LFS filter are Desktop's own).
4. A repository with husky or other hooks must still run them.
5. `git-secret-guard status` and `doctor` must show `GitHub Desktop: linked`.

Result: not yet recorded.

### System install (Rocky VM)

[`install --system`](system-install.md) needs root, so `tests/run.sh` covers it through the non-root test seam
(`tests/install/test_system_*.sh`, `tests/inspect/test_system_inspect.sh`) and the real thing is run by hand on the Linux test VM:
Rocky 9, SELinux enforcing, git 2.56 in `/usr/local/bin` and the packaged 2.52 in `/usr/bin`, fapolicyd only for its own run. Each run uses a root-owned
copy of the tree outside every home, throwaway accounts made with `useradd -m` (one mapped to SELinux `user_u`), fake values from the
repository's `fake_*` helpers (never printed; every output was checked for them), and ends with a before/after snapshot of `/opt`,
`/var/lib`, the system configs and the accounts that must match. Maintainer-reported results, recorded 2026-12-16:

| Area | What was checked | Result |
|---|---|---|
| Per-user commands unchanged | every command without `--system`, main and branch from the same path, stdout, stderr and status compared byte for byte | identical, apart from the help text's new `--system` lines |
| Clean start | a tree owned by an account or in its home refused; relative start refused; a test seam as root refused (exit 2); hostile `BASH_ENV`, `ENV`, `LD_PRELOAD`, `PATH`, `GIT_*` and an exported function, from a world-writable folder, reach no process after the clean start (the caller's own bash still reads `BASH_ENV`: hence the documented `env -i`); an account gets `must be run as root` | as documented |
| Install | root umask 077: generation 755/644, private state 700/600; rerun `already installed`; one changed byte publishes the next generation and keeps the previous; prune keeps two | as documented |
| Commits | both accounts, no per-user install: clean commit passes (TruffleHog at commit-msg), a staged fake key blocked at pre-commit, a fake token in the message blocked at commit-msg, no value shown; the same under a noexec `/tmp` and as `user_u` | blocked / passed as expected |
| Accounts cannot write | `/opt/git-secret-guard`, a generation, `/var/lib/git-secret-guard`, the lock, the pending record, `/etc/gitconfig` | refused |
| Hardened | `/opt` bind-mounted noexec: refused with the noexec cause, nothing changed; `--tools-from` without network installs, a missing or changed archive refused before any change | as documented |
| Machine folders | a link, mode 777, a group-writable `releases`, an account-owned `/var/lib/git-secret-guard`, before and after an install | refused, naming the folder |
| Lock | simultaneous installs, a live holder (refused after about 30 s, 31 tries), a dead holder and a reused pid (lock broken) | as documented |
| Uninstall | an existing config byte for byte back; a created config deleted, or kept when it gained a key; a key changed by hand refused; nothing installed `nothing to do` | as documented |
| Interrupted runs | 24 SIGKILLs during fresh installs, upgrades and uninstalls (each phase), TERM, INT and HUP | every one recovered with the next command; no commit passed unscanned, no event key named a missing generation |
| fapolicyd | fapolicyd 2.0.1 enforcing: install refused with the fapolicyd cause, nothing changed; the first install with fapolicyd stopped, its generation's files trusted afterwards, then the commits of two accounts; with one rule on the releases folder (`fagenrules --load`), an upgrade and one account's commits; trusting one generation's files as printed before cannot be followed (the rollback removed it; each upgrade has a new id); a source-built git untrusted for accounts (root needs it trusted too: fapolicyd 2.0.1's `uid=0` rule has `trust=1`, found by the #188 run; [hardened machines](system-install.md#hardened-machines)) | the rule works; [the step install prints](system-install.md#hardened-machines) |
| Narrow sudo | the documented entry for an admin group: `install --system` (twice), `status --system` and `uninstall --system` run, the `--tools-from` line not run; an extra flag, another folder, other commands, shells, `sudo -E` and setting or keeping `BASH_ENV`, `ENV` or `SHELLOPTS` refused by sudo; `sudo /bin/bash ...` matches where `/bin` links to `/usr/bin`; a kept `TMPDIR` is never used by root | as documented |
| Lifecycle, final code | install and rerun; an upgrade (scanners kept from the previous generation); `status --system` as root and as an account; plain `status` and `doctor` of a system-only account through the generation CLI; its commits; per-user to system and back; `uninstall --system` | as documented; the account's home listing identical before and after the root uninstall |

Planned native runs not yet recorded (as of 2026-12-16): Ubuntu with AppArmor (N9) and the git 2.54 floor (N10).

### Auto-update through the real Task Scheduler

Run by hand on 2026-11-23, not by a workflow: a Windows Server 2019 test machine (build 17763), Git for Windows 2.56.0, Git Bash driven over ssh
with a key. Two runs, each from a clean profile (no install, no task, no hook configuration, no `~/.local`, no `~/.gitconfig`): a clone over HTTPS
with `main` at `v1.2.0`, `bin/git-secret-guard install --auto-update`, and `v1.3.0` as the newest tag of the origin. In run 1 the user was logged on
at the console while the task ran; in run 2 nobody was logged on from start to end (`query user` listed no session).

- `install --auto-update` registers an hourly task, `Logon Mode: Interactive only`; `status` and `doctor` are clean; commits are scanned.
- **User logged on:** `schtasks /Run` and the task's own trigger updated 1.2.0 to 1.3.0 (record `result=updated`), then said `current`.
- **Nobody logged on, Interactive:** `schtasks /Run` reports success and **nothing runs** (event 332, no record), the own trigger likewise;
  13 minutes later `status` and `doctor` still said nothing (doctor's never-ran rule needs more than 4 hours).
- **Nobody logged on, the principal changed to S4U by hand:** both ways updated as with the user logged on.
- After the update the checkout was at `v1.3.0^{commit}` and `status` and `doctor` showed `last check ... current`. `uninstall` removed the
  task and every installed part; left behind were the scanners (no `--remove-tools`), the empty `~/.local/share` and `~/.local/state` and a
  0-byte `~/.gitconfig`, which the [Uninstall](install.md#uninstall) section does not list.

The S4U rows are an observation, not a supported setup; what they mean and what was not run is in the
[maintainer notes](autoupdate-maintainer.md). The suite is unchanged by these runs: `tests/run.sh` registers no task on any machine, and
`tests/autoupdate/test_autoupdate_schtasks.sh` still drives install, status, doctor and uninstall through the recording stand-in
`lc_schtasks_standin`.

### The released one-line installer, v1.5.0

Run by hand on 2026-12-04: the README one-liners against the public release, as throwaway standard users on Rocky Linux 9.8, an Intel
Mac (macOS 12.7.6, SSH logins only) and Windows Server 2019 (PowerShell 5.1). All checks passed on all three: a full clean clone at
v1.5.0, the pinned scanners, both hook events with `core.hooksPath` unset, clean `status` and `doctor`, a blocked fake key (not printed), a
clean commit, a current second run, `uninstall`. Auto-update: the systemd timer and the hourly task; on a Mac without a desktop login
`--auto-update` is refused before any change (#89) and the installer falls back to a plain install. On Windows the redirected output had no
marks, the second run left `Path` alone, SmartGit was not modified. Not covered: macOS with a desktop login (launchd).

### The released one-line installer and the upgrade from 1.5.1, v1.6.0

Run by hand on 2026-12-06 on the same three machines, fresh throwaway users, the public release only. v1.6.0 is the first release with a
signed tag ([Signed releases](auto-update.md#signed-releases)).

- **Fresh install** (the README one-liners): every v1.5.0 check again, plus the release key recorded in the state's `allowed_signers`
  with the release key's fingerprint and `tag v1.6.0 at HEAD is signed by this key, a verified release` printed; a secret only in the
  message blocked by `commit-msg`; the macOS trufflehog row shows `<file>:<line>` (#121).
- **Upgrade from 1.5.1** (installed by hand from a clone at `v1.5.1`, since the bootstrap always takes the newest tag): Linux, the timer's
  service updated to 1.6.0; Windows, `update` by hand (the task cannot run for an SSH-only user,
  [Auto-update on Windows](auto-update.md#auto-update-on-windows)); macOS without a desktop login, the one-liner again, which printed the
  verified-release line. 1.5.1's own update checks no signature; the 1.6.0 install it started recorded the key. Afterwards everything said
  1.6.0, the timer or task remained, and a fake secret was still blocked.
- **`uninstall`** removed the hook config, the installed copy, the state with the key record, the CLI link, the timer, the task and `Path`
  entry, and the `~/.zprofile` block; it kept the scanners and the clone, as documented.

Result: every install, upgrade, scan and uninstall check passed. One check of the test plan did not hold as written: `status` shows neither
the release key nor whether the release was verified. The install output confirmed the verification where an install checked the tag
(the fresh installs and the macOS one-liner upgrade); `allowed_signers` confirms only that the key was recorded. Not covered:
macOS with a desktop login (auto-update through launchd), and the Windows task started by Task Scheduler itself.

## SmartGit runs

The dated runs behind [what was and was not checked](smartgit.md#what-was-and-was-not-checked) in the SmartGit guide.

### The macOS spike (SmartGit 26.1)

Measured on a real Mac (macOS 26.7.1, arm64) with SmartGit 26.1.056 from `brew install --cask smartgit`; nothing below is inferred from the manual.

- **Bundle.** `/Applications/SmartGit.app`, `Contents/Info.plist`: `CFBundleShortVersionString` 26.1.056, `CFBundleVersion` 261056, `CFBundleIdentifier` com.syntevo.smartgit, launcher `Contents/MacOS/SmartGit`. The bundle holds a git at `Contents/Resources/git/bin/git` (**2.53.0**, older than 2.54: not scanned) and a `git-lfs` beside it (**3.7.1**, so the macOS bundle does include LFS).
- **Settings directory.** `~/Library/Preferences/SmartGit/<major>.<minor>` (here `26.1`), next to `smartgit.vmoptions` one level up. Files: `preferences.yml` (mode 0600), `smartgit.properties`, `logs/log.txt.0`, and secret files (`credentials.yml`, `passwords`, `evaluation`) that this tool never reads. The fixture `tests/fixtures/smartgit/macos-26.1/preferences.yml` is the real file with identifying values scrubbed.
- **The Git Executable.** Block `git:` of `preferences.yml` (2-space indent, flow-style lists elsewhere). *Bundled Git* after the setup wizard:

```
git:
  maxCount: 3
  alternatives: [/usr/bin/git, '${smartgit.install}/git/bin/git']
  executable: ${smartgit.install}/git/bin/git
  executable.absolute: /Applications/SmartGit.app/Contents/Resources/git/bin/git
  useOwnCredentialHelper: true
```

- **A plain absolute path works** in `executable:` (checked with `/usr/bin/git`, Apple Git 2.54.0, and with a symlink to it outside `alternatives:`): SmartGit logged `Git version is 'git version 2.54.0 ...'` and ran `<path> --version`, then used that git and read `~/.gitconfig` (including `hook.git-secret-guard.*`). `executable.absolute:` may equal the path or be absent (checked): SmartGit did not add it back.
- **Edited while closed:** accepted at the next start, and SmartGit rewrote the file during the run only in `vcsRecords.lastGitUsage` (a timestamp); `alternatives:` was not rewritten.
- **Edited while running:** the edit survived a clean quit (`osascript -e 'tell application "SmartGit" to quit'`) in this one run. SmartGit does rewrite the file while it runs, so a pending in-memory change could still overwrite an outside edit; hence the refusal while it runs.
- **"Other Git Executable"** was not clicked in the GUI; the written form above was run and accepted instead. Whether the wizard writes anything else (for example to `alternatives:`) for that choice is unknown.
- **The environment SmartGit gives git (measured for the Git LFS check).** SmartGit never ran `git lfs version` itself at startup (its log shows `git --version` and the `filter.lfs.*` lines of the git config only). With a logging wrapper as the Git Executable, the `PATH` seen by git was `<wrapper directory>:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin` when SmartGit was started the way the Dock does (`env -i HOME USER LOGNAME PATH=/usr/bin:/bin:/usr/sbin:/sbin open -a SmartGit`): SmartGit puts the directory of the Git Executable and `/opt/homebrew/bin` in front of what it inherited. Started from an interactive shell it also carried that shell's entries. That was measured on arm64 only (SmartGit 26.1.056). **Intel was read, not run:** the file `smartgit/system-properties` in `Contents/Resources/Java/smartgit.jar` of `smartgit-26_1_056-macos-x86_64.dmg` (sha-256 matching the Homebrew cask) has `executable.addHomebrewDirectoryToPath` (default true, "add `/opt/homebrew/bin` to the PATH on macOS") and `tools.prependGitBinToPath` (default true, "the Git binaries directory is prepended to the PATH"); the Intel build names no `/usr/local/bin` for this. Not measured at runtime: SmartGit on Intel, and how it handles a symlinked Homebrew git (`/usr/local/bin/git` pointing into the Cellar), that is whether the directory it prepends is the link's or the resolved Cellar one. Hence on Intel (`uname -m` x86_64, `smartgit_macos_path_suffix`) `/usr/local/bin` is added defensively, after `/opt/homebrew/bin` and before the system directories as macOS `/etc/paths` orders them; the target git there is normally `/usr/local/bin/git`, whose directory already comes first. `x86_64` is `uname -m` as the CLI's bash sees it: an x86_64 bash under Rosetta on Apple silicon reports it too and gets the Intel PATH, a superset of the arm64 one (not handled, as elsewhere in `lib/`). Any other `uname -m` value, or a failing `uname`, refuses the whole configure run before any change (`smartgit_lfs_plan` decides the launch path first, so no `brew install` is planned or run; the message names the problem). This is why the macOS LFS check runs under `env -i HOME PATH=<git directory>:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin` (Intel: `...:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`; override for tests only: `GSG_SMARTGIT_LAUNCH_PATH`). The measurement edited the real settings and `~/.gitconfig` with SmartGit closed, from full copies restored byte for byte afterwards.
- **Not measured on a Mac:** other major versions and a commit through the GUI. Linux: see the next section.

### The Linux spike (SmartGit 26.1)

Measured on Fedora 45 (host git `/usr/bin/git` 2.56.0, Flatpak 1.18.4) with the Flatpak `com.syntevo.SmartGit` 26.1.057 from Flathub and the official tarball `smartgit-26_1_057-linux-amd64.tar.gz`; nothing below is inferred.

- **Flatpak version.** `flatpak info` prints `Version: 26_1_057`; underscores are read as dots (`smartgit_find_flatpak`).
- **Settings.** Flatpak `~/.var/app/com.syntevo.SmartGit/config/smartgit/26.1/`, tarball `${XDG_CONFIG_HOME:-~/.config}/smartgit/26.1/`, `smartgit.vmoptions` one level up. Bundled state: `executable: ${smartgit.install}/git/bin/git` with `executable.absolute:` `/app/git/bin/git` (Flatpak) or `<install>/git/bin/git` (tarball, key order not kept). The flow list of `alternatives:` can wrap onto a continuation line. Fixtures: `tests/fixtures/smartgit/linux-flatpak-26.1`, `linux-flatpak-26.1-byhand`, `linux-tarball-26.1`.
- **After the four manual steps** SmartGit wrote `executable: ~/.local/share/smartgit/host-bin/git` and `executable.absolute: /home/<user>/...`: a `~/` value is read as that path (the absolute line wins) and judged inside the sandbox.
- **Bundled git.** 2.53.0 in both (`flatpak run --command=/app/git/bin/git com.syntevo.SmartGit --version` says `git version 2.53.0.dirty`; the `/app` path does not exist on the host, so the Flatpak's git is read through `flatpak run`, under the doctor time bound). `flatpak-spawn` is `/usr/bin/flatpak-spawn` inside the sandbox.
- **`flatpak ps`** keeps listing an instance for up to about ten seconds after a `flatpak run --command=...` ended, with a pid already gone; `--columns=pid,application` prints tab-separated lines without a header. The running check counts only live pids, so the tool's own probes never look like a running SmartGit.
- **`flatpak run` needs the session.** Under `env -i HOME PATH` it fails (`Can't find bus`), so the Flatpak verify runs in the installer's environment.
- **Cost.** Each Flatpak settings directory with a Git Executable (the bundled `/app/git/bin/git` or the wrapper) adds one `flatpak run --command=<git> ... --version`, under doctor's time bound, to `status`, `doctor` and `doctor --recheck` (`smartgit_add_settings`). Accepted: the git SmartGit runs is judged where SmartGit runs it.
- **Working directory.** The verify runs `flatpak run --cwd=~/.cache/smartgit-tmp` (an absolute path in the call), a directory under your home with the same path inside the sandbox, so it never depends on the directory install was started from. Confirmed by the real run of 2026-11-11.
- **Overrides.** In the by-hand spike `--user --show` was empty and `--system --show` held the permission made by hand. **The `--user` override alone is enough** (2026-11-11, `--system --show` empty): `flatpak-spawn --host /usr/bin/git --version` worked inside the sandbox; after `restore-smartgit` it fails again (`Portal call failed: org.freedesktop.DBus.Error.ServiceUnknown`, with the hint that `--host` only works when the Flatpak is allowed to talk to `org.freedesktop.Flatpak`).
- **Real run of the automated unit** (2026-11-11, Fedora 45, flatpak 1.18.4, SmartGit 26.1.057, host git 2.56.0). Install (rc 0), its verify inside the sandbox, a rerun ("nothing to change", every hash unchanged), `status`/`doctor` ("commits are scanned"), restore and a second install all ran as described in the SmartGit guide. The one leftover of a restore is an empty `~/.local/share/flatpak/overrides/` directory, made by `flatpak override --user` itself; it is not removed and is harmless. A pre-existing `~/.cache/smartgit-tmp` was used as it was (record `tmpdir=no`) and kept. **GUI commit** after that setup: a clean commit printed the summary line, a commit of a fake AWS key was refused, and SmartGit's log showed `Executing ... host-bin/git --version`, `Git version is 'git version 2.56.0'` and `host-bin/git lfs --version`.
- **Clicking OK in Preferences re-serialises the whole `preferences.yml`**: never edit while SmartGit runs.
- **Setup wizard.** A version directory whose wizard never reached *Finish* shows the wizard on every start; `startup` (with `evaluation`, `passwords`, `.backup/`) appears only after *Finish*, which also contacts the license server and writes `~/.gitconfig` with the wizard's name and email.
- **Running.** A java of the user whose command line holds `<install>/lib/bootloader.jar` (the Flatpak's shows `/app/lib/bootloader.jar`); `pgrep -u <uid> -f 'lib/bootloader\.jar'`.
- **Outside edit proven** (tarball): with SmartGit closed, both lines edited to a path outside `alternatives:`; at start SmartGit ran `<path> --version`, logged the version and left the file unchanged.
- **PATH.** The launcher (`#!/bin/bash --login`) passes the desktop session's `PATH` on; what git sees was not measured, hence the `/usr/local/bin:/usr/bin:/bin` suffix of the LFS check. SmartGit runs `git lfs` only on the wizard's Git page.
- **Not measured:** Snap and the `PATH` the Linux launcher gives git in a desktop session (Syntevo publishes no `.rpm`). The tarball, the authenticated push and a Git LFS action: next section; the `.deb`: the [Ubuntu run](#the-ubuntu-deb-run-2026-11-12).

### The Linux container runs (2026-11-12)

Rootless podman 4.9 on Fedora 45, image `fedora:45` with git 2.56.1, git-lfs 3.7.1, Xvfb, openbox and xdotool; the GUI was driven by clicks on the virtual display, nothing ran in a desktop session. The containers need `--security-opt seccomp=unconfined --security-opt label=disable --security-opt unmask=ALL` (GTK 3 of Fedora 45 decodes images through glycin, which starts bubblewrap, refused otherwise; SmartGit stopped at start with `SWTException: Invalid image`) and a non-empty `/etc/machine-id` (empty, the wizard's *Finish* fails with "Failed to detect a machine ID").

- **Tarball** `smartgit-26_1_057-linux-amd64.tar.gz`, SHA-256 `a33ec72fbc46132fae1ee26488fa185fdc4db9db7b7889bb43d5ffe7dda3096f` (equal to the published `.sha256` file), unpacked to `~/smartgit`. With `/usr/bin/git` present the wizard's Git page **preselects Other Git Executable `/usr/bin/git`** and shows its git and LFS versions; *Bundled Git* was picked to reach the state this tool exists for.
- **The tool on the tarball.** `install` printed the hint, `status` said `MISMATCH` and `doctor` a PROBLEM, `install --configure-smartgit` (rc 0) changed only the two lines and kept the mode, a clean commit through the GUI printed the summary line, a commit of a fake AWS key was refused in SmartGit's *Output* dialog, a rerun said "nothing to change", and `restore-smartgit` put the two lines back.
- **Install version.** `status` shows the tarball as `version unknown`. `com.syntevo.SmartGit.metainfo.xml` in the 26.1.057 tarball names release 23.1.4 (stale, never use it); the version is in `smartgit/build` inside `lib/smartgit.jar` (`buildNumber=261057`), not read because the tool does not depend on `unzip`.
- **First commit in an empty repository.** SmartGit made a commit `initial commit` itself and set the branch with `git update-ref`, no `git commit`, so no hook saw it; its tree was the empty tree `4b825dc`, so nothing could pass through it. The user's commit after it ran `git commit` and was scanned.
- **Restore after a GUI session.** SmartGit rewrites `preferences.yml` while it runs (`font: {family: Monospace, size: 10}`, `vcsRecords: {lastGitUsage: ...}`); `restore-smartgit` put the two Git Executable lines back and kept those, so the file differs from the one before install only by SmartGit's own writes.
- **Flatpak**, the host's system installation mounted read-only (same build 26_1_057, runtime `org.freedesktop.Platform` 26.08), session bus from `dbus-launch`. The wizard has no Git page there. Install (rc 0) and its verify inside the sandbox passed. A system override holding `org.freedesktop.Flatpak=talk` was present, so the record said `override=no` and this run says nothing about the `--user` override alone (proven on 2026-11-11, above).
- **Authenticated push.** Remote `http://127.0.0.1:8080/git/remote.git` (httpd `git-http-backend`, basic auth, a random password typed into SmartGit and never printed). SmartGit ran `host-bin/git -c credential.helper= -c "credential.helper=/app/bin/smartgit.sh --credential=N" push ...`; the wrapper's rewrite sent the host git back into the sandbox, SmartGit asked for its master password setup, then showed its *Login* dialog; the server logged a 401 and then the user on `git-receive-pack`, and the remote held the commit.
- **Git LFS through the GUI.** `*.bin` tracked, `lfs.url` a local file store (the test server has no LFS API); SmartGit marked the file `LFS`, the commit (only `.gitattributes` was scanned; the LFS file went in as a pointer and its content was not scanned, before the scan of LFS content) and the push ran through the wrapper; the remote holds the pointer and the store the object. SmartGit's commit message file was under `~/.cache/smartgit-tmp`, the `java.io.tmpdir` step at work.
- **Restore (Flatpak).** `smartgit.vmoptions` byte for byte, wrapper and record gone, `status` back to `MISMATCH`. The run printed only the Git Executable line, so the removed Flatpak steps went unnamed; the restore now names them in one line (`test_the_flatpak_setup_applies_the_four_steps_as_one_unit_a_rerun_carries_the_record_forward_and_the_restore_undoes_every_step_byte_for_byte`).

### The Ubuntu `.deb` run (2026-11-12)

A real Ubuntu 26.04.1 VM (kernel 7.0, 8 cores, no desktop session logged in), stock git 1:2.53.0-1ubuntu1.1; SmartGit under Xvfb with openbox, driven by xdotool over ssh, as in the container runs.

- **Package** `https://download.smartgit.dev/smartgit/smartgit-26_1_057-linux_amd64.deb`, SHA-256 `93fa7132c8d645898451f3d333e1dbbb8e3fa4104e2c8b7821788728577b0aff` (equal to the published `.sha256`). Control: `Version: 26.1.057`, `Depends: libc6,git,git-lfs` (git-lfs 3.7.1 came from the Ubuntu archive). Installs to `/usr/share/smartgit` (`bin/smartgit.sh`, `jre/`, `lib/`) and `/usr/share/applications/syntevo-smartgit.desktop`; no `/usr/bin/smartgit`, **no bundled git**. `lib/smartgit.jar` holds `smartgit/build` with `buildNumber=261057`; `status` says `version unknown`, as for the tarball.
- **Wizard.** *Bundled Git* greyed out, *Other Git Executable* `/usr/bin/git` preselected (Git 2.53.0, LFS 3.7.1). *Finish* wrote `~/.config/smartgit/26.1/{preferences.yml,startup}` and `~/.gitconfig`, and opened Firefox. The `git:` block has **no `executable.absolute:` line**: `alternatives: [/bin/git, /usr/bin/git]`, `executable: /usr/bin/git`. Ctrl+Q does not quit SmartGit there; *Repository, Exit* does.
- **Before install** `status` exits 1 on the git line and prints no SmartGit lines (it stops at "not installed"); `doctor` exits 2 ("doctor needs git >= 2.54").
- **Install** `install --upgrade-git --configure-smartgit` without a terminal (rc 0): route `ppa` (the archive offered 2.53.0), key fingerprint checked before `apt-get update`, `git` and `git-man` to `1:2.56.1-0ppa1~ubuntu26.04.1` in place (`/usr/bin/git`, no `/usr/local/bin/git`); then "SmartGit: nothing to change, every SmartGit settings directory already commits with a git of 2.54 or newer", `preferences.yml` byte for byte unchanged. `filter.lfs.*` was already in the system config (set by the git-lfs package), so no `git lfs install` ran.
- **GUI commits** through `/usr/bin/git`: SmartGit's log shows `stderr: git-secret-guard: scanned 1 file, 2 added lines ...: no findings`; a commit of a fake AWS key was refused in the *Output* dialog (`commit failed (return code 1)`), no commit landed, no key value in SmartGit's logs.
- **The edit, made reachable.** With SmartGit closed, `executable:` was pointed at a stock git 2.53.0 unpacked from the archive's `.deb` (`~/oldgit/usr/bin/git`); SmartGit accepted it and a GUI commit landed with no hook line. `status` `MISMATCH` (rc 1), `doctor` PROBLEM (rc 1); `--configure-smartgit` while SmartGit ran was refused (rc 1, file unchanged); then (rc 0) the plan, the verify ("a fake-token commit was blocked and a clean commit printed the summary line") and a one-line diff (`executable:` to `/usr/bin/git`; no `executable.absolute:` was added), mode 600 kept, manifest `orig_absolute=-`. GUI commits after it scanned and refused as above; a rerun said "nothing to change"; `restore-smartgit` put the line back (the file then differed from the copy only by SmartGit's `vcsRecords.lastGitUsage`), a second restore said "nothing to restore"; configure then `uninstall` left `preferences.yml` byte for byte as before.
- **SmartGit's own writes** over the session: `font: {}` to `{family: Ubuntu Mono, size: 11}` and `vcsRecords.lastGitUsage`.
- **Not measured:** the launcher `PATH` in a desktop session (SmartGit was started over ssh; the launcher is `#!/bin/bash --login`). Debian, where the edit is needed: the next section.

### The Debian `.deb` run (2026-11-12)

Rootless podman on Fedora 45, the Debian 13 image pinned in `tests/platform/ubuntu.sh` plus a user with passwordless sudo, Xvfb, openbox, xdotool, ImageMagick and GTK 3; the security options and `/etc/machine-id` of the container runs above, `--cpus 4`; the same `.deb` (SHA-256 `93fa7132...0aff`). Image kept as `localhost/gsg-deb13-smartgit:26.1.057`.

- **Package and wizard as on Ubuntu**: `Depends: libc6, git, git-lfs` (git-lfs 3.6.1 from Debian), no bundled git, *Other Git Executable* `/usr/bin/git` (git 2.47.3) preselected, no `executable.absolute:` line.
- **Before install** `status` rc 1 on the git line, `doctor` rc 2, as on Ubuntu.
- **Install** `install --upgrade-git --configure-smartgit` without a terminal, rc 0 in 90 s: route `source` ("Debian has no PPA"), 82 build packages, `make -j4` (the job count follows `nproc`, capped at 8; the run limited it with `OMP_NUM_THREADS=4`), git 2.56.0 in `/usr/local/bin`, then "the git on PATH (/usr/local/bin/git) is git 2.56.0 now; continuing", the warning that `/usr/bin/git` 2.47.3 ignores config hooks, and the SmartGit step in the same run: plan `Git Executable: /usr/bin/git, git 2.47.3 -> /usr/local/bin/git (git 2.56.0)`, verify through `/usr/local/bin/git`, one-line diff, mode 600, backup byte for byte. `doctor` afterwards: ok for SmartGit, one WARNING for the old `/usr/bin/git`.
- **Git LFS.** `git lfs install --skip-repo` ran here and not on Ubuntu: the source-built git read `/usr/local/etc/gitconfig`, not `/etc/gitconfig` where the git-lfs package keeps `filter.lfs.*`. `restore-smartgit` removed the user-level filters it had added, which left the git on `PATH` with none (this run predates source builds with `sysconfdir=/etc`, see [platforms.md](platforms.md#older-source-builds-without-sysconfdir)).
- **GUI**: SmartGit ran `/usr/local/bin/git ... commit`; a clean commit printed the summary line, a fake AWS key was refused in the *Output* dialog, no commit landed. Reruns with SmartGit open and closed: "nothing to change"; `restore-smartgit` while it ran was refused, then put `/usr/bin/git` back (only SmartGit's `font` and `vcsRecords` differ); configure then `uninstall` (rc 0) restored SmartGit first. The source-built git stays, as documented.

### The update runs (2026-11-12)

The same Ubuntu 26.04.1 VM, git 2.56.1 as `/usr/bin/git`, SmartGit pointed at a stock git 2.53.0 (`~/oldgit/usr/bin/git`) so the tool had an edit to make; older packages from the same download server, each equal to its published `.sha256`: `smartgit-26_1_056-linux_amd64.deb` (`4815697e...4c951d6d`, `buildNumber=261056`) and `smartgit-25_1_100-linux_amd64.deb` (`b46070d6...ed70cb16`, `buildNumber=251100`). 26.1.050 and 25.1.090 were also online; nothing older was found.

- **Minor, 26.1.056 to 26.1.057.** The 056 wizard writes the same `git:` block as 057. `install --configure-smartgit` accepted 056 (the tool judges the `26.1` directory) with the one-line edit. `apt-get install` of 057 left `preferences.yml` byte for byte; 057 started with no dialog, ran `/usr/bin/git --version`, and changed only its update-check lines (`prevCheckTime`, `checkedBuild` 261056 to 261057). After it: `status` and `doctor` rc 0, a GUI commit scanned, a fake key refused, a rerun "nothing to change", `restore-smartgit` put the old line back (the manifest hash still matched).
- **Major, 25.1.100 to 26.1.057.** 25.1 keeps its settings in `~/.config/smartgit/25.1`, same `git:` shape. The tool refused it ("SmartGit 25.1 was not recorded", rc 1) with the by-hand step, while `status`, `doctor` and the install hint advised `--configure-smartgit` (this run predates the left-over rule). After `apt-get install` of 057, SmartGit showed no import dialog and logged `Settings were upgraded from: 25.1`; `~/.config/smartgit/26.1/preferences.yml` held `upgradedFromVersion: '25.1'` and the old `executable:`, and the wizard still ran with that git preselected (green check). While the wizard was open `status` and `doctor` already reported 26.1 as not scanned; `--configure-smartgit` refused 26.1 for "no startup file" only. After *Finish*, `--configure-smartgit` edited 26.1 by one line and exited 1 for 25.1; GUI commits were scanned and a fake key refused, each commit also printing "1 coverage problem still open ... SmartGit 25.1". `restore-smartgit` and `uninstall` refused while SmartGit ran, then worked; 25.1 was never touched.
- **SmartGit updates itself.** Right after the 25.1.100 wizard the `.deb` SmartGit updated itself to 25.1.129 as the user, with no apt (`~/.local/share/smartgit/updates/`, 133 MB; log `Upgrade to version 25.1.129 (build 251129) successful`, then `running build 251129, installed build 251100`) and said a major update to 26.1 must be installed by hand. The running process still holds `/usr/share/smartgit/lib/bootloader.jar`, so the running check matches it. A version read from the install directory can therefore be older than the build that runs.

### The Windows spike (SmartGit 26.1)

Measured on 2026-11-12 on Windows Server 2019 (10.0.17763) with Git for Windows 2.56.0.windows.4, SmartGit 26.1.057 from `smartgit-26_1_057-win-installer.zip` (SHA-256 `1980ea2627ca314eead64fd768603c682c593cb3f03ab4905621d6d6eecbb0a0`, equal to the published `.sha256`; Inno Setup 6.7.1, Authenticode Valid, `CN=Syntevo GmbH`; silent with `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`). Nothing below is inferred from the manual. The fixture `tests/fixtures/smartgit/windows-26.1/preferences.yml` is the real file after the wizard with the `listx` uid and the `machineId` scrubbed.

- **Install.** Elevated: `C:\Program Files\SmartGit` with `bin\smartgit.exe`, `bin\smartgitc.exe`, `jre\` (Java 21), `lib\`, `git\` and `unins000.exe`. Registry: `HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\SmartGit c:/program files/smartgit_is1` with `Inno Setup: App Path` and `InstallLocation`, **no `DisplayVersion`**; the version is not in the exe resource either (it is `buildNumber=261057` inside `lib\smartgit.jar` and `updateCheck.checkedBuild: 261057` in `preferences.yml`). The tool reads no registry and no version for Windows.
- **Bundled git.** `git\bin\git.exe`, `git\cmd\git.exe` and `git\mingw64\bin\git.exe`, all `2.53.0.windows.2` (not scanned), with Git LFS 3.7.1 and `core.autocrlf=true` in its `etc\gitconfig`.
- **Settings.** `%APPDATA%\syntevo\SmartGit\26.1\` (`smartgit.vmoptions`, empty, one level up); nothing under `%LOCALAPPDATA%\syntevo`. Before the wizard: `preferences.yml` with `showSetup: true` and an empty `git:` block. `startup` (`success` and a timestamp) exists only after *Finish*, as on Linux. `preferences.yml` is LF, no BOM, ASCII until SmartGit re-serialises it (then UTF-8), owned by `BUILTIN\Administrators` for an administrator, which `-O` accepts.
- **Wizard.** The Git page preselects **Other Git Executable `C:\Program Files\Git\bin\git.exe`** (2.56.0, LFS 3.8.1) and also offers `C:\Program Files\Git\cmd\git.exe`; *Bundled Git* was picked to reach the state this tool exists for:

```
git:
  maxCount: 3
  alternatives: ['C:\Program Files\Git\bin\git.exe', '${smartgit.install}\git\bin\git.exe',
    'C:\Program Files\Git\cmd\git.exe']
  executable: ${smartgit.install}\git\bin\git.exe
  executable.absolute: C:\Program Files\SmartGit\git\bin\git.exe
  useOwnCredentialHelper: true
```

- **Edited from outside while closed, all accepted** (log: `Executing #0 [<dir>] "<backslash path>" --version`, `Git version is 'git version 2.56.0.windows.4'`): `C:/Program Files/Git/cmd/git.exe` on both lines; `C:\Program Files\Git\cmd\git.exe` on both lines (the form written by the tool); `C:/Program Files/Git/ucrt64/bin/git.exe` with `executable.absolute:` removed (not added back); and `executable:` set to Git for Windows with a stale bundled `executable.absolute:` left in place, where **`executable:` wins** (the tool's reading). SmartGit never rewrote these lines or `alternatives:` after an outside edit. A path that does not exist: `SEVERE ... The 'git' executable configured in the Preferences does not exist.`, file unchanged.
- **What SmartGit's own GUI writes.** Typing the path in Preferences and clicking OK writes nothing at once; the whole file is re-serialised **at exit**, with `executable: C:\Program Files\Git\cmd\git.exe` as a plain scalar with backslashes, `executable.absolute:` removed and `alternatives:` an MRU list of three (the key order is not stable: going back to *Bundled Git* appended `executable.absolute:` after `useOwnCredentialHelper`). That OK also filled in `cleanup`, `dateFormat`, `proxy`, `uiSettings` and more, and **added to `~/.gitconfig`**: `[commit] gpgSign = false`, `[pull] rebase = false`, `[gui] pruneduringfetch = true`, `[smartgit "submodule"] fetchalways/update/initializenew` and `[push] recurseSubmodules = check` (not touched by this tool).
- **Running.** After a Preferences OK, an outside edit made before the exit was **overwritten** at exit; with no pending GUI change an outside edit made while it ran survived a clean exit. Hence the refusal while it runs. One process, `C:\Program Files\SmartGit\bin\smartgit.exe` (an exe4j launcher with the JVM inside it), no `java.exe`. The `ps -W` line of Git Bash ends in that image path; `tasklist` answered `"smartgit.exe","2268",...`. *Repository, Exit* ends it in 1 to 2 seconds and removes the lock files; `<HOST>.port` stays, so it is not a running signal.
- **Which git.** The installed CLI said `git in use: /ucrt64/bin/git (git 2.56.0)`; `cygpath -w` of it is `C:\Program Files\Git\ucrt64\bin\git.exe`, while the registry `PATH` holds only `C:\Program Files\Git\cmd`. Both `cmd\git.exe` and `ucrt64\bin\git.exe` were accepted and ran the hook from the GUI. The tool writes `cmd\git.exe` when it exists and reports the git in use's version, because the GUI, the wizard and the registry `PATH` offer it and it survives the `mingw64` to `ucrt64` change of the layout (this Git for Windows has no `mingw64`).
- **The `PATH` git sees from SmartGit** (started through `explorer.exe`): `Git\ucrt64\libexec\git-core; Git\ucrt64\bin; Git\usr\bin; ~\bin; Git\mingw32\bin; Git\mingw64\bin; Git\usr\bin; Git\cmd; C:\Program Files\SmartGit\lib; C:\program files\smartgit\jre\bin;` then the registry `PATH`. The Git entries come from `cmd\git.exe` itself; SmartGit prepends the directory of the git, `SmartGit\lib` and `jre\bin`. A `ucrt64\bin\git.exe` started with a bare `PATH` that lacks its own directory does not find `git-lfs.exe`; with its directory first on `PATH`, which SmartGit and the launch path of this tool both give it, `ucrt64\bin\git.exe lfs version` says 3.8.1 as well. The tool writes `cmd\git.exe` because of the layout change and because it is what SmartGit offers, not because of LFS. The test stand-ins put the directory of the real git (and, for `cmd\git.exe`, `usr\bin`) on `PATH` the same way.
- **The environment of the checks.** With the real `cmd\git.exe`, `env -i HOME=<home> PATH=<git dir>:/c/Windows/System32:/c/Windows` ran `lfs version`, `init`, `add` and `commit`, with and without `SYSTEMROOT` (the MSYS `env` supplies it for a native program), so the tool passes `HOME`, `PATH` and the location of the global git config only.
- **GUI commits through Git for Windows 2.56.** A clean commit: SmartGit's log shows `stderr: git-secret-guard: scanned 1 file, 2 added lines (trufflehog 3.99.2, betterleaks 1.9.0): no findings, 2s`. A fake AWS key (`AKIA` and 16 characters of `A-Z2-7`; one with digits 0, 1, 8 or 9 is not an AWS key ID and passed the CLI and the GUI alike): refused, the *Output* dialog showed `git-secret-guard: 1 potential secret(s)... betterleaks aws-access-key-id ... commit failed (return code 1)`, no commit, and `AKIA` appears 0 times in SmartGit's log.
- **Hands-on run of the tool (2026-11-12),** against the real install with SmartGit started through `explorer.exe`: `install --configure-smartgit` wrote the `cmd\git.exe` form and SmartGit's log showed `Executing #0 [C:\Program Files\Git\cmd] "C:\Program Files\Git\cmd\git.exe" --version` and `Git version is 'git version 2.56.0.windows.4'`; a GUI clean commit printed the summary line; a GUI commit of a fake AWS key was refused and no key is in SmartGit's log; a rerun said "nothing to change"; `restore-smartgit` was refused while SmartGit ran and then put the two lines back; `uninstall` restored SmartGit first; a `26.2` settings directory was refused with the by-hand step naming the backslash path.
- **Preferences OK and the absolute line.** SmartGit drops `executable.absolute:` only when the Git Executable is really changed in Preferences (switching away and back left `executable: <our value>` with no absolute line); unrelated preference changes and an OK without a change keep it. `restore-smartgit` then leaves the file alone and keeps the backup, and says SmartGit rewrote its setting (same git, the absolute line differs or is gone) instead of reporting a change by the user.
- **Owner after the edit.** The replace by rename changes the owner of `preferences.yml` from `BUILTIN\Administrators` to the user; the ACL entries were identical and SmartGit read the file fine (measured).
- **Scratch commits of the verify** set `core.autocrlf=false` in their own repository (Git for Windows sets `true` in its system config and warns about LF on every add) and use neutral file names.
- **Not measured in this spike:** the wizard's *Search common installation locations*. The per-user location, the portable `7z`, the updates, Git LFS through the GUI and the consent prompt: next section.

### The Windows update, LFS, per-user, portable and prompt runs (2026-11-12)

Windows Server 2019, Git for Windows 2.56.0.windows.4, git-lfs 3.8.1, the v0.3.0 CLI from the checkout (`bin/git-secret-guard ... </dev/null`, except for the prompt run), real SmartGit driven through its GUI. The machine was restored to a backup afterwards: 91 files byte for byte, `status` identical, the registry exports identical after one repair (the `RegisteredApplications` key, below).

| Download | SHA-256 |
|---|---|
| `https://download.smartgit.dev/smartgit/smartgit-26_1_056-win-installer.zip` | `ae968124c61b520300ce9b89fcad78ef9f440eaa0f1102736cee1b07344249ae` |
| `https://download.smartgit.dev/smartgit/smartgit-25_1_100-win-installer.zip` | `7d1dc0fa5e1d0da58f1ae419d6f62a56f84d8dec35bc704f6c55c051da09d9b2` |
| `https://download.smartgit.dev/smartgit/smartgit-26_1_057-win-installer.zip` | `1980ea2627ca314eead64fd768603c682c593cb3f03ab4905621d6d6eecbb0a0` |
| `https://download.smartgit.dev/smartgit/smartgit-26_1_057-win-portable.7z` | `a9da90baa7bab43a4f132f1f3832206bb109eb0547f36e555162d0f7d746ad2f` |

Each equals its published `.sha256`; the setup programs are signed by Syntevo GmbH (valid). 26.1.050 and 25.1.090 also exist; 25.1.129 has no download (it came as a self-update). The archive was unpacked with 7-Zip's `7zr.exe` 26.04 from 7-zip.org (unsigned, no published hash; equal to the digest of the GitHub `ip7z/7zip` 26.04 asset, `256feca8...d282`).

- **Git LFS through the GUI (PASS, with the LFS content scan gap, closed since).** Configured (`cmd\git.exe`); a scratch repository with a local bare remote, `*.bin` tracked. SmartGit showed an `LFS` badge, "data.bin (should be LFS Object)", then "(LFS Object)" once staged. Commit and push ran through `C:\Program Files\Git\cmd\git.exe`; the remote holds the pointer (`size 4096`), `remote.git/lfs/objects/d7/d4/<oid>` is there with the file's SHA-256, and the log says `Uploading LFS objects: 100% (1/1)`. The only LFS command SmartGit ran itself was `"C:\Program Files\Git\usr\bin\sh.exe" -c "git-lfs smudge -- 'data.bin'"` (for the diff display); the upload ran inside `git push`. A commit of only the LFS file printed `git-secret-guard: no added lines to scan`; the LFS file plus a `README.txt` printed `scanned 1 file, 1 added line ...: no findings`. The gap is not SmartGit's: with the CLI and the installed hook a plain file holding a fake key was refused, while the same key in an LFS-tracked `.dat` landed with `scanned 1 file, 3 added lines: no findings`, edited after staging or not.
- **Minor update 26.1.056 to 26.1.057 (PASS).** A silent uninstall of 057 left the settings directory hash-identical. 056 installed: `preferences.yml` byte for byte, `status` rc 0, `doctor` rc 0, configure "nothing to change", 056 ran `cmd\git.exe` (2.56.0). 057 installed over 056 through the normal installer wizard: `preferences.yml` byte for byte, and 057 logged `Executing #0 [C:\Program Files\Git\cmd] "C:\Program Files\Git\cmd\git.exe" --version`. A GUI clean commit printed the summary line; a GUI fake key was refused (`betterleaks aws-access-key-id (finding) settings.txt:1`, `AKIA` 0 times in SmartGit's log). A rerun said "nothing to change"; `restore-smartgit` rc 0 with the manifest's `orig_hash` matching; a restore while SmartGit ran was refused (rc 1).
- **Major update 25.1.100 to 26.1.057 (as the Ubuntu run).** The 25.1 wizard preselected *Other Git Executable* `C:\Program Files\Git\bin\git.exe` (2.56.0); *Bundled Git* was picked (2.50.1, LFS 3.7.0). At *Finish* 25.1 updated itself to 25.1.129 (`Upgrade to version 25.1.129 (build 251129) successful`, through `%APPDATA%\syntevo\SmartGit\updates\`, 254 MB). **Unlike Linux, 25.1 also downloaded 26.1.052 by itself** and offered "Successfully downloaded version 26.1.052 ... Upgrade SmartGit" (not clicked). With 25.1 alone: `status` rc 1 `MISMATCH` with `run: git-secret-guard install --configure-smartgit`, `doctor` PROBLEM, configure refused "SmartGit 25.1 was not recorded" rc 1 (before the left-over rule). 26.1.057 installed over 25.1: log `Settings were upgraded from: 25.1`, `preferences.yml` got `upgradedFromVersion: '25.1'` and the bundled executable, and the wizard preselected *Bundled Git* (2.53.0). While the 26.1 wizard was open both directories said `MISMATCH` and configure refused 26.1 for "no startup file". After *Finish* configure (rc 1) edited 26.1 by exactly two lines and refused 25.1 with the by-hand step; 26.1 then said "commits are scanned", 25.1 stayed a PROBLEM. **The 25.1 directory then reports git 2.53.0**: its `executable.absolute:` points into `C:\Program Files\SmartGit`, which now holds 26.1's bundled git. No GUI fake-key commit was made in this run.
- **Per-user install.** Non-elevated (`runas /trustlevel:0x20000 ... /CURRENTUSER`) the installer aborted: "You must be logged in as an administrator when installing this program." Elevated, `/CURRENTUSER` was ignored and the install went per machine (HKLM). Elevated with `/DIR=%LOCALAPPDATA%\Programs\SmartGit`: installed there, uninstall key `HKLM\...\SmartGit c:/users/<user>/appdata/local/pr~F200E08C_is1`, the same settings directory `%APPDATA%\syntevo\SmartGit\26.1` (shared by every install of a major). `status` listed both installs; the process image was `...\AppData\Local\Programs\SmartGit\bin\smartgit.exe`; configure while it ran was refused (rc 1, file unchanged); with it closed configure rc 0, and that copy ran `cmd\git.exe`. On *Bundled Git* this copy runs its own `git\bin\git.exe` while `executable.absolute:` still names the Program Files one, and the tool reports the git of that line (the same version here; it would differ for two builds; `smartgit_classify_windows`). Its uninstall removed `%LOCALAPPDATA%\Programs` entirely and the shared `HKLM\SOFTWARE\SmartGit` (the reinstall put it back). No GUI fake-key commit was made in this copy.
- **Portable archive (not detected; decision: docs only, no code).** `bin\smartgit.vmoptions` holds `-Dsmartgit.settings=${smartgit.installation}\.settings` and `-Dsmartboot.sourceDirectory=.updates`: the settings live in `<unpack dir>\.settings\` directly, no `<major>` subdirectory, and nothing was written to `%APPDATA%` (hash-identical). The `git:` block has the same shape (`executable: ${smartgit.install}\git\bin\git.exe`, `executable.absolute: <unpack dir>\git\bin\git.exe`; `updateCheck.checkedBuild: 261057`). `status` and `doctor` did not list it; configure left it untouched; the running check caught it (it matches any `smartgit.exe`). **A GUI commit from the portable copy ran its bundled git 2.53.0 and landed unscanned while `status` said rc 0 "commits are scanned".** The by-hand steps are in [Windows, portable SmartGit](smartgit.md#windows-portable-smartgit-not-detected).
- **Interactive consent prompt (PASS).** In a mintty window (`/dev/pty0`, stdin and stderr terminals), keys sent after checking the focus: `Point SmartGit at C:\Program Files\Git\cmd\git.exe? [y/N]`. Enter: "SmartGit was not changed", rc 0, settings hash unchanged, no state directory. `y`: changed, the verify passed, rc 0, the diff exactly the two lines. winpty was not used.
- **Installer behaviour.** Installing over an existing copy through the wizard asks "Folder Exists ... install to that folder anyway?" (Yes/No). The *Finish* page has "Launch SmartGit" ticked, so SmartGit starts elevated from an elevated installer. The uninstaller's file name changes (`unins000`, `unins001`), and an uninstall sometimes leaves an empty `C:\Program Files\SmartGit`. The SmartGit wizard's *Finish* opens a Windows "How do you want to open this?" dialog (its welcome page).
- **SmartGit's uninstaller deletes `HKLM\SOFTWARE\RegisteredApplications`.** The uninstall log of 057 says `Deleting registry key: HKEY_LOCAL_MACHINE\SOFTWARE\RegisteredApplications`; the entries of 10 other applications (File Explorer, Chrome, ...) were gone, and `reg import` of the backup export restored them. A Syntevo bug, not this tool's; the user-facing warning is in the [Windows section](smartgit.md#windows) of the SmartGit guide. Reporting it to Syntevo is the owner's call.
- **Test-suite leftovers and `doctor`.** Left-over `~/.tmp/git-secret-guard-tests.*` directories make a full `doctor` exit 1 (18 problems here); with a findings record that makes every commit run `doctor --recheck`, and it delayed the verify inside install by about 2 minutes. These runs used `doctor --roots <empty dir>`.
- **Not done:** a real non-admin per-user install (the installer refuses it), a GUI fake-key commit in the major update and per-user runs, the interactive (non-silent) 25.1 installer, winpty.

