#!/usr/bin/env bash
# Shared helpers for dseek bats tests.

# Resolve repo root (one level up from tests/).
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
BIN_DIR="$REPO_ROOT/bin"

export PATH="$BIN_DIR:$PATH"

# Use an isolated tmux socket per test run so we don't disturb the user's real sessions.
export TMUX_TMPDIR="$(mktemp -d)"

# Friendly name we use throughout
export DSEEK_TEST_SESSION="dseek"

# Tear down any leftover dseek session on the isolated socket.
dseek_reset() {
    tmux kill-server 2>/dev/null || true
}

# Start a placeholder tmux window in the dseek session running `sleep 1000`,
# so dseek-list / dseek-stop have something real to find without booting claude.
# Usage: start_placeholder NAME [WORKDIR]
start_placeholder() {
    local name="$1"
    local workdir="${2:-$PWD}"
    workdir="$(cd "$workdir" && pwd -P)"
    if tmux has-session -t "$DSEEK_TEST_SESSION" 2>/dev/null; then
        tmux new-window -t "$DSEEK_TEST_SESSION" -n "$name" -c "$workdir" "sleep 1000"
    else
        tmux new-session -d -s "$DSEEK_TEST_SESSION" -n "$name" -c "$workdir" "sleep 1000"
    fi
}

# Start a tmux window that runs the test echo-worker. The worker reads pasted
# input and, when it sees the dseek sentinel, emits "echo-worker-marker" and
# echoes the sentinel back. Used to exercise dseek-send without booting claude.
# Usage: start_echo_worker NAME [WORKDIR]
start_echo_worker() {
    local name="$1"
    local workdir="${2:-$PWD}"
    workdir="$(cd "$workdir" && pwd -P)"
    local script="$TESTS_DIR/_echo_worker.sh"
    local cmd
    printf -v cmd 'bash %q' "$script"
    if tmux has-session -t "$DSEEK_TEST_SESSION" 2>/dev/null; then
        tmux new-window -t "$DSEEK_TEST_SESSION" -n "$name" -c "$workdir" "$cmd"
    else
        tmux new-session -d -s "$DSEEK_TEST_SESSION" -n "$name" -c "$workdir" "$cmd"
    fi
}

# Bats setup/teardown hooks are defined per-file (bats requires it in the test file),
# but tests can call these helpers from their own setup()/teardown().
