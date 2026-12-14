# A receipt is evidence, never a source of writable paths. Its tool set must be
# reconstructed from the actual configs before installation or removal.
function New-ReceiptBytes {
    param($Manifest, [AllowEmptyCollection()][string[]] $InstalledTools)

    $receipt = [ordered]@{
        SchemaVersion = 2
        PackageName = $Manifest.name
        PackageVersion = $Manifest.version
        PolicySha256 = $Manifest.policy.sha256.ToUpperInvariant()
        HelperSha256 = $Manifest.helper.sha256.ToUpperInvariant()
        QuarantineSha256 = $Manifest.quarantine.sha256.ToUpperInvariant()
        InstalledTools = @((Get-ToolCatalog).Keys | Where-Object { $InstalledTools -ccontains $_ })
    }
    return ,([Text.Encoding]::UTF8.GetBytes(($receipt | ConvertTo-Json -Depth 8) + "`n"))
}

function Read-OwnershipReceipt {
    param($Snapshot, $Manifest)

    $shared = $Snapshot.Shared
    $receipt = ConvertFrom-StrictJson (Read-StrictText $shared.Receipt).Text 'installation receipt'
    $fields = @('SchemaVersion','PackageName','PackageVersion','PolicySha256','HelperSha256','InstalledTools')
    if ($receipt.SchemaVersion -eq 2) { $fields += 'QuarantineSha256' }
    Assert-ObjectKeys $receipt $fields 'Installation receipt'
    if ($receipt.SchemaVersion -isnot [long] -or $receipt.SchemaVersion -notin @(1,2) -or
        $receipt.PackageName -isnot [string] -or $receipt.PackageName -cne $Manifest.name -or
        -not (Test-PackageVersion $receipt.PackageVersion) -or $receipt.InstalledTools -isnot [array] -or
        -not (Test-Sha256 $receipt.PolicySha256) -or -not (Test-Sha256 $receipt.HelperSha256)) {
        throw 'The installation receipt has an invalid identity, tool list or hash.'
    }
    if ($receipt.PolicySha256 -ne $shared.Policy.State.Sha256 -or $receipt.HelperSha256 -ne $shared.Helper.State.Sha256) {
        throw 'The policy or helper no longer matches its ownership receipt.'
    }
    if ($receipt.SchemaVersion -eq 2) {
        if (-not (Test-Sha256 $receipt.QuarantineSha256) -or
            $receipt.QuarantineSha256 -ne $shared.Quarantine.State.Sha256) {
            throw 'The quarantine helper is missing or differs from its ownership receipt.'
        }
    } elseif ($shared.Quarantine.State.Exists -or [semver] $receipt.PackageVersion -ge [semver] '1.3.1') {
        throw 'A legacy receipt cannot own the quarantine helper or a current installation.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $receipt.InstalledTools) {
        if ($name -isnot [string] -or $Snapshot.InstalledTools -cnotcontains $name -or -not $seen.Add($name)) {
            throw 'The receipt contains a duplicate tool or a tool without an exact managed block.'
        }
    }
    if ($seen.Count -ne $Snapshot.InstalledTools.Count) {
        throw 'The installation receipt omits an installed tool.'
    }
    if ([semver] $receipt.PackageVersion -gt [semver] $Manifest.version) {
        throw 'The installed version is newer. Use its matching package.'
    }
    return $receipt
}

function Assert-UpgradeSources {
    param($Manifest, $Receipt, [bool] $HasLegacyBlocks)

    # Earlier releases used the same helper with different policy revisions.
    # A matching receipt alone cannot vouch for arbitrary replacement bytes.
    $version = $Receipt.PackageVersion
    if ($Receipt.SchemaVersion -eq 2) {
        # Keep the old receipt-only migration for pre-1.3.1 profiles whose
        # entire shared payload already matches this package.
        if (-not $HasLegacyBlocks -and [semver] $version -lt [semver] '1.3.1' -and
            $Receipt.PolicySha256 -eq $Manifest.policy.sha256 -and
            $Receipt.HelperSha256 -eq $Manifest.helper.sha256 -and
            $Receipt.QuarantineSha256 -eq $Manifest.quarantine.sha256) { return }
        # A previous schema-2 installation must match its released bytes exactly.
        if (-not $HasLegacyBlocks -and $version -ceq '1.3.1' -and
            $Receipt.PolicySha256 -eq '0F80E00AC0DD7C12342A4072E41B9348EC5CB017FCD36C926D66D7572918F6B2' -and
            $Receipt.HelperSha256 -eq 'D2B36FF23CB171CF288C46B9E2805FF2360D037F531031F8253C01F67CF8ABDA' -and
            $Receipt.QuarantineSha256 -eq '51D931E59E92C7EC6177C0A0DC825D51F0E0FF90349771E52746696AC02C6B73') { return }
        throw 'The installed three-file set is not a verified upgrade source.'
    }
    $previousHelper = '70A676487C3F08480EB4891D09CD85802FD81B06A1B80621D7720B24EAB9212A'
    $v101 = $version -ceq '1.0.1' -and $Receipt.HelperSha256 -eq $previousHelper -and
        $Receipt.PolicySha256 -eq '765BBB9CE9D77BC6B8101C2A6A879A5B877C4E62CA80685E468D4DC89FE5BDC0'
    if ($HasLegacyBlocks -and -not $v101) { throw 'The old managed block does not belong to this installation.' }
    if ($v101) { return }
    if ($version -ceq '1.3.0' -and
        $Receipt.PolicySha256 -eq '85C7D67381885D5C16266BADE8C8838FE9A078A0399C14417CAF7AB863A1DC17' -and
        $Receipt.HelperSha256 -eq 'ECA964A786F4E29239E74DC36675A7BC35BEBEBF684E9F285C5031EA724CAE02') { return }
    if ($version -cin @('1.1.0','1.2.0','1.2.1') -and $Receipt.HelperSha256 -eq $previousHelper -and
        $Receipt.PolicySha256 -eq '34F59F304AD4360F3A9E5413D09029DBE0B23C49DCB3824BCAC1EAAE20E3B6DF') { return }
    throw 'Unrecognized policy/helper pair for this version. Check the matching package and backup.'
}

function Get-ProfileOwnership {
    param($Snapshot, $Manifest)

    $shared = $Snapshot.Shared
    $count = @($shared.Values | Where-Object { $_.State.Exists }).Count
    $version = $null
    $issues = [Collections.Generic.List[string]]::new()
    foreach ($adapter in $Snapshot.Adapters) {
        if ($adapter.Kind -eq 'Conflict') {
            $issues.Add("$($adapter.Tool) $($adapter.Reason) at $($adapter.File.Path)")
        }
    }

    try {
        if ($count -eq 0) {
            if ($Snapshot.InstalledTools.Count -or $Snapshot.LegacyTools.Count) {
                throw 'A safety block exists without shared files or an ownership receipt.'
            }
            $status = 'NOT_INSTALLED'
        } elseif ($count -eq 2 -and $shared.Policy.State.Exists -and $shared.Helper.State.Exists) {
            $legacy = $Manifest.legacyReceiptlessInstallations[0]
            if ($shared.Policy.State.Sha256 -ne $legacy.policySha256 -or $shared.Helper.State.Sha256 -ne $legacy.helperSha256) {
                throw 'Receiptless shared files do not match an exact supported legacy installation.'
            }
            if (-not ($Snapshot.InstalledTools.Count -or $Snapshot.LegacyTools.Count)) {
                throw 'Receiptless legacy shared files have no exact package-managed or supported unmanaged tool block.'
            }
            $version = $legacy.version
            $status = 'LEGACY_MIGRATION'
        } elseif (-not ($shared.Policy.State.Exists -and $shared.Helper.State.Exists -and $shared.Receipt.State.Exists)) {
            throw 'Partial installation. Policy, helper and receipt must all exist together.'
        } else {
            $receipt = Read-OwnershipReceipt $Snapshot $Manifest
            $version = $receipt.PackageVersion
            if (@($Snapshot.Adapters | Where-Object { $_.Kind -eq 'LegacyUnmanaged' }).Count) {
                throw 'Unmanaged legacy blocks are only supported during a receiptless v1.0.0 migration.'
            }
            if ($version -cne $Manifest.version) {
                Assert-UpgradeSources $Manifest $receipt ([bool] $Snapshot.LegacyTools.Count)
                $status = 'UPGRADE_AVAILABLE'
            } elseif ($Snapshot.LegacyTools.Count -or $shared.Policy.State.Sha256 -ne $Manifest.policy.sha256 -or
                $shared.Helper.State.Sha256 -ne $Manifest.helper.sha256 -or
                $shared.Quarantine.State.Sha256 -ne $Manifest.quarantine.sha256) {
                throw 'The installed rules differ from the package with the same version.'
            } elseif ($shared.Receipt.State.Sha256 -ne (Get-Sha256Hex (New-ReceiptBytes $Manifest $Snapshot.InstalledTools))) {
                # A v1 installer could record the right set in insertion order. Only
                # a reviewed install may normalize a structurally valid receipt.
                $status = 'RECEIPT_NOT_CANONICAL'
            } elseif ($Snapshot.InstalledTools.Count -eq 0) {
                $status = 'SHARED_ONLY'
            } else {
                $status = 'HEALTHY'
            }
        }
    } catch {
        $issues.Add($_.Exception.Message)
    }
    if ($issues.Count) { $status = 'ATTENTION' }
    return [pscustomobject]@{ Status = $status; InstalledVersion = $version; Issues = @($issues) }
}
