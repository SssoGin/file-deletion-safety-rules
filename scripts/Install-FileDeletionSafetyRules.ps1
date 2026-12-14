[CmdletBinding()]
param(
    [ValidateSet('Preview', 'Apply')]
    [string] $Mode = 'Preview',

    [string[]] $Tool = @('All'),

    [string] $UserProfileRoot = [Environment]::GetFolderPath('UserProfile'),

    [string] $ExpectedPlanSha256
)

# Backward-compatible JSON entry. Preview can never be upgraded by a stray hash.
if ($MyInvocation.InvocationName -eq '.') { return }
$options = @{ Action = 'Install'; Tool = $Tool; UserProfileRoot = $UserProfileRoot; Json = $true }
if ($Mode -eq 'Apply') { $options.Apply = $ExpectedPlanSha256 }
& (Join-Path $PSScriptRoot '..\safety.ps1') @options
exit $LASTEXITCODE
