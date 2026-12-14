#Requires -Version 7.0
<#
.SYNOPSIS
Inspect the current profile or preview a reviewed change to deletion-safety rules.
.DESCRIPTION
Status never writes. Verify requires all selected clients to be installed.
Install and Uninstall require an explicit tool selection and default to preview.
Use -Apply with the exact reviewed hash to commit that plan. No command here
recycles files, changes the current conversation switch or clears the Recycle Bin.
.EXAMPLE
.\safety.ps1
.EXAMPLE
.\safety.ps1 Install -Tool 'Codex,Claude'
.EXAMPLE
.\safety.ps1 Install -Tool Qoder
.EXAMPLE
.\safety.ps1 Verify -Tool All -Json
.EXAMPLE
.\safety.ps1 Uninstall -Tool Codex
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)]
    [ValidateSet('Status','Verify','Install','Uninstall')]
    [string] $Action = 'Status',
    [string[]] $Tool,
    [string] $UserProfileRoot = [Environment]::GetFolderPath('UserProfile'),
    [string] $Apply,
    [switch] $RemoveSharedFiles,
    [switch] $Json,
    [ValidateSet('zh-CN','en')]
    [string] $Language = $(if ($PSUICulture -like 'zh*') { 'zh-CN' } else { 'en' })
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$applyRequested = $PSBoundParameters.ContainsKey('Apply')
$readOnly = $Action -in @('Status','Verify')
$mode = if ($readOnly) { $Action } elseif ($applyRequested) { 'Apply' } else { 'Preview' }

try {
    if (-not $IsWindows) { throw 'This package requires Windows and PowerShell 7.' }
    if ($readOnly -and $applyRequested) { throw 'Status and Verify are read-only. Omit -Apply.' }
    if ($RemoveSharedFiles -and $Action -ne 'Uninstall') { throw 'Only Uninstall accepts -RemoveSharedFiles.' }
    if (-not $PSBoundParameters.ContainsKey('Tool')) {
        if (-not $readOnly) { throw 'Choose -Tool Codex, another client or explicitly -Tool All.' }
        $Tool = @('All')
    }

    # Check every private script against the manifest before dot-sourcing any of
    # them. Never execute file names supplied by a manifest, receipt or profile.
    $libraries = @(
        'scripts/lib/Files.ps1'
        'scripts/lib/Package.ps1'
        'scripts/lib/Profile.ps1'
        'scripts/lib/Receipt.ps1'
        'scripts/lib/Plan.ps1'
        'scripts/lib/Transaction.ps1'
        'scripts/lib/Commands.ps1'
        'scripts/lib/Console.ps1'
    )
    $manifestPath = Join-Path $PSScriptRoot 'manifest.json'
    foreach ($relative in @('manifest.json','scripts','scripts/lib') + $libraries) {
        $item = Get-Item -LiteralPath (Join-Path $PSScriptRoot $relative) -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked package path: $relative" }
    }
    $bootstrapHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $manifestPath).Hash
    $bootstrap = Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8 | ConvertFrom-Json -Depth 20
    foreach ($relative in $libraries) {
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $PSScriptRoot $relative)).Hash
        if ($bootstrap.files.$relative -isnot [string] -or $hash -ne $bootstrap.files.$relative) {
            throw "Package file hash mismatch: $relative"
        }
    }
    foreach ($relative in $libraries) { . (Join-Path $PSScriptRoot $relative) }
    $package = Read-SafetyPackage $PSScriptRoot $libraries $bootstrapHash
    $selected = @(Get-SelectedTools $Tool)
    $root = Get-NormalizedProfileRoot $UserProfileRoot
    $snapshot = Read-ProfileSnapshot $root $package
    $ownership = Get-ProfileOwnership $snapshot $package.Manifest
    if ($Action -eq 'Status') {
        $result = Get-InstallationStatus $package.Manifest $snapshot $ownership $selected
    } elseif ($Action -eq 'Verify') {
        $result = Test-SafetyInstallation $package $snapshot $ownership $selected
    } else {
        $operation = if ($Action -eq 'Install') { 'Install' } else { 'Uninstall' }
        $planResult = New-SafetyPlan $operation $package $snapshot $ownership $selected -RemoveSharedFiles:$RemoveSharedFiles
        $result = Invoke-ReviewedPlan $planResult $applyRequested $Apply
    }
    $code = switch ($result.Status) {
        'FAILED' { 1 }
        'ATTENTION' { 1 }
        'PLAN_REQUIRED' { 2 }
        'PLAN_MISMATCH' { 2 }
        'ROLLED_BACK' { 2 }
        'ROLLBACK_FAILED' { 3 }
        default { 0 }
    }
} catch {
    $result = [pscustomobject]@{ Mode = $mode; Status = 'FAILED'; Passed = $false; Message = $_.Exception.Message }
    $code = 1
}

if ($Json) {
    $result | ConvertTo-Json -Depth 14
} elseif ($result.PSObject.Properties['Message'] -and $result.Status -eq 'FAILED') {
    "FAILED  $($result.Message)"
} else {
    Format-SafetyOutput $result $Language $PSCommandPath -ToolSpecified:$PSBoundParameters.ContainsKey('Tool')
}
exit $code
