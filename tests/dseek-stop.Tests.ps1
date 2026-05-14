# Mirror of tests/test_dseek_stop.bats.

BeforeAll {
    . $PSScriptRoot/test_helper.ps1
    $script:DseekStop = Join-Path $script:BinDir 'dseek-stop.ps1'
    $script:DseekList = Join-Path $script:BinDir 'dseek-list.ps1'
}

Describe 'dseek-stop.ps1' {

    BeforeEach {
        $script:TempDir = Initialize-DseekTestEnv
    }

    AfterEach {
        Reset-DseekTestEnv -TempDir $script:TempDir
    }

    It 'errors when no workers exist' {
        $output = & pwsh -NoProfile -File $script:DseekStop ghost 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output | Out-String) | Should -Match 'ghost'
    }

    It 'errors when worker name does not match any registry dir' {
        Start-Placeholder -Name 'coder-a' -Workdir ([System.IO.Path]::GetTempPath()) | Out-Null

        $output = & pwsh -NoProfile -File $script:DseekStop coder-z 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output | Out-String) | Should -Match 'coder-z'

        # coder-a should still be alive.
        $listOut = & pwsh -NoProfile -File $script:DseekList
        ($listOut | Out-String) | Should -Match 'coder-a'
    }

    It 'kills the named worker and leaves siblings alone' {
        Start-Placeholder -Name 'coder-a' -Workdir ([System.IO.Path]::GetTempPath()) | Out-Null
        Start-Placeholder -Name 'coder-b' -Workdir $script:RepoRoot | Out-Null

        & pwsh -NoProfile -File $script:DseekStop coder-a
        $LASTEXITCODE | Should -Be 0

        $listOut = & pwsh -NoProfile -File $script:DseekList
        ($listOut | Out-String) | Should -Not -Match 'coder-a'
        ($listOut | Out-String) | Should -Match 'coder-b'
    }

    It 'on the last worker leaves the workers root empty' {
        Start-Placeholder -Name 'solo' -Workdir ([System.IO.Path]::GetTempPath()) | Out-Null

        & pwsh -NoProfile -File $script:DseekStop solo
        $LASTEXITCODE | Should -Be 0

        $listOut = & pwsh -NoProfile -File $script:DseekList
        ($listOut | Out-String).Trim() | Should -BeNullOrEmpty
    }

    It 'prints usage and exits non-zero with no argument' {
        $output = & pwsh -NoProfile -File $script:DseekStop 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output | Out-String) | Should -Match 'usage'
    }
}
