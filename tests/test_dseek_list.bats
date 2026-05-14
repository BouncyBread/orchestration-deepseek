#!/usr/bin/env bats

load test_helper

setup() {
    dseek_reset
}

teardown() {
    dseek_reset
}

@test "dseek-list prints nothing and exits 0 when no dseek session exists" {
    run dseek-list
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dseek-list shows one TSV row per active worker (name, cwd)" {
    local tmp_real repo_real
    tmp_real="$(cd /tmp && pwd -P)"
    repo_real="$(cd "$REPO_ROOT" && pwd -P)"

    start_placeholder coder-a /tmp
    start_placeholder coder-b "$REPO_ROOT"

    run dseek-list
    [ "$status" -eq 0 ]

    # Output should have exactly two lines, each "<name>\t<cwd>"
    [ "${#lines[@]}" -eq 2 ]

    # Order is whatever tmux returns; just check membership.
    found_a=0
    found_b=0
    for line in "${lines[@]}"; do
        name="${line%%$'\t'*}"
        cwd="${line#*$'\t'}"
        if [ "$name" = "coder-a" ] && [ "$cwd" = "$tmp_real" ]; then found_a=1; fi
        if [ "$name" = "coder-b" ] && [ "$cwd" = "$repo_real" ]; then found_b=1; fi
    done
    [ "$found_a" -eq 1 ]
    [ "$found_b" -eq 1 ]
}

@test "dseek-list exits 0 after a window is killed" {
    start_placeholder solo /tmp
    tmux kill-window -t "$DSEEK_TEST_SESSION:solo"
    run dseek-list
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
