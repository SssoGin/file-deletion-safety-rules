#Requires -Version 7.2
<#
.SYNOPSIS
List same-volume batches, inspect one, or preview a reversible move.
.DESCRIPTION
Isolate and Restore never write without the exact preview hash and batch ID.
The caller must independently review the paths, the reason for any junctions,
and the user's authorization. A manifest and its checksum are not authority.
.EXAMPLE
.\Quarantine.ps1
.EXAMPLE
.\Quarantine.ps1 Isolate -LiteralPath 'D:\Build\Old','D:\Logs\Old' -Json
.EXAMPLE
.\Quarantine.ps1 Restore -Drive D -BatchId 20260805T130000Z-a1b2c3d4 -Index 1
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][ValidateSet('List','Inspect','Isolate','Restore')][string] $Action = 'List',
    [string[]] $LiteralPath,
    [ValidatePattern('\A[A-Za-z]\z')][string] $Drive,
    [string] $BatchId,
    [int[]] $Index,
    [string[]] $ProtectedRoot,
    [string[]] $ReviewedNestedQuarantine,
    [switch] $AllowInternalJunction,
    [string] $Apply,
    [switch] $Json
)

function Get-QuarantineHash {
    param([string] $Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}

function Get-QuarantineVolume {
    param([string] $Letter)
    if ($Letter -cnotmatch '\A[A-Z]\z') { throw 'Use a local drive letter.' }
    # A SUBST alias or a network mapping is not an independent fixed volume.
    $volumes = @(Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$($Letter):'" -ErrorAction Stop)
    if ($volumes.Count -ne 1 -or $volumes[0].DriveType -ne 3 -or $volumes[0].FileSystem -ne 'NTFS' -or
        -not $volumes[0].DeviceID) { throw "Cannot verify a fixed NTFS volume for $Letter." }
    return [pscustomobject]@{
        Drive = $Letter
        Root = ($Letter + ':\.deletion-quarantine')
        Identity = Get-QuarantineHash $volumes[0].DeviceID
    }
}

function Test-QuarantineEntry {
    param([string] $Path)
    # Directory.Exists and Test-Path can turn inaccessible entries into false.
    try { [void] [IO.File]::GetAttributes($Path); return $true }
    catch [IO.FileNotFoundException] { return $false }
    catch [IO.DirectoryNotFoundException] { return $false }
}

function Assert-QuarantineSyntax {
    param([string] $Path)
    if ($Path -cnotmatch '\A[A-Za-z]:\\[^\\]' -or $Path.Substring(3) -match '[:*?"<>|/\x00-\x1f]|%[^%]+%|[ .](\\|$)' -or
        $Path.EndsWith('\') -or [IO.Path]::GetFullPath($Path) -cne $Path) {
        throw "Expected a canonical local path below a volume root. Got '$Path'."
    }
    foreach ($part in $Path.Substring(3).Split('\')) {
        if ($part -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)' -or $part.Length -gt 255) {
            throw "Unsupported name in $Path"
        }
    }
}

function Assert-QuarantineChain {
    param([string] $Path, [switch] $Directory)
    $cursor = [IO.Path]::GetPathRoot($Path)
    if (-not $cursor -or [IO.Path]::GetFullPath($Path) -cne $Path) { throw "Invalid path $Path" }
    foreach ($part in $Path.Substring($cursor.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries)) {
        $cursor = [IO.Path]::Combine($cursor, $part)
        $entry = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
        if ($entry.Name -ine $part -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            (($Directory -or $cursor -ne $Path) -and -not $entry.PSIsContainer)) {
            throw "Reparse point, alias or invalid directory at $cursor"
        }
    }
}

function Test-QuarantineContains {
    param([string] $Parent, [string] $Path)
    return $Parent.Equals($Path, [StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($Parent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Assert-QuarantineOrigins {
    param([string[]] $Paths, $Volume, [string[]] $Protected)
    if (-not $Paths.Count) { throw 'Select at least one explicit source.' }
    $profilePath = [Environment]::GetFolderPath('UserProfile')
    $kept = @($profilePath, $PSScriptRoot, (Get-Location -PSProvider FileSystem).ProviderPath)
    foreach ($extra in $Protected) {
        Assert-QuarantineSyntax $extra
        Assert-QuarantineChain $extra -Directory
        $kept += $extra
    }
    $trees = @(
        foreach ($special in @('Windows','ProgramFiles','ProgramFilesX86','CommonApplicationData','ApplicationData')) {
            [Environment]::GetFolderPath($special)
        }
        foreach ($name in @('.agents','.codex','.claude','.gemini','.config','.dsh','.qoder','.qoder-cn','.file-deletion-safety-rules-backups')) {
            [IO.Path]::Combine($profilePath,$name)
        }
    )
    $localData = [Environment]::GetFolderPath('LocalApplicationData')
    $tempPath = [IO.Path]::Combine($localData, 'Temp')
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $Paths) {
        Assert-QuarantineSyntax $path
        if ($path.Substring(0,1) -ne $Volume.Drive) { throw 'Select one volume per batch. Never copy across drives.' }
        if (-not $seen.Add($path)) { throw "Duplicate source $path" }
        if ($path -match '\\(\.deletion-quarantine|\.git|\.svn|\$Recycle\.Bin|System Volume Information)(\\|$)' -or
            (Test-QuarantineContains $Volume.Root $path) -or (Test-QuarantineContains $path $Volume.Root)) {
            throw "Protected path $path"
        }
        foreach ($root in $kept) {
            if ($root -and (Test-QuarantineContains $path $root)) { throw "Source contains a protected root at $root" }
        }
        foreach ($tree in $trees) {
            if ($tree -and ((Test-QuarantineContains $tree $path) -or (Test-QuarantineContains $path $tree))) {
                throw "Source overlaps protected content at $tree"
            }
        }
        if ($localData -and ((Test-QuarantineContains $path $localData) -or
            ((Test-QuarantineContains $localData $path) -and -not $path.StartsWith($tempPath + '\', [StringComparison]::OrdinalIgnoreCase)))) {
            throw "Protected application data at $path"
        }
    }
    foreach ($path in $Paths) {
        $parent = [IO.Path]::GetDirectoryName($path)
        while ($parent) {
            if ($seen.Contains($parent)) { throw "An ancestor is already selected for $path" }
            $parent = [IO.Path]::GetDirectoryName($parent)
        }
    }
}

function Assert-QuarantineStore {
    param([string] $Path, [switch] $Create)
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $trusted = @($owner.Value, 'S-1-5-18', 'S-1-5-32-544')
    $directory = [IO.DirectoryInfo]::new($Path)
    if (-not (Test-QuarantineEntry $Path)) {
        if (-not $Create) { return }
        # Supply the private ACL at creation. Never take ownership of or
        # change permissions on an existing folder or on the moved data.
        $security = [Security.AccessControl.DirectorySecurity]::new()
        $security.SetOwner($owner)
        $security.SetAccessRuleProtection($true,$false)
        foreach ($id in $trusted) {
            $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new($id),'FullControl','ContainerInherit, ObjectInherit','None','Allow'))
        }
        [IO.FileSystemAclExtensions]::Create($directory, $security)
    }
    Assert-QuarantineChain $Path -Directory
    $acl = [IO.FileSystemAclExtensions]::GetAccessControl($directory)
    $identityType = [Security.Principal.SecurityIdentifier]
    if (-not $acl.AreAccessRulesProtected -or $acl.GetOwner($identityType).Value -ne $owner.Value) {
        throw "The fixed quarantine root is not private to this account. Kept $Path unchanged."
    }
    $ownerAccess = $false
    foreach ($ace in $acl.GetAccessRules($true,$true,$identityType)) {
        if ($ace.AccessControlType -ne 'Allow' -or $ace.IdentityReference.Value -notin $trusted) {
            throw "Unexpected permissions on $Path"
        }
        if ($ace.IdentityReference.Value -eq $owner.Value -and $ace.FileSystemRights -eq 'FullControl' -and
            [int] $ace.InheritanceFlags -eq 3 -and [int] $ace.PropagationFlags -eq 0) { $ownerAccess = $true }
    }
    if (-not $ownerAccess) { throw "Cannot verify private inherited permissions on $Path" }
}

function Get-QuarantineName {
    param([int] $Number, [string] $Path)
    $prefix = $Number.ToString('D4',[Globalization.CultureInfo]::InvariantCulture)
    $name = $prefix + '__' + [IO.Path]::GetFileName($Path)
    if ($name.Length -gt 255) { return $prefix }
    return $name
}

function Assert-QuarantineStreams {
    param([string] $Path)
    # Account for every byte in the snapshot. An extended path also works on long NTFS trees.
    foreach ($stream in (Get-Item -LiteralPath ('\\?\' + $Path) -Stream '*' -Force -ErrorAction Stop)) {
        if ($stream.Stream -cne ':$DATA') { throw "Additional data stream at $Path" }
    }
}

function Get-QuarantineSnapshot {
    param([string] $Path, [string] $Original, [bool] $AllowLinks, [string[]] $Reviewed = @())
    Assert-QuarantineChain $Path
    $start = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $pending = [Collections.Generic.Stack[object]]::new()
    $pending.Push($start)
    $records = [Collections.Generic.List[string]]::new()
    $nested = [Collections.Generic.List[string]]::new()
    $files = 0L
    $directories = 0L
    $links = 0L
    $bytes = 0L
    while ($pending.Count) {
        $entry = $pending.Pop()
        $full = $entry.FullName
        if (-not (Test-QuarantineContains $Path $full)) { throw "Entry outside source at $full" }
        $relative = [IO.Path]::GetRelativePath($Path,$full)
        $value = ''
        $length = 0L
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if (-not $AllowLinks -or $entry.LinkType -ne 'Junction' -or $relative -eq '.') {
                throw "Unreviewed or unsupported reparse point at $full"
            }
            # Never enumerate a link. Check the recorded target against the
            # original namespace and the real directory at its current location.
            $value = $entry.LinkTarget
            Assert-QuarantineSyntax $value
            if (-not $value.StartsWith($Original + '\',[StringComparison]::OrdinalIgnoreCase)) {
                throw "Junction target outside the selected directory at $full"
            }
            $mapped = [IO.Path]::Combine($Path, $value.Substring($Original.Length + 1))
            Assert-QuarantineChain $mapped -Directory
            $kind = 'J'
            $links++
        } else {
            Assert-QuarantineStreams $full
            if ($entry.PSIsContainer) {
                if ($relative -ne '.' -and $entry.Name -in @('.git','.svn')) {
                    throw "A nested repository requires separate review at $full"
                }
                if ($relative -ne '.' -and $entry.Name -eq '.deletion-quarantine') {
                    $old = [IO.Path]::Combine($Original,$relative)
                    if ($Reviewed -cnotcontains $old) { throw "Unreviewed nested quarantine at $old" }
                    $nested.Add($old)
                }
                $kind = 'D'
                $directories++
                foreach ($child in (Get-ChildItem -LiteralPath $full -Force -ErrorAction Stop)) {
                    $pending.Push($child)
                }
            } else {
                if ($entry.LinkType -or $entry -isnot [IO.FileInfo]) { throw "Unsupported or linked file at $full" }
                $kind = 'F'
                $files++
                $length = $entry.Length
                $bytes += $length
                $handle = [IO.File]::Open($full,'Open','Read','Read')
                try { $value = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($handle)) }
                finally { $handle.Dispose() }
            }
        }
        $records.Add((@($kind,$relative,$length,$entry.LastWriteTimeUtc.Ticks,[int] $entry.Attributes,$value) -join [char] 0))
    }
    $records.Sort([StringComparer]::Ordinal)
    $nested.Sort([StringComparer]::Ordinal)
    return [pscustomobject][ordered]@{
        Type = $(if ($start.PSIsContainer) { 'Directory' } else { 'File' })
        Files = $files
        Directories = $directories
        Junctions = $links
        NestedQuarantines = @($nested)
        Bytes = $bytes
        Sha256 = Get-QuarantineHash ($records -join [char] 10)
    }
}

function Assert-QuarantineSnapshot {
    param($Item, [string] $At)
    $approved = $Item.Snapshot.NestedQuarantines
    $actual = Get-QuarantineSnapshot $At $Item.OriginalPath ($Item.Snapshot.Junctions -gt 0) $approved
    if ($actual.NestedQuarantines.Count -ne $approved.Count) { throw "Nested quarantine drift at $At" }
    foreach ($key in @('Type','Files','Directories','Junctions','Bytes','Sha256')) {
        if ($actual.$key -cne $Item.Snapshot.$key) { throw "Snapshot drift ($key) at $At" }
    }
}

function Get-QuarantineDocument {
    param($Batch)
    $body = ConvertTo-Json -InputObject $Batch -Compress -Depth 8
    $document = [ordered]@{ Batch = $Batch; Sha256 = Get-QuarantineHash $body }
    return (ConvertTo-Json -InputObject $document -Depth 9).Replace([string][char]13,'') + [char]10
}

function Read-QuarantineBatch {
    param($Volume,[string] $Id)
    if ($Id -cnotmatch '\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z') { throw 'Invalid batch ID.' }
    $directory = [IO.Path]::Combine($Volume.Root,$Id)
    $path = [IO.Path]::Combine($directory,'manifest.json')
    Assert-QuarantineChain $path
    $entry = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if ($entry.PSIsContainer -or $entry.LinkType -or $entry.Length -gt 16MB) { throw "Unexpected batch manifest at $path" }
    Assert-QuarantineStreams $path
    $text = [Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($path))
    $record = ConvertFrom-Json -InputObject $text -Depth 10 -ErrorAction Stop
    $batch = $record.Batch
    # Round-trip the complete document. Reject duplicate keys, edited mappings,
    # malformed checksums, relocated batches and unsupported layouts.
    if (-not $text.Equals((Get-QuarantineDocument $batch),[StringComparison]::Ordinal) -or
        $batch.SchemaVersion -isnot [long] -or $batch.SchemaVersion -ne 1 -or
        $batch.BatchId -cne $Id -or $batch.VolumeId -cne $Volume.Identity -or
        $batch.Items -isnot [array] -or -not $batch.Items.Count) { throw "Invalid batch manifest at $path" }
    $n = 0
    foreach ($item in $batch.Items) {
        $n++
        if ($item.OriginalPath -isnot [string] -or $item.QuarantinePath -isnot [string] -or
            $item.Index -isnot [long] -or $item.Index -ne $n) { throw "Invalid entry $n in $path" }
        Assert-QuarantineSyntax $item.OriginalPath
        $expected = [IO.Path]::Combine($directory,(Get-QuarantineName $n $item.OriginalPath))
        if ($item.OriginalPath.Substring(0,1) -ne $Volume.Drive -or
            -not $item.QuarantinePath.Equals($expected,[StringComparison]::Ordinal) -or
            $item.Snapshot.NestedQuarantines -isnot [array] -or
            $item.Snapshot.Type -cnotin @('File','Directory') -or $item.Snapshot.Sha256 -cnotmatch '\A[0-9A-F]{64}\z') {
            throw "Invalid batch mapping $n in $path"
        }
        foreach ($key in @('Files','Directories','Junctions','Bytes')) {
            if ($item.Snapshot.$key -isnot [long] -or $item.Snapshot.$key -lt 0) { throw "Invalid counts in $path" }
        }
    }
    return $batch
}

function Get-QuarantineInventory {
    param([string] $Letter)
    $letters = if ($Letter) { $Letter } else {
        foreach ($disk in [IO.DriveInfo]::GetDrives()) {
            if ($disk.DriveType -eq 'Fixed' -and $disk.IsReady) { $disk.Name.Substring(0,1) }
        }
    }
    $rows = [Collections.Generic.List[object]]::new()
    $issues = [Collections.Generic.List[string]]::new()
    foreach ($candidate in $letters) {
        try {
            $volume = Get-QuarantineVolume $candidate
            if (-not (Test-QuarantineEntry $volume.Root)) { continue }
            Assert-QuarantineStore $volume.Root
            foreach ($entry in (Get-ChildItem -LiteralPath $volume.Root -Force -ErrorAction Stop)) {
                try {
                    if (-not $entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        throw 'Unknown entry in the quarantine root.'
                    }
                    $batch = Read-QuarantineBatch $volume $entry.Name
                    $bytes = 0L
                    $present = 0
                    $examples = [Collections.Generic.List[string]]::new()
                    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                    [void] $names.Add('manifest.json')
                    foreach ($item in $batch.Items) {
                        [void] $names.Add([IO.Path]::GetFileName($item.QuarantinePath))
                        if (Test-QuarantineEntry $item.QuarantinePath) {
                            Assert-QuarantineChain $item.QuarantinePath
                            $present++
                            $bytes += $item.Snapshot.Bytes
                            if ($examples.Count -lt 2) { $examples.Add([IO.Path]::GetFileName($item.OriginalPath)) }
                        }
                    }
                    foreach ($child in (Get-ChildItem -LiteralPath $entry.FullName -Force -ErrorAction Stop)) {
                        if (-not $names.Contains($child.Name)) { $issues.Add("Unlisted item at $($child.FullName)") }
                    }
                    $state = if ($present -eq 0) { 'RECORD_ONLY' } elseif ($present -eq $batch.Items.Count) { 'PRESENT' } else { 'PARTIAL' }
                    $summary = $examples -join ', '
                    if ($present -gt $examples.Count) { $summary += ' +' + ($present - $examples.Count) }
                    $rows.Add([pscustomobject]@{
                        Drive = $candidate; BatchId = $entry.Name; State = $state
                        Summary = $summary
                        Present = $present; Total = $batch.Items.Count; RecordedBytes = $bytes; Path = $entry.FullName
                    })
                } catch { $issues.Add("$($entry.FullName) - $($_.Exception.Message)") }
            }
        } catch { $issues.Add("$candidate - $($_.Exception.Message)") }
    }
    return [pscustomobject]@{
        Status = $(if ($issues.Count) { 'ATTENTION' } else { 'LISTED' })
        Batches = @($rows | Sort-Object BatchId -Descending)
        Issues = @($issues)
    }
}

function New-QuarantineBatch {
    param($Volume, [string] $Id, [string[]] $Paths, [bool] $AllowLinks, [string[]] $Reviewed)
    $directory = [IO.Path]::Combine($Volume.Root,$Id)
    if (Test-QuarantineEntry $directory) { throw "Batch already exists at $directory" }
    $n = 0
    $nestedCount = 0
    $items = @(foreach ($path in $Paths) {
        $n++
        $name = Get-QuarantineName $n $path
        $snapshot = Get-QuarantineSnapshot $path $path $AllowLinks $Reviewed
        $nestedCount += $snapshot.NestedQuarantines.Count
        [pscustomobject][ordered]@{
            Index = $n
            OriginalPath = $path
            QuarantinePath = [IO.Path]::Combine($directory,$name)
            Snapshot = $snapshot
        }
    })
    if ($nestedCount -ne $Reviewed.Count) { throw 'The reviewed nested quarantine list is not an exact match.' }
    return [pscustomobject][ordered]@{
        SchemaVersion = 1; BatchId = $Id; VolumeId = $Volume.Identity; Items = $items
    }
}

function Select-QuarantineItems {
    param($Batch,[int[]] $Numbers)
    if (-not $Numbers.Count) { return $Batch.Items }
    $keep = [Collections.Generic.HashSet[int]]::new()
    foreach ($number in $Numbers) {
        if ($number -lt 1 -or $number -gt $Batch.Items.Count -or -not $keep.Add($number)) {
            throw "Invalid or duplicate index $number"
        }
    }
    return @($Batch.Items | Where-Object { $keep.Contains($_.Index) })
}

function Assert-QuarantineDestination {
    param([string] $Path)
    Assert-QuarantineChain ([IO.Path]::GetDirectoryName($Path)) -Directory
    if (Test-QuarantineEntry $Path) { throw "Destination occupied at $Path" }
}

function Invoke-QuarantineMoves {
    param($Volume,$Batch,[object[]] $Selection,[bool] $Restore,[string] $Document,
          [Collections.Generic.List[int]] $Completed)
    $directory = [IO.Path]::Combine($Volume.Root,$Batch.BatchId)
    $record = [IO.Path]::Combine($directory,'manifest.json')
    $bytes = [Text.Encoding]::UTF8.GetBytes($Document)
    if ($bytes.Length -gt 16MB) { throw 'Manifest too large. Review smaller batches.' }
    $mutex = [Threading.Mutex]::new($false,'Local\FileDeletionQuarantine-' + $Volume.Identity)
    $held = $false
    $handle = $null
    try {
        try { $held = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $held = $true; throw 'Inspect the interrupted batch first.' }
        if (-not $held) { throw 'Another quarantine operation is active on this volume.' }
        $current = Get-QuarantineVolume $Volume.Drive
        if ($current.Identity -cne $Volume.Identity -or $current.Root -cne $Volume.Root) { throw 'The volume changed.' }
        Assert-QuarantineStore $Volume.Root -Create:(-not $Restore)
        if ($Restore) {
            Assert-QuarantineChain $record
            $handle = [IO.File]::Open($record,'Open','Read','Read')
        } else {
            if (Test-QuarantineEntry $directory) { throw "Batch already exists at $directory" }
            # New-Item refuses reuse. No user-provided file name enters this path.
            [void] (New-Item -ItemType Directory -Path $directory -ErrorAction Stop)
            Assert-QuarantineChain $directory -Directory
            $handle = [IO.File]::Open($record,'CreateNew','ReadWrite','None')
            $handle.Write($bytes,0,$bytes.Length)
            $handle.Flush($true)
        }
        # Keep a handle on the exact manifest through all moves. A complete
        # mapping exists before the first rename even if a later item fails.
        $handle.Position = 0
        if ($handle.Length -ne $bytes.Length -or
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($handle)) -cne (Get-QuarantineHash $Document)) {
            throw "Manifest changed at $record"
        }
        foreach ($item in $Selection) {
            $from = if ($Restore) { $item.QuarantinePath } else { $item.OriginalPath }
            $to = if ($Restore) { $item.OriginalPath } else { $item.QuarantinePath }
            Assert-QuarantineSnapshot $item $from
            Assert-QuarantineStore $Volume.Root
            Assert-QuarantineChain $from
            Assert-QuarantineDestination $to
            Move-Item -LiteralPath $from -Destination $to -ErrorAction Stop
            if (Test-QuarantineEntry $from) { throw "Original path is still present at $from" }
            Assert-QuarantineSnapshot $item $to
            $Completed.Add([int] $item.Index)
        }
    } finally {
        if ($null -ne $handle) { $handle.Dispose() }
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Invoke-QuarantineCommand {
    param([hashtable] $Options,[Collections.Generic.List[int]] $Completed)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) { throw 'Quarantine requires Windows.' }
    $operation = if ($Options.ContainsKey('Action')) { [string] $Options.Action } else { 'List' }
    $allowed = @('Action','Json','Verbose','Debug','ErrorAction','InformationAction','ProgressAction','Drive')
    $allowed += switch ($operation) {
        'List' { }
        'Inspect' { 'BatchId'; 'Index' }
        'Isolate' { 'BatchId'; 'LiteralPath'; 'ProtectedRoot'; 'AllowInternalJunction'; 'ReviewedNestedQuarantine'; 'Apply' }
        'Restore' { 'BatchId'; 'Index'; 'ProtectedRoot'; 'Apply' }
        default { throw 'Invalid action.' }
    }
    foreach ($key in $Options.Keys) {
        if ($key -notin $allowed) { throw "Unexpected -$key for $operation." }
    }
    $letter = ([string] $Options['Drive']).ToUpperInvariant()
    if ($Options.ContainsKey('Drive') -and $letter -cnotmatch '\A[A-Z]\z') { throw 'Select one drive letter.' }
    if ($operation -eq 'List') { return Get-QuarantineInventory $letter }
    $applyRequested = $Options.ContainsKey('Apply')
    $id = [string] $Options['BatchId']
    $isolate = $operation -eq 'Isolate'
    $restore = $operation -eq 'Restore'
    $protected = [string[]] @()
    if ($Options.ContainsKey('ProtectedRoot')) { $protected = [string[]] $Options.ProtectedRoot }
    if ($isolate) {
        $paths = [string[]] $Options['LiteralPath']
        if (-not $paths -or -not $paths[0]) { throw 'Isolate requires -LiteralPath.' }
        if (-not $letter) { $letter = $paths[0].Substring(0,1).ToUpperInvariant() }
        if (-not $applyRequested -and -not $Options.ContainsKey('BatchId')) {
            $id = [DateTime]::UtcNow.ToString("yyyyMMdd'T'HHmmss'Z'",[Globalization.CultureInfo]::InvariantCulture) +
                '-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
        }
    }
    if ($id -cnotmatch '\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z' -or -not $letter) {
        throw 'Use the exact -BatchId from preview or List. Inspect and Restore also require -Drive.'
    }
    $volume = Get-QuarantineVolume $letter
    Assert-QuarantineStore $volume.Root
    $dir = [IO.Path]::Combine($volume.Root,$id)
    if ($isolate) {
        Assert-QuarantineOrigins $paths $volume $protected
        $reviewed = [string[]] @()
        if ($Options.ContainsKey('ReviewedNestedQuarantine')) {
            $reviewed = [string[]] $Options.ReviewedNestedQuarantine
            if (-not $reviewed) { throw 'Provide exact nested quarantine paths after review.' }
        }
        $batch = New-QuarantineBatch $volume $id $paths ([bool] $Options['AllowInternalJunction']) $reviewed
        $selected = @($batch.Items)
    } else {
        $batch = Read-QuarantineBatch $volume $id
        $numbers = [int[]] @()
        if ($Options.ContainsKey('Index')) {
            $numbers = [int[]] $Options.Index
            if (-not $numbers) { throw 'An explicit -Index cannot be empty.' }
        }
        $selected = @(Select-QuarantineItems $batch $numbers)
        if ($restore) {
            $origins = @($batch.Items | ForEach-Object { $_.OriginalPath })
            Assert-QuarantineOrigins $origins $volume $protected
            foreach ($item in $selected) {
                Assert-QuarantineDestination $item.OriginalPath
                Assert-QuarantineSnapshot $item $item.QuarantinePath
            }
        } else {
            $rows = @(foreach ($item in $selected) {
                $reason = $null
                $originState = 'UNCHECKED'
                try {
                    if (Test-QuarantineEntry $item.QuarantinePath) {
                        Assert-QuarantineSnapshot $item $item.QuarantinePath
                        $state = 'VERIFIED'
                        # An intact copy may still have no safe destination.
                        try {
                            Assert-QuarantineDestination $item.OriginalPath
                            $originState = 'AVAILABLE'
                        } catch { $originState = 'BLOCKED'; $reason = $_.Exception.Message }
                    } else { $state = 'NOT_PRESENT' }
                } catch { $state = 'ATTENTION'; $reason = $_.Exception.Message }
                [pscustomobject]@{
                    Index = $item.Index; State = $state; OriginState = $originState; OriginalPath = $item.OriginalPath
                    QuarantinePath = $item.QuarantinePath; Snapshot = $item.Snapshot; Message = $reason
                }
            })
            return [pscustomobject]@{
                Status = $(if (@($rows | Where-Object State -ne 'VERIFIED').Count) { 'ATTENTION' } else { 'VERIFIED' })
                Drive = $letter; BatchId = $id; Path = $dir; Items = $rows
            }
        }
    }
    $document = Get-QuarantineDocument $batch
    $binding = [ordered]@{
        Action = $(if ($isolate) { 'Isolate' } else { 'Restore' })
        ManifestSha256 = Get-QuarantineHash $document
        ProtectedRoot = @($protected)
        AllowInternalJunction = [bool] $Options['AllowInternalJunction']
        Selection = @($selected | ForEach-Object { $_.Index })
    }
    $digest = Get-QuarantineHash (ConvertTo-Json -InputObject $binding -Compress -Depth 5)
    $result = [pscustomobject]@{
        Status = 'PREVIEW'; Action = $binding.Action; Drive = $letter; BatchId = $id
        Path = $dir; PlanSha256 = $digest; Items = $selected; DiskSpaceFreed = $false
    }
    if ($applyRequested) {
        if ($Options.Apply -isnot [string] -or $Options.Apply -cnotmatch '\A[0-9A-Fa-f]{64}\z' -or $Options.Apply -ine $digest) {
            throw 'PLAN_MISMATCH. Review the current preview and batch ID.'
        }
        Invoke-QuarantineMoves $volume $batch $selected $restore $document $Completed
        $result.Status = if ($restore) { 'RESTORED_VERIFIED' } else { 'QUARANTINED_VERIFIED' }
    }
    return $result
}

# Dot-sourcing loads definitions for isolated tests without running an action.
if ($MyInvocation.InvocationName -eq '.') { return }
$completed = [Collections.Generic.List[int]]::new()
try {
    $result = Invoke-QuarantineCommand $PSBoundParameters $completed
    $code = if ($result.Status -eq 'ATTENTION') { 1 } else { 0 }
} catch {
    $result = [pscustomobject]@{
        Status = 'FAILED'; Message = $_.Exception.Message; VerifiedIndexes = @($completed)
        BatchId = $BatchId; DiskSpaceFreed = $false
    }
    $code = 1
}
if ($Json) {
    $result | ConvertTo-Json -Depth 10
} elseif ($Action -eq 'List' -and $result.Status -ne 'FAILED') {
    if ($result.Batches.Count) {
        foreach ($group in ($result.Batches | Group-Object Drive)) {
            [IO.Path]::GetDirectoryName($group.Group[0].Path)
            $group.Group | Format-Table BatchId,State,Present,Total,RecordedBytes,Summary -AutoSize -Wrap
        }
    } elseif (-not $result.Issues.Count) { 'No quarantine batches found.' }
    foreach ($issue in $result.Issues) { "ATTENTION  $issue" }
} else {
    $result
}
exit $code
