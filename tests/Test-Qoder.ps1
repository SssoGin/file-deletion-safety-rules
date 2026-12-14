[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
$packageRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$entry = Join-Path $packageRoot 'safety.ps1'
$root = New-TestRoot 'qoder' $FixtureParent
$profileRoot = New-TestProfile $root
$cases = [Collections.Generic.List[string]]::new()
$config = Join-Path $profileRoot '.qoder\AGENTS.md'
$cn = Join-Path $profileRoot '.qoder-cn\AGENTS.md'
$settings = Join-Path $profileRoot '.qoder\settings.json'
$projectRule = Join-Path $profileRoot '.qoder\rules\project.md'

function Invoke-IsolatedCommand {
    param([string] $Action, [string] $Tools, [string] $Expected, [int] $Code = 0, [hashtable] $Options = @{})
    $result = & $entry $Action -Tool $Tools -UserProfileRoot $profileRoot -Json @Options | ConvertFrom-Json -Depth 15
    if ($LASTEXITCODE -ne $Code -or $result.Status -cne $Expected) {
        throw "$Action failed. Expected $Expected ($Code), got $($result.Status) ($LASTEXITCODE)."
    }
    return $result
}
function Invoke-IsolatedChange {
    param([string] $Action, [string] $Tools)
    $preview = Invoke-IsolatedCommand $Action $Tools PREVIEW
    return Invoke-IsolatedCommand $Action $Tools APPLIED 0 @{ Apply = $preview.PlanSha256 }
}

$observed = Invoke-IsolatedCommand Status 'qoder' NOT_INSTALLED
Assert-True ($observed.Tools.Count -eq 1 -and $observed.Tools[0].Tool -ceq 'Qoder' -and
    $observed.Tools[0].Config -ceq $config -and [IO.Directory]::GetFileSystemEntries($profileRoot).Length -eq 0) 'Qoder status wrote a file or selected the wrong path.'
$cases.Add('InternationalDefaultPath')
[void] (Invoke-IsolatedCommand Install 'Qoder-CN' FAILED 1)
[void] (Invoke-IsolatedCommand Install 'QoderCN' FAILED 1)
Assert-True ([IO.Directory]::GetFileSystemEntries($profileRoot).Length -eq 0) 'An unsupported edition wrote files.'
$cases.Add('RejectCnClientNames')

$otherHashes = @{}
foreach ($other in @($cn, $settings, $projectRule)) {
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($other))
    [IO.File]::WriteAllText($other, '{}')
    $otherHashes[$other] = (Get-FileHash -LiteralPath $other).Hash
}
$original = "<!-- PERSONAL-AGENT-RULES:BEGIN -->`r`n原有规则`r`n<!-- PERSONAL-AGENT-RULES:END -->`r`n"
[IO.File]::WriteAllText($config, $original, [Text.UTF8Encoding]::new($true))
$before = (Get-FileHash -LiteralPath $config).Hash
$pre = Invoke-IsolatedCommand Install 'Qoder' PREVIEW
$adapter = @($pre.Plan.Operations | Where-Object Kind -eq 'Adapter')
Assert-True ($adapter.Count -eq 1 -and $adapter[0].Path -ceq $config -and $pre.ChangeCount -eq 4 -and
    -not ($pre | ConvertTo-Json -Depth 12).Contains('原有规则')) 'The single-client plan leaked rules or targeted the wrong edition.'
$cases.Add('PrivateTextStaysOutOfPlan')

$single = Invoke-BoundTransaction 'Install-FileDeletionSafetyRules.ps1' $profileRoot 'Qoder'
$status = Invoke-IsolatedCommand Status 'Qoder' HEALTHY
Assert-True ($single.PlanSha256 -eq $pre.PlanSha256 -and $status.Tools[0].PersonalRulesPresent -and
    ($status.InstalledTools -join ',') -ceq 'Qoder' -and $status.Tools[0].Block -ceq 'Exact') 'Legacy install and new command disagree.'
$cases.Add('LegacyEntryAndPersonalBlock')
$repeat = Invoke-IsolatedChange Install 'qOdEr'
$verify = Invoke-PackageScript 'Verify-FileDeletionSafetyRules.ps1' @('-Tool','Qoder','-UserProfileRoot',$profileRoot)
Assert-True ($verify.Data.Passed -and $repeat.ChangeCount -eq 0 -and $null -eq $repeat.BackupRoot) 'Qoder reinstall was not idempotent.'
$cases.Add('QoderOnlyVerifiesWithoutRewriting')
[void] (Invoke-BoundTransaction 'Uninstall-FileDeletionSafetyRules.ps1' $profileRoot 'Qoder' -RemoveShared)
Assert-True ((Get-FileHash -LiteralPath $config).Hash -eq $before) 'Uninstall changed adjacent text, BOM or CRLF.'
$cases.Add('PreservePersonalRulesByteForByte')

$previous = 'Codex,Claude,OpenCode,DeepSeekHarness,Antigravity'
[void] (Invoke-IsolatedChange Install $previous)
$five = Invoke-IsolatedCommand Status All HEALTHY
$beforeFive = @{}
foreach ($row in $five.Tools | Where-Object Tool -ne 'Qoder') {
    $beforeFive[$row.Config] = (Get-FileHash -LiteralPath $row.Config).Hash
}
$expanded = Invoke-IsolatedChange Install All
$verified = Invoke-IsolatedCommand Verify All VERIFIED
$installed = Get-Content -LiteralPath (Join-Path $profileRoot '.agents\file-deletion-safety-rules.install.json') -Raw | ConvertFrom-Json
Assert-True ($beforeFive.Count -eq 5 -and $expanded.ChangeCount -eq 2 -and $verified.Passed -and
    ($installed.InstalledTools -join ',') -ceq "$previous,Qoder") 'All did not expand five clients to six.'
$cases.Add('SixClientReceipt')
[void] (Invoke-IsolatedCommand Uninstall Qoder FAILED 1 @{ RemoveSharedFiles=$true })
$cases.Add('SharedFilesStillRequiredByFive')
$removal = Invoke-IsolatedCommand Uninstall Qoder PREVIEW
[IO.File]::AppendAllText($config, "`r`nA newer user instruction.`r`n")
[void] (Invoke-IsolatedCommand Uninstall Qoder PLAN_MISMATCH 2 @{ Apply=$removal.PlanSha256 })
$cases.Add('NewerUserTextInvalidatesPlan')
[void] (Invoke-IsolatedChange Uninstall Qoder)
$remaining = Invoke-IsolatedCommand Verify $previous VERIFIED
Assert-True ($remaining.Passed -and [IO.File]::ReadAllText($config).EndsWith("A newer user instruction.`r`n")) 'Partial uninstall lost another configuration.'
foreach ($path in $beforeFive.Keys) {
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -eq $beforeFive[$path]) 'One of the original five clients was edited.'
}
$cases.Add('PartialUninstallPreservesFiveAndUserSuffix')
foreach ($path in $otherHashes.Keys) {
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -eq $otherHashes[$path]) 'CN, settings or a project rule was modified.'
}
$cases.Add('UnrelatedConfigHashesUnchanged')

# Even an explicit user profile override must not write inside a CN tree.
$ordinaryHome = $profileRoot
foreach ($relative in @('.qoder-cn','AppData\Roaming\com.qodercn.app.stable\profile')) {
    $profileRoot = Join-Path $ordinaryHome $relative
    [void] [IO.Directory]::CreateDirectory($profileRoot)
    $blocked = Invoke-IsolatedCommand Install All FAILED 1
    Assert-True ($blocked.Message -like '*Qoder CN*' -and -not (Test-Path -LiteralPath (Join-Path $profileRoot '.agents'))) 'A CN profile overrode the edition boundary.'
}
$cases.Add('RefuseCnProfileRoots')

$profileRoot = New-TestProfile $root
$outside = New-TestProfile $root
[void] (New-Item -ItemType Junction -Path (Join-Path $profileRoot '.qoder') -Target $outside)
$rejected = Invoke-IsolatedCommand Install Qoder FAILED 1
Assert-True ($rejected.Message -like '*reparse point*' -and [IO.Directory]::GetFileSystemEntries($outside).Length -eq 0) 'Linked Qoder directory was accepted.'
$cases.Add('RefuseLinkedQoderProfile')

[pscustomobject]@{ Passed=$true; Test='QoderInternational'; Cases=$cases.Count; CaseNames=@($cases) } | ConvertTo-Json -Compress
