# ^ invariant #190 the Windows half of windows-system-e2e.sh; accounts, one user right, runs as another account, snapshots, one open file
# ^ security a disposable GitHub runner only; it makes and deletes local accounts and changes the batch logon right
# ^ security the password of the two accounts = E2E_PW, made for this run, never printed
param([string]$Verb, [string]$A = '', [string]$B = '', [string]$C = '', [string]$D = '', [string]$E = '')
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { [Console]::Error.WriteLine('windows-system-e2e.ps1: a GitHub runner only'); exit 2 }

$Names = 'gsgcione', 'gsgcitwo'
$Right = 'SeBatchLogonRight'
$HoldSeconds = 1200
$PollMs = 200

function Assert-Name([string]$Name) { if ($Names -cnotcontains $Name) { throw "not an account of this test: $Name" } }

function Get-Sid([string]$Name) { return (Get-LocalUser -Name $Name).SID.Value }

function Export-Rights([string]$File) {
    & "$env:SystemRoot\System32\secedit.exe" /export /areas USER_RIGHTS /cfg $File /quiet | Out-Null
    if (-not (Test-Path -LiteralPath $File)) { throw 'secedit exported no user rights' }
    return @(Get-Content -LiteralPath $File | Where-Object { $_ -match '^Se[A-Za-z]+ = ' } | Sort-Object)
}

# ^ invariant the secedit template names only the one right => every other right stays as it is
function Set-Batch([string]$Work, [string]$Name, [bool]$On) {
    $sid = '*' + (Get-Sid $Name)
    $line = @(Export-Rights "$Work\rights.inf" | Where-Object { $_ -match "^$Right = " })
    $have = @()
    if ($line.Count -eq 1) { $have = @($line[0].Substring($Right.Length + 3).Split(',') | Where-Object { $_ -ne $sid }) }
    if ($On) { $have += $sid }
    $text = "[Unicode]", 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1', '[Privilege Rights]', "$Right = $([string]::Join(',', $have))"
    Set-Content -LiteralPath "$Work\set.inf" -Value $text -Encoding Unicode
    & "$env:SystemRoot\System32\secedit.exe" /configure /db "$Work\set.sdb" /cfg "$Work\set.inf" /areas USER_RIGHTS /quiet | Out-Null
    $now = @(Export-Rights "$Work\rights.inf" | Where-Object { $_ -match "^$Right = " -and $_.Contains($sid) })
    if (($now.Count -eq 1) -ne $On) { throw "$Right was not changed for $Name" }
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
    [Console]::Out.WriteLine('{0} {1} {2} {3}' -f $t[0].State, $i.LastTaskResult, $when, $t[0].Principal.UserId)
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
