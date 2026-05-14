#!/usr/bin/env bats

load test_helper

setup() {
    dseek_reset
}

teardown() {
    dseek_reset
}

@test "dseek-send with no args prints usage and exits non-zero" {
    run dseek-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage"* ]]
}

@test "dseek-send errors when worker does not exist" {
    run dseek-send ghost "any prompt"
    [ "$status" -ne 0 ]
    [[ "$output" == *"ghost"* ]]
}

@test "dseek-send returns worker output between the two sentinels" {
    start_echo_worker echo-1 /tmp

    run dseek-send echo-1 "hello from test" --timeout 30
    [ "$status" -eq 0 ]
    [[ "$output" == *"echo-worker-marker"* ]]
}
