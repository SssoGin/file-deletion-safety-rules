[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
$packageRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
foreach ($name in @('Files','Plan','Transaction')) { . (Join-Path $packageRoot "scripts/lib/$name.ps1") }
$testRoot = New-TestRoot 'transaction' $FixtureParent
$cases = [Collections.Generic.List[string]]::new()

function New-SamplePlan {
    $root = New-TestProfile $testRoot
    $file = Join-Path $root 'rules.md'
    [IO.File]::WriteAllText($file, 'before')
    $source = Read-FileSnapshot $file
    $change = New-FileChange 0 'Adapter' $source ([Text.Encoding]::UTF8.GetBytes('after'))
    return [pscustomobject]@{
        Plan = [pscustomobject]@{ UserProfileRoot = $root; BackupParent = Join-Path $root 'backups'; Operations = @($change.Operation) }
        Inputs = @($source)
        Changes = @($change)
    }
}

$stale = New-SamplePlan
[IO.File]::WriteAllText($stale.Inputs[0].Path, 'drift')
$refused = $false
try { [void] (Invoke-SafetyTransaction $stale) } catch { $refused = $_.Exception.Message -like 'PLAN_DRIFT*' }
Assert-True ($refused -and -not (Test-Path -LiteralPath $stale.Plan.BackupParent)) 'A stale input created a transaction.'
$cases.Add('DriftBeforeBackup')

$locked = New-SamplePlan
$key = Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes($locked.Plan.UserProfileRoot.ToUpperInvariant()))
$gate = [Threading.Mutex]::new($true, "Local\FileDeletionSafetyRules-$key")
try {
    # A second PowerShell runspace owns a different thread. A mutex is reentrant
    # on the calling thread, so invoking directly would not test contention.
    $attempt = [PowerShell]::Create()
    [void] $attempt.AddScript({
        param($PackageRoot, $Plan)
        $ErrorActionPreference = 'Stop'
        . (Join-Path $PackageRoot 'scripts/lib/Files.ps1')
        . (Join-Path $PackageRoot 'scripts/lib/Transaction.ps1')
        try { [void] (Invoke-SafetyTransaction $Plan) } catch { $_.Exception.Message }
    }).AddArgument($packageRoot).AddArgument($locked)
    $result = @($attempt.Invoke())
    Assert-True ($result.Count -eq 1 -and $result[0] -like '*already active*' -and
        -not (Test-Path -LiteralPath $locked.Plan.BackupParent)) 'Overlapping writers were not rejected.'
    $cases.Add('ConcurrentWriterBlocked')
} finally {
    $gate.ReleaseMutex()
    $gate.Dispose()
    $attempt.Dispose()
}

# Inject interference only after the first verified write. The transaction must
# preserve the concurrent editor's bytes instead of rolling them back.
$originalWrite = ${function:Invoke-FileChange}
function Invoke-FileChange {
    param($Change, $Transaction)
    & $originalWrite $Change $Transaction
    [IO.File]::WriteAllText($Change.Operation.Path, 'external edit')
    throw 'simulated failure after an external edit'
}
$interfered = New-SamplePlan
$r = Invoke-SafetyTransaction $interfered
$backup = Join-Path $r.BackupRoot 'before-0000.bin'
Assert-True ($r.Status -eq 'ROLLBACK_FAILED' -and $r.RollbackFailures.Count -gt 0 -and
    [IO.File]::ReadAllText($interfered.Inputs[0].Path) -ceq 'external edit' -and
    [IO.File]::ReadAllText($backup) -ceq 'before') 'Rollback clobbered an external edit or lost the original.'
$cases.Add('RollbackPreservesExternalEdit')

function Invoke-FileChange {
    param($Change, $Transaction)
    & $originalWrite $Change $Transaction
    [IO.File]::WriteAllText($Transaction.Applied[0].Backup, 'different backup')
    throw 'simulated failure after a backup change'
}
$corrupt = New-SamplePlan
$r = Invoke-SafetyTransaction $corrupt
Assert-True ($r.Status -eq 'ROLLBACK_FAILED' -and [IO.File]::ReadAllText($corrupt.Inputs[0].Path) -ceq 'after') 'Rollback restored corrupt backup bytes.'
$cases.Add('RollbackRejectsCorruptBackup')

function Invoke-FileChange {
    param($Change, $Transaction)
    & $originalWrite $Change $Transaction
    throw 'simulated failure after a move'
}
$moved = New-SamplePlan
$moved.Changes = @((New-FileChange 0 'Policy' $moved.Inputs[0] -MoveToBackup))
$moved.Plan.Operations = @($moved.Changes[0].Operation)
$r = Invoke-SafetyTransaction $moved
Assert-True ($r.Status -eq 'ROLLED_BACK' -and [IO.File]::ReadAllText($moved.Inputs[0].Path) -ceq 'before') 'An already moved shared file was not restored.'
$cases.Add('MoveRollbackRestoresBytes')

[pscustomobject]@{ Passed=$true; Test='TransactionInterference'; Cases=$cases.Count; CaseNames=@($cases) } | ConvertTo-Json -Compress
