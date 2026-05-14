<#
.SYNOPSIS
    Kill the DeepSeek worker named NAME and clean its registry directory.
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)] [string] $Name
)

$ErrorActionPreference = 'Stop'

if (-not $Name) {
    Write-Error "usage: dseek-stop NAME"
    exit 64
}

$workerDir = Join-Path (Join-Path $env:LOCALAPPDATA 'dseek\workers') $Name
if (-not (Test-Path -LiteralPath $workerDir -PathType Container)) {
    Write-Error "no worker named '$Name'"
    exit 1
}

$pidPath = Join-Path $workerDir 'pid'
if (Test-Path -LiteralPath $pidPath) {
    $workerPid = (Get-Content -LiteralPath $pidPath -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
    if ($workerPid) {
        $proc = Get-Process -Id $workerPid -ErrorAction SilentlyContinue
        if ($proc) {
            try { Stop-Process -Id $workerPid -Force -ErrorAction Stop } catch { }
            # PS 5.1 lacks Wait-Process -Timeout; do it manually.
            try { [void] $proc.WaitForExit(5000) } catch { }
        }
    }
}

Remove-Item -LiteralPath $workerDir -Recurse -Force -ErrorAction SilentlyContinue
exit 0
