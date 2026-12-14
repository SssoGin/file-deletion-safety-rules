# The allow-list is independent of manifest.json. Its order is also the canonical
# order for command arguments, plan hashes, status output and InstalledTools.
function Get-ToolCatalog {
    return [ordered]@{
        Codex = @{ Config = '.codex/AGENTS.md'; Adapter = 'adapters/codex.md' }
        Claude = @{ Config = '.claude/CLAUDE.md'; Adapter = 'adapters/claude.md' }
        OpenCode = @{ Config = '.config/opencode/AGENTS.md'; Adapter = 'adapters/opencode.md' }
        DeepSeekHarness = @{ Config = '.dsh/AGENTS.md'; Adapter = 'adapters/deepseek-harness.md' }
        Antigravity = @{ Config = '.gemini/GEMINI.md'; Adapter = 'adapters/antigravity.md' }
        Qoder = @{ Config = '.qoder/AGENTS.md'; Adapter = 'adapters/qoder.md' }
    }
}

function Get-SelectedTools {
    param([string[]] $Requested)

    $names = @((Get-ToolCatalog).Keys)
    $known = [Collections.Generic.HashSet[string]]::new([string[]] $names, [StringComparer]::OrdinalIgnoreCase)
    $selected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($value in $Requested) {
        foreach ($part in $value.Split(',')) {
            $name = $part.Trim()
            if (-not $name.Equals('All', [StringComparison]::OrdinalIgnoreCase) -and -not $known.Contains($name)) {
                throw "Unknown tool '$name'. Choose All or one or more of $($names -join ', ')."
            }
            [void] $selected.Add($name)
        }
    }
    if ($selected.Count -eq 0) { throw 'Select at least one tool with -Tool.' }
    if ($selected.Contains('All')) {
        if ($selected.Count -ne 1) { throw 'Use All alone. Do not combine it with individual tools.' }
        return $names
    }
    return @($names | Where-Object { $selected.Contains($_) })
}

function Assert-UniqueJsonKeys {
    param([Text.Json.JsonElement] $Element)

    if ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $Element.EnumerateObject()) {
            if (-not $seen.Add($entry.Name)) { throw "Duplicate JSON property: $($entry.Name)" }
            Assert-UniqueJsonKeys $entry.Value
        }
    } elseif ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
        foreach ($entry in $Element.EnumerateArray()) { Assert-UniqueJsonKeys $entry }
    }
}

function ConvertFrom-StrictJson {
    param([string] $Text, [string] $Label)

    $document = $null
    try {
        $document = [Text.Json.JsonDocument]::Parse($Text)
        if ($document.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
            throw 'The root must be a JSON object.'
        }
        Assert-UniqueJsonKeys $document.RootElement
        return ConvertFrom-Json -InputObject $Text -Depth 20 -ErrorAction Stop
    } catch {
        throw "Invalid $Label JSON. $($_.Exception.Message)"
    } finally {
        if ($null -ne $document) { $document.Dispose() }
    }
}

function Assert-ObjectKeys {
    param($Object, [string[]] $Names, [string] $Label)

    $properties = @($Object.PSObject.Properties)
    if ($properties.Count -ne $Names.Count -or
        @($properties | Where-Object { $Names -cnotcontains $_.Name }).Count) {
        throw "$Label has missing or unsupported properties. Expected $($Names -join ', ')."
    }
}

function Test-PackageVersion {
    param($Value)
    return $Value -is [string] -and $Value -cmatch '\A[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z'
}

function Test-Sha256 {
    param($Value)
    return $Value -is [string] -and $Value -cmatch '\A[A-Fa-f0-9]{64}\z'
}

function Assert-ManifestContract {
    param($Manifest, [string[]] $Libraries)

    Assert-ObjectKeys $Manifest @('schemaVersion','name','version','displayName','platform','files',
        'sharedInstallDirectory','policy','helper','quarantine','unsupportedUnmanagedHeadings','legacyReceiptlessInstallations',
        'receipt','managedMarkers','tools') 'Manifest'
    foreach ($field in @($Manifest.name, $Manifest.platform, $Manifest.sharedInstallDirectory, $Manifest.policy.source,
        $Manifest.helper.source, $Manifest.policy.installedName, $Manifest.helper.installedName,
        $Manifest.quarantine.source, $Manifest.quarantine.installedName,
        $Manifest.receipt.installedName, $Manifest.managedMarkers.begin, $Manifest.managedMarkers.end)) {
        if ($field -isnot [string]) { throw 'Manifest identities, paths and markers must be strings.' }
    }
    if ($Manifest.schemaVersion -isnot [long] -or $Manifest.schemaVersion -ne 3 -or
        $Manifest.name -cne 'file-deletion-safety-rules' -or $Manifest.platform -cne 'windows' -or
        -not (Test-PackageVersion $Manifest.version)) {
        throw 'Package manifest identity is invalid.'
    }
    Assert-ObjectKeys $Manifest.policy @('source','installedName','sha256') 'Manifest policy'
    Assert-ObjectKeys $Manifest.helper @('source','installedName','sha256') 'Manifest helper'
    Assert-ObjectKeys $Manifest.quarantine @('source','installedName','sha256') 'Manifest quarantine'
    Assert-ObjectKeys $Manifest.receipt @('installedName') 'Manifest receipt'
    Assert-ObjectKeys $Manifest.managedMarkers @('begin','end') 'Manifest markers'
    if (-not [string]::Equals($Manifest.sharedInstallDirectory, '.agents', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.policy.source, 'policy/file-deletion-safety.md', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.policy.installedName, 'file-deletion-safety.md', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.helper.source, 'helpers/Recycle-Bin-Only.ps1', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.helper.installedName, 'Recycle-Bin-Only.ps1', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.quarantine.source, 'helpers/Quarantine.ps1', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.quarantine.installedName, 'Quarantine.ps1', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Manifest.receipt.installedName, 'file-deletion-safety-rules.install.json', [StringComparison]::Ordinal)) {
        throw 'Package manifest install paths are invalid.'
    }
    if ($Manifest.managedMarkers.begin -cne '<!-- FILE-DELETION-SAFETY-RULES:BEGIN -->' -or
        $Manifest.managedMarkers.end -cne '<!-- FILE-DELETION-SAFETY-RULES:END -->') {
        throw 'Package manifest managed markers are invalid.'
    }

    $catalog = Get-ToolCatalog
    Assert-ObjectKeys $Manifest.tools @($catalog.Keys) 'Manifest tools'
    $runtime = @('policy/file-deletion-safety.md','helpers/Recycle-Bin-Only.ps1','helpers/Quarantine.ps1','safety.ps1',
        'scripts/Install-FileDeletionSafetyRules.ps1','scripts/Uninstall-FileDeletionSafetyRules.ps1',
        'scripts/Verify-FileDeletionSafetyRules.ps1','scripts/Format-CleanupLocation.ps1') + $Libraries
    foreach ($name in $catalog.Keys) {
        $tool = $Manifest.tools.$name
        Assert-ObjectKeys $tool @('config','adapter') "Manifest tool $name"
        if ($tool.config -isnot [string] -or $tool.adapter -isnot [string] -or
            -not [string]::Equals($tool.config, $catalog[$name].Config, [StringComparison]::Ordinal) -or
            -not [string]::Equals($tool.adapter, $catalog[$name].Adapter, [StringComparison]::Ordinal)) {
            throw "Package manifest paths are invalid for tool: $name"
        }
        $runtime += $catalog[$name].Adapter
    }
    Assert-ObjectKeys $Manifest.files $runtime 'Manifest runtime files'
    foreach ($definition in @($Manifest.policy, $Manifest.helper, $Manifest.quarantine)) {
        if (-not (Test-Sha256 $definition.sha256) -or $definition.sha256 -ne $Manifest.files.($definition.source)) {
            throw 'Package manifest policy/helper hashes must match the runtime file set.'
        }
    }

    $headings = $Manifest.unsupportedUnmanagedHeadings
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($headings -isnot [array]) { throw 'Manifest unsupported headings must be an array.' }
    foreach ($heading in $headings) {
        if ($heading -isnot [string] -or [string]::IsNullOrWhiteSpace($heading) -or
            $heading -match '[\r\n]' -or -not $seen.Add($heading)) { throw 'Invalid or duplicate unmanaged heading.' }
    }
    foreach ($required in @('## 0.1 删除保护','## 0.1 文件安全删除规则会话开关','## 文件安全删除规则会话开关')) {
        if (-not $seen.Contains($required)) { throw 'A required unsupported unmanaged heading is missing.' }
    }

    # Only the known historical triple proves receiptless ownership. Unknown
    # triples cannot be added simply by editing the package manifest.
    $legacy = $Manifest.legacyReceiptlessInstallations
    if ($legacy -isnot [array] -or $legacy.Count -ne 1) { throw 'Expected exactly one legacy installation.' }
    Assert-ObjectKeys $legacy[0] @('version','policySha256','helperSha256','unmanagedAdapterSha256') 'Legacy installation'
    if ($legacy[0].version -isnot [string] -or $legacy[0].version -cne '1.0.0' -or
        -not (Test-Sha256 $legacy[0].policySha256) -or -not (Test-Sha256 $legacy[0].helperSha256) -or
        -not (Test-Sha256 $legacy[0].unmanagedAdapterSha256) -or
        $legacy[0].policySha256 -ne 'D477A246B6B25B2619E1CD2792CEAF1851450DC2FB79AB4F5FC288023FC99614' -or
        $legacy[0].helperSha256 -ne 'AF7E87EC8E5B6160E85A2E8EB069DF23D6A91B6BE81E8B434F36FCF516867128' -or
        $legacy[0].unmanagedAdapterSha256 -ne '318EEC7CE229B13BF02C669C6F80F09AA30313F969384AA5BFC4CA61B428F26B') {
        throw 'The exact supported v1.0.0 receiptless installation is missing.'
    }
}

function Read-SafetyPackage {
    param([string] $Root, [string[]] $Libraries, [string] $BootstrapHash)

    $manifestFile = Read-FileSnapshot (Resolve-ChildPath $Root 'manifest.json' 'manifest')
    if ($manifestFile.State.Sha256 -ne $BootstrapHash) { throw 'Manifest changed while loading the package.' }
    $manifest = ConvertFrom-StrictJson (Read-StrictText $manifestFile).Text 'manifest'
    Assert-ManifestContract $manifest $Libraries

    $files = @{}
    foreach ($entry in $manifest.files.PSObject.Properties) {
        $path = Resolve-ChildPath $Root $entry.Name 'runtime file'
        $file = Read-FileSnapshot $path
        if (-not (Test-Sha256 $entry.Value) -or $file.State.Sha256 -ne $entry.Value) {
            throw "Package file missing or hash mismatch: $($entry.Name)"
        }
        $files[$entry.Name] = $file
    }
    $policy = (Read-StrictText $files[$manifest.policy.source]).Text
    foreach ($spec in @($manifest.helper, $manifest.quarantine)) {
        if (-not $policy.Contains($files[$spec.source].State.Sha256)) {
            throw "The policy does not pin $($spec.source)."
        }
    }
    $templates = @{}
    foreach ($name in (Get-ToolCatalog).Keys) {
        $text = (Read-StrictText $files[$manifest.tools.$name.adapter]).Text.TrimEnd([char[]]"`r`n")
        if (-not $text.StartsWith($manifest.managedMarkers.begin, [StringComparison]::Ordinal) -or
            -not $text.EndsWith($manifest.managedMarkers.end, [StringComparison]::Ordinal) -or
            -not $text.Contains('{{POLICY_PATH}}')) { throw "Invalid adapter template for $name." }
        $templates[$name] = $text
    }
    return [pscustomobject]@{
        Manifest = $manifest
        ManifestHash = $manifestFile.State.Sha256
        Files = $files
        Templates = $templates
    }
}
