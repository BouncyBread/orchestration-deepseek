<#
.SYNOPSIS
    List active DeepSeek workers. TSV: name<TAB>cwd
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$rootDir = Join-Path $env:LOCALAPPDATA 'dseek\workers'
if (-not (Test-Path -LiteralPath $rootDir -PathType Container)) {
    exit 0
}

Get-ChildItem -LiteralPath $rootDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $dir = $_
    $pidPath = Join-Path $dir.FullName 'pid'
    $cwdPath = Join-Path $dir.FullName 'cwd'
    if (-not (Test-Path -LiteralPath $pidPath) -or -not (Test-Path -LiteralPath $cwdPath)) {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        return
    }
    $workerPid = (Get-Content -LiteralPath $pidPath -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
    if (-not $workerPid) { return }
    $proc = Get-Process -Id $workerPid -ErrorAction SilentlyContinue
    if (-not $proc) {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        return
    }
    $cwd = Get-Content -LiteralPath $cwdPath -Raw -ErrorAction SilentlyContinue
    if ($cwd) { $cwd = $cwd.TrimEnd("`r", "`n") }
    Write-Output ("{0}`t{1}" -f $dir.Name, $cwd)
}

exit 0
