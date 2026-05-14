#!/usr/bin/env bats

load test_helper

setup() {
    dseek_reset
}

teardown() {
    dseek_reset
}

@test "dseek-stop errors out when no dseek session exists" {
    run dseek-stop ghost
    [ "$status" -ne 0 ]
    [[ "$output" == *"ghost"* ]]
}

@test "dseek-stop errors out when worker name does not match any window" {
    start_placeholder coder-a /tmp
    run dseek-stop coder-z
    [ "$status" -ne 0 ]
    [[ "$output" == *"coder-z"* ]]

    # coder-a should still be alive.
    run tmux list-windows -t "$DSEEK_TEST_SESSION" -F '#W'
    [[ "$output" == *"coder-a"* ]]
}

@test "dseek-stop kills the named worker and leaves siblings alone" {
    start_placeholder coder-a /tmp
    start_placeholder coder-b "$REPO_ROOT"

    run dseek-stop coder-a
    [ "$status" -eq 0 ]

    run tmux list-windows -t "$DSEEK_TEST_SESSION" -F '#W'
    [[ "$output" != *"coder-a"* ]]
    [[ "$output" == *"coder-b"* ]]
}

@test "dseek-stop on the last worker tears down the session" {
    start_placeholder solo /tmp

    run dseek-stop solo
    [ "$status" -eq 0 ]

    run tmux has-session -t "$DSEEK_TEST_SESSION"
    [ "$status" -ne 0 ]
}

@test "dseek-stop with no argument prints usage and exits non-zero" {
    run dseek-stop
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage"* ]]
}
