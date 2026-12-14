[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
. (Join-Path $PSScriptRoot '..\helpers\Recycle-Bin-Only.ps1') -CheckSession

# This suite never touches a Recycle Bin. Replace the execution boundary before
# exercising any operation mode, including a request with a complete fingerprint.
$cases = [Collections.Generic.List[string]]::new()
$attempts = 0
function Invoke-VerifiedRecycle {
    $script:attempts++
    throw 'Unexpected recycle request.'
}
function Write-ResultAndExit {
    param($Status, $ErrorCode, $Message, $ExitCode, $Evidence)
    if ($ErrorCode -ceq 'RECYCLE_PATH_TOO_LONG') {
        Assert-True ($Status -ceq 'FAILED' -and $ExitCode -eq 2) 'Wrong refusal status or exit code.'
        $script:refusal = $Evidence
        throw $ErrorCode
    }
    return [pscustomobject]@{ Status = $Status; Message = $Message; Evidence = $Evidence }
}
function Assert-Refusal {
    param([string] $Case, [scriptblock] $Attempt)
    $code = ''
    $script:refusal = $null
    try { [void] (& $Attempt) } catch { $code = $_.Exception.Message }
    Assert-True ($code -ceq 'RECYCLE_PATH_TOO_LONG' -and $script:refusal.LimitIncludingTerminator -eq 260) "$Case got '$code'."
    $cases.Add($Case)
}

$testBin = 'X:\$Recycle.Bin\fixture'
$short = 'X:\project\output'
$long = 'X:\' + ('a' * 130) + '\' + ('b' * 80)
$budget = Assert-RecyclePathBudget $long $testBin (259 - $long.Length)
Assert-True ($budget.SourcePathChars -eq 259 -and $budget.ProjectedRecyclePathChars -lt 260) 'Incorrect accepted length at the source boundary.'
$cases.Add('SourceOneBelowLimit')
Assert-Refusal 'ExactMaxPath' { Assert-RecyclePathBudget $long $testBin (260 - $long.Length) }
Assert-Refusal 'DeepDirectoryChild' { Assert-RecyclePathBudget $long $testBin (262 - $long.Length) }
Assert-Refusal 'ProjectedBinTooLong' { Assert-RecyclePathBudget $short $testBin 205 }
Assert-Refusal 'BinPreservesExtension' { Assert-RecyclePathBudget ($short + '.test-profile') $testBin 195 }
Assert-Refusal 'LongLeaf' { Assert-RecyclePathBudget ($long + ('f' * 50)) $testBin 0 }
Assert-Refusal 'UnsafeLength' { Assert-RecyclePathBudget $short $testBin -1 }

$atLimit = 260 - ($testBin.Length + 1 + 34)
$below = Assert-RecyclePathBudget $short ($testBin + '\') ($atLimit - 1)
Assert-True ($below.ProjectedRecyclePathChars -eq 259) 'Trailing separator counted twice.'
$cases.Add('ProjectedOneBelowLimit')
Assert-Refusal 'ProjectedExactLimit' { Assert-RecyclePathBudget $short $testBin $atLimit }
Assert-True ($refusal.ProjectedRecyclePathChars -eq 260 -and $refusal.SourcePathChars -lt 260) 'Projection refused for the wrong reason.'

# Include an empty directory nested below a supplementary Unicode character.
$parent = Get-Item -LiteralPath $PSScriptRoot
$symbol = [char]::ConvertFromUtf32(0x1F4C1)
$emptyTree = & {
    function Get-ChildItem {
        param([string] $LiteralPath, [switch] $Force, [string] $ErrorAction)
        if ($LiteralPath -eq $parent.FullName) { $name = $symbol }
        elseif ($LiteralPath -eq ($parent.FullName + '\' + $symbol)) { $name = 'empty' }
        else { return }
        [pscustomobject]@{
            Name = $name; FullName = $LiteralPath + '\' + $name
            PSIsContainer = $true; Attributes = [IO.FileAttributes]::Directory
        }
    }
    Get-TargetSnapshot -TargetItem $parent
}
Assert-True ($emptyTree.DirectoryCount -eq 3 -and $emptyTree.FileCount -eq 0 -and
    $emptyTree.LongestSuffix -eq (1 + 2 + 1 + 5)) 'A directory or UTF-16 unit was skipped.'
$cases.Add('EmptyDirectoryAndUtf16')
Assert-Refusal 'SupplementaryExtension' { Assert-RecyclePathBudget ($short + '.' + $symbol) $testBin ($atLimit - 3) }

function Get-VerifiedRecycleSession { return @{ Identity = 'fixture'; Sid = 'fixture'; SessionId = 1 } }
function Get-CheckedRecycleTarget { return @{ FullName = $script:LiteralPath } }
function Get-RecycleVolumeContext {
    return @{ RecyclePath = $testBin; VolumeId = 'test'; RecycleCapacityBytes = 1MB; RecycleUsedBytes = 0; RecycleAvailableBytes = 1MB }
}
function Get-TargetSnapshot { return $script:simulated }

$CheckSession = $false
$ExpectedType = 'Directory'
$ExpectedFileCount = 1
$ExpectedDirectoryCount = 2
$ExpectedBytes = 1
$ExpectedMetadataFingerprint = 'A' * 64
$simulated = [pscustomobject]@{
    Type = 'Directory'; FileCount = 1; DirectoryCount = 2; Bytes = 1
    Fingerprint = $ExpectedMetadataFingerprint; LongestSuffix = 0L
}
foreach ($mode in @('Inspect','Validate','Execute')) {
    $InspectOnly = $mode -eq 'Inspect'
    $ValidateOnly = $mode -eq 'Validate'
    $validationRequested = [bool] $ValidateOnly
    $operationMode = if ($InspectOnly) { 'Inspect' } else { 'Snapshot' }
    if ($mode -ne 'Execute') {
        $LiteralPath = $short
        $simulated.LongestSuffix = $atLimit - 1
        $accepted = Invoke-RecycleMain
        $expected = if ($InspectOnly) { 'INSPECTED' } else { 'VALIDATED' }
        Assert-True ($accepted.Status -ceq $expected -and $accepted.Evidence.ProjectedRecyclePathChars -eq 259 -and
            $accepted.Evidence.SourcePathChars -eq ($short.Length + $atLimit - 1)) "Missing $mode evidence."
        $cases.Add("$mode-Accepted")
    }
    foreach ($scenario in @('Source','Destination')) {
        $refusal = $null
        if ($scenario -eq 'Source') {
            $LiteralPath = $long
            $simulated.LongestSuffix = 339 - $long.Length
        } else {
            $LiteralPath = $short
            $simulated.LongestSuffix = $atLimit
        }
        $result = Invoke-RecycleMain
        Assert-True ($attempts -eq 0 -and $result.Message -ceq 'RECYCLE_PATH_TOO_LONG') "$mode failed to stop $scenario overflow."
        if ($scenario -eq 'Source') {
            Assert-True ($refusal.SourcePathChars -eq 339 -and $refusal.ProjectedRecyclePathChars -lt 260) 'Incorrect source evidence.'
        } else {
            Assert-True ($refusal.SourcePathChars -lt 260 -and $refusal.ProjectedRecyclePathChars -eq 260) 'Incorrect destination evidence.'
        }
        $cases.Add("$mode-$scenario")
    }
}

# Exercise the last read-only gate independently of all OS operations.
$approved = $simulated.PSObject.Copy()
$approved.LongestSuffix = 1
function Test-Path { return $true }
Assert-Refusal 'FinalSnapshotRechecked' { Assert-FinalRecycleTarget $short $approved $testBin @{} }
Assert-True ($attempts -eq 0) 'A refused target reached the OS boundary.'

# Positive control. Only a valid short path may reach our simulated endpoint.
$simulated.LongestSuffix = 1
$control = Invoke-RecycleMain
Assert-True ($attempts -eq 1 -and $control.Message -ceq 'Unexpected recycle request.') 'Execution tripwire was not connected.'
$cases.Add('SimulatedExecutionControl')
[pscustomobject]@{ Passed = $true; Test = 'RecyclePath'; Cases = $cases.Count; CaseNames = @($cases) } | ConvertTo-Json -Compress
