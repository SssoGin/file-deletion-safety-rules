[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
. (Join-Path $PSScriptRoot '..\scripts\lib\Receipt.ps1')
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
$cases = [Collections.Generic.List[string]]::new()

# Exercise the published upgrade boundary without writing a real profile.
$released = @{
    SchemaVersion = 2
    PackageVersion = '1.3.1'
    PolicySha256 = '0F80E00AC0DD7C12342A4072E41B9348EC5CB017FCD36C926D66D7572918F6B2'
    HelperSha256 = 'D2B36FF23CB171CF288C46B9E2805FF2360D037F531031F8253C01F67CF8ABDA'
    QuarantineSha256 = '51D931E59E92C7EC6177C0A0DC825D51F0E0FF90349771E52746696AC02C6B73'
}
Assert-UpgradeSources $manifest $released $false
$cases.Add('AcceptReleasedThreeFileSet')

function Assert-UpgradeRefused {
    param([string] $Case, [hashtable] $Candidate, [bool] $Legacy = $false)
    $reason = ''
    try { Assert-UpgradeSources $manifest $Candidate $Legacy } catch { $reason = $_.Exception.Message }
    Assert-True ($reason -like '*not a verified upgrade source*') "$Case did not reject the mismatched source. $reason"
    $cases.Add($Case)
}

foreach ($field in @('PolicySha256','HelperSha256','QuarantineSha256')) {
    $changed = $released.Clone()
    $changed[$field] = '0' * 64
    Assert-UpgradeRefused "RejectChanged$field" $changed
}
Assert-UpgradeRefused 'RejectLegacyBlock' $released $true
$mixed = $released.Clone()
$mixed.HelperSha256 = $manifest.helper.sha256
Assert-UpgradeRefused 'RejectMixedVersions' $mixed
$mixed.PolicySha256 = $manifest.policy.sha256
$mixed.QuarantineSha256 = $manifest.quarantine.sha256
Assert-UpgradeRefused 'RejectMislabeledCurrentBytes' $mixed

[pscustomobject]@{ Passed = $true; Test = 'UpgradeSources'; Cases = $cases.Count; CaseNames = @($cases) } | ConvertTo-Json -Compress
