<#
.SYNOPSIS
Check the desktop session, inspect one target, validate a snapshot or recycle it.
.DESCRIPTION
-CheckSession reads no target. -InspectOnly reports metadata and capacity.
-ValidateOnly compares expected counts without moving anything. Only the default
execution form accepts a complete, reviewed snapshot for a Recycle Bin request.
-AllowUserTemp is scoped to a specific child of the current user's LocalAppData\Temp.
It never selects or authorizes any targets.
#>
[CmdletBinding(DefaultParameterSetName = 'Snapshot', PositionalBinding = $false)]
param(
    [Parameter(Mandatory, ParameterSetName = 'Session')]
    [switch] $CheckSession,

    [Parameter(Mandatory, ParameterSetName = 'Inspect')]
    [switch] $InspectOnly,

    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Inspect')]
    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Snapshot')]
    [ValidateNotNullOrEmpty()]
    [string] $LiteralPath,

    [Parameter(Mandatory, Position = 1, ParameterSetName = 'Snapshot')]
    [ValidateSet('File', 'Directory')]
    [string] $ExpectedType,

    [Parameter(Mandatory, Position = 2, ParameterSetName = 'Snapshot')]
    [long] $ExpectedFileCount,

    [Parameter(Mandatory, Position = 3, ParameterSetName = 'Snapshot')]
    [long] $ExpectedDirectoryCount,

    [Parameter(Mandatory, Position = 4, ParameterSetName = 'Snapshot')]
    [long] $ExpectedBytes,

    [Parameter(Position = 5, ParameterSetName = 'Snapshot')]
    [string] $ExpectedMetadataFingerprint,

    [Parameter(ParameterSetName = 'Inspect')]
    [Parameter(Position = 6, ParameterSetName = 'Snapshot')]
    [string[]] $ProtectedRoot = @(),

    [Parameter(ParameterSetName = 'Inspect')]
    [Parameter(ParameterSetName = 'Snapshot')]
    [switch] $AllowUserTemp,

    [Parameter(ParameterSetName = 'Snapshot')]
    [switch] $ValidateOnly
)

$operationMode = $PSCmdlet.ParameterSetName
$validationRequested = $PSBoundParameters.ContainsKey('ValidateOnly')
$ErrorActionPreference = 'Stop'
$InformationPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
Set-StrictMode -Version 3.0

function Write-ResultAndExit {
    param(
        [Parameter(Mandatory)][string] $Status,
        [Parameter(Mandatory)][string] $ErrorCode,
        [Parameter(Mandatory)][string] $Message,
        [Parameter(Mandatory)][int] $ExitCode,
        [hashtable] $Evidence = @{}
    )

    $result = [ordered]@{
        SchemaVersion = 1
        Status = $Status
        ErrorCode = $ErrorCode
        Message = $Message
        LiteralPath = $LiteralPath
        Evidence = $Evidence
    }
    [Console]::Out.WriteLine(($result | ConvertTo-Json -Depth 6 -Compress))
    exit $ExitCode
}

function Stop-Safely {
    param(
        [Parameter(Mandatory)][string] $ErrorCode,
        [Parameter(Mandatory)][string] $Message,
        [int] $ExitCode = 2,
        [hashtable] $Evidence = @{}
    )

    Write-ResultAndExit -Status 'FAILED' -ErrorCode $ErrorCode -Message $Message -ExitCode $ExitCode -Evidence $Evidence
}

function Get-ComparablePath {
    param([Parameter(Mandatory)][string] $PathValue)

    $fullPath = [System.IO.Path]::GetFullPath($PathValue)
    $rootPath = [System.IO.Path]::GetPathRoot($fullPath)
    if ([string]::Equals($fullPath, $rootPath, [StringComparison]::OrdinalIgnoreCase)) {
        return $rootPath
    }
    return $fullPath.TrimEnd([char[]]@('\', '/'))
}

function Test-FullyQualifiedLocalPath {
    param([Parameter(Mandatory)][string] $PathValue)

    return $PathValue.Length -ge 3 -and
        $PathValue -cmatch '^[A-Za-z]' -and
        $PathValue[1] -eq ':' -and
        ($PathValue[2] -eq '\' -or $PathValue[2] -eq '/')
}

function Resolve-CanonicalExistingPath {
    param([Parameter(Mandatory)][string] $PathValue)

    $fullPath = Get-ComparablePath $PathValue
    $rootPath = [System.IO.Path]::GetPathRoot($fullPath)
    $relativePath = $fullPath.Substring($rootPath.Length)
    if ([string]::IsNullOrEmpty($relativePath)) {
        return $rootPath
    }

    $canonicalPath = $rootPath
    $segments = @($relativePath.Split([char[]]@('\', '/'), [StringSplitOptions]::RemoveEmptyEntries))
    foreach ($segment in $segments) {
        $candidatePath = Join-Path -Path $canonicalPath -ChildPath $segment
        $item = Get-Item -LiteralPath $candidatePath -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $code = if ($candidatePath -eq $fullPath) { 'TARGET_REPARSE_POINT' } else { 'ANCESTOR_REPARSE_POINT' }
            Stop-Safely -ErrorCode $code -Message "A path component is a reparse point: $candidatePath"
        }
        $canonicalPath = Join-Path -Path $canonicalPath -ChildPath $item.Name
    }
    return Get-ComparablePath $canonicalPath
}

function Test-PathSame {
    param(
        [Parameter(Mandatory)][string] $Left,
        [Parameter(Mandatory)][string] $Right
    )

    return [string]::Equals((Get-ComparablePath $Left), (Get-ComparablePath $Right), [StringComparison]::OrdinalIgnoreCase)
}

function Test-PathSameOrChild {
    param(
        [Parameter(Mandatory)][string] $Candidate,
        [Parameter(Mandatory)][string] $Root
    )

    $candidatePath = Get-ComparablePath $Candidate
    $rootPath = Get-ComparablePath $Root
    if ([string]::Equals($candidatePath, $rootPath, [StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    $rootPrefix = $rootPath.TrimEnd([char[]]@('\', '/')) + [System.IO.Path]::DirectorySeparatorChar
    return $candidatePath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)
}

function Assert-TargetReparseSafe {
    param([Parameter(Mandatory)][System.IO.FileSystemInfo] $TargetItem)

    if ($TargetItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        Stop-Safely -ErrorCode 'TARGET_REPARSE_POINT' -Message 'The target is a reparse point.'
    }

    $ancestorPath = Split-Path -Parent $TargetItem.FullName
    while (-not [string]::IsNullOrEmpty($ancestorPath)) {
        $ancestorItem = Get-Item -LiteralPath $ancestorPath -Force -ErrorAction Stop
        if ($ancestorItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Stop-Safely -ErrorCode 'ANCESTOR_REPARSE_POINT' -Message "An ancestor is a reparse point: $ancestorPath"
        }
        $nextAncestor = Split-Path -Parent $ancestorPath
        if ([string]::Equals($nextAncestor, $ancestorPath, [StringComparison]::OrdinalIgnoreCase)) { break }
        $ancestorPath = $nextAncestor
    }
}

function Get-MetadataFingerprint {
    param([Parameter(Mandatory)][string[]] $Records)

    $ordered = @($Records)
    [Array]::Sort($ordered, [StringComparer]::Ordinal)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($ordered -join "`n"))
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha256.ComputeHash($bytes))).Replace('-', '')
    } finally {
        $sha256.Dispose()
    }
}

function Assert-RecyclePathBudget {
    param(
        [Parameter(Mandatory)][string] $SourcePath,
        [Parameter(Mandatory)][string] $RecyclePath,
        [Parameter(Mandatory)][long] $LongestSuffix
    )

    # NTFS can enumerate paths that the Shell cannot reliably recycle.
    # Count UTF-16 units and the separating slash, including empty directories.
    # Reserve "$R" plus 32 generated characters and the original extension.
    # This deliberately conservative estimate cannot guarantee recovery.
    $sourceChars = $SourcePath.Length + $LongestSuffix
    $binChars = $RecyclePath.TrimEnd('\').Length + 1 + 34 +
        [IO.Path]::GetExtension($SourcePath).Length + $LongestSuffix
    $budget = @{
        SourcePathChars = $sourceChars
        ProjectedRecyclePathChars = $binChars
        LimitIncludingTerminator = 260
    }
    if ($LongestSuffix -lt 0 -or $sourceChars -ge $budget.LimitIncludingTerminator -or
        $binChars -ge $budget.LimitIncludingTerminator) {
        Stop-Safely -ErrorCode 'RECYCLE_PATH_TOO_LONG' -Message 'The source or projected Recycle Bin path may exceed the Shell path limit. Keep the original in place.' -Evidence $budget
    }
    return $budget
}

function Get-TargetSnapshot {
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo] $TargetItem,
        [switch] $ThrowOnUnsafe,
        [switch] $UserTempScope
    )

    if (-not $TargetItem.PSIsContainer) {
        if ($UserTempScope) { Assert-TempFileAvailable $TargetItem.FullName }
        $records = @('F|.|' + [string] $TargetItem.Length + '|' + [string] $TargetItem.LastWriteTimeUtc.Ticks)
        return [pscustomobject]@{
            Type = 'File'
            FileCount = [long] 1
            DirectoryCount = [long] 0
            Bytes = [long] $TargetItem.Length
            LongestSuffix = 0L
            Fingerprint = Get-MetadataFingerprint -Records $records
        }
    }

    $fileCount = [long] 0
    $directoryCount = [long] 1
    $longestSuffix = 0L
    $byteCount = [long] 0
    $records = [System.Collections.Generic.List[string]]::new()
    $records.Add('D|.')
    $pendingDirectories = [System.Collections.Generic.Stack[string]]::new()
    $pendingDirectories.Push($TargetItem.FullName)

    while ($pendingDirectories.Count -gt 0) {
        $directoryPath = $pendingDirectories.Pop()
        $children = @(Get-ChildItem -LiteralPath $directoryPath -Force -ErrorAction Stop)
        foreach ($child in $children) {
            if ($child.Name -eq '.deletion-quarantine') {
                $message = 'The directory contains a protected quarantine. Review that batch separately.'
                if ($ThrowOnUnsafe) { throw $message }
                Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message $message
            }
            if ($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $message = "A descendant is a reparse point: $($child.FullName)"
                if ($ThrowOnUnsafe) { throw $message }
                Stop-Safely -ErrorCode 'DESCENDANT_REPARSE_POINT' -Message $message
            }
            if ($UserTempScope) { Assert-TempItemName $child.Name }
            $relativePath = $child.FullName.Substring($TargetItem.FullName.Length).TrimStart([char[]]@('\', '/'))
            $longestSuffix = [Math]::Max($longestSuffix, [long] (1 + $relativePath.Length))
            if ($child.PSIsContainer) {
                $directoryCount++
                $records.Add('D|' + [string] $relativePath.Length + ':' + $relativePath)
                $pendingDirectories.Push($child.FullName)
            } elseif ($child -is [System.IO.FileInfo]) {
                if ($UserTempScope) { Assert-TempFileAvailable $child.FullName }
                $fileCount++
                $byteCount += [long] $child.Length
                $records.Add('F|' + [string] $relativePath.Length + ':' + $relativePath + '|' + [string] $child.Length + '|' + [string] $child.LastWriteTimeUtc.Ticks)
            } else {
                $message = "A descendant has an unsupported filesystem type: $($child.FullName)"
                if ($ThrowOnUnsafe) { throw $message }
                Stop-Safely -ErrorCode 'TARGET_ITEM_UNSUPPORTED' -Message $message
            }
        }
    }

    return [pscustomobject]@{
        Type = 'Directory'
        FileCount = $fileCount
        DirectoryCount = $directoryCount
        Bytes = $byteCount
        LongestSuffix = $longestSuffix
        Fingerprint = Get-MetadataFingerprint -Records @($records)
    }
}

function Test-TargetSnapshotSame {
    param(
        [Parameter(Mandatory)][psobject] $Expected,
        [Parameter(Mandatory)][psobject] $Actual
    )

    return [string]::Equals([string] $Expected.Type, [string] $Actual.Type, [StringComparison]::Ordinal) -and
        [long] $Expected.FileCount -eq [long] $Actual.FileCount -and
        [long] $Expected.DirectoryCount -eq [long] $Actual.DirectoryCount -and
        [long] $Expected.Bytes -eq [long] $Actual.Bytes -and
        [string]::Equals([string] $Expected.Fingerprint, [string] $Actual.Fingerprint, [StringComparison]::Ordinal)
}

function Get-RecycleEntryNames {
    param([Parameter(Mandatory)][string] $RecyclePath)

    $recycleParent = [IO.Path]::GetDirectoryName($RecyclePath)
    foreach ($directory in @($recycleParent, $RecyclePath)) {
        if ([IO.File]::GetAttributes($directory) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'The Recycle Bin path traverses a reparse point.'
        }
    }
    if (-not (Test-Path -LiteralPath $RecyclePath -PathType Container)) {
        throw 'The current user Recycle Bin directory is unavailable.'
    }
    return @(
        Get-ChildItem -LiteralPath $RecyclePath -Force -ErrorAction Stop |
            ForEach-Object { $_.Name }
    )
}

function Read-RecycleMetadata {
    param([Parameter(Mandatory)][string] $MetadataPath)

    $bytes = [System.IO.File]::ReadAllBytes($MetadataPath)
    if ($bytes.Length -lt 24) {
        throw 'Recycle metadata is shorter than 24 bytes.'
    }

    $formatVersion = [BitConverter]::ToInt64($bytes, 0)
    $originalSize = [BitConverter]::ToInt64($bytes, 8)
    $deletedFileTime = [BitConverter]::ToInt64($bytes, 16)
    if ($formatVersion -eq 1) {
        if ($bytes.Length -lt 26) { throw 'Version 1 recycle metadata is incomplete.' }
        $originalPath = [Text.Encoding]::Unicode.GetString($bytes, 24, $bytes.Length - 24).TrimEnd([char[]]@([char] 0))
    } elseif ($formatVersion -eq 2) {
        if ($bytes.Length -lt 28) { throw 'Version 2 recycle metadata is incomplete.' }
        $pathLength = [BitConverter]::ToUInt32($bytes, 24)
        $pathByteCount = [int64] $pathLength * 2
        if ($pathLength -eq 0 -or 28 + $pathByteCount -gt $bytes.Length) {
            throw 'Version 2 recycle metadata path length is invalid.'
        }
        $originalPath = [Text.Encoding]::Unicode.GetString($bytes, 28, [int] $pathByteCount).TrimEnd([char[]]@([char] 0))
    } else {
        throw "Unsupported recycle metadata version: $formatVersion"
    }

    return [pscustomobject]@{
        Version = $formatVersion
        OriginalPath = $originalPath
        OriginalSize = $originalSize
        DeletedAtUtc = [DateTime]::FromFileTimeUtc($deletedFileTime)
    }
}

function Find-NewRecycleEvidence {
    param(
        [Parameter(Mandatory)][string] $RecyclePath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $EntryNamesBefore,
        [Parameter(Mandatory)][string] $NormalizedPath,
        [Parameter(Mandatory)][DateTime] $OperationStartedAtUtc,
        [Parameter(Mandatory)][psobject] $Snapshot,
        [int] $Attempts = 20,
        [int] $DelayMilliseconds = 100
    )

    if ($Attempts -lt 1 -or $DelayMilliseconds -lt 0) {
        throw 'Recycle evidence polling values are invalid.'
    }

    $beforeSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entryName in $EntryNamesBefore) {
        [void] $beforeSet.Add($entryName)
    }

    $matchingEvidence = @()
    for ($attempt = 0; $attempt -lt $Attempts -and $matchingEvidence.Count -eq 0; $attempt++) {
        if ($attempt -gt 0 -and $DelayMilliseconds -gt 0) {
            Start-Sleep -Milliseconds $DelayMilliseconds
        }

        $entryNamesAfter = @(Get-RecycleEntryNames -RecyclePath $RecyclePath)
        $newMetadataNames = @($entryNamesAfter | Where-Object {
            $_.StartsWith('$I', [StringComparison]::OrdinalIgnoreCase) -and -not $beforeSet.Contains($_)
        })
        $matchingEvidence = @($newMetadataNames | ForEach-Object {
            $metadataName = $_
            if ($metadataName.Length -lt 3) {
                return
            }

            $dataName = '$R' + $metadataName.Substring(2)
            if ($beforeSet.Contains($dataName) -or -not ($entryNamesAfter -contains $dataName)) {
                return
            }

            $metadataPath = Join-Path $RecyclePath $metadataName
            $dataPath = Join-Path $RecyclePath $dataName
            try {
                $metadataItem = Get-Item -LiteralPath $metadataPath -Force -ErrorAction Stop
                $dataItem = Get-Item -LiteralPath $dataPath -Force -ErrorAction Stop
                if ($metadataItem.PSIsContainer -or
                    ($metadataItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or
                    ($dataItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                    return
                }

                $metadata = Read-RecycleMetadata -MetadataPath $metadataPath
                $pathMatches = Test-PathSame $metadata.OriginalPath $NormalizedPath
                $timeMatches = $metadata.DeletedAtUtc -ge $OperationStartedAtUtc.AddSeconds(-5) -and
                    $metadata.DeletedAtUtc -le [DateTime]::UtcNow.AddSeconds(5)
                $metadataSizeMatches = $Snapshot.Type -eq 'Directory' -or $metadata.OriginalSize -eq $Snapshot.Bytes
                if (-not ($pathMatches -and $timeMatches -and $metadataSizeMatches)) { return }
                # Avoid traversing data belonging to unrelated concurrent recycle operations.
                $dataSnapshot = Get-TargetSnapshot -TargetItem $dataItem -ThrowOnUnsafe
                if (Test-TargetSnapshotSame -Expected $Snapshot -Actual $dataSnapshot) {
                    [pscustomobject]@{
                        MetadataName = $metadataName
                        DataName = $dataName
                        Metadata = $metadata
                        DataSnapshot = $dataSnapshot
                    }
                }
            } catch {
                return
            }
        })
    }

    return $matchingEvidence
}

function Get-RecycleBinUsageBytes {
    param([Parameter(Mandatory)][string] $VolumeRoot)

    if ($null -eq ('DeletionSafety.NativeRecycleBin' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace DeletionSafety
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct SHQUERYRBINFO
    {
        internal int cbSize;
        internal long i64Size;
        internal long i64NumItems;
    }

    public static class NativeRecycleBin
    {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHQueryRecycleBinW")]
        private static extern int SHQueryRecycleBin(string rootPath, ref SHQUERYRBINFO info);

        public static long GetSize(string rootPath)
        {
            SHQUERYRBINFO info = new SHQUERYRBINFO();
            info.cbSize = Marshal.SizeOf(typeof(SHQUERYRBINFO));
            int result = SHQueryRecycleBin(rootPath, ref info);
            if (result < 0)
            {
                Marshal.ThrowExceptionForHR(result);
            }
            return info.i64Size;
        }
    }
}
'@ -ErrorAction Stop
    }

    return [long] [DeletionSafety.NativeRecycleBin]::GetSize($VolumeRoot)
}

function Get-VerifiedRecycleSession {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        Stop-Safely -ErrorCode 'PLATFORM_UNSUPPORTED' -Message 'This helper supports Windows only.'
    }
    if (-not [Environment]::UserInteractive) {
        Stop-Safely -ErrorCode 'NON_INTERACTIVE_SESSION' -Message 'The recycle API requires an interactive Windows session.'
    }

    $currentIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $currentSessionId = (Get-Process -Id $PID).SessionId
    try {
        $explorerProcesses = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop)
        $sameSessionExplorers = @($explorerProcesses | Where-Object { $_.SessionId -eq $currentSessionId })
        if ($explorerProcesses.Count -eq 0) {
            Stop-Safely -ErrorCode 'EXPLORER_NOT_FOUND' -Message 'No interactive Explorer process is running.'
        }
        if ($sameSessionExplorers.Count -eq 0) {
            Stop-Safely -ErrorCode 'SESSION_MISMATCH' -Message 'Explorer is running in a different Windows session.'
        }
        $matchingExplorerCount = 0
        foreach ($explorerProcess in $sameSessionExplorers) {
            $ownerSidResult = Invoke-CimMethod -InputObject $explorerProcess -MethodName GetOwnerSid -ErrorAction Stop
            if ($ownerSidResult.ReturnValue -eq 0 -and [string]::Equals($ownerSidResult.Sid, $currentIdentity.User.Value, [StringComparison]::OrdinalIgnoreCase)) {
                $matchingExplorerCount++
            }
        }
        if ($matchingExplorerCount -eq 0) {
            Stop-Safely -ErrorCode 'IDENTITY_MISMATCH' -Message 'The helper identity does not match Explorer in the current session.'
        }
    } catch {
        Stop-Safely -ErrorCode 'IDENTITY_UNVERIFIABLE' -Message 'Explorer ownership could not be verified; refusing to recycle.'
    }
    return [pscustomobject]@{
        Identity = $currentIdentity.Name
        Sid = $currentIdentity.User.Value
        SessionId = $currentSessionId
    }
}

function Get-LocalAppDataPath {
    # Do not trust a caller-controlled TEMP or TMP environment variable.
    return [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
}

function Assert-TempFileAvailable {
    param([string] $Path)

    # Probe without reading any bytes. Never force-close a handle or retry
    # with more access. A passing probe cannot establish that a file is unused.
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
        $stream.Dispose()
    } catch {
        Stop-Safely -ErrorCode 'TEMP_ITEM_UNAVAILABLE' -Message "The selected Temp item is open or inaccessible: $Path"
    }
}

function Assert-TempItemName {
    param([string] $Name)

    if ($Name -in @('.git','.codex','.claude','.agents','.config','.gemini','.dsh','.qoder','.qoder-cn','.deletion-quarantine',
        '.file-deletion-safety-rules-backups','.env') -or $Name -match '^\.env\.|[.](db|sqlite|sqlite3|pfx|pem|key)$') {
        Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message 'The temporary item overlaps protected content.'
    }
}

function Assert-LocalDataScope {
    param([string] $Target, [string] $LocalData, [switch] $UserTempScope)

    if ([string]::IsNullOrWhiteSpace($LocalData) -or -not (Test-FullyQualifiedLocalPath $LocalData)) {
        Stop-Safely -ErrorCode 'PROTECTED_ROOT_INVALID' -Message 'Local application data could not be resolved.'
    }
    $tempRoot = Join-Path $LocalData 'Temp'
    if (Test-PathSame $Target $tempRoot) {
        Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message 'The user Temp directory itself is protected. Select specific reviewed children instead.'
    }
    $inTemp = Test-PathSameOrChild $Target $tempRoot
    if ($UserTempScope) {
        if (-not $inTemp) {
            Stop-Safely -ErrorCode 'TEMP_SCOPE_MISMATCH' -Message 'AllowUserTemp accepts only a specific child of the current user LocalAppData\Temp.'
        }
        # The target has already been expanded to long names, component by component.
        # Verify the independently resolved base too. Neither may traverse a link.
        $realTemp = Resolve-CanonicalExistingPath $tempRoot
        if (-not (Test-PathSame $realTemp $tempRoot) -or -not (Test-PathSameOrChild $Target $realTemp) -or
            (Test-PathSame $Target $realTemp)) {
            Stop-Safely -ErrorCode 'TEMP_SCOPE_MISMATCH' -Message 'The user Temp boundary could not be verified.'
        }
        foreach ($segment in $Target.Substring($realTemp.Length + 1).Split('\')) {
            Assert-TempItemName $segment
        }
    } elseif ($inTemp) {
        Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message 'A reviewed user Temp child requires explicit AllowUserTemp scope.'
    } elseif ((Test-PathSameOrChild $Target $LocalData) -or (Test-PathSameOrChild $LocalData $Target)) {
        Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message 'The target overlaps local application data.'
    }
}

function Get-CheckedRecycleTarget {
    param([string] $LiteralPath, [string[]] $ProtectedRoot, [switch] $UserTempScope)

    if ([string]::IsNullOrWhiteSpace($LiteralPath)) {
        Stop-Safely -ErrorCode 'PATH_NOT_ABSOLUTE' -Message 'LiteralPath must be an absolute filesystem path.'
    }
    if ($LiteralPath.StartsWith('\\', [StringComparison]::Ordinal)) {
        Stop-Safely -ErrorCode 'UNC_PATH_UNSUPPORTED' -Message 'UNC and device paths are not supported.'
    }
    if (-not (Test-FullyQualifiedLocalPath $LiteralPath)) {
        Stop-Safely -ErrorCode 'PATH_NOT_ABSOLUTE' -Message 'LiteralPath must be a fully qualified local-drive path.'
    }
    if ($LiteralPath.IndexOf('*') -ge 0 -or $LiteralPath.IndexOf('?') -ge 0) {
        Stop-Safely -ErrorCode 'PATH_WILDCARD_UNSUPPORTED' -Message 'Wildcard characters are not allowed.'
    }
    if ($LiteralPath.IndexOf(':', 2) -ge 0) {
        Stop-Safely -ErrorCode 'ALTERNATE_STREAM_UNSUPPORTED' -Message 'Alternate data stream paths are not supported.'
    }

    if ($LiteralPath -match '%[^%]+%|(?:^|[\\/])\.\.?(?:[\\/]|$)') {
        Stop-Safely -ErrorCode 'PATH_NOT_ABSOLUTE' -Message 'Use an expanded path without relative components.'
    }
    $lexicalPath = Get-ComparablePath $LiteralPath
    $volumeRoot = [System.IO.Path]::GetPathRoot($lexicalPath)
    if (Test-PathSame $lexicalPath $volumeRoot) {
        Stop-Safely -ErrorCode 'TARGET_IS_VOLUME_ROOT' -Message 'A volume root cannot be recycled by this helper.'
    }
    try {
        $normalizedPath = Resolve-CanonicalExistingPath $lexicalPath
    } catch [System.Management.Automation.ItemNotFoundException] {
        Stop-Safely -ErrorCode 'TARGET_NOT_FOUND' -Message 'The target does not exist.'
    }
    $volumeRoot = [System.IO.Path]::GetPathRoot($normalizedPath)
    if ($normalizedPath.Split('\') -contains '.deletion-quarantine') {
        Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message 'Quarantine files cannot be recycled by this helper.'
    }

    $targetItem = Get-Item -LiteralPath $normalizedPath -Force -ErrorAction Stop
    Assert-TargetReparseSafe -TargetItem $targetItem

    $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    $exactProtectedRoots = @($userProfile) + @($ProtectedRoot)
    foreach ($protectedPath in $exactProtectedRoots) {
        if ([string]::IsNullOrWhiteSpace($protectedPath) -or $protectedPath -match '[?*]|%[^%]+%' -or $protectedPath.Length -lt 3 -or $protectedPath.IndexOf(':', 2) -ge 0) {
            Stop-Safely -ErrorCode 'PROTECTED_ROOT_INVALID' -Message 'ProtectedRoot requires an expanded literal local path.'
        }
        if ($protectedPath.StartsWith('\\', [StringComparison]::Ordinal) -or -not (Test-FullyQualifiedLocalPath $protectedPath)) {
            Stop-Safely -ErrorCode 'PROTECTED_ROOT_INVALID' -Message "ProtectedRoot is not absolute: $protectedPath"
        }
        $normalizedProtectedPath = Get-ComparablePath $protectedPath
        try {
            $normalizedProtectedPath = Resolve-CanonicalExistingPath $normalizedProtectedPath
        } catch [System.Management.Automation.ItemNotFoundException] {
            Stop-Safely -ErrorCode 'PROTECTED_ROOT_NOT_FOUND' -Message "ProtectedRoot does not exist: $normalizedProtectedPath"
        }
        if (Test-PathSameOrChild $normalizedProtectedPath $normalizedPath) {
            Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message "The target is equal to or contains a protected root: $normalizedProtectedPath"
        }
    }

    Assert-LocalDataScope $normalizedPath (Get-LocalAppDataPath) -UserTempScope:$UserTempScope
    $protectedSubtrees = @(
        [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows),
        [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles),
        [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFilesX86),
        [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData),
        [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData),
        (Join-Path $userProfile '.codex'),
        (Join-Path $userProfile '.claude'),
        (Join-Path $userProfile '.agents'),
        (Join-Path $userProfile '.config'),
        (Join-Path $userProfile '.dsh'),
        (Join-Path $userProfile '.gemini'),
        (Join-Path $userProfile '.qoder'),
        (Join-Path $userProfile '.qoder-cn'),
        (Join-Path $userProfile '.file-deletion-safety-rules-backups'),
        (Join-Path $volumeRoot '$Recycle.Bin'),
        (Join-Path $volumeRoot 'System Volume Information')
    )
    foreach ($protectedSubtree in $protectedSubtrees) {
        if ([string]::IsNullOrWhiteSpace($protectedSubtree)) { continue }
        if ((Test-PathSameOrChild $normalizedPath $protectedSubtree) -or (Test-PathSameOrChild $protectedSubtree $normalizedPath)) {
            Stop-Safely -ErrorCode 'PROTECTED_TARGET' -Message "The target overlaps a protected system or configuration subtree: $protectedSubtree"
        }
    }
    return $targetItem
}

function Assert-ExpectedSnapshot {
    param([psobject] $Snapshot)

    if ($ExpectedFileCount -lt 0 -or $ExpectedDirectoryCount -lt 0 -or $ExpectedBytes -lt 0 -or
        (-not [string]::IsNullOrWhiteSpace($ExpectedMetadataFingerprint) -and $ExpectedMetadataFingerprint -notmatch '^[A-Fa-f0-9]{64}$')) {
        Stop-Safely -ErrorCode 'EXPECTED_SNAPSHOT_INVALID' -Message 'Expected counts/bytes must be non-negative and the optional metadata fingerprint must be SHA-256.'
    }
    if ($snapshot.Type -ne $ExpectedType) {
        Stop-Safely -ErrorCode 'SNAPSHOT_TYPE_MISMATCH' -Message "Expected $ExpectedType but found $($snapshot.Type)."
    }
    if ($snapshot.FileCount -ne $ExpectedFileCount -or $snapshot.DirectoryCount -ne $ExpectedDirectoryCount -or $snapshot.Bytes -ne $ExpectedBytes) {
        Stop-Safely -ErrorCode 'SNAPSHOT_DRIFT' -Message 'The target counts or byte size changed after authorization.' -Evidence @{
            ActualFileCount = $snapshot.FileCount
            ActualDirectoryCount = $snapshot.DirectoryCount
            ActualBytes = $snapshot.Bytes
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedMetadataFingerprint) -and
        -not [string]::Equals($ExpectedMetadataFingerprint, [string] $snapshot.Fingerprint, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Safely -ErrorCode 'SNAPSHOT_DRIFT' -Message 'The target metadata fingerprint changed after authorization.' -Evidence @{
            ActualMetadataFingerprint = $snapshot.Fingerprint
        }
    }
    if (-not $ValidateOnly -and [string]::IsNullOrWhiteSpace($ExpectedMetadataFingerprint)) {
        Stop-Safely -ErrorCode 'EXPECTED_SNAPSHOT_INVALID' -Message 'ExpectedMetadataFingerprint is required for a recycle operation.'
    }
}

function Get-RecycleVolumeContext {
    param([string] $VolumeRoot, [psobject] $Snapshot, [psobject] $Session)

    $driveLetter = $volumeRoot.Substring(0, 1)
    try {
        $volume = @(Get-Volume -DriveLetter $driveLetter -ErrorAction Stop)
    } catch {
        Stop-Safely -ErrorCode 'VOLUME_UNVERIFIABLE' -Message 'The target volume could not be inspected.'
    }
    if ($volume.Count -ne 1 -or [string] $volume[0].DriveType -ne 'Fixed') {
        Stop-Safely -ErrorCode 'VOLUME_UNSUPPORTED' -Message 'Only one local fixed Windows volume is supported.'
    }

    $volumeIdMatch = [regex]::Match([string] $volume[0].UniqueId, '\{[^}]+\}')
    if (-not $volumeIdMatch.Success) {
        Stop-Safely -ErrorCode 'RECYCLE_POLICY_UNVERIFIABLE' -Message 'The target volume identity could not be mapped to Recycle Bin policy.'
    }
    $bitBucketPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket'
    $globalPolicy = Get-ItemProperty -LiteralPath $bitBucketPath -ErrorAction Stop
    $globalNukeProperty = $globalPolicy.PSObject.Properties['NukeOnDelete']
    if ($null -ne $globalNukeProperty -and [int] $globalNukeProperty.Value -ne 0) {
        Stop-Safely -ErrorCode 'RECYCLE_DISABLED' -Message 'The current-user global policy is configured to delete permanently instead of recycling.'
    }

    $policyPath = $bitBucketPath + '\Volume\' + $volumeIdMatch.Value
    if (-not (Test-Path -LiteralPath $policyPath -PathType Container)) {
        Stop-Safely -ErrorCode 'RECYCLE_POLICY_UNVERIFIABLE' -Message 'No per-volume Recycle Bin policy exists for the current user.'
    }
    $policy = Get-ItemProperty -LiteralPath $policyPath -ErrorAction Stop
    $nukeProperty = $policy.PSObject.Properties['NukeOnDelete']
    $capacityProperty = $policy.PSObject.Properties['MaxCapacity']
    if ($null -eq $nukeProperty -or $null -eq $capacityProperty) {
        Stop-Safely -ErrorCode 'RECYCLE_POLICY_UNVERIFIABLE' -Message 'Required Recycle Bin policy values are missing.'
    }
    if ([int] $nukeProperty.Value -ne 0) {
        Stop-Safely -ErrorCode 'RECYCLE_DISABLED' -Message 'Windows policy is configured to delete permanently instead of recycling.'
    }
    $capacityBytes = [long] $capacityProperty.Value * 1MB
    if ($capacityBytes -le 0 -or $snapshot.Bytes -gt $capacityBytes) {
        Stop-Safely -ErrorCode 'RECYCLE_CAPACITY_EXCEEDED' -Message 'The target is larger than the configured Recycle Bin capacity.' -Evidence @{
            TargetBytes = $snapshot.Bytes
            CapacityBytes = $capacityBytes
        }
    }
    try {
        $currentRecycleBytes = Get-RecycleBinUsageBytes -VolumeRoot $volumeRoot
    } catch {
        Stop-Safely -ErrorCode 'RECYCLE_USAGE_UNVERIFIABLE' -Message 'The current Recycle Bin usage could not be queried; refusing to risk capacity eviction.'
    }
    if ($currentRecycleBytes -lt 0 -or $currentRecycleBytes -gt $capacityBytes) {
        Stop-Safely -ErrorCode 'RECYCLE_USAGE_INVALID' -Message 'The current Recycle Bin usage is outside the configured capacity range.' -Evidence @{
            CurrentRecycleBytes = $currentRecycleBytes
            CapacityBytes = $capacityBytes
        }
    }
    $availableRecycleBytes = $capacityBytes - $currentRecycleBytes
    if ($snapshot.Bytes -gt $availableRecycleBytes) {
        Stop-Safely -ErrorCode 'RECYCLE_CAPACITY_INSUFFICIENT' -Message 'The target does not fit in the remaining Recycle Bin capacity without risking eviction of existing items.' -Evidence @{
            TargetBytes = $snapshot.Bytes
            CurrentRecycleBytes = $currentRecycleBytes
            AvailableRecycleBytes = $availableRecycleBytes
            CapacityBytes = $capacityBytes
        }
    }

    $recyclePath = Join-Path $volumeRoot ('$Recycle.Bin\' + $Session.Sid)
    try {
        $entryNamesBefore = @(Get-RecycleEntryNames -RecyclePath $recyclePath)
    } catch {
        Stop-Safely -ErrorCode 'RECYCLE_BIN_UNVERIFIABLE' -Message 'The current user Recycle Bin entries cannot be read.'
    }
    return [pscustomobject]@{
        RecyclePath = $recyclePath
        EntryNamesBefore = $entryNamesBefore
        VolumeId = $volumeIdMatch.Value
        RecycleCapacityBytes = $capacityBytes
        RecycleUsedBytes = $currentRecycleBytes
        RecycleAvailableBytes = $availableRecycleBytes
    }
}

function Assert-FinalRecycleTarget {
    param([string] $NormalizedPath, [psobject] $Snapshot, [string] $RecyclePath, [hashtable] $CommonEvidence)

    if (-not (Test-Path -LiteralPath $normalizedPath)) {
        Stop-Safely -ErrorCode 'TARGET_NOT_FOUND' -Message 'The target disappeared before the recycle operation.' -Evidence $commonEvidence
    }
    $finalTargetItem = Get-CheckedRecycleTarget -LiteralPath $normalizedPath -ProtectedRoot $ProtectedRoot -UserTempScope:$AllowUserTemp
    $finalSnapshot = Get-TargetSnapshot -TargetItem $finalTargetItem -UserTempScope:$AllowUserTemp
    if (-not (Test-TargetSnapshotSame -Expected $snapshot -Actual $finalSnapshot)) {
        Stop-Safely -ErrorCode 'SNAPSHOT_DRIFT' -Message 'The target changed after preflight and before the recycle operation.' -Evidence @{
            AuthorizedFileCount = $snapshot.FileCount
            AuthorizedDirectoryCount = $snapshot.DirectoryCount
            AuthorizedBytes = $snapshot.Bytes
            AuthorizedMetadataFingerprint = $snapshot.Fingerprint
            ActualType = $finalSnapshot.Type
            ActualFileCount = $finalSnapshot.FileCount
            ActualDirectoryCount = $finalSnapshot.DirectoryCount
            ActualBytes = $finalSnapshot.Bytes
            ActualMetadataFingerprint = $finalSnapshot.Fingerprint
        }
    }

    $null = Assert-RecyclePathBudget -SourcePath $normalizedPath -RecyclePath $recyclePath -LongestSuffix $finalSnapshot.LongestSuffix
}

function Invoke-VerifiedRecycle {
    param([string] $NormalizedPath, [psobject] $Snapshot, [psobject] $Volume, [hashtable] $CommonEvidence)

    $recyclePath = $Volume.RecyclePath
    $entryNamesBefore = $Volume.EntryNamesBefore
    try {
        [void] (Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop)
    } catch {
        Stop-Safely -ErrorCode 'RECYCLE_RUNTIME_UNAVAILABLE' -Message 'The Microsoft Recycle Bin runtime could not be loaded.' -Evidence $commonEvidence
    }

    Assert-FinalRecycleTarget $normalizedPath $snapshot $recyclePath $commonEvidence
    $operationStartedAtUtc = [DateTime]::UtcNow
    try {
        if ($snapshot.Type -eq 'Directory') {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                $normalizedPath,
                [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,
                [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException
            )
        } else {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                $normalizedPath,
                [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,
                [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException
            )
        }
    } catch {
        if (-not (Test-Path -LiteralPath $normalizedPath)) {
            Write-ResultAndExit -Status 'SAFETY_INCIDENT' -ErrorCode 'RECYCLE_EXCEPTION_SOURCE_MISSING' -Message 'The recycle API threw after the source disappeared; recoverability is unverified.' -ExitCode 4 -Evidence $commonEvidence
        }
        Stop-Safely -ErrorCode 'RECYCLE_OPERATION_FAILED' -Message $_.Exception.Message -ExitCode 3 -Evidence $commonEvidence
    }

    if (Test-Path -LiteralPath $normalizedPath) {
        Stop-Safely -ErrorCode 'SOURCE_STILL_EXISTS' -Message 'The recycle API returned but the source still exists.' -ExitCode 3 -Evidence $commonEvidence
    }

    try {
        $matchingEvidence = @(Find-NewRecycleEvidence -RecyclePath $recyclePath -EntryNamesBefore $entryNamesBefore -NormalizedPath $normalizedPath -OperationStartedAtUtc $operationStartedAtUtc -Snapshot $snapshot)
    } catch {
        Write-ResultAndExit -Status 'SAFETY_INCIDENT' -ErrorCode 'RECYCLE_EVIDENCE_READ_FAILED' -Message 'The source disappeared but post-operation Recycle Bin evidence could not be read.' -ExitCode 4 -Evidence $commonEvidence
    }

    if ($matchingEvidence.Count -ne 1) {
        Write-ResultAndExit -Status 'SAFETY_INCIDENT' -ErrorCode 'RECYCLE_EVIDENCE_MISSING' -Message 'The source disappeared but one exact new Recycle Bin metadata/data pair could not be proven.' -ExitCode 4 -Evidence $commonEvidence
    }

    $successEvidence = $commonEvidence.Clone()
    $successEvidence['RecycleMetadataName'] = $matchingEvidence[0].MetadataName
    $successEvidence['RecycleDataName'] = $matchingEvidence[0].DataName
    $successEvidence['RecycleMetadataVersion'] = $matchingEvidence[0].Metadata.Version
    $successEvidence['RecycleDataType'] = $matchingEvidence[0].DataSnapshot.Type
    $successEvidence['RecycleDataFileCount'] = $matchingEvidence[0].DataSnapshot.FileCount
    $successEvidence['RecycleDataDirectoryCount'] = $matchingEvidence[0].DataSnapshot.DirectoryCount
    $successEvidence['RecycleDataBytes'] = $matchingEvidence[0].DataSnapshot.Bytes
    $successEvidence['RecycleDataMetadataFingerprint'] = $matchingEvidence[0].DataSnapshot.Fingerprint
    $successEvidence['DeletedAtUtc'] = $matchingEvidence[0].Metadata.DeletedAtUtc.ToString('o')
    Write-ResultAndExit -Status 'RECYCLED_VERIFIED' -ErrorCode 'NONE' -Message 'The source is absent and one exact new current-user Recycle Bin metadata/data pair was verified.' -ExitCode 0 -Evidence $successEvidence
}

function Invoke-RecycleMain {
    try {
        # Session checks precede all access to a user-supplied path.
        $session = Get-VerifiedRecycleSession
        if ($operationMode -eq 'Session') {
            if (-not $CheckSession) { Stop-Safely 'MODE_INVALID' 'CheckSession must be enabled.' }
            Write-ResultAndExit -Status 'SESSION_VERIFIED' -ErrorCode 'NONE' -Message 'Desktop session verified. No target was read.' -ExitCode 0 -Evidence @{
                Identity = $session.Identity; Sid = $session.Sid; SessionId = $session.SessionId
            }
            return
        }
        if (($operationMode -eq 'Inspect' -and -not $InspectOnly) -or ($validationRequested -and -not $ValidateOnly)) {
            Stop-Safely 'MODE_INVALID' 'A read-only switch cannot be explicitly disabled.'
        }
        $target = Get-CheckedRecycleTarget -LiteralPath $LiteralPath -ProtectedRoot $ProtectedRoot -UserTempScope:$AllowUserTemp
        $normalizedPath = Get-ComparablePath $target.FullName
        $snapshot = Get-TargetSnapshot -TargetItem $target -UserTempScope:$AllowUserTemp
        if ($operationMode -eq 'Snapshot') { Assert-ExpectedSnapshot $snapshot }
        $volume = Get-RecycleVolumeContext ([IO.Path]::GetPathRoot($normalizedPath)) $snapshot $session
        $budget = Assert-RecyclePathBudget -SourcePath $normalizedPath -RecyclePath $volume.RecyclePath -LongestSuffix $snapshot.LongestSuffix
        $evidence = @{
            NormalizedPath = $normalizedPath
            SourcePathChars = $budget.SourcePathChars
            ProjectedRecyclePathChars = $budget.ProjectedRecyclePathChars
            LimitIncludingTerminator = $budget.LimitIncludingTerminator
            UserTempScope = [bool] $AllowUserTemp
            Type = $snapshot.Type
            FileCount = $snapshot.FileCount
            DirectoryCount = $snapshot.DirectoryCount
            Bytes = $snapshot.Bytes
            MetadataFingerprint = $snapshot.Fingerprint
            Identity = $session.Identity
            Sid = $session.Sid
            SessionId = $session.SessionId
            VolumeId = $volume.VolumeId
            RecycleCapacityBytes = $volume.RecycleCapacityBytes
            RecycleUsedBytes = $volume.RecycleUsedBytes
            RecycleAvailableBytes = $volume.RecycleAvailableBytes
        }
        if ($operationMode -eq 'Inspect') {
            Write-ResultAndExit -Status 'INSPECTED' -ErrorCode 'NONE' -Message 'Snapshot only. No authorization was checked and no file was moved.' -ExitCode 0 -Evidence $evidence
            return
        }
        if ($ValidateOnly) {
            Write-ResultAndExit -Status 'VALIDATED' -ErrorCode 'NONE' -Message 'All preflight checks passed. No file was moved.' -ExitCode 0 -Evidence $evidence
            return
        }
        if ($operationMode -ne 'Snapshot' -or $InspectOnly -or $CheckSession -or $validationRequested) {
            Stop-Safely 'MODE_INVALID' 'A complete execution snapshot is required.'
        }
        Invoke-VerifiedRecycle $normalizedPath $snapshot $volume $evidence
    } catch {
        Write-ResultAndExit -Status 'FAILED' -ErrorCode 'INTERNAL_ERROR' -Message $_.Exception.Message -ExitCode 5
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-RecycleMain
}
