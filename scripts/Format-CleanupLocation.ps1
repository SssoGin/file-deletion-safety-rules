#Requires -Version 7.0
<#
.SYNOPSIS
Format the Location cell of a cleanup card from reviewed absolute paths.
.DESCRIPTION
This offline formatter reads no files, enumerates no directories and performs
no cleanup. Give it the normalized top-level targets from a verified snapshot.
For quarantine or recycling only, -SiblingInventory may contain the complete
same-snapshot inventory of each selected parent (including hidden entries).
Never use its presentation text as input to an execution command.
.EXAMPLE
$reviewedPaths | .\scripts\Format-CleanupLocation.ps1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, ValueFromPipeline)]
    [string[]] $LiteralPath,
    [ValidateSet('Exact','Quarantine','RecycleBin')]
    [string] $Mode = 'Exact',
    [string[]] $SiblingInventory,
    [switch] $Json
)

begin {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $comparison = [StringComparer]::OrdinalIgnoreCase
    $targets = [Collections.Generic.HashSet[string]]::new($comparison)
    $parents = [Collections.Generic.Dictionary[string,object]]::new($comparison)
    $hasInventory = $PSBoundParameters.ContainsKey('SiblingInventory')
    if ($hasInventory -and $Mode -eq 'Exact') {
        throw 'Inventory summaries require Quarantine or RecycleBin. Use Exact for irreversible actions.'
    }

    function Assert-DisplayPath {
        param([string] $Value)
        if ($Value -notmatch '^[A-Za-z]:\\[^\\]' -or $Value.Substring(2) -match '[:?*<>"|\x00-\x1f]|[. ](\\|$)|\\$|%[^%]+%' -or
            -not $Value.Equals([IO.Path]::GetFullPath($Value), [StringComparison]::Ordinal)) {
            throw 'Use normalized absolute local paths without wildcards, streams or relative segments.'
        }
    }

    function Format-InlinePath {
        param([string] $Value)
        # Choose a Markdown code span longer than any run of literal backticks.
        $width = 1
        foreach ($run in [regex]::Matches($Value, '`+')) { $width = [Math]::Max($width, $run.Length + 1) }
        $fence = '`' * $width
        if ($width -eq 1 -and -not $Value.StartsWith(' ')) { return $fence + $Value + $fence }
        return $fence + ' ' + $Value + ' ' + $fence
    }

    function Format-Names {
        param([string[]] $Names)
        # Sort the final numeric component as a number, so "9", "10" and "11"
        # stay adjacent. The match below still requires exact original spelling.
        $pattern = '^(.*?)(?<![0-9])([0-9]{1,15})([^0-9]*)$'
        $keys = [string[]]::new($Names.Length)
        for ($i = 0; $i -lt $Names.Length; $i++) {
            $number = [regex]::Match($Names[$i], $pattern)
            $keys[$i] = if ($number.Success) {
                $number.Groups[1].Value + [char]0 + $number.Groups[3].Value + [char]0 + $number.Groups[2].Value.PadLeft(15, '0')
            } else { $Names[$i] }
        }
        [Array]::Sort($keys, $Names, [StringComparer]::Ordinal)
        $parts = [Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $Names.Length; $i++) {
            $first = $Names[$i]
            $last = $i
            $number = [regex]::Match($first, $pattern)
            if ($number.Success) {
                $value = [long] $number.Groups[2].Value
                $format = 'D' + $number.Groups[2].Length
                while ($last + 1 -lt $Names.Length) {
                    $value++
                    $next = $number.Groups[1].Value + $value.ToString($format, [Globalization.CultureInfo]::InvariantCulture) + $number.Groups[3].Value
                    if (-not $Names[$last + 1].Equals($next, [StringComparison]::Ordinal)) { break }
                    $last++
                }
            }
            if ($last - $i -ge 2) {
                $parts.Add((Format-InlinePath $first) + ' 至 ' + (Format-InlinePath $Names[$last]) + "（连续 $($last-$i+1) 项）")
                $i = $last
            } else {
                $parts.Add((Format-InlinePath $first))
            }
        }
        return ($parts -join '、')
    }

    function Format-SiblingSelection {
        param([string[]] $Names, [string[]] $Kept)

        $shortest = Format-Names $Names
        $summary = '本次快照的全部直属项'
        if ($Kept.Count) { $summary += '，保留 ' + (Format-Names $Kept) }
        if ($summary.Length -lt $shortest.Length) { $shortest = $summary }
        if (-not $Kept.Count) { return $shortest }

        # Mixed directories can have hundreds of randomly named temporary
        # entries alongside unrelated items. Account for *every* retained
        # sibling of the same extension, including directories and hidden items.
        $extension = [IO.Path]::GetExtension($Names[0])
        if ($extension -notmatch '^\.[A-Za-z0-9]{1,16}$') { return $shortest }
        foreach ($name in $Names) {
            if (-not $comparison.Equals([IO.Path]::GetExtension($name), $extension)) { return $shortest }
        }
        $exceptions = @($Kept | Where-Object { $comparison.Equals([IO.Path]::GetExtension($_), $extension) })
        $summary = '本次快照中扩展名为 ' + (Format-InlinePath $extension) + ' 的全部直属项（不区分大小写）'
        if ($exceptions.Count) { $summary += '，保留 ' + (Format-Names $exceptions) }
        if ($summary.Length -lt $shortest.Length) { return $summary }
        return $shortest
    }
}

process {
    foreach ($path in $LiteralPath) {
        Assert-DisplayPath $path
        if (-not $targets.Add($path)) { throw "Duplicate target: $path" }
        $parent = [IO.Path]::GetDirectoryName($path)
        if (-not $parents.ContainsKey($parent)) {
            $parents.Add($parent, [Collections.Generic.List[string]]::new())
        }
        $parents[$parent].Add([IO.Path]::GetFileName($path))
    }
}

end {
    if (-not $targets.Count) { throw 'A non-empty target snapshot is required.' }
    foreach ($directory in $parents.Keys) {
        $ancestor = $directory
        while ($ancestor) {
            if ($targets.Contains($ancestor)) { throw "Target also contains another selected path: $ancestor" }
            $ancestor = [IO.Path]::GetDirectoryName($ancestor)
        }
    }

    $excluded = [Collections.Generic.Dictionary[string,object]]::new($comparison)
    if ($hasInventory) {
        $inventory = [Collections.Generic.HashSet[string]]::new($comparison)
        foreach ($path in $SiblingInventory) {
            Assert-DisplayPath $path
            $directory = [IO.Path]::GetDirectoryName($path)
            if (-not $parents.ContainsKey($directory) -or -not $inventory.Add($path)) {
                throw 'The sibling inventory has a duplicate or a different parent.'
            }
            if (-not $targets.Contains($path)) {
                if (-not $excluded.ContainsKey($directory)) { $excluded[$directory] = [Collections.Generic.List[string]]::new() }
                $excluded[$directory].Add([IO.Path]::GetFileName($path))
            }
        }
        if (-not $targets.IsSubsetOf($inventory)) { throw 'The sibling inventory omits a selected target.' }
    }

    $groups = @(foreach ($directory in $parents.Keys) {
        $names = $parents[$directory]
        if ($names.Count -eq 1) {
            Format-InlinePath ([IO.Path]::Combine($directory, $names[0]))
            continue
        }
        if ($hasInventory) {
            $kept = @()
            if ($excluded.ContainsKey($directory)) { $kept = $excluded[$directory].ToArray() }
            $description = Format-SiblingSelection $names.ToArray() $kept
        } else {
            $description = Format-Names $names.ToArray()
        }
        (Format-InlinePath $directory) + " 下 $($names.Count) 项（保留父目录） " + $description
    })
    $location = $groups -join '<br>'
    if ($Json) {
        [pscustomobject]@{ Location = $location; TopLevelCount = $targets.Count; ParentCount = $parents.Count } | ConvertTo-Json -Compress
    } else {
        $location
    }
}
