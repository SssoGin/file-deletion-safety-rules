# Shared test process boundary. Keep every behavioral case off the real profile.
function Assert-True {
    param([Parameter(Mandatory)][bool] $Condition, [Parameter(Mandatory)][string] $Message)
    if (-not $Condition) { throw $Message }
}

function New-TestRoot {
    param([string] $Suite, [string] $Parent)

    if (-not $Parent) { $Parent = Join-Path $PSScriptRoot '..\.test-profile' }
    $root = [IO.Path]::GetFullPath((Join-Path $Parent $Suite))
    $cursor = [IO.Path]::GetPathRoot($root)
    foreach ($segment in $root.Substring($cursor.Length).Split('\')) {
        $cursor = [IO.Path]::Combine($cursor, $segment)
        if ((Test-Path -LiteralPath $cursor) -and
            ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to write fixtures through a link at $cursor"
        }
    }
    [void] [IO.Directory]::CreateDirectory($root)
    return $root
}

function New-TestProfile {
    param([Parameter(Mandatory)][string] $TestRoot)
    $directory = Join-Path $TestRoot ([guid]::NewGuid().ToString('N'))
    [void] [IO.Directory]::CreateDirectory($directory)
    return $directory
}

function Invoke-TestProcess {
    param([Diagnostics.ProcessStartInfo] $StartInfo, [string] $Label)
    $StartInfo.UseShellExecute = $false
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $StartInfo.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $process = [Diagnostics.Process]::Start($StartInfo)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        return [pscustomobject]@{
            Path = $Label
            ExitCode = $process.ExitCode
            Stdout = $stdout.GetAwaiter().GetResult().Trim()
            Stderr = $stderr.GetAwaiter().GetResult().Trim()
        }
    } finally {
        $process.Dispose()
    }
}

function Invoke-PowerShellFile {
    param([Parameter(Mandatory)][string] $LiteralPath, [string[]] $Arguments = @())

    $startInfo = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($argument in @('-NoProfile','-NonInteractive','-File',$LiteralPath) + $Arguments) {
        [void] $startInfo.ArgumentList.Add($argument)
    }
    return Invoke-TestProcess $startInfo $LiteralPath
}

function Convert-ResultJson {
    param([Parameter(Mandatory)] $ProcessResult)

    Assert-True (-not $ProcessResult.Stderr) "Unexpected stderr for $($ProcessResult.Path) $($ProcessResult.Stderr)"
    Assert-True (-not [string]::IsNullOrWhiteSpace($ProcessResult.Stdout)) "Missing JSON from $($ProcessResult.Path)"
    return $ProcessResult.Stdout | ConvertFrom-Json -Depth 30
}

function Invoke-PackageScript {
    param([string] $Name, [string[]] $Arguments, [switch] $AllowFailure)
    $result = Invoke-PowerShellFile (Join-Path $packageRoot ('scripts\' + $Name)) $Arguments
    $data = Convert-ResultJson $result
    if (-not $AllowFailure) { Assert-True ($result.ExitCode -eq 0) "$Name failed. $($result.Stdout)" }
    return [pscustomobject]@{ ExitCode = $result.ExitCode; Data = $data }
}

function Invoke-BoundTransaction {
    param([string] $Name, [string] $Profile, [string] $Tool, [switch] $RemoveShared)
    $baseArguments = @('-Tool', $Tool, '-UserProfileRoot', $Profile)
    if ($RemoveShared) { $baseArguments += '-RemoveSharedFiles' }
    $preview = Invoke-PackageScript $Name (@('-Mode', 'Preview') + $baseArguments)
    $applied = Invoke-PackageScript $Name (@('-Mode', 'Apply') + $baseArguments + @('-ExpectedPlanSha256', $preview.Data.PlanSha256))
    Assert-True ($applied.Data.Status -eq 'APPLIED') "$Name did not apply its bound plan."
    return $applied.Data
}
