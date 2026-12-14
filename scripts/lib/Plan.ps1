# Build both the public operations and the private bytes from one list.
# File contents outside our managed block never enter the public JSON.
function New-FileChange {
    param(
        [int] $Index, [string] $Kind, $File,
        [AllowNull()][AllowEmptyCollection()][byte[]] $Bytes,
        $ToolName = $null, $Block = $null,
        [switch] $RemoveBlock, [switch] $MoveToBackup
    )

    $before = $File.State
    $after = New-FileState -Bytes $Bytes
    if ($MoveToBackup) {
        if ($after.Exists -or -not $before.Exists -or $Kind -notin @('Policy','Helper','Quarantine','Receipt')) {
            throw 'Only existing shared files can be moved to a backup.'
        }
        $action = 'MoveToBackup'
    } elseif (-not $after.Exists) {
        throw 'A planned write must have a byte payload.'
    } elseif (Test-StateMatches $before $after) {
        $action = 'Unchanged'
    } elseif ($RemoveBlock) {
        $action = 'RemoveManagedBlock'
    } elseif ($before.Exists) {
        $action = 'Update'
    } else {
        $action = 'Create'
    }

    $operation = [pscustomobject][ordered]@{
        Index = $Index
        Kind = $Kind
        Tool = $ToolName
        Path = $File.Path
        Action = $action
        BeforeExists = $before.Exists
        BeforeSha256 = $before.Sha256
        BeforeLength = $before.Length
        AfterExists = $after.Exists
        AfterSha256 = $after.Sha256
        AfterLength = $after.Length
        ProposedManagedBlock = $Block
    }
    return [pscustomobject]@{ Operation = $operation; Before = $before; After = $after; Bytes = $Bytes }
}

function New-SafetyPlan {
    param(
        [ValidateSet('Install','Uninstall')][string] $Operation,
        $Package, $Snapshot, $Ownership, [string[]] $SelectedTools,
        [switch] $RemoveSharedFiles
    )

    if ($Ownership.Issues.Count) { throw ($Ownership.Issues -join ' ') }
    $install = $Operation -eq 'Install'
    $manifest = $Package.Manifest
    $shared = $Snapshot.Shared
    $changes = [Collections.Generic.List[object]]::new()
    if ($install) {
        if ($RemoveSharedFiles) { throw 'RemoveSharedFiles is only available for Uninstall.' }
        foreach ($name in $Snapshot.LegacyTools) {
            if ($SelectedTools -cnotcontains $name) { throw "Select $name to migrate its exact legacy block." }
        }
        $afterTools = @((Get-ToolCatalog).Keys | Where-Object {
            $Snapshot.InstalledTools -ccontains $_ -or $SelectedTools -ccontains $_
        })
        foreach ($kind in @('Policy','Helper','Quarantine')) {
            $bytes = $Package.Files[$manifest.$kind.source].Bytes
            $changes.Add((New-FileChange $changes.Count $kind $shared[$kind] $bytes))
        }
    } else {
        if ($Ownership.Status -notin @('HEALTHY','SHARED_ONLY')) {
            throw "Uninstall requires an exact installation of this package. Status $($Ownership.Status). Run Status for details."
        }
        $afterTools = @($Snapshot.InstalledTools | Where-Object { $SelectedTools -cnotcontains $_ })
        if ($RemoveSharedFiles -and $afterTools.Count) {
            throw ('Shared files cannot be removed while managed blocks remain: ' + ($afterTools -join ', '))
        }
    }

    foreach ($adapter in $Snapshot.Adapters) {
        if ($SelectedTools -cnotcontains $adapter.Tool) { continue }
        if (-not $install -and $adapter.Kind -eq 'Absent') { continue }
        $bytes = Get-DesiredAdapterBytes $adapter $Operation
        # Match the personal rule template's whole-file limit. Never truncate either block.
        if ($install -and $adapter.Tool -eq 'Antigravity' -and $bytes.Length -gt 24000) {
            throw "Antigravity output would be $($bytes.Length) bytes. The combined rule file limit is 24000 bytes."
        }
        $block = if ($install) { $adapter.ExpectedBlock } else { $null }
        $changes.Add((New-FileChange $changes.Count 'Adapter' $adapter.File $bytes $adapter.Tool $block -RemoveBlock:(-not $install)))
    }
    if ($RemoveSharedFiles) {
        foreach ($kind in $shared.Keys) {
            $changes.Add((New-FileChange $changes.Count $kind $shared[$kind] -MoveToBackup))
        }
    } else {
        $bytes = New-ReceiptBytes $manifest $afterTools
        $changes.Add((New-FileChange $changes.Count 'Receipt' $shared.Receipt $bytes))
    }
    $backup = Resolve-ChildPath $Snapshot.Root '.file-deletion-safety-rules-backups' 'backup directory'
    if ([IO.File]::Exists($backup)) { throw "The backup directory is a file: $backup" }

    # All supported client configs participate in the ownership decision, including clients
    # outside the write set. Bind these inputs without publishing unrelated text.
    $dependencies = @($Snapshot.Files | ForEach-Object { [ordered]@{ Path = $_.Path; State = $_.State } })
    $public = [pscustomobject][ordered]@{
        SchemaVersion = 1
        Operation = $Operation
        PackageName = $manifest.name
        PackageVersion = $manifest.version
        ManifestSha256 = $Package.ManifestHash
        InputSha256 = Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $dependencies -Depth 6 -Compress)))
        UserProfileRoot = $Snapshot.Root
        SelectedTools = @($SelectedTools)
        InstalledVersion = $Ownership.InstalledVersion
        InstalledToolsBefore = @($Snapshot.InstalledTools)
        InstalledToolsAfter = @($afterTools)
        RemoveSharedFiles = [bool] $RemoveSharedFiles
        BackupParent = $backup
        Operations = @($changes | ForEach-Object { $_.Operation })
    }
    $planBytes = [Text.Encoding]::UTF8.GetBytes(($public | ConvertTo-Json -Depth 12 -Compress))
    return [pscustomobject]@{
        Plan = $public
        PlanSha256 = Get-Sha256Hex $planBytes
        Inputs = $dependencies
        Changes = @($changes | Where-Object { $_.Operation.Action -ne 'Unchanged' })
    }
}
