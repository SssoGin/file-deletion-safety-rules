[CmdletBinding()]
param(
    [string[]] $Tool = @('All'),

    [string] $UserProfileRoot = [Environment]::GetFolderPath('UserProfile')
)

# Backward-compatible JSON entry. Preview can never be upgraded by a stray hash.
if ($MyInvocation.InvocationName -eq '.') { return }
$options = @{ Action = 'Verify'; Tool = $Tool; UserProfileRoot = $UserProfileRoot; Json = $true }
& (Join-Path $PSScriptRoot '..\safety.ps1') @options
exit $LASTEXITCODE
