<#
.SYNOPSIS
    Spawn a DeepSeek-backed Claude Code worker on Windows.

.DESCRIPTION
    Mirrors bash dseek-start. Launches dseek-pty.exe (a ConPTY wrapper) which in turn
    spawns Claude Code attached to a real pseudo-console. Worker state lives in
    %LOCALAPPDATA%\dseek\workers\<name>\.

.PARAMETER Name
    Worker name. Must not collide with an existing worker.

.PARAMETER Workdir
    Working directory for the Claude Code process. Defaults to current directory.

.PARAMETER System
    Path to a system prompt file appended via --append-system-prompt.

.EXAMPLE
    .\dseek-start.ps1 coder-1 -Workdir . -System ..\lib\system-prompts\coder.md
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
    [string] $Workdir,
    [string] $System
)

$ErrorActionPreference = 'Stop'

if (-not $env:DEEPSEEK_API_KEY) {
    Write-Error "DEEPSEEK_API_KEY not set"
    exit 1
}

if ($System -and -not (Test-Path -LiteralPath $System -PathType Leaf)) {
    Write-Error "system prompt file not readable: $System"
    exit 1
}

if (-not $Workdir) { $Workdir = (Get-Location).Path }
$Workdir = (Resolve-Path -LiteralPath $Workdir).Path

$rootDir = Join-Path $env:LOCALAPPDATA 'dseek\workers'
$workerDir = Join-Path $rootDir $Name

if (Test-Path -LiteralPath $workerDir) {
    $existingPidPath = Join-Path $workerDir 'pid'
    if (Test-Path -LiteralPath $existingPidPath) {
        $existingPid = Get-Content -LiteralPath $existingPidPath -ErrorAction SilentlyContinue
        if ($existingPid -and (Get-Process -Id $existingPid -ErrorAction SilentlyContinue)) {
            Write-Error "worker '$Name' already exists"
            exit 1
        }
    }
    Remove-Item -LiteralPath $workerDir -Recurse -Force -ErrorAction SilentlyContinue
}

New-Item -ItemType Directory -Path $workerDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $workerDir 'cwd') -Value $Workdir -NoNewline
Set-Content -LiteralPath (Join-Path $workerDir 'started_at') -Value ([DateTimeOffset]::UtcNow.ToString('o')) -NoNewline

$transcriptLog = Join-Path $workerDir 'transcript.log'
$pidFile = Join-Path $workerDir 'pid'
$pipeIn = "dseek-$Name-in"
$pipeOut = "dseek-$Name-out"

# Build the Claude Code command line. On Windows, claude ships as claude.cmd, so we
# go through cmd.exe /c to invoke the shim properly inside the pseudo-console.
$claudeArgs = @('/c', 'claude.cmd', '--permission-mode', 'auto')
if ($System) {
    $sysContent = Get-Content -LiteralPath $System -Raw
    $claudeArgs += @('--append-system-prompt', $sysContent)
}

# Both deepseek-v4-pro and deepseek-v4-flash have a 1M-token context window, but Claude
# Code doesn't recognise those model IDs and falls back to assuming 200k — so it
# auto-compacted workers at a fifth of their real window. CLAUDE_CODE_MAX_CONTEXT_TOKENS
# is only honoured for models whose resolved ID doesn't start with "claude-", which both
# DeepSeek IDs satisfy. Override with DSEEK_MAX_CONTEXT_TOKENS if the API ever changes.
$maxContextTokens = if ($env:DSEEK_MAX_CONTEXT_TOKENS) { $env:DSEEK_MAX_CONTEXT_TOKENS } else { '1000000' }

# Env overrides for the child Claude process.
$envArgs = @(
    '--env', 'ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic',
    '--env', "ANTHROPIC_AUTH_TOKEN=$($env:DEEPSEEK_API_KEY)",
    '--env', 'ANTHROPIC_DEFAULT_OPUS_MODEL=deepseek-v4-pro',
    '--env', 'ANTHROPIC_DEFAULT_SONNET_MODEL=deepseek-v4-pro',
    '--env', 'ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek-v4-flash',
    '--env', "CLAUDE_CODE_MAX_CONTEXT_TOKENS=$maxContextTokens",
    '--env', 'ANTHROPIC_API_KEY='   # blank out, mirroring `unset` in bash
)

# Test hook: bypass dseek-pty.exe entirely (tests set this to point at a stub spawner).
$ptySpawner = $env:DSEEK_PTY_CMD
if (-not $ptySpawner) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $ptySpawner = Join-Path $scriptDir 'dseek-pty.exe'
    if (-not (Test-Path -LiteralPath $ptySpawner)) {
        Write-Error "dseek-pty.exe not found next to this script. Build it: cd bin\dseek-pty; dotnet publish -c Release -r win-x64 --self-contained=false -o .."
        exit 1
    }
}

$ptyArgs = @(
    '--name', $Name,
    '--workdir', $Workdir,
    '--pipe-in', $pipeIn,
    '--pipe-out', $pipeOut,
    '--log', $transcriptLog,
    '--pidfile', $pidFile
) + $envArgs + @('--', 'cmd.exe') + $claudeArgs

$proc = Start-Process -FilePath $ptySpawner -ArgumentList $ptyArgs -WindowStyle Hidden -PassThru
# Belt-and-braces: dseek-pty also writes its own pid file, but Start-Process already gave us the PID.
if (-not (Test-Path -LiteralPath $pidFile)) {
    Set-Content -LiteralPath $pidFile -Value $proc.Id -NoNewline
}

# Wait up to 10s for the helper to register (pid file present + transcript started).
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline) {
    if ((Test-Path -LiteralPath $pidFile) -and (Test-Path -LiteralPath $transcriptLog)) { break }
    Start-Sleep -Milliseconds 200
}

# Auto-dismiss the workspace-trust prompt: poll the (ANSI-stripped) transcript for ~10s.
$ansi = [regex]::new("[\x1B\x9B][\[\]()#;?]*((?:[0-9]{1,4}(?:;[0-9]{0,4})*)?[0-9A-PRZcf-ntqry=><~])")
$trustDeadline = (Get-Date).AddSeconds(10)
$dismissed = $false
while ((Get-Date) -lt $trustDeadline -and -not $dismissed) {
    Start-Sleep -Milliseconds 500
    if (-not (Test-Path -LiteralPath $transcriptLog)) { continue }
    $raw = ''
    try { $raw = Get-Content -LiteralPath $transcriptLog -Raw -ErrorAction Stop } catch { continue }
    if (-not $raw) { continue }
    $clean = $ansi.Replace($raw, '')
    if ($clean -match 'trust this folder') {
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pipeIn, [System.IO.Pipes.PipeDirection]::Out)
            $client.Connect(2000)
            $sw = New-Object System.IO.StreamWriter($client)
            $sw.Write("`r")
            $sw.Flush()
            $sw.Dispose(); $client.Dispose()
            $dismissed = $true
        } catch {
            # Pipe not ready yet — try again next iteration.
        }
    } elseif ($clean -match '(│ > |Welcome to Claude Code)') {
        break
    }
}

Write-Output "started worker '$Name' (workdir: $Workdir)"
Write-Output "tail with: Get-Content '$transcriptLog' -Wait"
