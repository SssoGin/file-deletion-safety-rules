[CmdletBinding()]
param(
    [ValidateSet('Preview', 'Apply')]
    [string] $Mode = 'Preview',

    [string[]] $Tool = @('All'),

    [string] $UserProfileRoot = [Environment]::GetFolderPath('UserProfile'),

    [switch] $RemoveSharedFiles,

    [string] $ExpectedPlanSha256
)

# Backward-compatible JSON entry. Preview can never be upgraded by a stray hash.
if ($MyInvocation.InvocationName -eq '.') { return }
$options = @{ Action = 'Uninstall'; Tool = $Tool; UserProfileRoot = $UserProfileRoot; Json = $true }
if ($Mode -eq 'Apply') { $options.Apply = $ExpectedPlanSha256 }
$options.RemoveSharedFiles = $RemoveSharedFiles
& (Join-Path $PSScriptRoot '..\safety.ps1') @options
exit $LASTEXITCODE
