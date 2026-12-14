[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')

$packageRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$testRoot = New-TestRoot 'manifest-contract' $FixtureParent
$fixtureRoot = Join-Path $testRoot ([guid]::NewGuid().ToString('N'))
$profileRoot = Join-Path $testRoot ([guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
[IO.Directory]::CreateDirectory($profileRoot) | Out-Null

$manifestPath = Join-Path $packageRoot 'manifest.json'
$manifest = Get-Content -Raw -LiteralPath $manifestPath -Encoding utf8 | ConvertFrom-Json -Depth 30
$runtimePaths = @($manifest.files.PSObject.Properties | ForEach-Object { [string] $_.Name })
foreach ($relativePath in $runtimePaths) {
    $sourcePath = Join-Path $packageRoot ($relativePath -replace '/', '\')
    $targetPath = Join-Path $fixtureRoot ($relativePath -replace '/', '\')
    [IO.Directory]::CreateDirectory((Split-Path -Parent $targetPath)) | Out-Null
    [IO.File]::Copy($sourcePath, $targetPath, $false)
}

$manifest.files.PSObject.Properties.Remove('adapters/opencode.md')
[IO.File]::WriteAllText((Join-Path $fixtureRoot 'manifest.json'), ($manifest | ConvertTo-Json -Depth 30) + "`n", [Text.UTF8Encoding]::new($false))

$installerPath = Join-Path $fixtureRoot 'scripts\Install-FileDeletionSafetyRules.ps1'
$installerResult = Invoke-PowerShellFile -LiteralPath $installerPath -Arguments @('-Mode', 'Preview', '-Tool', 'Codex', '-UserProfileRoot', $profileRoot)
$installer = Convert-ResultJson -ProcessResult $installerResult
Assert-True -Condition ($installerResult.ExitCode -ne 0 -and $installer.Status -eq 'FAILED') -Message 'RED: installer accepted a manifest with a missing runtime-file entry.'

$originalInstallerPath = Join-Path $packageRoot 'scripts\Install-FileDeletionSafetyRules.ps1'
$installPreviewResult = Invoke-PowerShellFile -LiteralPath $originalInstallerPath -Arguments @('-Mode', 'Preview', '-Tool', 'Codex', '-UserProfileRoot', $profileRoot)
$installPreview = Convert-ResultJson -ProcessResult $installPreviewResult
Assert-True -Condition ($installPreviewResult.ExitCode -eq 0) -Message 'Manifest-contract fixture Preview failed.'
$installApplyResult = Invoke-PowerShellFile -LiteralPath $originalInstallerPath -Arguments @('-Mode', 'Apply', '-Tool', 'Codex', '-UserProfileRoot', $profileRoot, '-ExpectedPlanSha256', [string] $installPreview.PlanSha256)
$installApply = Convert-ResultJson -ProcessResult $installApplyResult
Assert-True -Condition ($installApplyResult.ExitCode -eq 0 -and $installApply.Status -eq 'APPLIED') -Message 'Manifest-contract fixture Apply failed.'

$uninstallerPath = Join-Path $fixtureRoot 'scripts\Uninstall-FileDeletionSafetyRules.ps1'
$uninstallerResult = Invoke-PowerShellFile -LiteralPath $uninstallerPath -Arguments @('-Mode', 'Preview', '-Tool', 'Codex', '-UserProfileRoot', $profileRoot)
$uninstaller = Convert-ResultJson -ProcessResult $uninstallerResult
Assert-True -Condition ($uninstallerResult.ExitCode -ne 0 -and $uninstaller.Status -eq 'FAILED') -Message 'RED: uninstaller accepted a manifest with a missing runtime-file entry.'

$verifierPath = Join-Path $fixtureRoot 'scripts\Verify-FileDeletionSafetyRules.ps1'
$verifierResult = Invoke-PowerShellFile -LiteralPath $verifierPath -Arguments @('-Tool', 'Codex', '-UserProfileRoot', $profileRoot)
$verifier = Convert-ResultJson -ProcessResult $verifierResult
Assert-True -Condition ($verifierResult.ExitCode -ne 0 -and -not $verifier.Passed) -Message 'RED: verifier accepted a manifest with a missing runtime-file entry.'

$entry = Join-Path $fixtureRoot 'safety.ps1'
$copy = Join-Path $fixtureRoot 'manifest.json'
$original = [IO.File]::ReadAllText($manifestPath)
function Assert-RejectedPackage {
    param([string] $ExpectedReason)
    $result = & $entry Install -Tool Codex -UserProfileRoot $profileRoot -Json | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 1 -and $result.Status -eq 'FAILED' -and
        $result.Message -like $ExpectedReason) "Expected rejection '$ExpectedReason'. Got $($result | ConvertTo-Json -Depth 4)"
}

[IO.File]::WriteAllText($copy, $original.Replace('"schemaVersion": 3,','"schemaVersion": 3, "schemaVersion": 3,'))
Assert-RejectedPackage '*Duplicate JSON property*'
[IO.File]::WriteAllText($copy, $original.Replace('"Quarantine.ps1"','"unmanaged.ps1"'))
Assert-RejectedPackage '*install paths are invalid*'
[IO.File]::WriteAllText($copy, $original.Replace('.codex/AGENTS.md','../other/AGENTS.md'))
Assert-RejectedPackage '*paths are invalid*'
[IO.File]::WriteAllText($copy, $original.Replace('.qoder/AGENTS.md','.qoder-cn/AGENTS.md'))
Assert-RejectedPackage '*paths are invalid*Qoder*'
$custom = $original | ConvertFrom-Json
$custom.legacyReceiptlessInstallations += @($custom.legacyReceiptlessInstallations[0])
[IO.File]::WriteAllText($copy, ($custom | ConvertTo-Json -Depth 20))
Assert-RejectedPackage '*exactly one legacy*'

[IO.File]::WriteAllText($copy, $original)
$probe = & $entry Install -Tool Codex -UserProfileRoot $profileRoot -Json | ConvertFrom-Json
Assert-True ($LASTEXITCODE -eq 0 -and $probe.Status -eq 'PREVIEW') 'A manifest-only runtime distribution cannot run.'
[IO.File]::WriteAllText($copy, $original + "`n")
$mismatch = & $entry Install -Tool Codex -Apply $probe.PlanSha256 -UserProfileRoot $profileRoot -Json | ConvertFrom-Json
Assert-True ($LASTEXITCODE -eq 2 -and $mismatch.Status -eq 'PLAN_MISMATCH') 'Manifest drift was not bound to Preview.'

$library = Join-Path $fixtureRoot 'scripts\lib\Transaction.ps1'
[IO.File]::AppendAllText($library, "`nthrow 'An unchecked library was loaded.'`n")
Assert-RejectedPackage '*hash mismatch*Transaction.ps1*'

[pscustomobject]@{
    Passed = $true
    Test = 'ManifestContract'
    TestRoot = $testRoot
    Cases = 11
} | ConvertTo-Json -Compress
