# CLAUDE.md — orchestrator guidance for this repo

This file is loaded automatically by Claude Code when it opens this repo. It tells the parent (orchestrator) Claude session how to use the `dseek-*` CLI to delegate focused coding work to cheaper DeepSeek-API-backed Claude Code workers.

## What this repo is

A small CLI for spawning Claude Code subagents that talk to DeepSeek's Anthropic-compatible API instead of Anthropic's. The parent session (you, usually Opus) keeps the orchestration context; the workers do narrow coding work against failing tests, and you read the diff after.

- `bin/dseek-{start,send,list,stop}` — bash + tmux implementation (macOS/Linux).
- `bin/dseek-{start,send,list,stop}.ps1` — PowerShell implementation (Windows; uses `bin/dseek-pty.exe` for ConPTY).
- `lib/system-prompts/coder.md` — the system prompt every worker is launched with.
- `tests/` — bats suite (bash) and Pester suite (PowerShell).

## Required environment

`DEEPSEEK_API_KEY` must be set in the parent shell before running any `dseek-*` command. Get one at https://platform.deepseek.com.

**Hard rule: never commit the key.** Specifically:

- Never write `DEEPSEEK_API_KEY=sk-…` into any file in this repo.
- Never paste the key into a system prompt, test fixture, README example, or commit message.
- The `.gitignore` already blocks `.env*`, but that is belt-and-braces — the primary defense is you not putting it in a file.
- If you see a key (`sk-…` pattern) in a `git diff`, abort the commit and fix it first.

## When to delegate to a dseek worker

Reach for `dseek-send` instead of the built-in `Agent` tool when **all** of these are true:

- The spec is captured in failing tests (bats, Pester, jest, pytest, etc.) — the worker can run them and know when it's done.
- The change is localized: ≤3 files, single function or small feature.
- No design judgment is needed — the "what" is settled, only the "how" remains.
- The worker doesn't need to make product decisions or weigh trade-offs.

Use the built-in `Agent` tool (Explore / Plan / general-purpose) instead when:

- You're researching the codebase or synthesizing a plan.
- The change spans many files or unfamiliar areas.
- The work requires judgment about API design, naming, UX, or architecture.

Just do it yourself (no delegation) when:

- It's a single-line edit or trivial rename.
- You already have the code change in your head — delegating costs more than typing.

## How to delegate

```bash
# 1. Spawn a worker with the focused-coder system prompt
dseek-start coder-1 --workdir . --system lib/system-prompts/coder.md

# 2. Send it a task. The prompt should name the failing test(s).
dseek-send coder-1 "Make tests/test_foo.bats pass. Don't edit the tests themselves."

# 3. When done, stop the worker. Workers are cheap to spin up — don't keep them around.
dseek-stop coder-1
```

`dseek-send` blocks until the worker emits its sentinel (or hits the idle/timeout limits). Its stdout is the worker's response — use that directly.

For one-shot delegations, the `/dseek` slash command wraps `start → send → stop` into one call: `/dseek make tests/test_foo.bats pass`.

## Reviewing worker output

After `dseek-send` returns, **always** review the diff with `git diff` (or `git status` if files were created). The worker has been told not to add comments, refactors, or speculative changes — but verify. If something is off, you have three options:

1. Re-prompt the same worker with a correction (`dseek-send coder-1 "..."`).
2. Stop it and start fresh.
3. Edit yourself.

Don't accumulate fix-ups by re-prompting indefinitely; if the worker is going in circles after 2 attempts, take over.

## Project conventions

- **Bash scripts use `set -euo pipefail`** (or `set -eu` where unbound vars are intentional, like `dseek-send`). Follow this pattern.
- **No unused vars in PowerShell** — PSScriptAnalyzer-clean.
- **Tests are the spec.** When fixing a bug, write a failing test first and let the worker make it pass.
- **No emojis in code or commits** unless explicitly requested.

## When NOT to use this repo

This repo is for delegating coding work to a cheaper model from inside Claude Code. It is not:

- A general-purpose DeepSeek client (use the official SDK).
- A multi-agent framework (no message-passing, no shared scratchpad — each worker is isolated).
- A way to run Claude Code headlessly (use `claude -p` for that).
