<#
Shared helpers for Pester suites. Mirrors tests/test_helper.bash.

Tests dot-source this file inside their BeforeAll block:
    . $PSScriptRoot/test_helper.ps1
#>

$script:TestsDir = $PSScriptRoot
$script:RepoRoot = (Resolve-Path (Join-Path $TestsDir '..')).Path
$script:BinDir   = Join-Path $RepoRoot 'bin'

function Initialize-DseekTestEnv {
    <#
    Per-test isolation: redirect %LOCALAPPDATA% to a temp dir so worker registry
    operations don't touch real user state. Returns the temp dir path so the
    test can clean it up.
    #>
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("dseek-test-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $env:LOCALAPPDATA = $tmp

    # Force the PowerShell scripts to use the in-tree _echo_worker.ps1 instead of dseek-pty.exe.
    $script:EchoWorker = Join-Path $TestsDir '_echo_worker.ps1'
    $env:DSEEK_PTY_CMD = 'pwsh'   # the wrapper below adds the -File arg

    return $tmp
}

function Reset-DseekTestEnv {
    param([string] $TempDir)
    # Clean any stray worker processes the test spawned.
    if (Test-Path -LiteralPath (Join-Path $TempDir 'dseek\workers')) {
        Get-ChildItem -LiteralPath (Join-Path $TempDir 'dseek\workers') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $pidPath = Join-Path $_.FullName 'pid'
            if (Test-Path -LiteralPath $pidPath) {
                $workerPid = (Get-Content -LiteralPath $pidPath -ErrorAction SilentlyContinue).Trim()
                if ($workerPid) { try { Stop-Process -Id $workerPid -Force -ErrorAction SilentlyContinue } catch {} }
            }
        }
    }
    if (Test-Path -LiteralPath $TempDir) {
        Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $env:LOCALAPPDATA = $null
    $env:DSEEK_PTY_CMD = $null
}

function Start-Placeholder {
    <#
    Mirrors bash start_placeholder: create a worker registry directory pointing at
    a long-running process so dseek-list / dseek-stop have something real to find.
    Doesn't boot Claude or even a pipe server.
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [string] $Workdir
    )
    if (-not $Workdir) { $Workdir = (Get-Location).Path }
    $Workdir = (Resolve-Path -LiteralPath $Workdir).Path

    $workerDir = Join-Path $env:LOCALAPPDATA "dseek\workers\$Name"
    New-Item -ItemType Directory -Path $workerDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $workerDir 'cwd') -Value $Workdir -NoNewline

    $proc = Start-Process -FilePath 'pwsh' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 1000') -WindowStyle Hidden -PassThru
    Set-Content -LiteralPath (Join-Path $workerDir 'pid') -Value $proc.Id -NoNewline
    return $proc.Id
}

function Start-EchoWorker {
    <#
    Mirrors bash start_echo_worker: full setup so dseek-send can talk to a fake worker.
    Spawns _echo_worker.ps1 with the pipes and log dseek-send.ps1 expects.
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [string] $Workdir
    )
    if (-not $Workdir) { $Workdir = (Get-Location).Path }
    $Workdir = (Resolve-Path -LiteralPath $Workdir).Path

    $workerDir = Join-Path $env:LOCALAPPDATA "dseek\workers\$Name"
    New-Item -ItemType Directory -Path $workerDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $workerDir 'cwd') -Value $Workdir -NoNewline

    $log = Join-Path $workerDir 'transcript.log'
    $pidFile = Join-Path $workerDir 'pid'
    $pipeIn = "dseek-$Name-in"
    $pipeOut = "dseek-$Name-out"

    $proc = Start-Process -FilePath 'pwsh' `
        -ArgumentList @('-NoProfile', '-File', $script:EchoWorker,
            '--pipe-in', $pipeIn, '--pipe-out', $pipeOut,
            '--log', $log, '--pidfile', $pidFile) `
        -WindowStyle Hidden -PassThru

    # Wait briefly for the pipe to come up.
    $deadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $deadline -and -not (Test-Path -LiteralPath $pidFile)) {
        Start-Sleep -Milliseconds 100
    }
    return $proc.Id
}
