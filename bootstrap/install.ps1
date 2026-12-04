# git-secret-guard one-line installer for Windows PowerShell 5.1 and later:
#   irm https://github.com/LightspeedDMS/git-secret-guard/releases/latest/download/install.ps1 | iex
# It clones (or fast-forwards) the repository to the newest release tag in $HOME\.local\src\git-secret-guard and runs
# bin\git-secret-guard.cmd install --auto-update (one plain install after a refusal that names no flag), then status and doctor.
# Rules (bootstrap/README.md): a thin wrapper, no install logic, never edits git config, no flag of its own.
# Only function definitions until the last line, which calls Invoke-GsgBootstrap: a cut download runs nothing.
# Under irm | iex it never calls exit (that would close your PowerShell): the result is $LASTEXITCODE and the last lines
# printed. 0 installed, 1 refused or failed, 3 a git upgrade was handed off; any other code is install's own, passed on.
# Run as a file (powershell -File install.ps1) it exits with that code.
# install's stdin and stderr are this console (its questions are asked there); its stdout is shown through PowerShell.
# The text is ASCII only: Windows PowerShell may decode a downloaded script as Latin-1.
# Environment: GSG_CLONE_DIR (another clone folder), GSG_QUIET=1 (no progress lines), GSG_REPO_URL (tests only).
# For install only it sets GSG_INSTALL_HINT_FILE (install writes there the flag a refusal names) and puts the old value back.

function Write-GsgSay([string]$Text) { Write-Host "git-secret-guard installer: $Text" }

function Write-GsgStep([int]$N, [string]$Text) {
    if ($env:GSG_QUIET -ne '1' -and -not [Console]::IsOutputRedirected) { Write-Host "[$N/6] $Text" }
}

# Two spellings of one GitHub repository compare equal (https or ssh, .git or not, any case).
function ConvertTo-GsgUrl([string]$Url) {
    $u = $Url.TrimEnd('/')
    if ($u.EndsWith('.git')) { $u = $u.Substring(0, $u.Length - 4) }
    if ($u.StartsWith('git@github.com:')) { $u = 'https://github.com/' + $u.Substring(15) }
    if ($u.StartsWith('ssh://git@github.com/')) { $u = 'https://github.com/' + $u.Substring(21) }
    if ($u.StartsWith('https://github.com/')) { $u = $u.ToLowerInvariant() }
    return $u
}

# The checks auto-update makes on an owner's checkout, before any change: origin, not shallow, on main, no tracked change.
function Test-GsgExisting([string]$Dir, [string]$Url) {
    $origin = git -C $Dir config --get remote.origin.url 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $origin) { Write-GsgSay "$Dir is a git repository with no origin remote; nothing was changed"; return $false }
    if ((ConvertTo-GsgUrl $origin) -ne (ConvertTo-GsgUrl $Url)) { Write-GsgSay "$Dir is a clone of $origin, not of $Url; nothing was changed"; return $false }
    $shallow = git -C $Dir rev-parse --is-shallow-repository 2>$null
    if ($LASTEXITCODE -ne 0 -or $shallow -ne 'false') { Write-GsgSay "$Dir is a shallow clone or cannot be read, which auto-update skips; nothing was changed"; return $false }
    $head = git -C $Dir symbolic-ref -q HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or $head -ne 'refs/heads/main') { Write-GsgSay "$Dir is not on main, which auto-update skips; nothing was changed"; return $false }
    $dirty = git -C $Dir --no-optional-locks status --porcelain --untracked-files=no 2>$null
    if ($LASTEXITCODE -ne 0 -or $dirty) { Write-GsgSay "$Dir has changes to tracked files, which auto-update skips; nothing was changed"; return $false }
    return $true
}

# Sets $script:GsgTag and $script:GsgCommit to the newest vX.Y.Z merged into origin/main whose VERSION blob is exactly X.Y.Z and
# one newline: the rule of auto-update (lib/autoupdate/autoupdate.sh, autoupdate_tags_sized), the size first, then the text.
# The pattern below is the GSG_UPDATE_TAG_RE of auto-update (tests/project/test_release_page.sh compares them).
function Select-GsgTag([string]$Dir) {
    $tags = @(git -C $Dir tag --merged refs/remotes/origin/main --list 'v*' 2>$null)
    if ($LASTEXITCODE -ne 0) { Write-GsgSay "git cannot list the release tags of $Dir"; return $false }
    $best = $null
    foreach ($t in $tags) {
        if ($t -notmatch '^v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$') { continue }
        $ver = $t.Substring(1)
        $size = git -C $Dir cat-file -s "refs/tags/${t}:VERSION" 2>$null
        if ($LASTEXITCODE -ne 0 -or "$size" -ne [string]($ver.Length + 1)) { continue }
        $have = git -C $Dir show "refs/tags/${t}:VERSION" 2>$null
        if ($LASTEXITCODE -ne 0 -or -not ($have -is [string]) -or $have -cne $ver) { continue }
        if ($null -eq $best -or [version]$ver -gt [version]$best.Substring(1)) { $best = $t }
    }
    if ($null -eq $best) { Write-GsgSay "$Dir has no release tag (vX.Y.Z on main with VERSION X.Y.Z); nothing was installed"; return $false }
    $script:GsgTag = $best
    $script:GsgCommit = git -C $Dir rev-parse --verify -q "refs/tags/$best^{commit}" 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $script:GsgCommit) { Write-GsgSay "git cannot read the commit of $best"; return $false }
    return $true
}

# Removes the clone this run started and did not finish: $script:GsgNew 1 = the folder was missing (removed), 2 = it was empty
# (emptied); 0 = none. Called after a failure and from the finally block of Invoke-GsgBootstrap (Ctrl-C).
function Remove-GsgNewClone([string]$Dir) {
    $kind = $script:GsgNew
    $script:GsgNew = 0
    if ($kind -eq 0) { return }
    try {
        if ($kind -eq 2) {
            Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop | Remove-Item -Recurse -Force -ErrorAction Stop
        } elseif (Test-Path -LiteralPath $Dir) {
            Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction Stop
        }
        Write-GsgSay "the new clone in $Dir was not finished and was removed again"
    } catch {
        Write-GsgSay "the new clone in $Dir was not finished, and removing it failed ($($_.Exception.Message)); delete $Dir by hand"
    }
}

# A missing or empty folder gets a fresh full clone of main reset to the tag (removed again when not finished); a clone of
# ours is fetched (tags never forced) and fast-forwarded; anything else is refused before any change.
function Get-GsgRelease([string]$Dir, [string]$Url) {
    $exists = Test-Path -LiteralPath $Dir
    $empty = $exists -and (Test-Path -LiteralPath $Dir -PathType Container) -and -not (Get-ChildItem -LiteralPath $Dir -Force | Select-Object -First 1)
    if (-not $exists -or $empty) {
        Write-GsgStep 2 "cloning $Url into $Dir"
        $parent = Split-Path -Parent $Dir
        if (-not (Test-Path -LiteralPath $parent)) {
            try { $null = New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop }
            catch { Write-GsgSay "cannot create the folder $parent ($($_.Exception.Message)); nothing was changed"; return $false }
        }
        $script:GsgNew = if ($empty) { 2 } else { 1 }
        git clone -q --no-checkout -b main -- $Url $Dir | Out-Host
        if ($LASTEXITCODE -ne 0) { Write-GsgSay "git could not clone the main branch of $Url into $Dir"; Remove-GsgNewClone $Dir; return $false }
        Write-GsgStep 3 'moving to the newest release'
        if (Select-GsgTag $Dir) {
            git -C $Dir reset -q --hard $script:GsgCommit | Out-Host
            if ($LASTEXITCODE -eq 0) { $script:GsgNew = 0; return $true }
        }
        Remove-GsgNewClone $Dir
        return $false
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git') -PathType Container)) {
        Write-GsgSay "$Dir exists and is not a git-secret-guard clone; nothing was changed; move it away or set GSG_CLONE_DIR"
        return $false
    }
    if (-not (Test-GsgExisting $Dir $Url)) { return $false }
    Write-GsgStep 2 "updating the clone in $Dir"
    git -C $Dir fetch -q --no-tags origin '+refs/heads/main:refs/remotes/origin/main' 'refs/tags/v*:refs/tags/v*' | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-GsgSay "git could not fetch origin into $Dir; nothing else was changed"; return $false }
    Write-GsgStep 3 'moving to the newest release'
    if (-not (Select-GsgTag $Dir)) { return $false }
    git -C $Dir merge-base --is-ancestor HEAD $script:GsgCommit
    if ($LASTEXITCODE -ne 0) { Write-GsgSay "$Dir has commits $script:GsgTag does not have, which auto-update skips"; return $false }
    git -C $Dir merge -q --ff-only $script:GsgCommit | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-GsgSay "git could not fast-forward $Dir to $script:GsgTag"; return $false }
    return $true
}

# Runs install ARGS with GSG_INSTALL_HINT_FILE set (the file removed first, the old value put back after); sets $script:GsgRc
# and $script:GsgHint, the flag install's refusal recorded (--replace-hooks-path or --upgrade-git) or ''.
# install writes the flag there (lib/install/install.sh, install_hint_flag); the update child never gets the variable.
function Invoke-GsgCli([string]$Cli, [string[]]$Arguments) {
    $hint = $script:GsgHintFile
    $script:GsgHint = ''
    if (Test-Path -LiteralPath $hint) {
        try { Remove-Item -LiteralPath $hint -Force -ErrorAction Stop }
        catch { Write-GsgSay "cannot clear $hint; install did not run"; $script:GsgRc = 1; return }
    }
    $old = $env:GSG_INSTALL_HINT_FILE
    $env:GSG_INSTALL_HINT_FILE = $hint
    try {
        & $Cli install @Arguments
        $script:GsgRc = $LASTEXITCODE
    } finally {
        $env:GSG_INSTALL_HINT_FILE = $old
    }
    if (Test-Path -LiteralPath $hint) {
        $flag = Get-Content -LiteralPath $hint -TotalCount 1
        if ($flag -ceq '--replace-hooks-path' -or $flag -ceq '--upgrade-git') { $script:GsgHint = $flag }
    }
}

# install --auto-update once; on a refusal (exit 1) recording no flag one plain install, never a third run; exit 3 stops at
# once. A refusal recording a flag gets no plain install: it would refuse the same way and ask the git question again.
# After the plain install stopped with exit 1, the follow-up has no --auto-update: install --auto-update did not finish.
function Invoke-GsgInstall([string]$Cli) {
    $script:GsgAuto = $true
    Invoke-GsgCli $Cli @('--auto-update')
    if ($script:GsgRc -eq 1 -and -not $script:GsgHint) {
        # Not "refused, nothing was changed": install --auto-update can exit 1 after its changes (a failed enable of the update job).
        Write-GsgSay 'install --auto-update did not finish (exit 1, see above); trying a plain install (no auto-update) once'
        $script:GsgAuto = $false
        Invoke-GsgCli $Cli @()
        if ($script:GsgRc -eq 0) {
            # status's auto-update line, not on or off from here: a plain install keeps a recorded auto-update.
            Write-GsgSay 'install --auto-update did not finish this run (see above); the auto-update line of status below shows whether auto-update is set up'
        }
    }
    if ($script:GsgRc -eq 1) {
        $cmd = "& `"$Cli`" install"
        if ($script:GsgAuto) { $cmd = "$cmd --auto-update" }
        if ($script:GsgHint) { $cmd = "$cmd $($script:GsgHint)" }
        Write-GsgSay 'install stopped with exit 1 (the reason is above); once you have read it, run:'
        Write-Host ''
        Write-Host "    $cmd"
        Write-Host ''
        Write-GsgSay "if that does not help, ask in $script:GsgSupport"
    } elseif ($script:GsgRc -eq 3) {
        Write-GsgSay 'install handed a git upgrade off (exit 3): finish the git upgrade as it says above, then run the one-line installer again'
    } elseif ($script:GsgRc -ne 0) {
        Write-GsgSay "install failed with exit $($script:GsgRc) (above); see $script:GsgSupport"
    }
}

# doctor's output is shown whole; a failure is a warning naming its summary line, never a failed run.
function Invoke-GsgDoctor([string]$Cli) {
    $out = @(& $Cli doctor 2>&1 | ForEach-Object { "$_" })
    $rc = $LASTEXITCODE
    $out | Out-Host
    if ($rc -eq 0) { return }
    $summary = @($out | Where-Object { $_ -like 'summary:*' } | Select-Object -Last 1)
    if ($summary.Count -eq 0) { $summary = @($out | Select-Object -Last 1) }
    Write-GsgSay "warning: doctor reports a problem (exit $rc): $($summary -join '')"
    Write-GsgSay 'the hook is installed; read the report above, or run git-secret-guard doctor again later'
}

# The mark only at a console and with NO_COLOR empty, as gsg_bs_terminal of install.sh and ui_decide of the CLI; plain output stays
# byte-stable (PowerShell 5.1 wrote the mark as ? in captured output). The redirect is an argument so a test can ask about a console.
function Test-GsgMark([bool]$Redirected) {
    return ((-not $Redirected) -and (-not $env:NO_COLOR))
}

function Write-GsgFinish([string]$Dir) {
    $version = (Get-Content -LiteralPath (Join-Path $Dir 'VERSION') -TotalCount 1)
    $mark = ''
    if (Test-GsgMark ([Console]::IsOutputRedirected)) { $mark = [char]::ConvertFromUtf32(0x2705) + ' ' }
    Write-Host "${mark}git-secret-guard $version is installed and scans every commit (clone: $Dir)"
    $bin = Join-Path $HOME '.local\bin'
    if (-not (($env:Path -split ';') -contains $bin)) {
        Write-Host "$bin is not on PATH in this window: open a new terminal to run git-secret-guard"
    }
}

# The clone folder, absolute (a relative GSG_CLONE_DIR is taken from PowerShell's current location), without a trailing
# separator, below a folder of its own: a drive root or a folder right below it is refused. Sets $script:GsgDir.
function Resolve-GsgCloneDir {
    $dir = if ($env:GSG_CLONE_DIR) { $env:GSG_CLONE_DIR } else { Join-Path $HOME '.local\src\git-secret-guard' }
    try { $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dir) }
    catch { Write-GsgSay "the clone folder [$dir] cannot be resolved ($($_.Exception.Message)); nothing was changed"; return $false }
    $full = $full.TrimEnd('\', '/')
    $root = [System.IO.Path]::GetPathRoot($full)
    $parent = if ($full) { Split-Path -Parent $full } else { '' }
    if (-not $root -or -not $parent -or $parent.TrimEnd('\', '/') -eq $root.TrimEnd('\', '/')) {
        Write-GsgSay "the clone folder [$dir] needs a parent folder below a drive root (GSG_CLONE_DIR); nothing was changed"
        return $false
    }
    $script:GsgDir = $full
    return $true
}

# The steps after the temporary folder exists. Sets $script:GsgResult.
function Invoke-GsgSteps([string]$Url) {
    $script:GsgResult = 1
    if (-not (Get-GsgRelease $script:GsgDir $Url)) { return }
    $cli = Join-Path $script:GsgDir 'bin\git-secret-guard.cmd'
    Write-GsgStep 4 "installing $($script:GsgTag): git-secret-guard install --auto-update"
    Invoke-GsgInstall $cli
    if ($script:GsgRc -ne 0) { $script:GsgResult = $script:GsgRc; return }
    Write-GsgStep 5 'checking the install: git-secret-guard status'
    & $cli status
    if ($LASTEXITCODE -ne 0) {
        Write-GsgSay "status reports a problem (exit $LASTEXITCODE, above); the install is not complete; see $script:GsgSupport"
        return
    }
    Write-GsgStep 6 'checking the machine: git-secret-guard doctor'
    Invoke-GsgDoctor $cli
    Write-GsgFinish $script:GsgDir
    $script:GsgResult = 0
}

# The entry point. Its result is $global:LASTEXITCODE (see the header). A finally block removes the temporary folder and a
# clone this run started and did not finish, also when Ctrl-C stops the script.
function Invoke-GsgBootstrap {
    $ErrorActionPreference = 'Continue'
    $script:GsgSupport = 'https://github.com/LightspeedDMS/git-secret-guard/issues'
    $script:GsgAuto = $true
    $script:GsgRc = 0
    $script:GsgNew = 0
    $script:GsgHint = ''
    $script:GsgResult = 1
    $global:LASTEXITCODE = 1
    $url = if ($env:GSG_REPO_URL) { $env:GSG_REPO_URL } else { 'https://github.com/LightspeedDMS/git-secret-guard.git' }
    if (-not (Resolve-GsgCloneDir)) { $global:LASTEXITCODE = 1; return }
    Write-GsgStep 1 'checking git'
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        Write-GsgSay 'git is not installed or not on PATH; install Git for Windows (any version, install offers an upgrade) and run the one-line installer again'
        $global:LASTEXITCODE = 1
        return
    }
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ('gsg-bootstrap.' + [guid]::NewGuid().ToString('N'))
    try { $null = New-Item -ItemType Directory -Path $work -ErrorAction Stop }
    catch { Write-GsgSay "cannot create a temporary folder ($($_.Exception.Message)); nothing was changed"; $global:LASTEXITCODE = 1; return }
    # Forward slashes: install's bash opens the path, and Windows takes both separators.
    $script:GsgHintFile = (Join-Path $work 'hint').Replace('\', '/')
    try {
        Invoke-GsgSteps $url
    } finally {
        Remove-GsgNewClone $script:GsgDir
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $work) { Write-GsgSay "cannot remove the temporary folder $work" }
    }
    $global:LASTEXITCODE = $script:GsgResult
}

Invoke-GsgBootstrap; if ($PSCommandPath) { exit $global:LASTEXITCODE }
