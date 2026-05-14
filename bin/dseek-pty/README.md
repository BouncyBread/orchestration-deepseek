# dseek-pty

ConPTY wrapper used by the PowerShell `dseek-*` scripts on Windows. PowerShell can't give a child process a real TTY by itself; this helper does, via the Win32 `CreatePseudoConsole` API.

## What it does

- Creates a Windows pseudo-console (200x50, fixed).
- Spawns the supplied command attached to that pseudo-console (so Claude Code sees a real TTY).
- Exposes two named pipes (`\\.\pipe\<pipe-in>` and `\\.\pipe\<pipe-out>`) for the parent PowerShell scripts to write input / read output.
- Mirrors all PTY output to a transcript log file as well, so `dseek-send` can do baseline-then-tail sentinel detection without racing the pipe reader.
- Exits when the child exits.

## Build

Requires the [.NET 8 SDK](https://dotnet.microsoft.com/download).

```powershell
cd bin\dseek-pty
dotnet publish -c Release -r win-x64 --self-contained=false -o ..
```

This produces `bin\dseek-pty.exe` (single file, ~1MB; needs the .NET 8 runtime on the user's box, not the SDK).

For a fully self-contained ~70MB exe (no .NET runtime needed):

```powershell
dotnet publish -c Release -r win-x64 --self-contained=true -p:PublishSingleFile=true -o ..
```

## Usage

```
dseek-pty.exe --name NAME --workdir DIR --pipe-in PIPE-NAME --pipe-out PIPE-NAME
              --log PATH [--pidfile PATH] [--env KEY=VAL ...] -- <command> [args...]
```

The PowerShell scripts call this — you shouldn't need to invoke it directly.

## Smoke test

```powershell
.\dseek-pty.exe --help     # prints usage, exits 0
```

## Notes

- **Unsigned binary**: Windows SmartScreen will warn on first run. `Unblock-File dseek-pty.exe` or "More info → Run anyway".
- **Tests bypass this exe** via `$env:DSEEK_PTY_CMD`, which the PowerShell scripts honor as an alternative spawner. See `tests/_echo_worker.ps1` for the test stand-in.
