# orchestration-deepseek

Spawn cheap [DeepSeek](https://platform.deepseek.com)-backed Claude Code subagents from inside a parent Claude Code (Opus) session. The parent does the orchestration, the workers do the typing.

```
┌──────────────────────────┐         ┌────────────────────────────┐
│  Parent: Claude Code     │  spawns │  Worker: claude (DeepSeek) │
│  (Opus, you, the user)   │ ──────▶ │  --permission-mode auto    │
│  reads diff, plans next  │         │  runs in tmux / ConPTY      │
└──────────────────────────┘         └────────────────────────────┘
              │                                     ▲
              │ dseek-send NAME "make tests pass"   │ sentinel-bracketed reply
              └─────────────────────────────────────┘
```

Workers point `ANTHROPIC_BASE_URL` at `https://api.deepseek.com/anthropic` and use DeepSeek model IDs as the Opus/Sonnet/Haiku slots, so an existing Claude Code install becomes a DeepSeek client without code changes to Claude Code itself.

- **macOS / Linux**: bash + tmux. Each worker is a tmux window in session `dseek`.
- **Windows**: PowerShell + a small ConPTY helper exe. Each worker is a detached process tracked under `%LOCALAPPDATA%\dseek\workers\`.

## Install

### Prerequisites

| Platform        | Need                                                                 |
| --------------- | -------------------------------------------------------------------- |
| macOS / Linux   | `bash` (>=4), `tmux`, `claude` (Claude Code CLI)                     |
| Windows         | PowerShell 5.1 or 7+, `claude.cmd` (Claude Code CLI), `dseek-pty.exe` (build instructions below) |
| Both            | A DeepSeek API key (https://platform.deepseek.com)                   |

### Get the code

```bash
git clone https://github.com/BouncyBread/orchestration-deepseek.git
cd orchestration-deepseek
```

### Put `bin/` on `PATH`

**macOS / Linux** — add to `~/.zshrc` or `~/.bashrc`:

```bash
export PATH="$HOME/path/to/orchestration-deepseek/bin:$PATH"
```

Or symlink the four scripts:

```bash
ln -s "$PWD"/bin/dseek-* /usr/local/bin/
```

**Windows** — in PowerShell (one-time, persists):

```powershell
$repo = "C:\path\to\orchestration-deepseek\bin"
[Environment]::SetEnvironmentVariable("Path", "$([Environment]::GetEnvironmentVariable('Path','User'));$repo", "User")
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned    # if not already
```

### Set your DeepSeek key

```bash
# macOS / Linux — add to your shell rc
export DEEPSEEK_API_KEY="sk-…"
```

```powershell
# Windows — session only (recommended; never persist secrets via setx)
$env:DEEPSEEK_API_KEY = "sk-…"
```

⚠️ **Never commit your key.** The `.gitignore` blocks `.env*`, but the real defense is not putting the key in a file in the first place.

### Build `dseek-pty.exe` (Windows only)

The Windows scripts call `dseek-pty.exe`, a small C# helper that owns a Windows ConPTY (giving Claude Code a real TTY) and shuttles I/O over named pipes. Sources are in `bin/dseek-pty/`.

```powershell
cd bin\dseek-pty
dotnet publish -c Release -r win-x64 --self-contained=false -o ..
cd ..\..
.\bin\dseek-pty.exe --help    # smoke test
```

Requires the .NET 8 SDK (https://dotnet.microsoft.com/download). End users only need the .NET 8 runtime to *run* the exe.

The first time you run it, Windows SmartScreen will warn (it's unsigned). Click "More info → Run anyway", or `Unblock-File bin\dseek-pty.exe`.

## Usage

```bash
dseek-start coder-1 --workdir . --system lib/system-prompts/coder.md
dseek-send  coder-1 "Make tests/test_foo.bats pass. Don't edit the tests."
dseek-list                                              # name<TAB>cwd
dseek-stop  coder-1
```

PowerShell flags use `-Workdir` / `-System` / `-Timeout` instead of the `--`-prefixed bash flags; everything else is identical.

### Inside a parent Claude Code session

Drop the contents of [`CLAUDE.md`](./CLAUDE.md) into your project's CLAUDE.md (or `~/.claude/CLAUDE.md` for global) so the parent session knows when to delegate. Combined with `.claude/settings.json` (which pre-allows the `dseek-*` Bash invocations), the parent will reach for `dseek-send` automatically without permission prompts.

A `/dseek` slash command (`.claude/commands/dseek.md`) wraps the `start → send → stop` lifecycle into one call.

## How it works

`dseek-start` exports DeepSeek-pointing env vars and launches Claude Code:

```
ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic
ANTHROPIC_AUTH_TOKEN=$DEEPSEEK_API_KEY
ANTHROPIC_DEFAULT_OPUS_MODEL=deepseek-v4-pro
ANTHROPIC_DEFAULT_SONNET_MODEL=deepseek-v4-pro
ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek-v4-flash
CLAUDE_CODE_MAX_CONTEXT_TOKENS=1000000
```

Both DeepSeek V4 models have a **1,048,576-token** context window (confirmed by the API's
own over-length error). Claude Code doesn't recognise those model IDs, so without the last
line it assumes 200k and auto-compacts workers at a fifth of their real window. The env var
is only honoured for models whose resolved ID doesn't start with `claude-`, which both
DeepSeek IDs satisfy. It's set to a round 1,000,000 rather than the exact ceiling to leave
headroom — Claude Code estimates usage with Claude's tokenizer, not DeepSeek's, so a
zero-margin setting risks a hard 400 instead of a compact. Override with
`DSEEK_MAX_CONTEXT_TOKENS`.

`dseek-send` appends a per-invocation sentinel (`===DSEEK-DONE-{ts}-{pid}-{rand}===`) to the prompt, pastes both into the worker, then polls the worker's pane (tmux on bash; named pipe + ANSI-stripped transcript on Windows) for two occurrences of the sentinel — one in the prompt echo, one in the worker's reply. Output between them is the response.

`dseek-list` and `dseek-stop` are bookkeeping over tmux windows (bash) or `%LOCALAPPDATA%\dseek\workers\` registry directories (PowerShell).

## Testing

```bash
# bash suite (macOS/Linux). Uses an isolated tmux socket; doesn't disturb your real sessions.
bats tests/
```

```powershell
# Pester 5 suite (Windows). Bypasses dseek-pty.exe via $env:DSEEK_PTY_CMD hook.
Invoke-Pester tests\
```

Both suites use a fake `_echo_worker` (`.sh` / `.ps1`) so neither depends on a real Claude install or a network round-trip.

## Repo layout

```
bin/
  dseek-start, dseek-send, dseek-list, dseek-stop          bash + tmux (macOS/Linux)
  dseek-start.ps1, dseek-send.ps1, dseek-list.ps1, dseek-stop.ps1   PowerShell (Windows)
  dseek-pty/                                                C# ConPTY helper sources
  dseek-pty.exe                                             built helper (Windows users)
lib/
  system-prompts/coder.md                                   focused-coder system prompt
tests/
  test_dseek_*.bats, _echo_worker.sh, test_helper.bash      bats suite
  *.Tests.ps1, _echo_worker.ps1                             Pester suite
.claude/
  settings.json, commands/dseek.md                          orchestrator wiring
CLAUDE.md                                                   project guidance for Claude Code
```

## License

[MIT](./LICENSE)
