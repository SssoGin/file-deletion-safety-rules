# Rendering consumes only the public result. It never re-reads the profile.
function Format-SafetyOutput {
    param($Result, [string] $Language, [string] $EntryPath, [switch] $ToolSpecified)
    $zh = $Language -eq 'zh-CN'
    $status = $Result.Status
    if ($Result.PSObject.Properties['Message']) {
        "$status  $($Result.Message)"
        if ($status -in @('PLAN_REQUIRED','PLAN_MISMATCH') -and $zh) {
            '未写入文件。请重新预览，核对清单后使用该次预览的完整哈希。'
        }
        return
    }
    if ($Result.Mode -eq 'Status') {
        $descriptions = @{
            NOT_INSTALLED = '尚未安装'
            HEALTHY = '已安装，文件与回执一致'
            SHARED_ONLY = '仅保留共享文件'
            UPGRADE_AVAILABLE = '已安装较早版本，可预览升级'
            LEGACY_MIGRATION = '检测到可迁移的旧版'
            RECEIPT_NOT_CANONICAL = '回执格式或顺序需规范化，可预览重新安装'
            ATTENTION = '发现冲突，已阻止写入'
        }
        $labels = @{ Exact = '规则块匹配'; Absent = '未安装'; LegacyManaged = '旧版规则'; LegacyUnmanaged = '旧版规则'; Conflict = '冲突' }
        if ($zh) {
            "文件安全删除规则  当前用户  $($descriptions[$status])"
            "包版本 $($Result.PackageVersion)    用户目录 $($Result.UserProfileRoot)"
            if ($Result.InstalledVersion) { "已装版本 $($Result.InstalledVersion)" }
        } else {
            "File Deletion Safety Rules  $status"
            "Package $($Result.PackageVersion)    Profile $($Result.UserProfileRoot)"
            if ($Result.InstalledVersion) { "Installed $($Result.InstalledVersion)" }
        }
        ''
        foreach ($row in $Result.Tools) {
            $label = if ($zh) { $labels[$row.Block] } else { $row.Block }
            $personal = if (-not $row.PersonalRulesPresent) { '' } elseif ($zh) { '  · 个人规则' } else { '  + personal rules' }
            $display = if ($row.Tool -ne 'Qoder') { $row.Tool } elseif ($zh) { 'Qoder 国际版' } else { 'Qoder (Intl)' }
            '{0,-16} {1}{2}  {3}' -f $display, $label, $personal, $row.Config
        }
        ''
        foreach ($file in $Result.Shared) {
            $state = if ($file.Exists) { '+' } else { '-' }
            "$state $($file.Path)"
        }
        foreach ($issue in $Result.Issues) { "! $issue" }
        if ($Result.Issues.Count) {
            if ($zh) { '先核对冲突文件和备份。不会自动覆盖已有内容。' }
            else { 'Review the conflicting files and backups before making changes.' }
        } else {
            $requested = @($Result.Tools | ForEach-Object { $_.Tool })
            $installed = @($Result.InstalledTools + $Result.MigrationRequired | Select-Object -Unique)
            $scope = if ($ToolSpecified -or -not $installed.Count) { $requested } else { $installed }
            $missing = @($scope | Where-Object { $Result.InstalledTools -cnotcontains $_ })
            $outside = @($Result.MigrationRequired | Where-Object { $scope -cnotcontains $_ })
            if ($outside.Count) {
                if ($zh) { "升级还需要迁移旧版规则，请先核对  $($outside -join ', ')" }
                else { "Migration also requires review of  $($outside -join ', ')" }
                return
            }
            $suggested = $scope -join ','
            $action = if ($status -eq 'HEALTHY' -and -not $missing.Count) { 'Verify' } else { 'Install' }
            if ($zh) { '可用的只读命令' } else { 'Suggested read-only command' }
            Get-SafetyCommandLine $EntryPath $action $suggested $Result.UserProfileRoot
        }
        return
    }
    if ($Result.Mode -eq 'Verify') {
        $failed = @($Result.Checks | Where-Object { -not $_.Passed })
        $passed = $Result.Checks.Count - $failed.Count
        if ($zh) { "$status  通过 $passed / $($Result.Checks.Count) 项检查" }
        else { "$status  $passed / $($Result.Checks.Count) checks passed" }
        if (-not $Result.Passed) { "$($Result.InstallationStatus)  $($Result.UserProfileRoot)" }
        foreach ($check in $failed) { "! $($check.Check)  $($check.Detail.Path)" }
        foreach ($issue in $Result.Issues) { "! $issue" }
        return
    }

    $plan = $Result.Plan
    $tools = $plan.SelectedTools -join ','
    $names = @{
        Install = '安装'; Uninstall = '卸载'; Create = '新建'; Update = '更新'; Unchanged = '保持原样'
        RemoveManagedBlock = '移除规则块'; MoveToBackup = '移至备份'
    }
    if ($zh) {
        "$status  $($names[$plan.Operation])  $tools    计划变更 $($Result.ChangeCount) 项"
        "包版本 $($plan.PackageVersion)    备份父目录 $($plan.BackupParent)"
    } else {
        "$status  $($plan.Operation)  $tools    $($Result.ChangeCount) planned changes"
        "Package $($plan.PackageVersion)    Backup parent $($plan.BackupParent)"
    }
    foreach ($op in $plan.Operations) {
        $label = if ($zh) { $names[$op.Action] } else { $op.Action }
        "  $label  $($op.Path)"
    }
    if ($zh) { "计划完成后使用共享规则的工具  $($plan.InstalledToolsAfter -join ', ')" }
    else { "Clients after this plan  $($plan.InstalledToolsAfter -join ', ')" }

    if ($Result.Mode -eq 'Preview') {
        $blocks = @($plan.Operations | Where-Object {
            $_.ProposedManagedBlock -and $_.Action -ne 'Unchanged'
        } | ForEach-Object { $_.ProposedManagedBlock } | Select-Object -Unique)
        foreach ($block in $blocks) { ''; $block }
        ''
        "PlanSha256  $($Result.PlanSha256)"
        if ($Result.ChangeCount) {
            if ($zh) { '仅预览，未写入文件。确认以上范围后，可执行下一行。' }
            else { 'Preview only. Review the plan before running the next line.' }
            Get-SafetyCommandLine $EntryPath $plan.Operation $tools $plan.UserProfileRoot $plan.RemoveSharedFiles $Result.PlanSha256
        } elseif ($zh) { '没有变更，无需执行。' }
        else { 'No changes. No apply step needed.' }
    } else {
        if ($Result.BackupRoot) { "BackupRoot  $($Result.BackupRoot)" }
        if ($Result.OperationError) { "! $($Result.OperationError)" }
        foreach ($failure in $Result.RollbackFailures) { "! $failure" }
        if ($status -eq 'APPLIED' -and $plan.Operation -eq 'Install' -and $Result.ChangeCount) {
            if ($zh) { '写入已核对。请新开会话加载规则。' }
            else { 'Writes verified. Start a new conversation to load the rules.' }
        }
    }
}

function Get-SafetyCommandLine {
    param([string] $Entry, [string] $Action, [string] $Tools, [string] $Root, [bool] $RemoveShared = $false, [string] $Hash)
    # Literal PowerShell arguments, including paths with apostrophes and brackets.
    $command = if ([IO.Path]::GetDirectoryName($Entry) -eq $PWD.Path) { '.\safety.ps1' }
        else { "& '" + $Entry.Replace("'", "''") + "'" }
    if ($Tools -eq ((Get-ToolCatalog).Keys -join ',')) { $Tools = 'All' }
    $line = "$command $Action -Tool '$Tools'"
    if ($Root -cne [Environment]::GetFolderPath('UserProfile')) {
        $line += " -UserProfileRoot '" + $Root.Replace("'", "''") + "'"
    }
    if ($RemoveShared) { $line += ' -RemoveSharedFiles' }
    if ($Hash) { $line += " -Apply $Hash" }
    return $line
}
