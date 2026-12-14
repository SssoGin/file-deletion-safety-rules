# Config parsing has no write side effects. Only an exact block is removable.
# Keep the unmodified prefix and suffix private, including their original line endings.
function Test-UnmanagedHeading {
    param([string] $Text, [string[]] $Headings)
    foreach ($heading in $Headings) {
        if ([regex]::IsMatch($Text, '(?m)^' + [regex]::Escape($heading) + '[ \t]*\r?$')) { return $true }
    }
    return $false
}

function Get-LegacyBlockHash {
    param([string] $Block, [string] $PolicyTarget)

    # Authenticate the original adapter text independently of its absolute profile path.
    if (-not $Block.Contains($PolicyTarget) -or $Block.Contains('{{POLICY_PATH}}')) { return '' }
    $canonical = $Block.Replace("`r`n", "`n").Replace($PolicyTarget, '{{POLICY_PATH}}')
    return Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes($canonical))
}

function Read-AdapterState {
    param($File, [string] $Name, [string] $PolicyTarget, $Package)

    $manifest = $Package.Manifest
    $begin = $manifest.managedMarkers.begin
    $end = $manifest.managedMarkers.end
    $info = Read-StrictText $File
    $text = $info.Text
    $newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $kind = 'Absent'
    $reason = $null
    $start = -1
    $length = 0
    $beginCount = [regex]::Matches($text, [regex]::Escape($begin)).Count
    $endCount = [regex]::Matches($text, [regex]::Escape($end)).Count
    $expected = $Package.Templates[$Name].Replace('{{POLICY_PATH}}', $PolicyTarget)

    if ($beginCount -or $endCount) {
        $start = $text.IndexOf($begin, [StringComparison]::Ordinal)
        $last = $text.IndexOf($end, [StringComparison]::Ordinal)
        $length = $last + $end.Length - $start
        if ($beginCount -ne 1 -or $endCount -ne 1 -or $last -le $start) {
            $reason = 'InvalidMarkers'
        } elseif (($start -gt 0 -and $text[$start-1] -ne "`n") -or
            ($start + $length -lt $text.Length -and $text[$start + $length] -notin @("`r","`n"))) {
            $reason = 'InlineMarkers'
        } elseif (Test-UnmanagedHeading $text.Remove($start, $length) $manifest.unsupportedUnmanagedHeadings) {
            $reason = 'MixedRules'
        } else {
            $block = $text.Substring($start, $length)
            # Outside edits may use another newline style. Only compare the block itself.
            $newline = if ($block.Contains("`r`n")) { "`r`n" } else { "`n" }
            if ($block.Equals(($expected -replace '\r?\n', $newline), [StringComparison]::Ordinal)) {
                $kind = 'Exact'
            } elseif ($Name -in @('Codex','Claude','OpenCode') -and
                (Get-LegacyBlockHash $block $PolicyTarget) -eq '7CD286138094DAE3B3213C4AA2760F347B7FEFA5D14FE972DC54FDA5D4B67807') {
                # The exact managed template shipped in v1.0.0 and v1.0.1.
                $kind = 'LegacyManaged'
            } else {
                $reason = 'ModifiedBlock'
            }
        }
    } elseif (Test-UnmanagedHeading $text $manifest.unsupportedUnmanagedHeadings) {
        $found = [regex]::Matches($text, '(?ms)^## 0\.1 文件安全删除规则会话开关[ \t]*\r?\n.*?(?=^#{1,2}[ \t]+|\z)')
        $reason = 'UnmanagedRules'
        if ($found.Count -eq 1) {
            $block = $found[0].Value.TrimEnd([char[]]"`r`n")
            $start = $found[0].Index
            $length = $block.Length
            $legacyHash = $manifest.legacyReceiptlessInstallations[0].unmanagedAdapterSha256
            if ((Get-LegacyBlockHash $block $PolicyTarget) -eq $legacyHash -and
                -not (Test-UnmanagedHeading $text.Remove($start, $length) $manifest.unsupportedUnmanagedHeadings)) {
                $kind = 'LegacyUnmanaged'
                $reason = $null
            }
        }
    }

    # A refresh of the personal rules or MALTS must not replace our block
    # incidentally. Reject both appending to and editing inside another block.
    $prefix = if ($start -ge 0) { $text.Substring(0, $start) } else { $text }
    foreach ($owner in @('PERSONAL-AGENT-RULES','MALTS')) {
        $opens = [regex]::Matches($prefix, "<!-- $($owner):BEGIN\b").Count
        $closes = [regex]::Matches($prefix, "<!-- $($owner):END\b").Count
        if ($opens -gt $closes) { $reason = 'NestedManagedBlock' }
    }
    if ($reason) { $kind = 'Conflict' }
    return [pscustomobject]@{
        Tool = $Name
        PersonalRulesPresent = $text.Contains('<!-- PERSONAL-AGENT-RULES:BEGIN -->') -and $text.Contains('<!-- PERSONAL-AGENT-RULES:END -->')
        File = $File
        Kind = $kind
        Reason = $reason
        BeginCount = $beginCount
        EndCount = $endCount
        Info = $info
        Start = $start
        Length = $length
        Newline = $newline
        ExpectedBlock = $expected -replace '\r?\n', $newline
    }
}

function Get-DesiredAdapterBytes {
    param($Adapter, [ValidateSet('Install','Uninstall')][string] $Operation)

    $text = $Adapter.Info.Text
    $newline = $Adapter.Newline
    if ($Operation -eq 'Uninstall') {
        if ($Adapter.Kind -ne 'Exact') { throw 'Only an exact managed block can be removed.' }
        $prefix = $text.Substring(0, $Adapter.Start)
        $suffix = $text.Substring($Adapter.Start + $Adapter.Length)
        # Reverse our single separator only for a terminal, complete block. If
        # the user appended rules, keep the line boundary between both sections.
        if ($suffix -ceq $newline -and $prefix.EndsWith($newline, [StringComparison]::Ordinal)) {
            $prefix = $prefix.Substring(0, $prefix.Length - $newline.Length)
        }
        if ($suffix.StartsWith($newline, [StringComparison]::Ordinal)) {
            $suffix = $suffix.Substring($newline.Length)
        }
        $desired = $prefix + $suffix
    } elseif ($Adapter.Kind -eq 'Exact') {
        return ,$Adapter.File.Bytes
    } elseif ($Adapter.Kind -eq 'Absent') {
        $separator = if ($text.Length -gt 0) { $newline } else { '' }
        $desired = $text + $separator + $Adapter.ExpectedBlock + $newline
    } elseif ($Adapter.Kind -in @('LegacyManaged','LegacyUnmanaged')) {
        $desired = $text.Remove($Adapter.Start, $Adapter.Length).Insert($Adapter.Start, $Adapter.ExpectedBlock)
    } else {
        throw 'Cannot change a conflicting config.'
    }
    return ,(Convert-TextToBytes $desired $Adapter.Info.HasUtf8Bom)
}

function Read-ProfileSnapshot {
    param([string] $Root, $Package)

    $manifest = $Package.Manifest
    $shared = [ordered]@{}
    foreach ($kind in @('Policy','Helper','Quarantine','Receipt')) {
        $relative = $manifest.sharedInstallDirectory + '/' + $manifest.$kind.installedName
        $shared[$kind] = Read-FileSnapshot (Resolve-ChildPath $Root $relative $kind)
    }
    $adapters = @(foreach ($name in (Get-ToolCatalog).Keys) {
        $path = Resolve-ChildPath $Root $manifest.tools.$name.config "$name config"
        Read-AdapterState (Read-FileSnapshot $path) $name $shared.Policy.Path $Package
    })
    return [pscustomobject]@{
        Root = $Root
        Shared = $shared
        Adapters = $adapters
        InstalledTools = @($adapters | Where-Object { $_.Kind -in @('Exact','LegacyManaged') } | ForEach-Object { $_.Tool })
        LegacyTools = @($adapters | Where-Object { $_.Kind -like 'Legacy*' } | ForEach-Object { $_.Tool })
        Files = @($shared.Values) + @($adapters | ForEach-Object { $_.File })
    }
}
