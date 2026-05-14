# Mirror of tests/test_dseek_send.bats.

BeforeAll {
    . $PSScriptRoot/test_helper.ps1
    $script:DseekSend = Join-Path $script:BinDir 'dseek-send.ps1'
}

Describe 'dseek-send.ps1' {

    BeforeEach {
        $script:TempDir = Initialize-DseekTestEnv
    }

    AfterEach {
        Reset-DseekTestEnv -TempDir $script:TempDir
    }

    It 'prints usage and exits non-zero when called with no args' {
        $output = & pwsh -NoProfile -File $script:DseekSend 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output | Out-String) | Should -Match 'usage'
    }

    It 'errors when worker does not exist' {
        $output = & pwsh -NoProfile -File $script:DseekSend ghost 'any prompt' 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output | Out-String) | Should -Match 'ghost'
    }

    It 'returns worker output between the two sentinels' {
        Start-EchoWorker -Name 'echo-1' -Workdir ([System.IO.Path]::GetTempPath()) | Out-Null

        $output = & pwsh -NoProfile -File $script:DseekSend 'echo-1' 'hello from test' -Timeout 30
        $LASTEXITCODE | Should -Be 0
        ($output | Out-String) | Should -Match 'echo-worker-marker'
    }
}
