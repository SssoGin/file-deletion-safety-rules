[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')

$root = New-TestProfile (New-TestRoot 'preflight' $FixtureParent)
$localData = Join-Path $root 'Local'
$temp = Join-Path $localData 'Temp'
$child = Join-Path $temp 'installer residue'
$other = Join-Path $localData 'Temp-other'
foreach ($dir in @($child, $other)) { [void] [IO.Directory]::CreateDirectory($dir) }
$file = Join-Path $child 'sample.txt'
[IO.File]::WriteAllText($file, 'fixture')
$hash = (Get-FileHash -LiteralPath $file).Hash
$cases = [Collections.Generic.List[string]]::new()
$helper = Join-Path $PSScriptRoot '..\helpers\Recycle-Bin-Only.ps1'

# Load definitions only. Replace OS integrations with an isolated local data
# directory, synthetic volume/session evidence and an execution tripwire.
. $helper -CheckSession
function Get-LocalAppDataPath { return $script:localData }
function Stop-Safely {
    param([string] $ErrorCode, [string] $Message, [int] $ExitCode, [hashtable] $Evidence)
    throw "$ErrorCode $Message"
}
function Get-VerifiedRecycleSession { return @{ Identity = 'fixture'; Sid = 'fixture'; SessionId = 1 } }
function Get-RecycleVolumeContext {
    return @{ RecyclePath = 'X:\$Recycle.Bin\fixture'; VolumeId = 'fixture'; RecycleCapacityBytes = 10MB; RecycleUsedBytes = 0; RecycleAvailableBytes = 10MB }
}
function Write-ResultAndExit {
    param($Status, $ErrorCode, $Message, $ExitCode, $Evidence)
    return [pscustomobject]@{ Status = $Status; ErrorCode = $ErrorCode; Message = $Message; Evidence = $Evidence }
}
$executionAttempted = $false
function Invoke-VerifiedRecycle {
    $script:executionAttempted = $true
    throw 'Read-only operation attempted a recycle.'
}
function Assert-Refusal {
    param([string] $Case, [string] $Code, [scriptblock] $Attempt)
    $message = ''
    try { [void] (& $Attempt) } catch { $message = $_.Exception.Message }
    Assert-True ($message.StartsWith($Code + ' ', [StringComparison]::Ordinal)) "$Case expected $Code, got '$message'."
    $cases.Add($Case)
}

Assert-Refusal 'TempProtectedByDefault' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $file @() }
Assert-Refusal 'NoTempRoot' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $temp @() -UserTempScope }
Assert-Refusal 'NoLookalikeSibling' 'TEMP_SCOPE_MISMATCH' { Get-CheckedRecycleTarget $other @() -UserTempScope }
Assert-Refusal 'NoOtherLocalData' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $other @() }
Assert-Refusal 'NoOtherUserOrVolume' 'TEMP_SCOPE_MISMATCH' { Get-CheckedRecycleTarget $root @() -UserTempScope }
Assert-Refusal 'ExplicitProtectedRootStillWins' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $child @($file) -UserTempScope }
Assert-Refusal 'RejectUnexpandedTarget' 'PATH_NOT_ABSOLUTE' { Get-CheckedRecycleTarget (Join-Path $localData '%TEMP%') @() -UserTempScope }
Assert-Refusal 'RejectRelativeParent' 'PATH_NOT_ABSOLUTE' { Get-CheckedRecycleTarget ($temp + '\..\Temp-other') @() -UserTempScope }
Assert-Refusal 'RejectAlternateStream' 'ALTERNATE_STREAM_UNSUPPORTED' { Get-CheckedRecycleTarget ($file + ':stream') @() -UserTempScope }
Assert-Refusal 'RejectWildcard' 'PATH_WILDCARD_UNSUPPORTED' { Get-CheckedRecycleTarget (Join-Path $temp '*') @() -UserTempScope }

$holding = Join-Path $root 'project\.deletion-quarantine'
[void] [IO.Directory]::CreateDirectory($holding)
$held = Join-Path $holding 'manifest.json'
[IO.File]::WriteAllText($held, '{}')
Assert-Refusal 'NoRecycleOfQuarantine' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $holding @() }
Assert-Refusal 'NoRecycleOfQuarantinedData' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $held @() }
Assert-Refusal 'NoRecycleOfQuarantineParent' 'PROTECTED_TARGET' { Get-TargetSnapshot (Get-Item -LiteralPath (Split-Path -Parent $holding)) }

foreach ($name in @('.qoder','.qoder-cn')) {
    $clientDir = Join-Path $temp $name
    [void] [IO.Directory]::CreateDirectory($clientDir)
    Assert-Refusal "ProtectedTempProfile-$name" 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $clientDir @() -UserTempScope }
}

# No operating-system deletion is called in these path-budget tests.
$probeSnapshot = Get-TargetSnapshot (Get-Item -LiteralPath $child)
Assert-True ($probeSnapshot.LongestSuffix -eq '\sample.txt'.Length) 'The nested path length must include the separator.'
$leafSnapshot = Get-TargetSnapshot (Get-Item -LiteralPath $file)
Assert-True ($leafSnapshot.LongestSuffix -eq 0) 'A file contributes no descendant suffix.'
$testBin = 'X:\$Recycle.Bin\fixture'

$sessionOnly = Invoke-RecycleMain
Assert-True ($sessionOnly.Status -eq 'SESSION_VERIFIED') 'Session check did not stop before target access.'
$cases.Add('SessionOnly')

# Set the same bound mode flags without reloading the real integrations.
$operationMode = 'Inspect'
$LiteralPath = $child
$AllowUserTemp = $true
$InspectOnly = $true
$CheckSession = $false
$inspection = Invoke-RecycleMain
Assert-True ($inspection.Status -eq 'INSPECTED' -and $inspection.Evidence.UserTempScope -and
    $inspection.Evidence.FileCount -eq 1 -and $inspection.Evidence.DirectoryCount -eq 1 -and
    $inspection.Evidence.Bytes -eq 7 -and $inspection.Evidence.MetadataFingerprint -match '^[A-F0-9]{64}$') "Inspection failed. $($inspection.Message)"
Assert-True ($inspection.Evidence.SourcePathChars -eq $file.Length -and
    $inspection.Evidence.ProjectedRecyclePathChars -eq ($testBin.Length + 1 + 34 + '\sample.txt'.Length) -and
    $inspection.Evidence.LimitIncludingTerminator -eq 260) 'Missing path evidence for inspection.'
$cases.Add('InspectNamedTempChild')

$operationMode = 'Snapshot'
$InspectOnly = $false
$ValidateOnly = $true
$validationRequested = $true
$ExpectedType = 'Directory'
$ExpectedFileCount = 1
$ExpectedDirectoryCount = 1
$ExpectedBytes = 7
$ExpectedMetadataFingerprint = $inspection.Evidence.MetadataFingerprint
$validation = Invoke-RecycleMain
Assert-True ($validation.Status -eq 'VALIDATED' -and $validation.Evidence.UserTempScope) "Validation failed. $($validation.Message)"
$cases.Add('ValidateSameTempSnapshot')
Assert-True ($validation.Evidence.SourcePathChars -eq $inspection.Evidence.SourcePathChars -and
    $validation.Evidence.ProjectedRecyclePathChars -eq $inspection.Evidence.ProjectedRecyclePathChars) 'Validation path evidence drifted.'
$cases.Add('InspectAndValidateBudgetAgree')
$ValidateOnly = $false
$ExpectedMetadataFingerprint = ''
$snapshot = Get-TargetSnapshot (Get-Item -LiteralPath $child)
Assert-Refusal 'MissingFingerprint' 'EXPECTED_SNAPSHOT_INVALID' { Assert-ExpectedSnapshot $snapshot }
$ExpectedMetadataFingerprint = '0' * 64
Assert-Refusal 'WrongFingerprint' 'SNAPSHOT_DRIFT' { Assert-ExpectedSnapshot $snapshot }
$disabled = Invoke-RecycleMain
Assert-True ($disabled.Status -eq 'FAILED' -and $disabled.Message -like '*MODE_INVALID*') 'An explicitly disabled validation switch entered execution.'
$cases.Add('FalseValidationCannotExecute')

$lockedStream = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
try {
    Assert-Refusal 'LockedTempFileRetained' 'TEMP_ITEM_UNAVAILABLE' { Get-TargetSnapshot (Get-Item -LiteralPath $file) -UserTempScope }
    Assert-Refusal 'LockedTempChildRetained' 'TEMP_ITEM_UNAVAILABLE' { Get-TargetSnapshot (Get-Item -LiteralPath $child) -UserTempScope }
} finally {
    $lockedStream.Dispose()
}

$protected = Join-Path $child '.env'
[IO.File]::WriteAllText($protected, 'dummy')
Assert-Refusal 'ProtectedDescendant' 'PROTECTED_TARGET' { Get-TargetSnapshot (Get-Item -LiteralPath $child) -UserTempScope }
Assert-Refusal 'ProtectedLeaf' 'PROTECTED_TARGET' { Get-CheckedRecycleTarget $protected @() -UserTempScope }
$link = Join-Path $temp 'linked'
New-Item -ItemType Junction -Path $link -Target $other | Out-Null
Assert-Refusal 'NoJunction' 'TARGET_REPARSE_POINT' { Get-CheckedRecycleTarget $link @() -UserTempScope }
Assert-Refusal 'NoJunctionAncestor' 'ANCESTOR_REPARSE_POINT' { Get-CheckedRecycleTarget (Join-Path $link 'not-read') @() -UserTempScope }

function Get-VerifiedRecycleSession { throw 'SESSION_MISMATCH' }
$targetRead = $false
function Get-CheckedRecycleTarget { $script:targetRead = $true; throw 'Unexpected target access.' }
$result = Invoke-RecycleMain
Assert-True ($result.Message -eq 'SESSION_MISMATCH' -and -not $targetRead) 'Target inspected before session identity.'
$cases.Add('SessionBeforeTarget')
Assert-True (-not $executionAttempted -and (Get-FileHash -LiteralPath $file).Hash -eq $hash) 'Read-only test crossed the execution boundary.'
[pscustomobject]@{ Passed = $true; Test = 'ReadOnlyPreflight'; Cases = $cases.Count; CaseNames = @($cases) } | ConvertTo-Json -Compress
