# ^ invariant #190 the Windows half of windows-system-e2e.sh; accounts, one user right, runs as another account, snapshots, one open file
# ^ security a disposable GitHub runner only; it makes and deletes local accounts and changes the batch logon right
# ^ security the password of the two accounts = E2E_PW, made for this run, never printed
param([string]$Verb, [string]$A = '', [string]$B = '', [string]$C = '', [string]$D = '', [string]$E = '')
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
# ^ security the SYSTEM task of s4u-probe has no GITHUB_ACTIONS; its one verb is let in as SYSTEM only
$AsSystem = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18'
if ($env:GITHUB_ACTIONS -ne 'true' -and -not ($Verb -ceq 's4u-system' -and $AsSystem)) {
    [Console]::Error.WriteLine('windows-system-e2e.ps1: a GitHub runner only')
    exit 2
}

$Names = 'gsgcione', 'gsgcitwo'
$Right = 'SeBatchLogonRight'
$HoldSeconds = 1200
$PollMs = 200
$LogLines = 20

function Assert-Name([string]$Name) { if ($Names -cnotcontains $Name) { throw "not an account of this test: $Name" } }

function Get-Sid([string]$Name) { return (Get-LocalUser -Name $Name).SID.Value }

# ^ invariant an earlier export file of the same name is removed first => the lines are never those of an older export
function Export-Rights([string]$File) {
    if (Test-Path -LiteralPath $File) { Remove-Item -LiteralPath $File }
    & "$env:SystemRoot\System32\secedit.exe" /export /areas USER_RIGHTS /cfg $File /quiet | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ne 0 -or -not (Test-Path -LiteralPath $File)) { throw "secedit exported no user rights (exit $rc)" }
    return @(Get-Content -LiteralPath $File | Where-Object { $_ -match '^Se[A-Za-z]+ = ' } | Sort-Object)
}

# ^ external secedit /export may write an account by its name, not as *SID => every entry is compared as a SID
function ConvertTo-Sid([string]$Entry) {
    if ($Entry.StartsWith('*')) { return $Entry.Substring(1) }
    try { return (New-Object Security.Principal.NTAccount($Entry)).Translate([Security.Principal.SecurityIdentifier]).Value }
    catch { throw "the entry [$Entry] of $Right names no account Windows can translate to a SID" }
}

# ^ invariant prints the SID of every account holding the right, nothing when no account holds it
function Get-BatchSids([string]$File) {
    foreach ($l in @(Export-Rights $File | Where-Object { $_.StartsWith("$Right = ") })) {
        foreach ($e in $l.Substring($Right.Length + 3).Split(',')) { if ($e -ne '') { ConvertTo-Sid $e } }
    }
}

# ^ security rights lines and SIDs of a throwaway runner only; the password never reaches this text
function Get-BatchEvidence([string]$Work, [string]$Name, [string]$Why) {
    $line = @(Export-Rights "$Work\evidence.inf" | Where-Object { $_.StartsWith("$Right = ") })
    $tail = @()
    foreach ($f in "$Work\set.log", "$env:SystemRoot\security\logs\scesrv.log") {
        if (Test-Path -LiteralPath $f) { $tail += "$($f): " + [string]::Join(' | ', @(Get-Content -LiteralPath $f -Tail $LogLines)) }
    }
    return "$Right was not changed for $Name ($Why; SID $(Get-Sid $Name); exported: $([string]::Join(' ', $line)); $([string]::Join('; ', $tail)))"
}

# ^ invariant the secedit template names only the one right => every other right stays as it is; a fresh database per change
function Set-Batch([string]$Work, [string]$Name, [bool]$On) {
    $sid = Get-Sid $Name
    $have = @(Get-BatchSids "$Work\rights.inf" | Where-Object { $_ -ne $sid })
    if ($On) { $have += $sid }
    $list = [string]::Join(',', @($have | ForEach-Object { '*' + $_ }))
    $text = "[Unicode]", 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1', '[Privilege Rights]', "$Right = $list"
    Set-Content -LiteralPath "$Work\set.inf" -Value $text -Encoding Unicode
    foreach ($f in "$Work\set.sdb", "$Work\set.log") { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f } }
    & "$env:SystemRoot\System32\secedit.exe" /configure /db "$Work\set.sdb" /cfg "$Work\set.inf" /areas USER_RIGHTS /log "$Work\set.log" /quiet | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ne 0) { throw (Get-BatchEvidence $Work $Name "secedit /configure exit $rc") }
    $now = @(Get-BatchSids "$Work\rights.inf" | Where-Object { $_ -eq $sid })
    if (($now.Count -eq 1) -ne $On) { throw (Get-BatchEvidence $Work $Name "secedit /configure exit 0, the export disagrees") }
}

# ^ invariant the account starts with its own variables only, as after a logon; this process writes Out and Err
function Invoke-As([string]$Name, [string]$Out, [string]$Err, [int]$Seconds, [string]$Exe, [string]$Words) {
    $p = New-Object Diagnostics.ProcessStartInfo
    $p.FileName = $Exe
    $p.Arguments = $Words
    $p.UseShellExecute = $false
    $p.CreateNoWindow = $true
    $p.RedirectStandardOutput = $true
    $p.RedirectStandardError = $true
    $p.RedirectStandardInput = $true
    $p.WorkingDirectory = "$env:SystemRoot\System32"
    $p.UserName = $Name
    $p.Domain = $env:COMPUTERNAME
    $p.Password = ConvertTo-SecureString $env:E2E_PW -AsPlainText -Force
    $p.LoadUserProfile = $true
    $home2 = "$env:SystemDrive\Users\$Name"
    $p.EnvironmentVariables.Clear()
    $set = @{
        SystemRoot = $env:SystemRoot; windir = $env:SystemRoot; SystemDrive = $env:SystemDrive; ProgramData = $env:ProgramData
        ProgramFiles = $env:ProgramFiles; ComSpec = "$env:SystemRoot\System32\cmd.exe"; USERNAME = $Name; USERPROFILE = $home2
        HOMEDRIVE = $env:SystemDrive; HOMEPATH = "\Users\$Name"; APPDATA = "$home2\AppData\Roaming"; LOCALAPPDATA = "$home2\AppData\Local"
        TEMP = "$home2\AppData\Local\Temp"; TMP = "$home2\AppData\Local\Temp"
        PATH = "$env:SystemRoot\System32;$env:SystemRoot;$env:ProgramFiles\Git\cmd"
    }
    foreach ($k in $set.Keys) { $p.EnvironmentVariables[$k] = $set[$k] }
    $run = [Diagnostics.Process]::Start($p)
    $run.StandardInput.Close()
    $o = $run.StandardOutput.ReadToEndAsync()
    $e2 = $run.StandardError.ReadToEndAsync()
    if (-not $run.WaitForExit($Seconds * 1000)) {
        & "$env:SystemRoot\System32\taskkill.exe" /F /T /PID $run.Id 2>&1 | Out-Null
        [IO.File]::WriteAllText($Err, "no end within $Seconds seconds")
        return 124
    }
    [IO.File]::WriteAllText($Out, $o.Result)
    [IO.File]::WriteAllText($Err, $e2.Result)
    return $run.ExitCode
}

# ^ invariant one line per fact, sorted; tasks below \Microsoft\ are left out (Windows adds and removes its own)
function Save-Snapshot([string]$Dir, [string]$Config) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    Export-Rights "$Dir\rights.inf" | Set-Content -LiteralPath "$Dir\rights.txt"
    Remove-Item -LiteralPath "$Dir\rights.inf"
    Get-ScheduledTask | Where-Object { -not $_.TaskPath.StartsWith('\Microsoft\') } | ForEach-Object { $_.TaskPath + $_.TaskName } | Sort-Object |
        Set-Content -LiteralPath "$Dir\tasks.txt"
    Get-LocalGroup | ForEach-Object {
        $g = $_.Name
        $adsi = [ADSI]"WinNT://$env:COMPUTERNAME/$g,group"
        @($adsi.psbase.Invoke('Members')) | ForEach-Object { $g + ' ' + $_.GetType().InvokeMember('ADsPath', 'GetProperty', $null, $_, $null) }
    } | Where-Object { $_ -notmatch 'gsgci(one|two)$' } | Sort-Object | Set-Content -LiteralPath "$Dir\groups.txt"
    [Environment]::GetEnvironmentVariable('Path', 'Machine') | Set-Content -LiteralPath "$Dir\path.txt"
    if (Test-Path -LiteralPath $Config) {
        (Get-Acl -LiteralPath $Config).GetSecurityDescriptorSddlForm('Access') | Set-Content -LiteralPath "$Dir\config-access.txt"
        (Get-FileHash -Algorithm SHA256 -LiteralPath $Config).Hash | Set-Content -LiteralPath "$Dir\config-hash.txt"
    }
}

function Show-Task([string]$Name) {
    $t = @(Get-ScheduledTask -TaskPath '\' | Where-Object { $_.TaskName -eq $Name })
    if ($t.Count -ne 1) { [Console]::Out.WriteLine('absent'); return }
    $i = $t[0] | Get-ScheduledTaskInfo
    $when = 'never'
    if ($null -ne $i.LastRunTime -and $i.LastRunTime.Year -gt 2000) { $when = $i.LastRunTime.ToString('yyyyMMddHHmmss') }
    # ^ hazard -f inside WriteLine(...) => each comma separates WriteLine's arguments, -f gets one value; the runner's "Error formatting a string"
    [Console]::Out.WriteLine([string]::Join(' ', [string[]]@($t[0].State, $i.LastTaskResult, $when, $t[0].Principal.UserId)))
}

$ProbePrefix = 'gsg-e2e-s4u-probe-'
$ProbeSeconds = 20
$ProbeSystemSeconds = 300
$ProbeSddl = 'O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)'
# ^ external Task Scheduler constants; logon S4U 2, service account 5; state queued 2, running 4; no result yet 0x41303, 0x41301, 0x41325
$ProbeS4u = 2
$ProbeService = 5
$ProbeActive = @(2, 4)
$ProbeNoResult = @(0x41303, 0x41301, 0x41325)
$ProbeCmd = "$env:SystemRoot\System32\cmd.exe"
$ProbeExit = '/d /c exit 7'

function Format-Fault($Err) { return '0x{0:X8}' -f $Err.Exception.GetBaseException().HResult }

# ^ invariant deletes the probe task Name when it exists; a failed delete throws
function Remove-ProbeTask($Root, [string]$Name) {
    foreach ($t in @($Root.GetTasks(1))) {
        if ($t.Name -ne $Name) { continue }
        if ($ProbeActive -contains $t.State) { $t.Stop(0) }
        $Root.DeleteTask($Name, 0)
    }
}

# ^ invariant one line LABEL register R [start S [result X]]; R, S = ok or the HRESULT; X = LastTaskResult, 0x00000007 = cmd ran as the account
# ^ invariant Principal '' leaves the definition's UserId unset; UserId and Sddl $null are left out of the registration
function Test-S4uVariant($Root, [string]$Label, [int]$Flags, $UserId, [string]$Principal, $Sddl, [string]$Exe, [string]$Words, [int]$Logon, [int]$Seconds) {
    $name = $ProbePrefix + $Label
    $s = New-Object -ComObject Schedule.Service
    $s.Connect()
    $def = $s.NewTask(0)
    if ($Principal -ne '') { $def.Principal.UserId = $Principal }
    $def.Principal.LogonType = $Logon
    $def.Principal.RunLevel = 0
    $def.Settings.DisallowStartIfOnBatteries = $false
    $def.Settings.StopIfGoingOnBatteries = $false
    $def.Settings.ExecutionTimeLimit = "PT$($ProbeSystemSeconds)S"
    $act = $def.Actions.Create(0)
    $act.Path = $Exe
    $act.Arguments = $Words
    $line = "$Label register "
    try {
        try { $task = $Root.RegisterTaskDefinition($name, $def, $Flags, $UserId, $null, $Logon, $Sddl) } catch { return $line + (Format-Fault $_) }
        $line += 'ok start '
        try { [void]$task.Run($null) } catch { return $line + (Format-Fault $_) }
        $end = [DateTime]::UtcNow.AddSeconds($Seconds)
        while ([DateTime]::UtcNow -lt $end) {
            [Threading.Thread]::Sleep($PollMs)
            if ($ProbeActive -notcontains $task.State -and $ProbeNoResult -notcontains $task.LastTaskResult) { break }
        }
        return $line + 'ok result ' + ('0x{0:X8}' -f $task.LastTaskResult)
    } finally { Remove-ProbeTask $Root $name }
}

# ^ invariant appends one line to Out at once => a later hang or failure keeps every row measured before it (review B1)
function Add-ProbeLine([string]$Out, [string]$Line) { [IO.File]::AppendAllText($Out, $Line + "`r`n") }

# ^ external MS-TSCH 3.2.5.1.1, Security Contexts for Tasks; an administrator needs the password of another account for S4U, the variants test the rest
function Invoke-S4uVariants($Root, [string]$Name, [string]$Tag, [string]$Out) {
    $sid = Get-Sid $Name
    $qualified = "$env:COMPUTERNAME\$Name"
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-current" 0x12 $sid $sid $ProbeSddl $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-principal-entry" 0x2 $sid $sid $ProbeSddl $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-no-sddl" 0x12 $sid $sid $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-defaults" 0x2 $sid $sid $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-computer-name" 0x2 $qualified $qualified $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-bare-name" 0x2 $Name $Name $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-definition-only" 0x2 $null $sid $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
    Add-ProbeLine $Out (Test-S4uVariant $Root "$Tag-argument-only" 0x2 $sid '' $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
}

$NativeSeconds = 20
$NativeDrainMs = 5000
# ^ invariant 'exit N TEXT' or 'timeout'; stdin closed at once = EOF for a stdin reader; past Seconds the process is killed (review B1)
# ^ external a console read (CONIN$) gets no EOF; only the kill bounds it
function Invoke-Bounded([string]$Exe, [string]$Words, [int]$Seconds) {
    $p = New-Object Diagnostics.ProcessStartInfo
    $p.FileName = $Exe
    $p.Arguments = $Words
    $p.UseShellExecute = $false
    $p.CreateNoWindow = $true
    $p.RedirectStandardInput = $true
    $p.RedirectStandardOutput = $true
    $p.RedirectStandardError = $true
    $run = [Diagnostics.Process]::Start($p)
    $run.StandardInput.Close()
    $o = $run.StandardOutput.ReadToEndAsync()
    $e = $run.StandardError.ReadToEndAsync()
    if (-not $run.WaitForExit($Seconds * 1000)) {
        try { $run.Kill() } catch [InvalidOperationException] { }
        if (-not $run.WaitForExit($NativeDrainMs)) { return 'timeout, the process did not end after the kill' }
        return 'timeout'
    }
    if (-not $o.Wait($NativeDrainMs) -or -not $e.Wait($NativeDrainMs)) { return "exit $($run.ExitCode) output not closed" }
    return "exit $($run.ExitCode) " + (($o.Result + ' ' + $e.Result) -replace '\s+', ' ').Trim()
}

# ^ external schtasks /NP = S4U and may ask for a password (doc:autoupdate-maintainer.md) => bounded; a task it made goes in Clear-ProbeTasks
function Test-S4uSchtasks([string]$Name) {
    $words = "/Create /TN $($ProbePrefix)admin-schtasks /RU $Name /NP /SC ONCE /ST 23:59 /TR `"$ProbeCmd $ProbeExit`" /F"
    return 'admin-schtasks create ' + (Invoke-Bounded "$env:SystemRoot\System32\schtasks.exe" $words $NativeSeconds)
}

# ^ invariant removes every task named ProbePrefix*; a SYSTEM hop stopped at its limit leaves its inner tasks (review N35)
function Clear-ProbeTasks($Root) {
    $n = 0
    foreach ($t in @($Root.GetTasks(1))) {
        if (-not $t.Name.StartsWith($ProbePrefix)) { continue }
        Remove-ProbeTask $Root $t.Name
        $n++
    }
    return "sweep removed $n"
}

# ^ invariant #211 measurement only; Out gets one line per variant as administrator, the caller's own S4U, schtasks, the same variants as SYSTEM last
function Invoke-S4uProbe([string]$Name, [string]$Out, [string]$Work) {
    [IO.File]::WriteAllText($Out, '')
    $s = New-Object -ComObject Schedule.Service
    $s.Connect()
    $root = $s.GetFolder('\')
    try {
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        Invoke-S4uVariants $root $Name 'admin' $Out
        Add-ProbeLine $Out (Test-S4uVariant $root 'admin-self' 0x2 $me $me $null $ProbeCmd $ProbeExit $ProbeS4u $ProbeSeconds)
        Add-ProbeLine $Out (Test-S4uSchtasks $Name)
        $sysOut = "$Work\system.txt"
        $words = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$PSCommandPath`" s4u-system $Name `"$sysOut`""
        Add-ProbeLine $Out (Test-S4uVariant $root 'system-hop' 0x2 'S-1-5-18' 'S-1-5-18' $ProbeSddl "$PSHOME\powershell.exe" $words $ProbeService $ProbeSystemSeconds)
        if ([IO.File]::Exists($sysOut)) { foreach ($l in @(Get-Content -LiteralPath $sysOut)) { Add-ProbeLine $Out $l } } else { Add-ProbeLine $Out 'system wrote no result' }
    } finally { Add-ProbeLine $Out (Clear-ProbeTasks $root) }
}

function Remove-Account([string]$Name) {
    $u = @(Get-LocalUser | Where-Object { $_.Name -eq $Name })
    if ($u.Count -eq 0) { return }
    $sid = $u[0].SID.Value
    Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq $sid } | Remove-CimInstance
    Remove-LocalUser -Name $Name
}

try {
    switch -CaseSensitive ($Verb) {
        'account-add' {
            Assert-Name $A
            if (@(Get-LocalUser | Where-Object { $_.Name -eq $A }).Count -ne 0) { throw "the account $A exists already; refused" }
            New-LocalUser -Name $A -Password (ConvertTo-SecureString $env:E2E_PW -AsPlainText -Force) -AccountNeverExpires -Description 'gsg e2e' | Out-Null
            Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $A
        }
        'account-drop' { Assert-Name $A; Remove-Account $A }
        'account-sid' { Assert-Name $A; [Console]::Out.WriteLine((Get-Sid $A)) }
        'batch-on' { Assert-Name $B; Set-Batch $A $B $true }
        'batch-off' { Assert-Name $B; Set-Batch $A $B $false }
        'run' { Assert-Name $A; exit (Invoke-As $A $B $C ([int]$D) $E $env:E2E_WORDS) }
        'snapshot' { Save-Snapshot $A $B }
        'task' { Show-Task $A }
        's4u-probe' { Assert-Name $A; Invoke-S4uProbe $A $B $C }
        's4u-system' {
            Assert-Name $A
            $s = New-Object -ComObject Schedule.Service
            $s.Connect()
            [IO.File]::WriteAllText($B, '')
            Invoke-S4uVariants $s.GetFolder('\') $A 'system' $B
        }
        'procs' { Assert-Name $A; [Console]::Out.WriteLine(@(Get-Process -IncludeUserName | Where-Object { $_.UserName -eq "$env:COMPUTERNAME\$A" }).Count) }
        'hold' {
            $s = New-Object IO.FileStream($A, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            try {
                [IO.File]::WriteAllText($B, 'open')
                $end = [DateTime]::UtcNow.AddSeconds($HoldSeconds)
                while (-not [IO.File]::Exists($C) -and [DateTime]::UtcNow -lt $end) { [Threading.Thread]::Sleep($PollMs) }
            } finally { $s.Close() }
        }
        default { throw "unknown verb [$Verb]" }
    }
} catch {
    [Console]::Error.WriteLine('windows-system-e2e.ps1 ' + $Verb + ': ' + $_.Exception.Message)
    if ($Verb -ceq 'run') { exit 97 }
    exit 1
}
exit 0
