#!/usr/bin/env bash
# Test-only stand-in for a real DeepSeek worker.
# Reads the pasted prompt line-by-line; when it sees the per-invocation sentinel,
# emits a marker line and then echoes the sentinel back. Stays alive so the
# orchestrator can capture the pane before tmux closes the window.
while IFS= read -r line; do
    if [[ "$line" == *"=DSEEK-DONE-"* ]]; then
        echo "echo-worker-marker"
        echo "$line"
        exec sleep 1000
    fi
done
