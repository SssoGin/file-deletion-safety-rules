# One byte snapshot per read. Text, digest and the planned write share the same preimage.
function Get-Sha256Hex {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]] $Bytes)

    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($algorithm.ComputeHash($Bytes))).Replace('-', '')
    } finally {
        $algorithm.Dispose()
    }
}

function Get-NormalizedProfileRoot {
    param([Parameter(Mandatory)][string] $Path)

    if ($Path -notmatch '^[a-zA-Z]:[\\/]' -or $Path.Substring(2) -match '[:*?]') {
        throw 'UserProfileRoot must be a fully qualified local-drive path.'
    }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    # A mistaken profile override must not create a second .qoder or a
    # shared installation inside the separate Qoder CN data directories.
    foreach ($segment in $full.Split('\')) {
        if ($segment.TrimEnd([char[]]' .') -in @('.qoder-cn','com.qodercn.app.stable')) {
            throw 'A Qoder CN directory cannot be used as UserProfileRoot.'
        }
    }
    $volume = [IO.Path]::GetPathRoot($full)
    if ($full -eq $volume) { throw 'A volume root cannot be used as UserProfileRoot.' }
    if ([IO.DriveInfo]::new($volume).DriveType -ne [IO.DriveType]::Fixed) {
        throw 'UserProfileRoot must be on a local fixed volume.'
    }
    Assert-NoReparseTraversal -Root $full -LiteralPath $full -Label 'UserProfileRoot'
    if (-not [IO.Directory]::Exists($full)) { throw "UserProfileRoot does not exist: $full" }
    return $full
}

function Assert-NoReparseTraversal {
    param(
        [Parameter(Mandatory)][string] $Root,
        [Parameter(Mandatory)][string] $LiteralPath,
        [Parameter(Mandatory)][string] $Label
    )

    $base = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $full = [IO.Path]::GetFullPath($LiteralPath)
    if (-not $full.Equals($base, [StringComparison]::OrdinalIgnoreCase) -and
        -not $full.StartsWith($base + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "$Label escapes its allowed root: $LiteralPath"
    }

    # Walk from the drive down. Never probe a child through an unchecked parent.
    $cursor = [IO.Path]::GetPathRoot($full)
    foreach ($segment in $full.Substring($cursor.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries)) {
        $cursor = [IO.Path]::Combine($cursor, $segment)
        try {
            $attributes = [IO.File]::GetAttributes($cursor)
        } catch [IO.FileNotFoundException] {
            break
        } catch [IO.DirectoryNotFoundException] {
            break
        }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "$Label traverses a reparse point: $cursor"
        }
        if ($cursor -ne $full -and -not ($attributes -band [IO.FileAttributes]::Directory)) {
            throw "$Label has a non-directory parent: $cursor"
        }
    }
}

function Resolve-ChildPath {
    param([string] $Root, [string] $RelativePath, [string] $Label)

    if ([string]::IsNullOrWhiteSpace($RelativePath) -or [IO.Path]::IsPathRooted($RelativePath) -or
        $RelativePath -match '[:*?]|(^|[\\/])\.\.?([\\/]|$)') {
        throw "$Label must be a non-empty relative path within its root."
    }
    $resolved = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $RelativePath))
    Assert-NoReparseTraversal -Root $Root -LiteralPath $resolved -Label $Label
    return $resolved
}

function New-FileState {
    param([AllowNull()][AllowEmptyCollection()][byte[]] $Bytes)
    if ($null -eq $Bytes) {
        return [pscustomobject]@{ Exists = $false; Sha256 = $null; Length = [long] 0 }
    }
    return [pscustomobject]@{ Exists = $true; Sha256 = Get-Sha256Hex $Bytes; Length = [long] $Bytes.Length }
}

function Read-FileSnapshot {
    param([Parameter(Mandatory)][string] $LiteralPath)

    $bytes = $null
    try {
        $bytes = [IO.File]::ReadAllBytes($LiteralPath)
    } catch [IO.FileNotFoundException] {
        # A missing file is distinct from a present, zero-byte file.
    } catch [IO.DirectoryNotFoundException] {
        # New profiles can have missing parents.
    }
    return [pscustomobject]@{
        Path = $LiteralPath
        State = New-FileState -Bytes $bytes
        Bytes = $bytes
    }
}

function Read-StrictText {
    param([Parameter(Mandatory)] $Snapshot)

    $bytes = $Snapshot.Bytes
    if ($null -eq $bytes) { return [pscustomobject]@{ Text = ''; HasUtf8Bom = $true } }
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $offset = if ($bom) { 3 } else { 0 }
    try {
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $offset, $bytes.Length - $offset)
    } catch {
        throw "Invalid UTF-8 in $($Snapshot.Path)"
    }
    if ($text.Contains([char] 0)) { throw "NUL is not valid in a rule file: $($Snapshot.Path)" }
    return [pscustomobject]@{ Text = $text; HasUtf8Bom = $bom }
}

function Convert-TextToBytes {
    param([AllowEmptyString()][string] $Text, [bool] $HasUtf8Bom)
    $encoding = [Text.UTF8Encoding]::new($HasUtf8Bom, $true)
    return ,([byte[]] ($encoding.GetPreamble() + $encoding.GetBytes($Text)))
}

function Test-StateMatches {
    param([Parameter(Mandatory)] $Expected, [Parameter(Mandatory)] $Actual)
    return $Expected.Exists -eq $Actual.Exists -and $Expected.Length -eq $Actual.Length -and
        [string]::Equals($Expected.Sha256, $Actual.Sha256, [StringComparison]::OrdinalIgnoreCase)
}
