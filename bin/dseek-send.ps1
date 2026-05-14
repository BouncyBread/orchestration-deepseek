<#
.SYNOPSIS
    Send PROMPT to worker NAME, wait for the per-invocation sentinel, print response.

.DESCRIPTION
    Mirrors bash dseek-send. Pastes the prompt into the worker via the in-pipe,
    polls the worker's transcript log for the sentinel (twice — prompt echo + reply),
    then emits the slice between the two sentinels.

.PARAMETER Name
    Worker name (must be in %LOCALAPPDATA%\dseek\workers\).

.PARAMETER Prompt
    The prompt text to send.

.PARAMETER Timeout
    Total timeout in seconds. Default 300.
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)] [string] $Name,
    [Parameter(Position = 1)] [string] $Prompt,
    [int] $Timeout = 300
)

$ErrorActionPreference = 'Stop'

if (-not $Name -or -not $Prompt) {
    Write-Error "usage: dseek-send NAME PROMPT [-Timeout SEC]"
    exit 64
}

$idleLimit = 60

$workerDir = Join-Path (Join-Path $env:LOCALAPPDATA 'dseek\workers') $Name
if (-not (Test-Path -LiteralPath $workerDir -PathType Container)) {
    Write-Error "no worker named '$Name'"
    exit 1
}

$transcriptLog = Join-Path $workerDir 'transcript.log'
$pipeIn = "dseek-$Name-in"

if (-not (Test-Path -LiteralPath $transcriptLog)) {
    # Create empty so baseline read doesn't fail.
    New-Item -ItemType File -Path $transcriptLog -Force | Out-Null
}

# Per-invocation sentinel — appears in prompt echo (1st) and worker reply (2nd).
$runId = "{0}-{1}-{2}" -f ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()), $PID, (Get-Random)
$sentinel = "===DSEEK-DONE-$runId==="
$fullPrompt = "$Prompt`n`nWhen fully done with this task, output exactly this line on its own:`n$sentinel"

# Snapshot transcript size BEFORE sending — slice point for sentinel detection.
$baseline = (Get-Item -LiteralPath $transcriptLog).Length

# Connect to the worker's in-pipe and write the prompt + double Enter (mirroring bash belt-and-braces).
$client = $null
try {
    $client = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pipeIn, [System.IO.Pipes.PipeDirection]::Out)
    $client.Connect(5000)
    $sw = New-Object System.IO.StreamWriter($client, [System.Text.UTF8Encoding]::new($false))
    $sw.AutoFlush = $true
    $sw.Write($fullPrompt)
    $sw.Write("`r")
    Start-Sleep -Milliseconds 200
    $sw.Write("`r")
    $sw.Flush()
} catch {
    Write-Error "dseek-send: failed to write to worker '$Name': $($_.Exception.Message)"
    if ($client) { $client.Dispose() }
    exit 1
}
# Keep $sw / $client alive for the duration of the read loop so the worker doesn't EOF on us.

$ansi = [regex]::new("[\x1B\x9B][\[\]()#;?]*((?:[0-9]{1,4}(?:;[0-9]{0,4})*)?[0-9A-PRZcf-ntqry=><~])")

function Read-PostBaseline {
    param([long] $From)
    if (-not (Test-Path -LiteralPath $transcriptLog)) { return '' }
    try {
        $fs = [System.IO.File]::Open($transcriptLog, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            if ($From -gt $fs.Length) { return '' }
            [void] $fs.Seek($From, [System.IO.SeekOrigin]::Begin)
            $reader = New-Object System.IO.StreamReader($fs)
            return $reader.ReadToEnd()
        } finally { $fs.Dispose() }
    } catch { return '' }
}

function Slice-BetweenSentinels {
    param([string] $Raw)
    if (-not $Raw) { return '' }
    $clean = $ansi.Replace($Raw, '')
    $first = $clean.IndexOf($sentinel)
    if ($first -lt 0) { return '' }
    $second = $clean.IndexOf($sentinel, $first + $sentinel.Length)
    if ($second -lt 0) { return '' }
    $start = $first + $sentinel.Length
    $body = $clean.Substring($start, $second - $start)
    return $body.Trim("`r", "`n", " ")
}

$deadline = (Get-Date).AddSeconds($Timeout)
$lastHash = ''
$idleSince = Get-Date

try {
    while ($true) {
        $now = Get-Date
        if ($now -gt $deadline) {
            $raw = Read-PostBaseline -From $baseline
            $body = Slice-BetweenSentinels -Raw $raw
            if ($body) { Write-Output $body }
            Write-Error "dseek-send: timeout after ${Timeout}s without sentinel"
            exit 2
        }

        $raw = Read-PostBaseline -From $baseline
        if ($raw) {
            $clean = $ansi.Replace($raw, '')
            $count = ([regex]::Matches($clean, [regex]::Escape($sentinel))).Count
            if ($count -ge 2) {
                $body = Slice-BetweenSentinels -Raw $raw
                Write-Output $body
                exit 0
            }

            $sha = [System.Security.Cryptography.SHA1]::Create()
            try {
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($raw)
                $hash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
            } finally { $sha.Dispose() }

            if ($hash -eq $lastHash) {
                if (($now - $idleSince).TotalSeconds -ge $idleLimit) {
                    $body = Slice-BetweenSentinels -Raw $raw
                    if ($body) { Write-Output $body }
                    Write-Error "dseek-send: idle for ${idleLimit}s without sentinel"
                    exit 3
                }
            } else {
                $lastHash = $hash
                $idleSince = $now
            }
        }

        Start-Sleep -Milliseconds 500
    }
}
finally {
    if ($sw) { try { $sw.Dispose() } catch {} }
    if ($client) { try { $client.Dispose() } catch {} }
}
