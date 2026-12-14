[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')

function New-FixtureProfile {
    $profile = Join-Path $testRoot ('profile with spaces-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($profile) | Out-Null
    return $profile
}

function Read-Receipt {
    param([string] $Profile)
    return Get-Content -Raw -LiteralPath (Join-Path $Profile '.agents\file-deletion-safety-rules.install.json') -Encoding utf8 | ConvertFrom-Json
}

$packageRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$manifest = Get-Content -Raw -LiteralPath (Join-Path $packageRoot 'manifest.json') -Encoding utf8 | ConvertFrom-Json
$testRoot = New-TestRoot 'antigravity' $FixtureParent
$cases = [Collections.Generic.List[string]]::new()
$installer = 'Install-FileDeletionSafetyRules.ps1'
$uninstaller = 'Uninstall-FileDeletionSafetyRules.ps1'
$verifier = 'Verify-FileDeletionSafetyRules.ps1'

$singleProfile = New-FixtureProfile
$singleConfig = Join-Path $singleProfile '.gemini\GEMINI.md'
[IO.Directory]::CreateDirectory((Split-Path -Parent $singleConfig)) | Out-Null
$originalText = "# Existing synthetic rules`r`n`r`nKeep synthetic-user-rule.`r`n"
[IO.File]::WriteAllText($singleConfig, $originalText, [Text.UTF8Encoding]::new($true))
$singleInstall = Invoke-BoundTransaction -Name $installer -Profile $singleProfile -Tool Antigravity
$singleBytes = [IO.File]::ReadAllBytes($singleConfig)
$singleText = Get-Content -Raw -LiteralPath $singleConfig -Encoding utf8
$singleReceipt = Read-Receipt -Profile $singleProfile
Assert-True -Condition ($singleBytes[0] -eq 0xEF -and $singleBytes[1] -eq 0xBB -and $singleBytes[2] -eq 0xBF) -Message 'Antigravity installation lost the UTF-8 BOM.'
Assert-True -Condition ($singleText.StartsWith($originalText.TrimEnd([char[]]@("`r", "`n")) + "`r`n`r`n")) -Message 'Existing Antigravity text or CRLF style changed.'
Assert-True -Condition (@($singleReceipt.InstalledTools).Count -eq 1 -and $singleReceipt.InstalledTools[0] -eq 'Antigravity' -and $singleReceipt.PackageVersion -eq $manifest.version) -Message 'Antigravity-only receipt is incorrect.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $singleProfile '.codex\AGENTS.md'))) -Message 'Antigravity-only installation modified another tool.'
$cases.Add('AntigravityOnlyPreservesContentBomAndNewlines')

$singleHash = (Get-FileHash -LiteralPath $singleConfig).Hash
$repeated = Invoke-BoundTransaction -Name $installer -Profile $singleProfile -Tool Antigravity
$singleVerification = Invoke-PackageScript -Name $verifier -Arguments @('-Tool', 'Antigravity', '-UserProfileRoot', $singleProfile)
Assert-True -Condition ($null -eq $repeated.BackupRoot -and (Get-FileHash -LiteralPath $singleConfig).Hash -eq $singleHash -and $singleVerification.Data.Passed) -Message 'Antigravity installation is not idempotent or does not verify.'
$cases.Add('AntigravityOnlyIsIdempotentAndVerifies')

$upgradeProfile = New-FixtureProfile
$foreignConfig = Join-Path $upgradeProfile '.gemini\config\AGENTS.md'
[IO.Directory]::CreateDirectory((Split-Path -Parent $foreignConfig)) | Out-Null
[IO.File]::WriteAllText($foreignConfig, "# Unrelated synthetic global rules`nPreserve this file.`n", [Text.UTF8Encoding]::new($false))
$foreignHash = (Get-FileHash -LiteralPath $foreignConfig).Hash
# Recreate the historical 4-to-5 transition without adding newer clients.
$fiveClients = 'Codex,Claude,OpenCode,DeepSeekHarness,Antigravity'
$allInstall = Invoke-BoundTransaction -Name $installer -Profile $upgradeProfile -Tool $fiveClients
$removeForOldFixture = Invoke-BoundTransaction -Name $uninstaller -Profile $upgradeProfile -Tool Antigravity
$oldReceipt = Read-Receipt -Profile $upgradeProfile
Assert-True -Condition (@($oldReceipt.InstalledTools).Count -eq 4) -Message 'The upgrade fixture is not a four-tool installation.'
$oldReceipt.PackageVersion = '1.2.0'
$upgradeReceiptPath = Join-Path $upgradeProfile '.agents\file-deletion-safety-rules.install.json'
[IO.File]::WriteAllText($upgradeReceiptPath, ($oldReceipt | ConvertTo-Json -Depth 8) + "`n", [Text.UTF8Encoding]::new($false))
$oldToolHashes = @('Codex', 'Claude', 'OpenCode', 'DeepSeekHarness') | ForEach-Object {
    Get-FileHash -LiteralPath (Join-Path $upgradeProfile $manifest.tools.$_.config)
}
$upgraded = Invoke-BoundTransaction -Name $installer -Profile $upgradeProfile -Tool $fiveClients
$upgradedReceipt = Read-Receipt -Profile $upgradeProfile
$allVerification = Invoke-PackageScript -Name $verifier -Arguments @('-Tool', $fiveClients, '-UserProfileRoot', $upgradeProfile)
Assert-True -Condition (@($upgradedReceipt.InstalledTools).Count -eq 5 -and $upgradedReceipt.InstalledTools -ccontains 'Antigravity' -and $upgradedReceipt.PackageVersion -eq $manifest.version -and $allVerification.Data.Passed) -Message 'The 1.2.0 four-tool installation did not upgrade to all five tools.'
foreach ($oldToolHash in $oldToolHashes) {
    Assert-True -Condition ((Get-FileHash -LiteralPath $oldToolHash.Path).Hash -eq $oldToolHash.Hash) -Message 'Adding Antigravity changed an existing tool.'
}
Assert-True -Condition ((Get-FileHash -LiteralPath $foreignConfig).Hash -eq $foreignHash) -Message 'Adding Antigravity changed another global rule file.'
$cases.Add('FourTool120UpgradePreservesExistingAndForeignRules')

$upgradeConfig = Join-Path $upgradeProfile '.gemini\GEMINI.md'
$cleanBytes = [IO.File]::ReadAllBytes($upgradeConfig)
[IO.File]::AppendAllText($upgradeConfig, "`n<!-- FILE-DELETION-SAFETY-RULES:BEGIN -->`nextra block`n<!-- FILE-DELETION-SAFETY-RULES:END -->`n", [Text.UTF8Encoding]::new($false))
$tamperedVerification = Invoke-PackageScript -Name $verifier -Arguments @('-Tool', 'Antigravity', '-UserProfileRoot', $upgradeProfile) -AllowFailure
$tamperedUninstall = Invoke-PackageScript -Name $uninstaller -Arguments @('-Mode', 'Preview', '-Tool', 'Antigravity', '-UserProfileRoot', $upgradeProfile) -AllowFailure
Assert-True -Condition ($tamperedVerification.ExitCode -ne 0 -and -not $tamperedVerification.Data.Passed -and $tamperedUninstall.ExitCode -ne 0) -Message 'Modified or duplicated Antigravity rules were accepted.'
[IO.File]::WriteAllBytes($upgradeConfig, $cleanBytes)
$cases.Add('AntigravityTamperingIsRejectedBeforeUninstall')

$unsafeSharedRemoval = Invoke-PackageScript -Name $uninstaller -Arguments @('-Mode', 'Preview', '-Tool', 'Antigravity', '-UserProfileRoot', $upgradeProfile, '-RemoveSharedFiles') -AllowFailure
Assert-True -Condition ($unsafeSharedRemoval.ExitCode -ne 0 -and (Test-Path -LiteralPath (Join-Path $upgradeProfile '.agents\Recycle-Bin-Only.ps1'))) -Message 'Shared files can be removed while four other tools depend on them.'
$cases.Add('SharedFilesRemainProtectedWhileOtherToolsAreInstalled')

$partialUninstall = Invoke-BoundTransaction -Name $uninstaller -Profile $upgradeProfile -Tool Antigravity
$remainingReceipt = Read-Receipt -Profile $upgradeProfile
$remainingVerification = Invoke-PackageScript -Name $verifier -Arguments @('-Tool', 'Codex', '-UserProfileRoot', $upgradeProfile)
Assert-True -Condition (@($remainingReceipt.InstalledTools).Count -eq 4 -and $remainingReceipt.InstalledTools -cnotcontains 'Antigravity' -and $remainingVerification.Data.Passed -and [IO.File]::ReadAllText($upgradeConfig).Length -eq 0) -Message 'Antigravity-only uninstall damaged shared ownership or left its block.'
Assert-True -Condition ((Get-FileHash -LiteralPath $foreignConfig).Hash -eq $foreignHash) -Message 'Partial uninstall changed unrelated global rules.'
$cases.Add('PartialUninstallLeavesFourToolsAndSharedFilesValid')

$lastUninstall = Invoke-BoundTransaction -Name $uninstaller -Profile $singleProfile -Tool Antigravity -RemoveShared
$afterSingleText = Get-Content -Raw -LiteralPath $singleConfig -Encoding utf8
Assert-True -Condition ($afterSingleText -ceq $originalText -and [Convert]::ToHexString([IO.File]::ReadAllBytes($singleConfig)) -eq [Convert]::ToHexString([byte[]] ([Text.UTF8Encoding]::new($true).GetPreamble() + [Text.Encoding]::UTF8.GetBytes($originalText)))) -Message 'Uninstall removed existing user rules or retained the managed block.'
foreach ($sharedName in @('file-deletion-safety.md', 'Recycle-Bin-Only.ps1', 'file-deletion-safety-rules.install.json')) {
    Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $singleProfile ('.agents\' + $sharedName)))) -Message 'Last-tool uninstall retained a selected shared file.'
}
Assert-True -Condition (Test-Path -LiteralPath $lastUninstall.BackupRoot -PathType Container) -Message 'Removed shared files have no transaction backup.'
$cases.Add('LastToolUninstallPreservesUserRulesAndRecoveryBackup')

$linkedProfile = New-FixtureProfile
$outsideProfile = New-FixtureProfile
$outsideConfig = Join-Path $outsideProfile 'GEMINI.md'
[IO.File]::WriteAllText($outsideConfig, "# Outside synthetic rules`n", [Text.UTF8Encoding]::new($false))
$outsideHash = (Get-FileHash -LiteralPath $outsideConfig).Hash
New-Item -ItemType Junction -Path (Join-Path $linkedProfile '.gemini') -Target $outsideProfile | Out-Null
$linkedPreview = Invoke-PackageScript -Name $installer -Arguments @('-Mode', 'Preview', '-Tool', 'Antigravity', '-UserProfileRoot', $linkedProfile) -AllowFailure
Assert-True -Condition ($linkedPreview.ExitCode -ne 0 -and (Get-FileHash -LiteralPath $outsideConfig).Hash -eq $outsideHash) -Message 'A linked Antigravity path was followed or its target was changed.'
$cases.Add('LinkedAntigravityProfileIsRejectedWithoutChangingTarget')

[pscustomobject]@{ Passed = $true; Test = 'AntigravitySupport'; Cases = $cases.Count; CaseNames = @($cases) } | ConvertTo-Json -Depth 4 -Compress
