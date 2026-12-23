# ^ external powershell -File gsg-system.ps1 VERB; called by lib/platform/win_system.sh and bin/git-secret-guard only
# ^ invariant the request is tab-separated lines on stdin, the answer tab-separated lines on stdout; the last line is ok or fail<TAB>reason, exit 0 or 1
# ^ security any exception ends in fail; no value of a config file goes in or out; an answer with no ok is a refusal

# ^ security PSModulePath set before any cmdlet runs; the inherited one may name a folder of the user => their module in an elevated process
param([string]$Verb)
$env:PSModulePath = [Environment]::SystemDirectory + '\WindowsPowerShell\v1.0\Modules'
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$SidSystem = 'S-1-5-18'
$SidAdmins = 'S-1-5-32-544'
$SidInstaller = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
$SidCreatorOwner = 'S-1-3-0'
$SidOwnerRights = 'S-1-3-4'
$Trusted = @{ $SidSystem = 1; $SidAdmins = 1; $SidInstaller = 1 }

# ^ external write bits of an access mask (winnt.h); data 2, append 4, EA 0x10, delete child 0x40, attributes 0x100, DELETE, WRITE_DAC,
# ^ external WRITE_OWNER, MAXIMUM_ALLOWED, GENERIC_ALL and GENERIC_WRITE
$WriteMask = 0x520D0156
# ^ security on a folder above the item adding entries is allowed (C:\ and C:\ProgramData let users do it); deleting or replacing the judged child is not
$AddOnly = 0x116
$MaxEntries = 2000
$MaxDepth = 64

# ^ security OWNER RIGHTS with read control only => an account owning a record has no implicit right to change its access list
$Rights = @{
    private = 'O:BAG:BAD:P(A;OICI;RC;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
    public  = 'O:BAG:BAD:P(A;OICI;RC;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)'
}
$OwnerAccess = [Security.AccessControl.AccessControlSections]'Owner,Group,Access'
$Utf8 = New-Object Text.UTF8Encoding($false)
$Out = New-Object IO.StreamWriter([Console]::OpenStandardOutput(), $Utf8)
$Out.NewLine = "`n"
$SeamTop = ''
$Judged = @{}
$Bound = @{}

function Say { $Out.WriteLine([string]::Join("`t", [string[]]$args)) }

function Stop-Run([string]$Reason) {
    Say 'fail' (($Reason -replace '[\x00-\x1f\x7f]+', ' ').Trim())
    $Out.Flush()
    exit 1
}

function Read-Request {
    $r = New-Object IO.StreamReader([Console]::OpenStandardInput(), $Utf8)
    $lines = New-Object Collections.Generic.List[object]
    for ($n = 0; $n -le $MaxEntries; $n++) {
        $line = $r.ReadLine()
        if ($null -eq $line) { return , $lines }
        $line = $line.TrimEnd("`r")
        if ($line.Length -gt 0) { $lines.Add($line.Split("`t")) }
    }
    throw 'the request is too long'
}

function Show([string]$Path) { return $Path.Replace('\', '/') }

# ^ invariant returns the raw descriptor (owner, group, DACL) of an existing path; it never follows the path into another object's text form
function Get-Raw([string]$Path) {
    if ([IO.Directory]::Exists($Path)) { $s = [IO.Directory]::GetAccessControl($Path, $OwnerAccess) } else { $s = [IO.File]::GetAccessControl($Path, $OwnerAccess) }
    return New-Object Security.AccessControl.RawSecurityDescriptor($s.GetSecurityDescriptorBinaryForm(), 0)
}

# ^ invariant Mode item, above (a folder above the item) or private; '' = accepted, else the reason; deny entries never help an item to pass
# ^ invariant an untrusted owner passes only below a folder of $Bound; OWNER RIGHTS without a write bit there and here => he can change nothing he owns
# ^ security $Bound starts at a folder with a trusted owner => a tree an account made elsewhere with such an entry is still refused by its owner
function Get-Fault([string]$Path, [string]$Mode) {
    $raw = Get-Raw $Path
    $name = Show $Path
    $mask = $WriteMask
    if ($Mode -eq 'above') { $mask = $WriteMask -band (-bnot $AddOnly) }
    if ($null -eq $raw.Owner) { return "$name has no owner" }
    if ($null -eq $raw.DiscretionaryAcl) { return "$name has no access list" }
    $held = $false
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) { return "$name has an access entry of a kind this check does not know" }
        if ($ace.AceQualifier -eq 'AccessDenied') { continue }
        if ($ace.AceQualifier -ne 'AccessAllowed') { return "$name has an access entry of a kind this check does not know" }
        $sid = $ace.SecurityIdentifier.Value
        # ^ external AceFlags is an enum of bytes; -band on it throws in PowerShell 5.1 => as [int]
        $inheritOnly = ([int]$ace.AceFlags -band [int][Security.AccessControl.AceFlags]::InheritOnly) -ne 0
        if ($sid -eq $SidOwnerRights) { if (-not $inheritOnly) { $held = ($ace.AccessMask -band $WriteMask) -eq 0 } }
        elseif ($Mode -eq 'private' -and -not $Trusted.ContainsKey($sid)) { return "$name is open to $sid" }
        if ($Trusted.ContainsKey($sid) -or ($ace.AccessMask -band $mask) -eq 0) { continue }
        if ($inheritOnly -and ($Mode -eq 'above' -or $sid -eq $SidCreatorOwner)) { continue }
        if ($sid -eq $SidOwnerRights -and $Trusted.ContainsKey($raw.Owner.Value)) { continue }
        return "$name is writable by $sid"
    }
    if (-not $Trusted.ContainsKey($raw.Owner.Value) -and -not ($held -and $Mode -ne 'private' -and $Bound.ContainsKey([string][IO.Path]::GetDirectoryName($Path)))) {
        return "$name is owned by $($raw.Owner.Value)"
    }
    if ($held) { $Bound[$Path] = 1 }
    if ($Mode -eq 'private' -and ($raw.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -eq 0) {
        return "$name takes access entries from its parent folder"
    }
    return ''
}

# ^ invariant Want folder, file or any; judges one existing entry; a reparse point of any kind (link, junction, mount point) is refused
function Test-Entry([string]$Path, [string]$Want, [string]$Mode) {
    $key = "$Mode|$Want|$Path"
    if ($Judged.ContainsKey($key)) { return '' }
    $name = Show $Path
    try { $attr = [IO.File]::GetAttributes($Path) } catch { return "$name does not exist or cannot be read" }
    if (($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return "$name is a link" }
    $isFolder = ($attr -band [IO.FileAttributes]::Directory) -ne 0
    if ($Want -eq 'folder' -and -not $isFolder) { return "$name is not a directory" }
    if ($Want -eq 'file' -and $isFolder) { return "$name is not a regular file" }
    try { $fault = Get-Fault $Path $Mode } catch { return "the access list of $name cannot be read" }
    if ($fault -eq '') { $Judged[$key] = 1 }
    return $fault
}

# ^ security MountedDevices names the letters of real volumes => a subst letter, whose meaning belongs to one logon session, is refused
function Test-Volume([string]$Root) {
    if ($Judged.ContainsKey("volume|$Root")) { return '' }
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\MountedDevices', $false)
    try { $real = $k.GetValueNames() -contains ('\DosDevices\' + $Root.Substring(0, 2).ToUpperInvariant()) } finally { $k.Close() }
    $drive = New-Object IO.DriveInfo($Root)
    if (-not $real -or $drive.DriveType -ne [IO.DriveType]::Fixed -or ('NTFS', 'ReFS') -notcontains $drive.DriveFormat) {
        return "$(Show $Root) is not a local fixed NTFS or ReFS volume"
    }
    $Judged["volume|$Root"] = 1
    return ''
}

# ^ invariant '' or the reason; REPLY form of the path must be C:/x with no empty, . or .. part, no stream name and no trailing dot or space
function Test-Shape([string]$Path) {
    if ($Path -cnotmatch '^[A-Za-z]:\\([^\\/:*?"<>|\x00-\x1f]*[^\\/:*?"<>|\x00-\x1f. ])?(\\[^\\/:*?"<>|\x00-\x1f]*[^\\/:*?"<>|\x00-\x1f. ])*\z') {
        return "[$(Show $Path)] is not a plain absolute path"
    }
    return ''
}

# ^ invariant judges the volume, every folder above Path and Path itself; Kind dir, file, exec, parent or private
# ^ security exec judges the folder of the program as an item; a DLL planted beside it would run with it
function Test-Path2([string]$Kind, [string]$Path) {
    $fault = Test-Shape $Path
    if ($fault -ne '') { return $fault }
    $root = $Path.Substring(0, 3)
    $fault = Test-Volume $root
    if ($fault -ne '') { return $fault }
    if ($Kind -eq 'exec' -and -not [IO.File]::Exists($Path) -and [IO.File]::Exists($Path + '.exe')) { $Path += '.exe' }
    $parts = $Path.Substring(3).Split('\')
    if ($Path.Length -eq 3) { $parts = @() }
    $cur = $root
    for ($i = 0; $i -lt $parts.Length; $i++) {
        $mode = 'above'
        if ($Kind -eq 'exec' -and $i -eq $parts.Length - 1) { $mode = 'item' }
        if (-not $SeamTop.StartsWith($cur.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            $fault = Test-Entry $cur 'folder' $mode
            if ($fault -ne '') { return $fault }
        }
        $cur = $cur.TrimEnd('\') + '\' + $parts[$i]
    }
    switch ($Kind) {
        'dir' { return Test-Entry $cur 'folder' 'item' }
        'parent' { return Test-Entry $cur 'folder' 'above' }
        'private' { return Test-Entry $cur 'folder' 'private' }
        'file' { return Test-Entry $cur 'file' 'item' }
        'exec' { return Test-Entry $cur 'file' 'item' }
    }
    throw "unknown kind $Kind"
}

# ^ invariant every entry of Path, itself included, folders before their content; at most MaxEntries over one request line, no reparse point entered
function Get-Entries([string]$Path, [Collections.Generic.List[string]]$List, [int]$Depth) {
    if ($Depth -gt $MaxDepth) { throw "$(Show $Path) is nested too deep" }
    if ($List.Count -ge $MaxEntries) { throw "more than $MaxEntries entries below one tree" }
    $List.Add($Path)
    $attr = [IO.File]::GetAttributes($Path)
    if (($attr -band [IO.FileAttributes]::Directory) -eq 0 -or ($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return }
    foreach ($e in [IO.Directory]::GetFileSystemEntries($Path)) { Get-Entries $e $List ($Depth + 1) }
}

function Test-Tree([string]$Root, [string[]]$Items) {
    $fault = Test-Path2 'dir' $Root
    if ($fault -ne '') { return $fault }
    $list = New-Object Collections.Generic.List[string]
    foreach ($item in $Items) {
        $p = $Root + '\' + $item.Replace('/', '\')
        $fault = Test-Shape $p
        if ($fault -eq '') { $fault = Test-Entry $p 'any' 'item' }
        if ($fault -ne '') { return $fault }
        Get-Entries $p $list 0
    }
    foreach ($e in $list) {
        $fault = Test-Entry $e 'any' 'item'
        if ($fault -ne '') { return $fault }
    }
    return ''
}

# ^ invariant one bad<TAB>N<TAB>reason line per failing request line N (from 1); a line of an unknown kind ends the run
function Invoke-Protect($Request) {
    $n = 0
    foreach ($r in $Request) {
        $n++
        if ($r.Length -lt 2) { throw 'a request line has no path' }
        $path = $r[1].Replace('/', '\')
        if ($r[0] -eq 'tree') { $fault = Test-Tree $path ([string[]]($r | Select-Object -Skip 2)) } else { $fault = Test-Path2 $r[0] $path }
        if ($fault -ne '') { Say 'bad' $n $fault }
    }
}

function New-Descriptor([bool]$Folder, [string]$Sddl, [string]$Sections) {
    if ($Folder) { $s = New-Object Security.AccessControl.DirectorySecurity } else { $s = New-Object Security.AccessControl.FileSecurity }
    $s.SetSecurityDescriptorSddlForm($Sddl, [Security.AccessControl.AccessControlSections]$Sections)
    return $s
}

function Set-Descriptor([string]$Path, [string]$Sddl, [string]$Sections) {
    $folder = [IO.Directory]::Exists($Path)
    $s = New-Descriptor $folder $Sddl $Sections
    if ($folder) { [IO.Directory]::SetAccessControl($Path, $s) } else { [IO.File]::SetAccessControl($Path, $s) }
}

# ^ invariant a line have KIND PATH names a folder to judge, every other line KIND PATH one to create; all have lines are judged before the first create
# ^ security the descriptor goes in with the create call => no moment with inherited rights; an entry somebody made first fails the check after it
function Invoke-Mkdir($Request) {
    foreach ($r in $Request) {
        if ($r[0] -cne 'have') { continue }
        $fault = Test-Path2 $r[1] $r[2].Replace('/', '\')
        if ($fault -ne '') { throw $fault }
    }
    foreach ($r in $Request) {
        if ($r[0] -ceq 'have') { continue }
        $path = $r[1].Replace('/', '\')
        if (-not $Rights.ContainsKey($r[0])) { throw 'unknown folder kind' }
        $fault = Test-Path2 'parent' ([IO.Path]::GetDirectoryName($path))
        if ($fault -ne '') { throw $fault }
        if ([IO.Directory]::Exists($path) -or [IO.File]::Exists($path)) { throw "$(Show $path) exists already" }
        [void][IO.Directory]::CreateDirectory($path, (New-Descriptor $true $Rights[$r[0]] 'Owner,Group,Access'))
        $kind = 'dir'
        if ($r[0] -eq 'private') { $kind = 'private' }
        $fault = Test-Path2 $kind $path
        if ($fault -ne '') { throw $fault }
    }
}

# ^ invariant seal ROOT gives owner Administrators, no entry of its own, inheritance on for ROOT and everything below => the rights of the folder it lies in
function Invoke-Seal($Request) {
    foreach ($r in $Request) {
        $list = New-Object Collections.Generic.List[string]
        Get-Entries $r[1].Replace('/', '\') $list 0
        foreach ($e in $list) {
            if (([IO.File]::GetAttributes($e) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "$(Show $e) is a link" }
            Set-Descriptor $e 'O:BAD:' 'Owner,Access'
        }
        foreach ($e in $list) {
            $fault = Test-Entry $e 'any' 'item'
            if ($fault -ne '') { throw $fault }
        }
    }
}

# ^ invariant the access list as text without the mark "inherited" => a file git wrote anew under the same folder equals the one it replaced
function Get-AclKey($Raw) {
    if ($null -eq $Raw.DiscretionaryAcl) { return 'none' }
    $parts = @([string](($Raw.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -ne 0))
    foreach ($ace in $Raw.DiscretionaryAcl) {
        $copy = $ace.Copy()
        $copy.AceFlags = [Security.AccessControl.AceFlags]([int]$copy.AceFlags -band (-bnot [int][Security.AccessControl.AceFlags]::Inherited))
        $bytes = New-Object byte[] $copy.BinaryLength
        $copy.GetBinaryForm($bytes, 0)
        $parts += [BitConverter]::ToString($bytes)
    }
    return [string]::Join('|', $parts)
}

# ^ invariant acl-write SDDL PATH gives PATH the access list of SDDL and a trusted owner; both are read back, a difference fails
function Invoke-AclWrite($Request) {
    foreach ($r in $Request) {
        $path = $r[2].Replace('/', '\')
        $want = New-Object Security.AccessControl.RawSecurityDescriptor($r[1])
        $key = Get-AclKey $want
        # ^ order owner before the access list; Windows maps an inherited CREATOR OWNER entry to the owner at write time => the account came back (#190 r9)
        if (-not $Trusted.ContainsKey((Get-Raw $path).Owner.Value)) { Set-Descriptor $path 'O:BA' 'Owner' }
        if ((Get-AclKey (Get-Raw $path)) -ne $key) { Set-Descriptor $path $r[1] 'Access' }
        $now = Get-Raw $path
        if ((Get-AclKey $now) -ne $key) { throw "the access list of $(Show $path) cannot be kept" }
        if (-not $Trusted.ContainsKey($now.Owner.Value)) { throw "the owner of $(Show $path) cannot be kept" }
    }
}

# ^ external a filtered administrator token holds the Administrators group for deny only => IsInRole is false until "Run as administrator"
# ^ external ProgramData comes from the ProfileList key; the known-folder call returns nothing under the clean environment (measured, build 17763)
function Invoke-Identity {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $admin = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.SecurityIdentifier]$SidAdmins)
    Say 'sid' $id.User.Value
    Say 'privileged' $(if ($admin -or $id.IsSystem) { 'yes' } else { 'no' })
    $pf = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    $lm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    $k = $lm.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList', $false)
    $pd = [string]$k.GetValue('ProgramData', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $pd = $pd -ireplace '^%SystemDrive%', [Environment]::SystemDirectory.Substring(0, 2)
    foreach ($f in $pf, $pd) { if ((Test-Shape $f) -ne '') { throw 'the Program Files or ProgramData folder of Windows cannot be read' } }
    Say 'programfiles' (Show $pf)
    Say 'programdata' (Show $pd)
    $git = ''
    $k = $lm.OpenSubKey('SOFTWARE\GitForWindows', $false)
    if ($null -ne $k) { $git = ([string]$k.GetValue('InstallPath', '')).TrimEnd('\') }
    Say 'gitforwindows' (Show $git)
}

# ^ invariant proc answers time<TAB>PID<TAB>creation time (FILETIME) of a running process, gone<TAB>PID without one; anything unreadable fails
function Invoke-Proc($Request) {
    foreach ($r in $Request) {
        $p = $null
        try { $p = [Diagnostics.Process]::GetProcessById([int]$r[1]) } catch [ArgumentException] { Say 'gone' $r[1]; continue }
        Say 'time' $r[1] $p.StartTime.ToFileTimeUtc()
    }
}

# ^ invariant the name Windows gives a SID, or unknown (a deleted account, a domain out of reach)
function Get-AccountName([string]$Sid) {
    try { return (New-Object Security.Principal.SecurityIdentifier($Sid)).Translate([Security.Principal.NTAccount]).Value } catch { return 'unknown' }
}

# ^ external ProfileImagePath is stored with %SystemDrive% or %SystemRoot%; expanded from System32's own path, not from the environment
function Get-ProfilePath($Key) {
    $dir = [string]$Key.GetValue('ProfileImagePath', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $system = [Environment]::SystemDirectory
    $dir = $dir -ireplace '^%SystemRoot%', [IO.Path]::GetDirectoryName($system) -ireplace '^%SystemDrive%', $system.Substring(0, 2)
    return $dir.TrimEnd('\')
}

# ^ invariant account<TAB>SID<TAB>NAME<TAB>HOME<TAB>MARKS per account; local accounts joined to profiles by SID, a profile without one (domain, service) too
# ^ invariant HOME and MARKS are - when empty; marks disabled, service, no-profile, profile-unloaded, joined by commas
function Invoke-Accounts {
    $names = @{}
    $off = @{}
    $dirs = @{}
    foreach ($a in ([wmisearcher]'SELECT SID, Name, Disabled FROM Win32_UserAccount WHERE LocalAccount = TRUE').Get()) {
        $names[[string]$a.SID] = [string]$a.Name
        if ($a.Disabled) { $off[[string]$a.SID] = 1 }
    }
    $list = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList', $false)
    foreach ($sid in $list.GetSubKeyNames()) {
        if ($sid -cnotmatch '\AS-1-[0-9-]+\z') { continue }
        $dirs[$sid] = Get-ProfilePath $list.OpenSubKey($sid, $false)
        if (-not $names.ContainsKey($sid)) { $names[$sid] = Get-AccountName $sid }
    }
    $loaded = [Microsoft.Win32.Registry]::Users.GetSubKeyNames()
    foreach ($sid in ($names.Keys | Sort-Object)) {
        $marks = @()
        if ($off.ContainsKey($sid)) { $marks += 'disabled' }
        if ($SidSystem, 'S-1-5-19', 'S-1-5-20' -contains $sid) { $marks += 'service' }
        if (-not $dirs.ContainsKey($sid) -or $dirs[$sid] -eq '') { $marks += 'no-profile' } elseif ($loaded -notcontains $sid) { $marks += 'profile-unloaded' }
        $dir = '-'
        if ($marks -notcontains 'no-profile') { $dir = Show $dirs[$sid] }
        if ($marks.Length -eq 0) { $marks = @('-') }
        Say 'account' $sid $names[$sid] $dir ([string]::Join(',', $marks))
    }
}

$RunPrefix = 'git-secret-guard-run-'
$RunMarker = 'git-secret-guard: one bounded check as one account; removed when it ends'
$RunStaleHours = 1
$RunPollMs = 250
# ^ external LastTaskResult before the end of a run = 0x41303 has not run yet, 0x41301 running, 0x41325 queued (SCHED_S_*)
$NoResultYet = @(0x41303, 0x41301, 0x41325)
$RunGraceSeconds = 20
# ^ external Task Scheduler constants; logon S4U 2, service account 5; create only 2 + no entry for the principal 0x10; state queued 2, running 4
$LogonTypes = @{ s4u = 2; service = 5 }
$RegisterFlags = 0x12
$ActiveStates = @(2, 4)
# ^ external ERROR_LOGON_TYPE_NOT_GRANTED as an HRESULT; the account has no batch logon right
$NoBatchRight = 0x80070569
# ^ external E_ACCESSDENIED of RegisterTaskDefinition; an administrator registers an S4U task of another account only with its password (MS-TSCH 3.2.5.1.1)
$S4uRefusedHResult = 0x80070005

# ^ security a task action expands %NAME% and $(Arg0), a quote ends the argument => a word holding one is refused, never escaped
function Join-Arguments([string[]]$Words) {
    foreach ($w in $Words) {
        if ($w -match '["%\x00-\x1f]' -or $w.Contains('$(') -or $w.EndsWith('\')) { throw 'a word of the task holds a character it cannot carry' }
    }
    return [string]::Join(' ', [string[]]@($Words | ForEach-Object { '"' + $_ + '"' }))
}

# ^ external Task Scheduler gives a principal back as a SID or as the localized account name
function Get-PrincipalSid([string]$Name) {
    if ($Name -like 'S-1-*') { return $Name }
    return (New-Object Security.Principal.NTAccount($Name)).Translate([Security.Principal.SecurityIdentifier]).Value
}

function Open-Scheduler {
    $s = New-Object -ComObject Schedule.Service
    $s.Connect()
    return $s
}

# ^ invariant deletes the task and the channel folder of one run; a missing one is fine, one still there afterwards throws
function Remove-Run($Root, [string]$Name, [string]$Folder) {
    foreach ($t in @($Root.GetTasks(1))) {
        if ($t.Name -ne $Name) { continue }
        if ($ActiveStates -contains $t.State) { $t.Stop(0) }
        $Root.DeleteTask($Name, 0)
    }
    if ([IO.Directory]::Exists($Folder)) { [IO.Directory]::Delete($Folder, $true) }
}

# ^ invariant removes every run of Tag and runs of anybody older than RunStaleHours (a killed command leaves them); only tasks with our marker
# ^ coupled the name of a run is prefix, tag, creation time, random part; its channel folder below Var has the same name
function Clear-Runs($Root, [string]$Tag, [string]$Var) {
    $old = [DateTime]::UtcNow.AddHours(-$RunStaleHours).ToString('yyyyMMddHHmmss')
    $names = @{}
    foreach ($t in @($Root.GetTasks(1))) { if ($t.Name.StartsWith($RunPrefix) -and $t.Definition.RegistrationInfo.Description -eq $RunMarker) { $names[$t.Name] = 1 } }
    if ([IO.Directory]::Exists($Var)) { foreach ($d in [IO.Directory]::GetDirectories($Var, $RunPrefix + '*')) { $names[[IO.Path]::GetFileName($d)] = 1 } }
    foreach ($n in @($names.Keys)) {
        if ($n -cnotmatch '\Agit-secret-guard-run-([0-9]+)-([0-9]{14})-[0-9a-f]{32}\z') { continue }
        if ($Matches[1] -eq $Tag -or [string]::CompareOrdinal($Matches[2], $old) -lt 0) { Remove-Run $Root $n "$Var\$n" }
    }
}

# ^ security the account wrote the file; owner exactly Sid (an elevated token makes it Administrators), no link, bounded size, frame with the nonce of this run
# ^ invariant prints one out line per line and the exit line; anything else throws
function Read-Frame([string]$File, [string]$Sid, [string]$Nonce, [int]$MaxBytes) {
    if (-not [IO.File]::Exists($File)) { throw 'the task wrote no result' }
    if (([IO.File]::GetAttributes($File) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'the result of the task is a link' }
    $owner = (Get-Raw $File).Owner.Value
    if ($owner -eq $SidAdmins) { throw 'the account ran with full administrator rights; its result is not used' }
    if ($owner -ne $Sid) { throw 'the result of the task belongs to another account' }
    $s = New-Object IO.FileStream($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite,Delete')
    try {
        $buf = New-Object byte[] ($MaxBytes + 1)
        $n = 0
        while ($n -lt $buf.Length) {
            $got = $s.Read($buf, $n, $buf.Length - $n)
            if ($got -le 0) { break }
            $n += $got
        }
    } finally { $s.Close() }
    if ($n -gt $MaxBytes) { throw 'the result of the task is too large' }
    $text = $Utf8.GetString($buf, 0, $n)
    $head = "begin $Nonce`n"
    if (-not $text.StartsWith($head, [StringComparison]::Ordinal) -or $text.Substring($head.Length - 1) -cnotmatch "(?s)\A\n(.*)\nend $Nonce ([0-9]{1,3})\n\z") {
        throw 'the result of the task is not complete'
    }
    $body = $Matches[1]
    $status = $Matches[2]
    if ($body.EndsWith("`n")) { $body = $body.Substring(0, $body.Length - 1) }
    if ($body.Length -gt 0) { foreach ($line in $body.Split("`n")) { Say 'out' $line } }
    Say 'exit' $status
}

# ^ invariant Stage = register, start or result; the first two are HRESULTs of Task Scheduler, a result of 1 to 255 is the exit status of the program (#211)
# ^ invariant Kind = s4u or service; only an S4U registration names the password rule
function Get-TaskFault([string]$Stage, [int]$Code, [string]$Kind) {
    if ($Code -eq $NoBatchRight) { return 'the account has no right to log on as a batch job' }
    if ($Stage -ceq 'register' -and $Kind -ceq 's4u' -and $Code -eq $S4uRefusedHResult) {
        return "Windows lets an administrator register a task of another account only with that account's password, and none is asked for (0x{0:X8})" -f $Code
    }
    if ($Stage -ceq 'register') { return 'Windows refused the task (0x{0:X8})' -f $Code }
    if ($Stage -ceq 'start') { return 'the task could not be started (0x{0:X8})' -f $Code }
    if ($Code -ge 1 -and $Code -le 255) { return "the task ended with status $Code before it wrote a result" }
    return 'the task did not run (0x{0:X8})' -f $Code
}

# ^ invariant returns once the task has a result of its own (an exit status or a launch failure) or Seconds passed; Read-Frame decides on success
function Wait-Run($Task, [int]$Seconds) {
    $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $end) {
        [Threading.Thread]::Sleep($RunPollMs)
        if ($ActiveStates -notcontains $Task.State -and $NoResultYet -notcontains $Task.LastTaskResult) { return }
    }
}

# ^ invariant request run SID KIND SECONDS MAXBYTES VAR TAG PROGRAM WORDS...; @OUT@ and @NONCE@ among the words become the result file and the nonce
# ^ security no right is granted and no password asked; no trigger, least privilege; only SYSTEM and Administrators may touch it
function Invoke-RunAs($Request) {
    if ($Request.Count -ne 1 -or $Request[0].Length -lt 9) { throw 'the run request is not complete' }
    $r = $Request[0]
    $sid = $r[1]
    $seconds = [int]$r[3]
    $var = $r[5].Replace('/', '\')
    if ($sid -cnotmatch '\AS-1-[0-9-]+\z' -or -not $LogonTypes.ContainsKey($r[2]) -or $r[6] -cnotmatch '\A[0-9]+\z') { throw 'the run request is not valid' }
    $nonce = [Guid]::NewGuid().ToString('N')
    $name = $RunPrefix + $r[6] + '-' + [DateTime]::UtcNow.ToString('yyyyMMddHHmmss') + '-' + [Guid]::NewGuid().ToString('N')
    $folder = "$var\$name"
    $words = @($r | Select-Object -Skip 8 | ForEach-Object { if ($_ -ceq '@OUT@') { Show "$folder\out" } elseif ($_ -ceq '@NONCE@') { $nonce } else { $_ } })
    $program = $r[7].Replace('/', '\')
    $line = Join-Arguments $words
    $fault = Test-Path2 'private' $var
    if ($fault -eq '') { $fault = Test-Path2 'exec' $program }
    if ($fault -ne '') { throw $fault }
    $root = (Open-Scheduler).GetFolder('\')
    Clear-Runs $root 'none' $var
    try {
        # ^ security the account may add one file and list the folder, nothing else; OWNER RIGHTS keeps it from opening its file to others
        [void][IO.Directory]::CreateDirectory($folder, (New-Descriptor $true ($Rights['private'] + "(A;;0x1200ab;;;$sid)") 'Owner,Group,Access'))
        $def = (Open-Scheduler).NewTask(0)
        $def.RegistrationInfo.Description = $RunMarker
        $def.Principal.UserId = $sid
        $def.Principal.LogonType = $LogonTypes[$r[2]]
        $def.Principal.RunLevel = 0
        $def.Settings.Hidden = $true
        $def.Settings.DisallowStartIfOnBatteries = $false
        $def.Settings.StopIfGoingOnBatteries = $false
        $def.Settings.ExecutionTimeLimit = "PT$($seconds)S"
        $act = $def.Actions.Create(0)
        $act.Path = $program
        $act.Arguments = $line
        $act.WorkingDirectory = [Environment]::SystemDirectory
        try { $task = $root.RegisterTaskDefinition($name, $def, $RegisterFlags, $sid, $null, $LogonTypes[$r[2]], 'O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)') } catch {
            throw (Get-TaskFault 'register' $_.Exception.GetBaseException().HResult $r[2])
        }
        $xml = [xml]$task.Xml
        $who = Get-PrincipalSid ([string]$xml.Task.Principals.Principal.UserId)
        if ($who -ne $sid -or [string]$xml.Task.Actions.Exec.Command -cne $program -or [string]$xml.Task.Actions.Exec.Arguments -cne $line) {
            throw 'Windows did not keep the task as it was given'
        }
        try { [void]$task.Run($null) } catch { throw (Get-TaskFault 'start' $_.Exception.GetBaseException().HResult $r[2]) }
        Wait-Run $task ($seconds + $RunGraceSeconds)
        if (-not [IO.File]::Exists("$folder\out")) { throw (Get-TaskFault 'result' $root.GetTask($name).LastTaskResult $r[2]) }
        Read-Frame "$folder\out" $sid $nonce ([int]$r[4])
    } finally { Remove-Run $root $name $folder }
}

$JobName = 'git-secret-guard-system-update'
$JobMarker = 'generated by git-secret-guard install --system --auto-update; uninstall --system removes this task'
# ^ external Task Scheduler constants; validate only 1, create or update 6 + no entry for the principal 0x10; time trigger 1, ignore a second instance 2
$ValidateOnly = 1
$JobRegisterFlags = 0x16
$TimeTrigger = 1
$IgnoreNew = 2
$HighestRights = 1
$FileNotFound = 0x80070002
$DescriptorParts = 7

function Find-Job($Root) {
    try { return $Root.GetTask($JobName) } catch {
        if ($_.Exception.GetBaseException().HResult -eq $FileNotFound) { return $null }
        throw
    }
}

# ^ external /s strips exactly the outer quotes, /d skips the AutoRun value of the registry; the wrapper path keeps its own quotes
function Get-JobArguments([string]$Wrapper) { return '/d /q /s /c ""' + $Wrapper + '""' }

# ^ security '' = only SYSTEM and administrators can change the task and it runs as SYSTEM; another principal or a writable descriptor is named
function Get-JobFault($Task) {
    $raw = New-Object Security.AccessControl.RawSecurityDescriptor($Task.GetSecurityDescriptor($DescriptorParts))
    if ($null -eq $raw.Owner -or -not $Trusted.ContainsKey($raw.Owner.Value)) { return 'it is owned by another account' }
    if ($null -eq $raw.DiscretionaryAcl) { return 'it has no access list' }
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) { return 'it has an access entry of a kind this check does not know' }
        if ($ace.AceQualifier -eq 'AccessDenied' -or $Trusted.ContainsKey($ace.SecurityIdentifier.Value)) { continue }
        if (($ace.AccessMask -band $WriteMask) -ne 0) { return "it is writable by $($ace.SecurityIdentifier.Value)" }
    }
    if ((Get-PrincipalSid ([string]$Task.Definition.Principal.UserId)) -ne $SidSystem) { return 'it does not run as SYSTEM' }
    return ''
}

# ^ invariant the definition as Windows gives it back, without the date of its registration and without its on or off switch (the pause changes that)
function Get-JobHash($Task) {
    $xml = New-Object Xml.XmlDocument
    $xml.LoadXml($Task.Xml)
    $ns = New-Object Xml.XmlNamespaceManager($xml.NameTable)
    $ns.AddNamespace('t', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
    foreach ($p in '/t:Task/t:RegistrationInfo/t:Date', '/t:Task/t:Settings/t:Enabled') {
        $node = $xml.SelectSingleNode($p, $ns)
        if ($null -ne $node) { [void]$node.ParentNode.RemoveChild($node) }
    }
    $sum = [Security.Cryptography.SHA256]::Create().ComputeHash($Utf8.GetBytes($xml.OuterXml))
    return [BitConverter]::ToString($sum).Replace('-', '').ToLowerInvariant()
}

# ^ invariant ours yes = our marker and exactly one action, System32's cmd.exe with our wrapper; no text of a foreign task is printed
function Show-Job($Task, [string]$Wrapper) {
    if ($null -eq $Task) { Say 'job' 'absent'; return }
    $yes = @{ $true = 'yes'; $false = 'no' }
    $acts = $Task.Definition.Actions
    $ours = $Task.Definition.RegistrationInfo.Description -ceq $JobMarker -and $acts.Count -eq 1 -and $acts.Item(1).Type -eq 0
    if ($ours) { $ours = $acts.Item(1).Path -ceq ([Environment]::SystemDirectory + '\cmd.exe') -and $acts.Item(1).Arguments -ceq (Get-JobArguments $Wrapper) }
    $fault = Get-JobFault $Task
    if ($fault -eq '') { $fault = '-' }
    $last = 'never'
    if ($Task.LastRunTime.Year -gt 2000) { $last = '0x{0:X8}' -f $Task.LastTaskResult }
    $next = '-'
    if ($Task.NextRunTime.Year -gt 2000) { $next = $Task.NextRunTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
    Say 'job' 'present'
    Say 'ours' $yes[[bool]$ours]
    Say 'fault' $fault
    Say 'sha' (Get-JobHash $Task)
    Say 'enabled' $yes[[bool]$Task.Enabled]
    Say 'running' $yes[[bool]($ActiveStates -contains $Task.State)]
    Say 'last' $last
    Say 'next' $next
}

# ^ why the first run in five minutes, not at once; the enrolment still holds the lock when it registers the task
# ^ why a missed run starts later, not skipped; a laptop off at every full hour would never update
function New-JobDefinition($Service, [string]$Wrapper, [int]$Seconds) {
    $def = $Service.NewTask(0)
    $def.RegistrationInfo.Description = $JobMarker
    $def.Principal.UserId = $SidSystem
    $def.Principal.LogonType = $LogonTypes['service']
    $def.Principal.RunLevel = $HighestRights
    $def.Settings.MultipleInstances = $IgnoreNew
    $def.Settings.StartWhenAvailable = $true
    $def.Settings.DisallowStartIfOnBatteries = $false
    $def.Settings.StopIfGoingOnBatteries = $false
    $def.Settings.ExecutionTimeLimit = "PT$($Seconds)S"
    $when = $def.Triggers.Create($TimeTrigger)
    $when.StartBoundary = [DateTime]::Now.AddMinutes(5).ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    $when.RandomDelay = 'PT10M'
    $when.Repetition.Interval = 'PT1H'
    $act = $def.Actions.Create(0)
    $act.Path = [Environment]::SystemDirectory + '\cmd.exe'
    $act.Arguments = Get-JobArguments $Wrapper
    $act.WorkingDirectory = [Environment]::SystemDirectory
    return $def
}

# ^ invariant requests read WRAPPER, write WRAPPER SECONDS, enable yes or no, wait SECONDS (answers idle or running), delete
# ^ security under the seam nothing in Task Scheduler changes; write asks Windows to validate the definition and registers nothing
function Invoke-Job($Request) {
    if ($Request.Count -ne 1) { throw 'the job request is not complete' }
    $r = $Request[0]
    $seam = $SeamTop -ne ''
    if ($seam -and ('enable', 'delete') -ccontains $r[0]) { throw 'the test seam changes no task' }
    $service = Open-Scheduler
    $root = $service.GetFolder('\')
    $task = Find-Job $root
    if ($r[0] -ceq 'read') { Show-Job $task $r[1].Replace('/', '\'); return }
    if ($r[0] -ceq 'write') {
        $wrapper = $r[1].Replace('/', '\')
        $fault = Test-Path2 'file' $wrapper
        if ($fault -eq '') { $fault = Test-Path2 'exec' ([Environment]::SystemDirectory + '\cmd.exe') }
        if ($fault -ne '') { throw $fault }
        if ($null -ne $task -and $task.Definition.RegistrationInfo.Description -cne $JobMarker) { throw 'a task of this name was not created by git-secret-guard' }
        $flags = $JobRegisterFlags
        if ($seam) { $flags = $ValidateOnly }
        $def = New-JobDefinition $service $wrapper ([int]$r[2])
        [void]$root.RegisterTaskDefinition($JobName, $def, $flags, $SidSystem, $null, $LogonTypes['service'], 'O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;BU)')
        if ($seam) { Say 'validated' } else { Say 'registered' }
        return
    }
    if ($null -eq $task) { if ($r[0] -ceq 'wait') { Say 'idle' }; return }
    switch -CaseSensitive ($r[0]) {
        'enable' { $task.Enabled = $r[1] -ceq 'yes' }
        'delete' {
            $root.DeleteTask($JobName, 0)
            if ($null -ne (Find-Job $root)) { throw 'the task is still there after its deletion' }
        }
        'wait' {
            $end = [DateTime]::UtcNow.AddSeconds([int]$r[1])
            while ($ActiveStates -contains $task.State -and [DateTime]::UtcNow -lt $end) { [Threading.Thread]::Sleep($RunPollMs) }
            if ($ActiveStates -contains $task.State) { Say 'running' } else { Say 'idle' }
        }
        default { throw 'unknown job request' }
    }
}

try {
    $request = Read-Request
    # ^ security the seam line comes from win_helper only under sys_test_mode; it trusts the caller's own account and skips the folders above the sandbox
    if ($request.Count -gt 0 -and $request[0][0] -eq 'seam') {
        $SeamTop = $request[0][1].Replace('/', '\')
        $Trusted[[Security.Principal.WindowsIdentity]::GetCurrent().User.Value] = 1
        $request.RemoveAt(0)
    }
    switch ($Verb) {
        'identity' { Invoke-Identity; Invoke-Protect $request }
        'protect' { Invoke-Protect $request }
        'mkdir' { Invoke-Mkdir $request }
        'seal' { Invoke-Seal $request }
        'acl-read' { foreach ($r in $request) { Say 'sddl' (Get-Raw $r[1].Replace('/', '\')).GetSddlForm($OwnerAccess) } }
        'acl-write' { Invoke-AclWrite $request }
        'proc' { Invoke-Proc $request }
        'accounts' { Invoke-Accounts }
        'job' { Invoke-Job $request }
        'run-as' { Invoke-RunAs $request }
        'run-clean' { foreach ($r in $request) { Clear-Runs (Open-Scheduler).GetFolder('\') $r[1] $r[2].Replace('/', '\') } }
        default { throw 'unknown verb' }
    }
    Say 'ok'
    $Out.Flush()
} catch {
    Stop-Run $_.Exception.Message
}
exit 0
