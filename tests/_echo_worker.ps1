<#
Test stand-in for dseek-pty.exe. Mirrors tests/_echo_worker.sh.

Takes the same CLI shape as dseek-pty.exe so the PowerShell scripts can swap
this in via $env:DSEEK_PTY_CMD. Writes a pid file, hosts the named in-pipe,
echoes received bytes into the transcript log (mimicking terminal echo of the
prompt paste), and when it detects "=DSEEK-DONE-" in the input it appends
"echo-worker-marker" + the sentinel to the transcript log so dseek-send
sees two sentinel occurrences.
#>

param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Args)

$ErrorActionPreference = 'Stop'

# Parse the same args dseek-pty.exe accepts; we ignore env / command.
$pipeIn = $null
$pipeOut = $null
$logPath = $null
$pidFile = $null
$i = 0
while ($i -lt $Args.Count) {
    switch ($Args[$i]) {
        '--pipe-in'  { $pipeIn  = $Args[$i + 1]; $i += 2; continue }
        '--pipe-out' { $pipeOut = $Args[$i + 1]; $i += 2; continue }
        '--log'      { $logPath = $Args[$i + 1]; $i += 2; continue }
        '--pidfile'  { $pidFile = $Args[$i + 1]; $i += 2; continue }
        '--' { $i = $Args.Count; break }
        default { $i += 1 }
    }
}

if (-not $pipeIn -or -not $logPath) {
    Write-Error "echo-worker: missing --pipe-in or --log"
    exit 64
}

if ($pidFile) {
    Set-Content -LiteralPath $pidFile -Value $PID -NoNewline
}

# Touch the log so baseline reads succeed.
New-Item -ItemType File -Path $logPath -Force | Out-Null

# Host the in-pipe; the out-pipe is created so callers don't fail to connect, but never written to.
$serverIn = New-Object System.IO.Pipes.NamedPipeServerStream($pipeIn, [System.IO.Pipes.PipeDirection]::In, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte, [System.IO.Pipes.PipeOptions]::Asynchronous)
$serverOut = $null
if ($pipeOut) {
    $serverOut = New-Object System.IO.Pipes.NamedPipeServerStream($pipeOut, [System.IO.Pipes.PipeDirection]::Out, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte, [System.IO.Pipes.PipeOptions]::Asynchronous)
}

try {
    $serverIn.WaitForConnection()

    $logStream = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    $buf = New-Object byte[] 4096
    $accum = ''

    while ($true) {
        $n = $serverIn.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }

        # Echo received bytes to the transcript (mimics the TTY echoing back the paste).
        $logStream.Write($buf, 0, $n)
        $logStream.Flush()

        $chunk = [System.Text.Encoding]::UTF8.GetString($buf, 0, $n)
        $accum += $chunk

        if ($accum -match '=DSEEK-DONE-([0-9A-Za-z\-]+)===') {
            $sentinel = "===DSEEK-DONE-$($Matches[1])==="
            $reply = "`necho-worker-marker`n$sentinel`n"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($reply)
            $logStream.Write($bytes, 0, $bytes.Length)
            $logStream.Flush()
            break
        }
    }

    $logStream.Dispose()
    # Stay alive so dseek-list / dseek-stop can act on a live PID.
    Start-Sleep -Seconds 1000
}
finally {
    try { $serverIn.Dispose() } catch {}
    if ($serverOut) { try { $serverOut.Dispose() } catch {} }
    if ($pidFile) { try { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue } catch {} }
}
