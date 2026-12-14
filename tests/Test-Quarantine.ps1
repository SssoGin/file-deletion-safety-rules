[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
$tools = Join-Path $PSScriptRoot '..\helpers\Quarantine.ps1'
. $tools

$root = New-TestProfile (New-TestRoot 'quarantine' $FixtureParent)
$letter = $root.Substring(0,1).ToUpperInvariant()
$store = Join-Path $root 'private-store'
$cases = [Collections.Generic.List[string]]::new()
# Replace only drive discovery. Production has no writable root override.
function Get-QuarantineVolume {
    param([string] $Letter)
    if ($Letter -cne $script:letter) { throw 'Unexpected drive.' }
    return [pscustomobject]@{ Drive=$Letter; Root=$script:store; Identity=(Get-QuarantineHash $script:root) }
}
function Invoke-Example {
    param([hashtable] $Options)
    $script:done = [Collections.Generic.List[int]]::new()
    Invoke-QuarantineCommand $Options $script:done
}
function Assert-Blocked {
    param([string] $Name, [hashtable] $Options, [string] $Reason)
    $message = ''
    try { [void] (Invoke-Example $Options) }
    catch { $message = $_.Exception.Message }
    Assert-True ($message -like $Reason) "$Name expected '$Reason' got '$message'."
    $cases.Add($Name)
}
function New-Sample {
    param([string] $Relative)
    $file = Join-Path $script:root $Relative
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file,'sample')
    return $file
}
function Invoke-ExampleMove {
    param([hashtable] $Options)
    $plan = Invoke-Example $Options
    $parameters = $Options + @{Apply=$plan.PlanSha256}
    $parameters.BatchId = $plan.BatchId
    return Invoke-Example $parameters
}

$left = New-Sample "one\report [1] O'Brien.txt"
$right = New-Sample "two\report [1] O'Brien.txt"
$base = @{Action='Isolate'; LiteralPath=@($left,$right)}
$list = @{Action='List';Drive=$letter}
$empty = Invoke-Example $list
$plan = Invoke-Example $base
Assert-True ($empty.Batches.Count -eq 0 -and $plan.Status -eq 'PREVIEW' -and $plan.Items.Count -eq 2 -and
    -not (Test-Path -LiteralPath $store)) 'List or preview created a store.'
$cases.Add('ReadOnlyDefault')
$bound = $base + @{ BatchId=$plan.BatchId; Apply=$plan.PlanSha256 }
Assert-Blocked 'NoApplyWithoutId' ($base + @{Apply=$plan.PlanSha256}) '*exact -BatchId*'
Assert-Blocked 'NoEmptyApply' ($base + @{BatchId=$plan.BatchId; Apply=''}) '*PLAN_MISMATCH*'
Assert-Blocked 'NoWritesFromList' ($list + @{Apply=$plan.PlanSha256}) '*Unexpected*'
Assert-Blocked 'DoNotIgnoreIndex' ($base + @{Index=@(1)}) '*Unexpected*'
Assert-Blocked 'Duplicate' @{Action='Isolate';LiteralPath=@($left,$left)} '*Duplicate*'
Assert-Blocked 'Ancestor' @{Action='Isolate';LiteralPath=@($left,(Split-Path -Parent $left))} '*ancestor*'
Assert-Blocked 'ProtectedRoot' @{Action='Isolate';LiteralPath=@((Split-Path -Parent $left));ProtectedRoot=@((Split-Path -Parent $left))} '*protected root*'
Assert-Blocked 'ChangedProtection' ($bound + @{ProtectedRoot=@($root)}) '*PLAN_MISMATCH*'
Assert-Blocked 'NoBatchTraversal' ($base + @{BatchId='..\elsewhere'}) '*exact -BatchId*'
Assert-Blocked 'Relative' @{Action='Isolate';LiteralPath=@('x.txt');Drive=$letter} '*canonical*'
Assert-Blocked 'NoTraversal' @{Action='Isolate';LiteralPath=@($root+'\one\..\two')} '*canonical*'
Assert-Blocked 'NoStreams' @{Action='Isolate';LiteralPath=@($left+':extra')} '*canonical*'
$other = if ($letter -eq 'Z') {'Y'} else {'Z'}
Assert-Blocked 'NoCrossVolume' @{Action='Isolate';LiteralPath=@($left,($other+':\moved.txt'))} '*one volume*'
$stamp = [IO.File]::GetLastWriteTimeUtc($right)
[IO.File]::WriteAllText($right,'edited')
[IO.File]::SetLastWriteTimeUtc($right,$stamp)
Assert-Blocked 'SameSizeAndTimeDrift' $bound '*PLAN_MISMATCH*'
Assert-True (-not (Test-Path -LiteralPath $store) -and [IO.File]::Exists($left)) 'Plan mismatch changed the filesystem.'
[IO.File]::WriteAllText($right,'sample')
[IO.File]::SetLastWriteTimeUtc($right,$stamp)
$held = Invoke-Example $bound
$one = $held.Items[0].QuarantinePath
$two = $held.Items[1].QuarantinePath
Assert-True ($held.Status -eq 'QUARANTINED_VERIFIED' -and -not $held.DiskSpaceFreed -and
    [IO.Path]::GetDirectoryName($one) -ceq [IO.Path]::GetDirectoryName($two) -and
    [IO.Path]::GetFileName($one).StartsWith('0001__') -and [IO.Path]::GetFileName($two).StartsWith('0002__') -and
    [IO.File]::ReadAllText($one) -ceq 'sample' -and [IO.File]::ReadAllText($two) -ceq 'sample' -and
    -not [IO.File]::Exists($left) -and -not [IO.File]::Exists($right)) 'Same-name payloads were not moved separately.'
$cases.Add('OneBatchWithDuplicateNames')
Assert-Blocked 'NoReuse' $bound '*already exists*'
$view = Invoke-Example $list
Assert-True ($view.Status -eq 'LISTED' -and $view.Batches.Count -eq 1 -and
    $view.Batches[0].Present -eq 2 -and $view.Batches[0].RecordedBytes -eq 12) "Unexpected inventory $($view.Issues)"
$cases.Add('SummaryWithoutPayloadScan')
$inspect = @{Action='Inspect';Drive=$letter;BatchId=$held.BatchId}
$restore = @{Action='Restore';Drive=$letter;BatchId=$held.BatchId}
$read = Invoke-Example $inspect
Assert-True ($read.Status -eq 'VERIFIED' -and $read.Items[1].OriginalPath -ceq $right) 'Lost origin mapping.'
$cases.Add('VerifyBoth')
Assert-Blocked 'NoBadIndex' ($restore + @{Index=@(1,1)}) '*duplicate index*'
Assert-Blocked 'NoEmptyIndex' ($restore + @{Index=@()}) '*cannot be empty*'
$undo = Invoke-Example $restore
[IO.File]::WriteAllText($right,'user data')
$occupied = Invoke-Example $inspect
Assert-True ($occupied.Items[0].OriginState -eq 'AVAILABLE' -and $occupied.Items[1].OriginState -eq 'BLOCKED' -and
    $occupied.Items[1].State -eq 'VERIFIED') 'Inspection confused content integrity and destination conflicts.'
$cases.Add('ReportRestoreConflict')
Assert-Blocked 'NoOverwriteOrPartialRestore' ($restore + @{Apply=$undo.PlanSha256}) '*occupied*'
Assert-True ([IO.File]::Exists($one) -and [IO.File]::ReadAllText($right) -ceq 'user data') 'Restore overwrote existing data.'
$partial = Invoke-ExampleMove ($restore + @{Index=@(1)})
Assert-True ($partial.Status -eq 'RESTORED_VERIFIED' -and [IO.File]::ReadAllText($left) -ceq 'sample' -and
    (Invoke-Example $list).Batches[0].State -eq 'PARTIAL') 'Selective restore did not preserve the other entry.'
$cases.Add('SelectiveRestore')
[IO.File]::WriteAllText($two,'change')
$changed = Invoke-Example $inspect
Assert-True ($changed.Status -eq 'ATTENTION' -and $changed.Items[0].State -eq 'NOT_PRESENT' -and
    $changed.Items[1].State -eq 'ATTENTION') 'A changed payload was reported as verified.'
$cases.Add('DetectTampering')
$ledger = Join-Path $held.Path 'manifest.json'
[IO.File]::AppendAllText($ledger,' ')
Assert-Blocked 'EditedManifest' ($restore + @{Index=@(2)}) '*Invalid batch manifest*'
Assert-True ((Invoke-Example $list).Status -eq 'ATTENTION') 'A broken batch was silently hidden.'
$cases.Add('SurfaceInvalidLedger')

$folder = Join-Path $root '模拟目录'
$inner = New-Sample '模拟目录\真实\file.txt'
$aliasPath = Join-Path $folder '入口'
[void] (New-Item -ItemType Junction -Path $aliasPath -Target (Split-Path -Parent $inner))
$dirRequest = @{Action='Isolate';LiteralPath=@($folder)}
Assert-Blocked 'JunctionNeedsReview' $dirRequest '*reparse point*'
Assert-Blocked 'LinkedAncestor' @{Action='Isolate';LiteralPath=@((Join-Path $aliasPath 'file.txt'))} '*Reparse point*'
$dirMove = Invoke-ExampleMove ($dirRequest + @{AllowInternalJunction=$true})
Assert-True ($dirMove.Items[0].Snapshot.Junctions -eq 1 -and $dirMove.Items[0].Snapshot.Files -eq 1 -and
    $dirMove.Items[0].Snapshot.Directories -eq 2 -and -not [IO.File]::Exists($inner)) 'Link was counted as a payload.'
$cases.Add('InternalJunctionNoTraversal')
[void] (Invoke-ExampleMove @{Action='Restore';Drive=$letter;BatchId=$dirMove.BatchId})
Assert-True ((Get-Item -LiteralPath $aliasPath -Force).LinkType -eq 'Junction' -and [IO.File]::ReadAllText($inner) -ceq 'sample') 'Directory did not restore.'
$cases.Add('DirectoryRoundTrip')
$outside = Join-Path $folder 'outside'
[void] (New-Item -ItemType Junction -Path $outside -Target (Split-Path -Parent $left))
Assert-Blocked 'ExternalTargetRejected' ($dirRequest + @{AllowInternalJunction=$true}) '*outside the selected directory*'

$originalStore = $store
$store = Join-Path $root 'redirect'
[void] (New-Item -ItemType Junction -Path $store -Target $originalStore)
Assert-Blocked 'StoreLinkRejected' @{Action='Isolate';LiteralPath=@($left)} '*reparse point*'
$store = New-TestProfile $root
Assert-Blocked 'NeverTakeOverPublicDirectory' @{Action='Isolate';LiteralPath=@($left)} '*not private*'
$store = $originalStore

# Fail just before the second move. Recovery uses the original ledger, not
# a re-scan of everything in either source directory.
$first = New-Sample 'partial\one.log'
$last = New-Sample 'partial\two.log'
$pair = @{Action='Isolate';LiteralPath=@($first,$last)}
$preview = Invoke-Example $pair
function Move-Item {
    param([string] $LiteralPath,[string] $Destination,[string] $ErrorAction)
    if ($LiteralPath -eq $script:last) { throw 'Simulated interruption' }
    Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop
}
Assert-Blocked 'InterruptedBatch' ($pair + @{BatchId=$preview.BatchId; Apply=$preview.PlanSha256}) '*Simulated interruption*'
Assert-True ($done.Count -eq 1 -and $done[0] -eq 1 -and [IO.File]::Exists($last) -and
    [IO.File]::Exists($preview.Items[0].QuarantinePath) -and [IO.File]::Exists((Join-Path $preview.Path 'manifest.json'))) 'Partial state was lost.'
[void] (Invoke-ExampleMove @{Action='Restore';Drive=$letter;BatchId=$preview.BatchId;Index=@(1)})
Assert-True ([IO.File]::Exists($first) -and [IO.File]::Exists($last)) 'Partial recovery failed.'
$cases.Add('InterruptedBatchRecovery')

$legacyParent = Join-Path $root 'legacy'
$legacyFile = New-Sample 'legacy\source\.deletion-quarantine\old-batch\old.log'
$legacyRoot = Join-Path $legacyParent 'source\.deletion-quarantine'
$moveLegacy = @{Action='Isolate';LiteralPath=@($legacyParent)}
Assert-Blocked 'ProtectLegacyBatch' $moveLegacy '*unreviewed nested quarantine*'
Assert-Blocked 'NoBroadLegacyConsent' ($moveLegacy + @{ReviewedNestedQuarantine=@($legacyParent)}) '*unreviewed nested quarantine*'
Assert-Blocked 'NoUnusedLegacyConsent' ($moveLegacy + @{ReviewedNestedQuarantine=@($legacyRoot,$legacyRoot)}) '*not an exact match*'
Assert-Blocked 'ProtectStoreItself' @{Action='Isolate';LiteralPath=@($legacyRoot);ReviewedNestedQuarantine=@($legacyRoot)} '*protected path*'
$nestedMove = Invoke-ExampleMove ($moveLegacy + @{ReviewedNestedQuarantine=@($legacyRoot)})
Assert-True ($nestedMove.Items[0].Snapshot.NestedQuarantines[0] -ceq $legacyRoot) 'Missing legacy recovery scope.'
[void] (Invoke-ExampleMove @{Action='Restore';Drive=$letter;BatchId=$nestedMove.BatchId})
Assert-True ([IO.File]::ReadAllText($legacyFile) -ceq 'sample') 'Verified legacy wrapper was lost.'
$cases.Add('ExplicitNestedRoundTrip')

$longName = ('a' * 247) + '.log'
$long = New-Sample ('long\' + $longName)
$longPlan = Invoke-ExampleMove @{Action='Isolate';LiteralPath=@($long)}
Assert-True ([IO.Path]::GetFileName($longPlan.Items[0].QuarantinePath) -ceq '0001') 'Oversize name was not shortened.'
[void] (Invoke-ExampleMove @{Action='Restore';Drive=$letter;BatchId=$longPlan.BatchId})
Assert-True ([IO.File]::ReadAllText($long) -ceq 'sample') 'Original long filename did not restore.'
$cases.Add('LongNameRoundTrip')
[pscustomobject]@{ Passed=$true; Test='Quarantine'; Cases=$cases.Count; CaseNames=@($cases) } | ConvertTo-Json -Compress
