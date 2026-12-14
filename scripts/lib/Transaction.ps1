# Install and uninstall have the same write protocol. Nothing interprets a plan
# provided by the caller. Only private changes rebuilt from local files get here.
function Assert-FileState {
    param([string] $Root, [string] $Path, $Expected, [string] $Stage)
    Assert-NoReparseTraversal $Root $Path $Stage
    if (-not (Test-StateMatches $Expected (Read-FileSnapshot $Path).State)) {
        throw "PLAN_DRIFT during $Stage at $Path"
    }
}

function Assert-PlanState {
    param($PlanResult, [switch] $After)

    $expected = @{}
    foreach ($item in $PlanResult.Inputs) { $expected[$item.Path] = $item.State }
    if ($After) {
        foreach ($change in $PlanResult.Changes) { $expected[$change.Operation.Path] = $change.After }
    }
    foreach ($path in $expected.Keys) {
        Assert-FileState $PlanResult.Plan.UserProfileRoot $path $expected[$path] 'transaction verification'
    }
}

function Write-ExclusiveBytes {
    param([string] $Path, [AllowEmptyCollection()][byte[]] $Bytes)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }
}

function New-TargetParent {
    param([string] $Root, [string] $Path, $Created)

    Assert-NoReparseTraversal $Root $Path 'target parent'
    $parent = [IO.Path]::GetDirectoryName($Path)
    $missing = [Collections.Generic.Stack[string]]::new()
    while (-not [IO.Directory]::Exists($parent)) {
        if ($parent -eq $Root) { throw 'The profile directory disappeared.' }
        $missing.Push($parent)
        $parent = [IO.Path]::GetDirectoryName($parent)
    }
    while ($missing.Count) {
        $directory = $missing.Pop()
        Assert-NoReparseTraversal $Root $directory 'target directory'
        if (-not [IO.Directory]::Exists($directory)) {
            [void] [IO.Directory]::CreateDirectory($directory)
            $Created.Add($directory)
        }
    }
}

function Invoke-FileChange {
    param($Change, $Transaction)

    $op = $Change.Operation
    $root = $Transaction.Root
    $index = $op.Index.ToString('D4')
    $move = $op.Action -eq 'MoveToBackup'
    $backupName = if ($move) { "removed-$index-" + [IO.Path]::GetFileName($op.Path) } else { "before-$index.bin" }
    $backup = Resolve-ChildPath $Transaction.Backup $backupName 'transaction backup'
    Assert-NoReparseTraversal $root $backup 'transaction backup'
    if (-not $move) {
        New-TargetParent $root $op.Path $Transaction.Created
        $pending = Resolve-ChildPath $Transaction.Backup "pending-$index.tmp" 'pending write'
        Write-ExclusiveBytes $pending $Change.Bytes
        Assert-FileState $root $pending $Change.After 'staged bytes'
    }
    Assert-NoReparseTraversal $root $backup 'transaction backup'
    if (Test-Path -LiteralPath $backup) { throw "Backup path already exists: $backup" }
    Assert-FileState $root $op.Path $Change.Before 'pre-write check'
    if ($move) {
        [IO.File]::Move($op.Path, $backup)
    } elseif ($Change.Before.Exists) {
        # Replace atomically retains the actual overwritten bytes in a single backup.
        [IO.File]::Replace($pending, $op.Path, $backup)
    } else {
        # A file that appears after preview must never turn Create into Replace.
        [IO.File]::Move($pending, $op.Path)
    }
    $Transaction.Applied.Add([pscustomobject]@{ Change = $Change; Backup = $backup })
    if ($Change.Before.Exists) { Assert-FileState $root $backup $Change.Before 'backup verification' }
    Assert-FileState $root $op.Path $Change.After 'post-write verification'
}

function Undo-FileChange {
    param($Entry, $Transaction)

    $change = $Entry.Change
    $op = $change.Operation
    $root = $Transaction.Root
    $index = $op.Index.ToString('D4')
    Assert-NoReparseTraversal $root $op.Path 'rollback target'
    $current = (Read-FileSnapshot $op.Path).State
    if (Test-StateMatches $change.Before $current) { return }
    if (-not (Test-StateMatches $change.After $current)) {
        throw 'The target changed independently. Left it untouched.'
    }
    Assert-NoReparseTraversal $root $Transaction.Backup 'rollback directory'
    if ($change.Before.Exists) {
        Assert-FileState $root $Entry.Backup $change.Before 'rollback source'
    }
    if ($op.Action -eq 'MoveToBackup') {
        [IO.File]::Move($Entry.Backup, $op.Path)
    } elseif (-not $change.Before.Exists) {
        [IO.File]::Move($op.Path, (Join-Path $Transaction.Backup "created-$index.bin"))
    } else {
        $pending = Join-Path $Transaction.Backup "restore-$index.tmp"
        $displaced = Join-Path $Transaction.Backup "rollback-after-$index.bin"
        Assert-NoReparseTraversal $root $displaced 'rollback backup'
        if (Test-Path -LiteralPath $displaced) { throw 'Rollback backup already exists.' }
        [IO.File]::Copy($Entry.Backup, $pending, $false)
        Assert-FileState $root $pending $change.Before 'staged rollback'
        Assert-FileState $root $op.Path $change.After 'pre-rollback check'
        [IO.File]::Replace($pending, $op.Path, $displaced)
        Assert-FileState $root $displaced $change.After 'rollback backup'
    }
    Assert-FileState $root $op.Path $change.Before 'rollback verification'
}

function Undo-SafetyTransaction {
    param($Transaction, $PlanResult)

    for ($i = $Transaction.Applied.Count - 1; $i -ge 0; $i--) {
        $entry = $Transaction.Applied[$i]
        try { Undo-FileChange $entry $Transaction }
        catch { "$($entry.Change.Operation.Path) $($_.Exception.Message)" }
    }
    for ($i = $Transaction.Created.Count - 1; $i -ge 0; $i--) {
        $directory = $Transaction.Created[$i]
        try {
            Assert-NoReparseTraversal $Transaction.Root $directory 'rollback directory'
            if ([IO.Directory]::Exists($directory) -and [IO.Directory]::GetFileSystemEntries($directory).Length -eq 0) {
                Assert-NoReparseTraversal $Transaction.Root $Transaction.Backup 'rollback backup'
                [IO.Directory]::Move($directory, (Join-Path $Transaction.Backup "created-directory-$i"))
            }
        } catch { "$directory $($_.Exception.Message)" }
    }
    foreach ($change in $PlanResult.Changes) {
        try { Assert-FileState $Transaction.Root $change.Operation.Path $change.Before 'rollback verification' }
        catch { $_.Exception.Message }
    }
}

function Invoke-SafetyTransaction {
    param($PlanResult)

    $plan = $PlanResult.Plan
    $root = $plan.UserProfileRoot
    $key = Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant()))
    $mutex = [Threading.Mutex]::new($false, "Local\FileDeletionSafetyRules-$key")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] {
            $acquired = $true
            throw 'An earlier transaction stopped unexpectedly. Inspect Status and the last backup before retrying.'
        }
        if (-not $acquired) { throw 'Another installation transaction is already active for this profile.' }
        Assert-PlanState $PlanResult
        $result = [pscustomobject]@{ Status = 'APPLIED'; BackupRoot = $null; OperationError = $null; RollbackFailures = @() }
        if (-not $PlanResult.Changes.Count) { return $result }

        $stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ') + '-' + [guid]::NewGuid().ToString('N')
        $backup = Resolve-ChildPath $plan.BackupParent $stamp 'transaction backup'
        Assert-NoReparseTraversal $root $backup 'transaction backup'
        if (Test-Path -LiteralPath $backup) { throw "Transaction already exists: $backup" }
        [void] [IO.Directory]::CreateDirectory($backup)
        Assert-NoReparseTraversal $root $backup 'transaction backup'
        $transaction = @{
            Root = $root
            Backup = $backup
            Applied = [Collections.Generic.List[object]]::new()
            Created = [Collections.Generic.List[string]]::new()
        }
        $result.BackupRoot = $backup
        try {
            Write-ExclusiveBytes (Join-Path $backup 'plan.json') ([Text.Encoding]::UTF8.GetBytes(($plan | ConvertTo-Json -Depth 12)))
            foreach ($change in $PlanResult.Changes) { Invoke-FileChange $change $transaction }
            Assert-PlanState $PlanResult -After
        } catch {
            $result.OperationError = $_.Exception.Message
            $result.RollbackFailures = @(Undo-SafetyTransaction $transaction $PlanResult)
            $result.Status = if ($result.RollbackFailures.Count) { 'ROLLBACK_FAILED' } else { 'ROLLED_BACK' }
        }
        return $result
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
