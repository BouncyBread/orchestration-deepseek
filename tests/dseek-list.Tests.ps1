# Mirror of tests/test_dseek_list.bats.

BeforeAll {
    . $PSScriptRoot/test_helper.ps1
    $script:DseekList = Join-Path $script:BinDir 'dseek-list.ps1'
}

Describe 'dseek-list.ps1' {

    BeforeEach {
        $script:TempDir = Initialize-DseekTestEnv
    }

    AfterEach {
        Reset-DseekTestEnv -TempDir $script:TempDir
    }

    It 'prints nothing and exits 0 when no workers exist' {
        $output = & pwsh -NoProfile -File $script:DseekList 2>&1
        $LASTEXITCODE | Should -Be 0
        ($output | Out-String).Trim() | Should -BeNullOrEmpty
    }

    It 'shows one TSV row per active worker (name, cwd)' {
        $tmpReal = (Resolve-Path ([System.IO.Path]::GetTempPath())).Path.TrimEnd('\')
        $repoReal = (Resolve-Path $script:RepoRoot).Path.TrimEnd('\')

        Start-Placeholder -Name 'coder-a' -Workdir $tmpReal | Out-Null
        Start-Placeholder -Name 'coder-b' -Workdir $repoReal | Out-Null

        $output = & pwsh -NoProfile -File $script:DseekList
        $LASTEXITCODE | Should -Be 0

        $lines = ($output | Out-String).Trim() -split "`r?`n" | Where-Object { $_ }
        $lines.Count | Should -Be 2

        $foundA = $false; $foundB = $false
        foreach ($line in $lines) {
            $parts = $line -split "`t", 2
            if ($parts[0] -eq 'coder-a' -and $parts[1].TrimEnd('\') -eq $tmpReal) { $foundA = $true }
            if ($parts[0] -eq 'coder-b' -and $parts[1].TrimEnd('\') -eq $repoReal) { $foundB = $true }
        }
        $foundA | Should -BeTrue
        $foundB | Should -BeTrue
    }

    It 'exits 0 and GCs the dir after a worker process is killed' {
        $workerPid = Start-Placeholder -Name 'solo' -Workdir ([System.IO.Path]::GetTempPath())
        Stop-Process -Id $workerPid -Force
        Start-Sleep -Milliseconds 200

        $output = & pwsh -NoProfile -File $script:DseekList
        $LASTEXITCODE | Should -Be 0
        ($output | Out-String).Trim() | Should -BeNullOrEmpty
    }
}
