[CmdletBinding()]
param([string] $FixtureParent)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestSupport.ps1')

$testRoot = New-TestRoot 'workflow' $FixtureParent
$parent = New-TestProfile $testRoot
$entry = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\safety.ps1'))
$cases = [Collections.Generic.List[string]]::new()
$homePath = Join-Path $parent "资料 [01] O'Brien"
[void] [IO.Directory]::CreateDirectory($homePath)
function Invoke-CommandCheck {
    param([hashtable] $Options, [string] $Status, [int] $Exit = 0)
    $result = & $entry -UserProfileRoot $homePath -Json @Options | ConvertFrom-Json -Depth 16
    if ($LASTEXITCODE -ne $Exit -or $result.Status -cne $Status) {
        throw "Expected $Status ($Exit), received $LASTEXITCODE and $($result | ConvertTo-Json -Depth 14)."
    }
    return $result
}
function Invoke-PlanCheck {
    param([hashtable] $Options)
    $preview = Invoke-CommandCheck $Options 'PREVIEW'
    return Invoke-CommandCheck ($Options + @{ Apply = $preview.PlanSha256 }) 'APPLIED'
}

$initial = Invoke-CommandCheck @{} 'NOT_INSTALLED'
Assert-True ($initial.Tools.Count -eq 6 -and [IO.Directory]::GetFileSystemEntries($homePath).Length -eq 0) 'Status wrote to a new profile.'
$cases.Add('ReadOnlyDefault')
$focused = @(& $entry Status -Tool Antigravity -UserProfileRoot $homePath -Language zh-CN)
Assert-True ($LASTEXITCODE -eq 0 -and $focused[-1].Contains("Install -Tool 'Antigravity'")) 'Status suggested the wrong client on a new profile.'
$cases.Add('StatusKeepsRequestedClient')
[void] (Invoke-CommandCheck @{ Action='Install' } FAILED 1)
[void] (Invoke-CommandCheck @{ Action='Uninstall' } FAILED 1)
[void] (Invoke-CommandCheck @{ Action='Install'; Tool='Codex,All' } FAILED 1)
[void] (Invoke-CommandCheck @{ Action='Install'; Tool='Codex,' } FAILED 1)
[void] (Invoke-CommandCheck @{ Action='Status'; Apply='0' * 64 } FAILED 1)
[void] (Invoke-CommandCheck @{ Action='Install'; Tool='All'; RemoveSharedFiles=$true } FAILED 1)
Assert-True ([IO.Directory]::GetFileSystemEntries($homePath).Length -eq 0) 'Invalid options wrote files.'
$cases.Add('NoImplicitScopeChanges')

$one = @{ Action='Install'; Tool='antigravity' }
[void] (Invoke-CommandCheck ($one + @{ Apply='' }) PLAN_REQUIRED 2)
[void] (Invoke-CommandCheck ($one + @{ Apply='0' * 64 }) PLAN_MISMATCH 2)
$pretty = @(& $entry -UserProfileRoot $homePath @one -Language zh-CN)
Assert-True ($LASTEXITCODE -eq 0 -and $pretty[-1].Contains("O''Brien") -and $pretty[-1] -match '-Apply [0-9A-F]{64}$') 'The copyable preview line is unsafe.'
$tokens = $null
$errors = $null
[void] [Management.Automation.Language.Parser]::ParseInput($pretty[-1], [ref] $tokens, [ref] $errors)
Assert-True (-not $errors.Count -and [IO.Directory]::GetFileSystemEntries($homePath).Length -eq 0) 'A preview executed or produced a malformed command.'
$cases.Add('ExplicitHashAndQuotedPreview')

$gemini = Join-Path $homePath '.gemini\GEMINI.md'
[void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($gemini))
$personal = "<!-- PERSONAL-AGENT-RULES:BEGIN -->`r`nPersonal-only secret placeholder {{POLICY_PATH}}`r`n<!-- PERSONAL-AGENT-RULES:END -->`r`n`r`n`r`n"
[IO.File]::WriteAllText($gemini, $personal, [Text.UTF8Encoding]::new($true))
$before = (Get-FileHash -LiteralPath $gemini).Hash
$first = Invoke-PlanCheck $one
Assert-True (-not (($first | ConvertTo-Json -Depth 16).Contains('Personal-only secret'))) 'Plan disclosed personal content.'
$cases.Add('NoPrivateConfigText')
$more = @{ Action='Install'; Tool='claude,CoDeX,Codex' }
$preview = Invoke-CommandCheck $more PREVIEW
$otherPreview = Invoke-CommandCheck @{ Action='install'; Tool=@('codex','Claude') } PREVIEW
Assert-True ($preview.PlanSha256 -ceq $otherPreview.PlanSha256 -and ($preview.Plan.SelectedTools -join ',') -ceq 'Codex,Claude') 'Equivalent tool inputs are unstable.'
$cases.Add('CanonicalSelection')
$native = Invoke-PowerShellFile $entry @('Install','-Tool','Claude,Codex','-Json','-UserProfileRoot',$homePath)
Assert-True ($native.ExitCode -eq 0 -and (Convert-ResultJson $native).PlanSha256 -ceq $preview.PlanSha256) 'Native argument parsing changed the plan.'
$cases.Add('NativeCommaSelection')

[IO.File]::AppendAllText($gemini, "outside`r`n", [Text.UTF8Encoding]::new($false))
[void] (Invoke-CommandCheck ($more + @{ Apply=$preview.PlanSha256 }) PLAN_MISMATCH 2)
Assert-True (-not (Test-Path -LiteralPath (Join-Path $homePath '.codex\AGENTS.md'))) 'The stale expansion plan wrote a config.'
$cases.Add('UnselectedDependencyDrift')
[void] (Invoke-PlanCheck $more)
$state = Invoke-CommandCheck @{} HEALTHY
$verification = Invoke-CommandCheck @{ Action='Verify'; Tool='Antigravity,Codex,Claude' } VERIFIED
Assert-True ($verification.Passed -and ($state.InstalledTools -join ',') -ceq 'Codex,Claude,Antigravity' -and $state.Tools[4].PersonalRulesPresent) 'Reverse order installation is inconsistent.'
$cases.Add('ReverseOrderThenVerify')
$existingClient = @(& $entry Status -Tool Antigravity -UserProfileRoot $homePath -Language en)
$missingClient = @(& $entry Status -Tool OpenCode -UserProfileRoot $homePath -Language en)
Assert-True ($existingClient[-1].Contains("Verify -Tool 'Antigravity'") -and $missingClient[-1].Contains("Install -Tool 'OpenCode'")) 'Status confused the selected client with the whole profile.'
$cases.Add('StatusDistinguishesInstalledAndMissing')
$repeat = Invoke-PlanCheck $more
Assert-True ($null -eq $repeat.BackupRoot -and $repeat.ChangeCount -eq 0) 'No-op apply created another backup.'
$cases.Add('NoChangeNoBackup')

$receiptPath = Join-Path $homePath '.agents\file-deletion-safety-rules.install.json'
$receipt = Get-Content -Raw -LiteralPath $receiptPath | ConvertFrom-Json
$receipt.InstalledTools = @('Antigravity','Claude','Codex')
[IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json) + "`n")
[void] (Invoke-CommandCheck @{} RECEIPT_NOT_CANONICAL)
[void] (Invoke-CommandCheck @{ Action='Verify'; Tool='Codex' } FAILED 1)
$repair = Invoke-PlanCheck $more
Assert-True ($repair.ChangeCount -eq 1 -and $repair.Plan.Operations[-1].Kind -eq 'Receipt') 'Normalization changed client rules.'
$cases.Add('ReviewedReceiptNormalization')
[void] (Invoke-PlanCheck @{ Action='Uninstall'; Tool='All'; RemoveSharedFiles=$true })
[void] (Invoke-CommandCheck @{} NOT_INSTALLED)
$actual = [IO.File]::ReadAllText($gemini)
Assert-True ($actual.StartsWith($personal) -and $actual.EndsWith("outside`r`n") -and -not $actual.Contains('FILE-DELETION-SAFETY-RULES')) 'Uninstall did not preserve adjacent user content.'
$cases.Add('PersonalBlockAndSuffixSurviveUninstall')

# Round-trip existing empty, whitespace-only, no-final-LF, BOM and mixed-EOL files.
$variants = @('',"   `n`n",'no terminal newline',"a`n`r`n",$personal,"# Qoder user rules`n")
$hashes = @{}
for ($i = 0; $i -lt $initial.Tools.Count; $i++) {
    $file = $initial.Tools[$i].Config
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file, $variants[$i], [Text.UTF8Encoding]::new($i -ge 3))
    $hashes[$file] = (Get-FileHash -LiteralPath $file).Hash
}
[void] (Invoke-PlanCheck @{ Action='Install'; Tool='All' })
[void] (Invoke-PlanCheck @{ Action='Uninstall'; Tool='All' })
[void] (Invoke-CommandCheck @{} SHARED_ONLY)
foreach ($file in $hashes.Keys) {
    Assert-True ((Get-FileHash -LiteralPath $file).Hash -eq $hashes[$file]) "User config changed on round trip at $file"
}
Assert-True ((Get-FileHash -LiteralPath $gemini).Hash -eq $before) 'The original BOM and trailing newlines changed.'
$cases.Add('ExactRoundTripAllClients')

[IO.File]::WriteAllText($gemini, '<!-- PERSONAL-AGENT-RULES:BEGIN -->')
[void] (Invoke-CommandCheck $one FAILED 1)
$issue = Invoke-CommandCheck @{} ATTENTION 1
Assert-True ($issue.Tools[4].Reason -eq 'NestedManagedBlock') 'A nested block could be introduced.'
$cases.Add('PersonalBlockNestingRefused')
[IO.File]::WriteAllText($gemini, ('x' * 23000))
$tooLarge = Invoke-CommandCheck @{ Action='Install'; Tool='All' } FAILED 1
Assert-True ($tooLarge.Message -like '*24000*' -and (Get-Item -LiteralPath $gemini).Length -eq 23000) 'Oversized Antigravity file was accepted or truncated.'
$cases.Add('CombinedAntigravityByteLimit')
[IO.File]::WriteAllBytes($gemini, [byte[]]@(0xC0,0x81))
[void] (Invoke-CommandCheck $one FAILED 1)
$cases.Add('InvalidUtf8Refused')

[pscustomobject]@{ Passed=$true; Test='SafetyWorkflow'; Cases=$cases.Count; CaseNames=@($cases) } | ConvertTo-Json -Compress
