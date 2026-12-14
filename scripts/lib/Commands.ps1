function Get-InstallationStatus {
    param($Manifest, $Snapshot, $Ownership, [string[]] $SelectedTools)

    $tools = @(foreach ($adapter in $Snapshot.Adapters) {
        if ($SelectedTools -ccontains $adapter.Tool) {
            [pscustomobject]@{
                Tool = $adapter.Tool
                Config = $adapter.File.Path
                Exists = $adapter.File.State.Exists
                Block = $adapter.Kind
                PersonalRulesPresent = $adapter.PersonalRulesPresent
                Reason = $adapter.Reason
            }
        }
    })
    $shared = @(foreach ($kind in $Snapshot.Shared.Keys) {
        $file = $Snapshot.Shared[$kind]
        [pscustomobject]@{ Kind = $kind; Path = $file.Path; Exists = $file.State.Exists; Sha256 = $file.State.Sha256 }
    })
    return [pscustomobject]@{
        Mode = 'Status'
        Status = $Ownership.Status
        PackageName = $Manifest.name
        PackageVersion = $Manifest.version
        InstalledVersion = $Ownership.InstalledVersion
        UserProfileRoot = $Snapshot.Root
        InstalledTools = @($Snapshot.InstalledTools)
        MigrationRequired = @($Snapshot.LegacyTools)
        Tools = $tools
        Shared = $shared
        Issues = @($Ownership.Issues)
    }
}

function New-HashCheck {
    param([string] $Name, [string] $Expected, $File)
    return [pscustomobject]@{
        Check = $Name
        Passed = $File.State.Sha256 -eq $Expected
        Detail = [pscustomobject]@{ Expected = $Expected; Actual = $File.State.Sha256; Path = $File.Path }
    }
}

function Test-SafetyInstallation {
    param($Package, $Snapshot, $Ownership, [string[]] $SelectedTools)
    $manifest = $Package.Manifest
    $checks = @(
        # Read-SafetyPackage has already checked the full contract and captured these exact bytes.
        [pscustomobject]@{
            Check = 'ManifestIdentity'
            Passed = $true
            Detail = @{ SchemaVersion = $manifest.schemaVersion; Name = $manifest.name; Version = $manifest.version }
        }
        foreach ($kind in @('Policy','Helper','Quarantine')) {
            $spec = $manifest.$kind
            New-HashCheck "Package$($kind)Hash" $spec.sha256 $Package.Files[$spec.source]
        }
        foreach ($entry in $manifest.files.PSObject.Properties) {
            New-HashCheck ('PackageFileHash:' + $entry.Name) $entry.Value $Package.Files[$entry.Name]
        }
        foreach ($kind in @('Policy','Helper','Quarantine')) {
            New-HashCheck "Installed$($kind)Hash" $manifest.$kind.sha256 $Snapshot.Shared[$kind]
        }
        foreach ($adapter in $Snapshot.Adapters) {
            if ($SelectedTools -ccontains $adapter.Tool -or $adapter.Kind -eq 'Conflict') {
                $reason = if (-not $adapter.File.State.Exists) { 'ConfigMissing' }
                    elseif ($adapter.Reason) { $adapter.Reason } else { $adapter.Kind }
                [pscustomobject]@{
                    Check = "$($adapter.Tool).ManagedBlockExact"
                    Passed = $adapter.Kind -eq 'Exact'
                    Detail = [pscustomobject]@{
                        Path = $adapter.File.Path
                        Reason = $reason
                        BeginCount = $adapter.BeginCount
                        EndCount = $adapter.EndCount
                        MatchCount = [int] ($adapter.Kind -eq 'Exact')
                    }
                }
            }
        }
        $expected = Get-Sha256Hex (New-ReceiptBytes $manifest $Snapshot.InstalledTools)
        $check = New-HashCheck 'InstalledReceiptExact' $expected $Snapshot.Shared.Receipt
        $check.Detail | Add-Member -NotePropertyName InstalledTools -NotePropertyValue $Snapshot.InstalledTools
        $check
    )
    $passed = $Ownership.Status -in @('HEALTHY','SHARED_ONLY') -and @($checks | Where-Object { -not $_.Passed }).Count -eq 0
    return [pscustomobject]@{
        Mode = 'Verify'
        Status = if ($passed) { 'VERIFIED' } else { 'FAILED' }
        Passed = $passed
        PackageName = $manifest.name
        PackageVersion = $manifest.version
        InstalledVersion = $Ownership.InstalledVersion
        UserProfileRoot = $Snapshot.Root
        Checks = $checks
        Issues = @($Ownership.Issues)
        InstallationStatus = $Ownership.Status
    }
}

function Invoke-ReviewedPlan {
    param($PlanResult, [bool] $ApplyRequested, [string] $ExpectedPlanSha256)

    $hash = $PlanResult.PlanSha256
    if (-not $ApplyRequested) {
        return [pscustomobject]@{
            Mode = 'Preview'; Status = 'PREVIEW'; PlanSha256 = $hash; Plan = $PlanResult.Plan
            ChangeCount = $PlanResult.Changes.Count
        }
    }
    if (-not (Test-Sha256 $ExpectedPlanSha256)) {
        return [pscustomobject]@{
            Mode = 'Apply'; Status = 'PLAN_REQUIRED'
            Message = 'Apply requires the exact PlanSha256 from Preview.'
        }
    }
    if ($hash -ne $ExpectedPlanSha256) {
        return [pscustomobject]@{
            Mode = 'Apply'; Status = 'PLAN_MISMATCH'
            ExpectedPlanSha256 = $ExpectedPlanSha256.ToUpperInvariant()
            ActualPlanSha256 = $hash
            Message = 'The plan changed. No files were written. Review a new Preview.'
        }
    }

    $result = Invoke-SafetyTransaction $PlanResult
    return [pscustomobject]@{
        Mode = 'Apply'
        Status = $result.Status
        PlanSha256 = $hash
        BackupRoot = $result.BackupRoot
        OperationError = $result.OperationError
        RollbackFailures = @($result.RollbackFailures)
        Plan = $PlanResult.Plan
        ChangeCount = $PlanResult.Changes.Count
    }
}
