[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
$formatter = Join-Path $PSScriptRoot '..\scripts\Format-CleanupLocation.ps1'
$cases = [Collections.Generic.List[string]]::new()

# These are display strings only. None of the paths has to exist.
$all = @(1..200 | ForEach-Object { 'D:\Build\Logs\run-{0:D4}.log' -f $_ })
$location = $all | & $formatter
Assert-True ($location.Length -lt 100 -and [regex]::Matches($location, 'D:\\Build\\Logs').Count -eq 1 -and
    $location.Contains('连续 200 项') -and $location.Contains('保留父目录')) 'Repeated 200 sibling paths.'
$cases.Add('TwoHundredSiblingsOnePrefix')
$subset = $all[0..97] + $all[99..199]
$exact = & $formatter -LiteralPath $subset -Json | ConvertFrom-Json
Assert-True ($exact.TopLevelCount -eq 199 -and $exact.ParentCount -eq 1 -and
    $exact.Location.Contains('run-0098.log') -and $exact.Location.Contains('run-0100.log') -and
    -not $exact.Location.Contains('run-0099.log')) 'A missing sequence member was included.'
$cases.Add('NumberingGap')
$compact = & $formatter -LiteralPath $subset -Mode RecycleBin -SiblingInventory $all
Assert-True ($compact.Contains('保留 `run-0099.log`') -and $compact.Length -lt $exact.Location.Length) 'An exact shorter exception list was missed.'
$cases.Add('OneExplicitExclusion')
$random = @(1..100 | ForEach-Object { 'D:\random\' + [guid]::NewGuid().ToString('N') + '.tmp' })
$group = & $formatter -LiteralPath $random -Mode Quarantine -SiblingInventory $random
Assert-True ($group.Length -lt 80 -and $group.Contains('全部直属项') -and $group.Contains('100 项')) 'Irregular names were dumped unnecessarily.'
$cases.Add('AllDirectChildren')
$unnumbered = @(1..120 | ForEach-Object { "D:\Build\Logs\run-$_.log" })
$range = $unnumbered | & $formatter
Assert-True ($range.Length -lt 100 -and $range.Contains('连续 120 项')) 'Unpadded numeric names were not compacted.'
$cases.Add('UnpaddedSequence')
$mixed = $random + @(1..100 | ForEach-Object { "D:\random\$([guid]::NewGuid().ToString('N')).txt" }) + @('D:\random\active.TMP')
$selectedType = & $formatter -LiteralPath $random -Mode RecycleBin -SiblingInventory $mixed
Assert-True ($selectedType.Length -lt 120 -and $selectedType.Contains('扩展名为 `.tmp`') -and $selectedType.Contains('保留 `active.TMP`') -and
    -not $selectedType.Contains('.txt')) 'A mixed directory lost its open same-type exclusion or dumped unrelated items.'
$cases.Add('CompleteInventoryWithExtensionExceptions')
$partial = & $formatter -LiteralPath $random -Mode RecycleBin
Assert-True (-not $partial.Contains('扩展名为') -and $partial.Contains([IO.Path]::GetFileName($random[0]))) 'No sibling evidence for an extension summary.'
$cases.Add('ExtensionNeedsInventory')
$twoTypes = & $formatter -LiteralPath @($random + $mixed[100]) -Mode Quarantine -SiblingInventory $mixed
Assert-True (-not $twoTypes.Contains('扩展名为')) 'Different extensions were summarized as one type.'
$cases.Add('NoCrossExtensionSummary')
$separate = & $formatter -LiteralPath @('D:\a\x','D:\b\x','C:\a\x') -Json | ConvertFrom-Json
Assert-True ($separate.ParentCount -eq 3 -and $separate.Location.Contains('C:\a\x') -and $separate.Location.Contains('D:\b\x')) 'Different directories merged.'
$cases.Add('MultipleParents')
$escaped = & $formatter -LiteralPath @('D:\a\x`y','D:\a\abc')
Assert-True ($escaped.Contains('`` x`y ``')) 'Markdown code delimiter leaked from a file name.'
$cases.Add('MarkdownLiteral')

function Assert-RejectedLocation {
    param([string] $Case, [hashtable] $Options)
    $rejected = $false
    try { [void] (& $formatter @Options) } catch { $rejected = $true }
    Assert-True $rejected "Ambiguous location was accepted for $Case"
    $cases.Add($Case)
}
Assert-RejectedLocation 'ExactNeedsNames' @{ LiteralPath=$subset; SiblingInventory=$all }
Assert-RejectedLocation 'NoAncestorOverlap' @{ LiteralPath=@('D:\a','D:\a\b') }
Assert-RejectedLocation 'NoDuplicatePath' @{ LiteralPath=@('D:\a','D:\A') }
Assert-RejectedLocation 'InventoryCannotOmitSelection' @{ LiteralPath=$all; Mode='RecycleBin'; SiblingInventory=$subset }
Assert-RejectedLocation 'NoWildcards' @{ LiteralPath=@('D:\Logs\*.log') }
Assert-RejectedLocation 'NoRelativePath' @{ LiteralPath=@('D:\Logs\..\other') }

[pscustomobject]@{
    Passed=$true; Test='CompactLocation'; Cases=$cases.Count; CaseNames=@($cases)
    FullLength=($all -join '、').Length; CompactLength=$location.Length
} | ConvertTo-Json -Compress
