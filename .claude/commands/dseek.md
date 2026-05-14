---
description: Delegate a focused coding task to a fresh DeepSeek-backed Claude Code worker (start → send → stop).
---

You're about to delegate the following task to a DeepSeek worker:

```
$ARGUMENTS
```

Use the `dseek-*` CLI to spawn a one-shot worker and run the task. Steps:

1. **Pick a worker name** based on the task: `dseek-$(date +%s)` is fine for a one-shot, or something semantic like `dseek-fix-auth`.
2. **Start the worker** with the focused-coder system prompt and the current directory as workdir:
   ```bash
   dseek-start $NAME --workdir . --system lib/system-prompts/coder.md
   ```
   (If `lib/system-prompts/coder.md` doesn't exist in this repo, drop the `--system` flag.)
3. **Send the task**, naming the failing test(s) the worker should make green:
   ```bash
   dseek-send $NAME "$ARGUMENTS"
   ```
   The send call blocks until the worker emits its sentinel. The stdout is the worker's reply.
4. **Read the diff** with `git diff` (or `git status` if files were created). Verify the change is what was asked for and nothing extra.
5. **Stop the worker** — workers are cheap, don't keep them around:
   ```bash
   dseek-stop $NAME
   ```

If the worker's reply indicates it's blocked, re-prompt with the clarification. If it's gone in circles after 2 attempts, take over and edit yourself.

**Before delegating, sanity-check** that this task is a fit:
- Spec captured in failing tests? ✓
- ≤3 files of localized change? ✓
- No design judgment needed? ✓

If any answer is no, this should probably be the built-in `Agent` tool or a direct edit, not a dseek worker. See [CLAUDE.md](../../CLAUDE.md) for the full delegation guide.
