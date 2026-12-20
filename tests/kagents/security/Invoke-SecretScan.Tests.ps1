#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Ende-zu-Ende: Invoke-SecretScan.ps1 läuft als eigener Prozess (echte Exitcodes) gegen die Attrappe
# Fake-Gitleaks.ps1 am Anfang von PATH. Das echte gitleaks wird nie gestartet (die CI hat keines).
# Geheimnisse entstehen zur Laufzeit; kein Literal, das wie ein Geheimnis aussieht.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:Tool = Join-Path $script:KAgentsPlugin 'tools' 'security' 'Invoke-SecretScan.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Secret = 'gh' + 'p_' + ('a' * 36)

    $script:FakeBin = Join-Path $TestDrive 'bin'
    New-Item -ItemType Directory -Path $script:FakeBin | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'Fake-Gitleaks.ps1') (Join-Path $script:FakeBin 'Fake-Gitleaks.ps1')
    if ($IsWindows) {
        Copy-Item (Join-Path $PSScriptRoot 'Fake-Gitleaks.ps1') (Join-Path $script:FakeBin 'gitleaks.ps1')
    } else {
        $shim = Join-Path $script:FakeBin 'gitleaks'
        Set-Content -LiteralPath $shim -Encoding utf8NoBOM -Value @('#!/bin/sh', 'exec pwsh -NoProfile -NonInteractive -File "$(dirname "$0")/Fake-Gitleaks.ps1" "$@"')
        chmod +x $shim
    }
    $script:SavedPath = $env:PATH
    $script:SavedCwd = [Environment]::CurrentDirectory
    $script:StateFile = Join-Path $TestDrive 'state.json'
    $env:KAGENTS_FAKE_GITLEAKS_STATE = $script:StateFile

    # Neues Git-Repo (ohne Commit) im TestDrive
    function script:New-Repo {
        param([string]$Name)
        $dir = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Path $dir | Out-Null
        & git -C $dir init --quiet 2>&1 | Out-Null
        $dir
    }

    # Startet das Werkzeug als Prozess im Ordner Cwd. WithFake=$false: PATH ohne gitleaks.
    function script:Invoke-Tool {
        param([string[]]$Arguments, [hashtable]$State = @{}, [string]$Cwd, [switch]$NoGitleaks)
        Set-Content -LiteralPath $script:StateFile -Value (ConvertTo-Json -InputObject $State -Depth 12) -Encoding utf8NoBOM
        if ($NoGitleaks) {
            $empty = Join-Path $TestDrive 'empty-bin'
            New-Item -ItemType Directory -Path $empty -Force | Out-Null
            $env:PATH = $empty
        } else {
            $env:PATH = $script:FakeBin + [System.IO.Path]::PathSeparator + $script:SavedPath
        }
        if ($Cwd) { [Environment]::CurrentDirectory = $Cwd; Push-Location -LiteralPath $Cwd }
        try {
            $output = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @Arguments 2>&1
            $code = $LASTEXITCODE
        } finally {
            $env:PATH = $script:SavedPath
            if ($Cwd) { Pop-Location }
            [Environment]::CurrentDirectory = $script:SavedCwd
        }
        $after = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json -AsHashtable
        [pscustomobject]@{ Exit = $code; Output = ($output -join "`n"); Calls = @($after['calls'] | Where-Object { $_ } | ForEach-Object { ,@($_) }) }
    }
    function script:Get-Finding { param([string]$Rule = 'github-pat', [string]$Commit = '') @{ File = 'src/a.txt'; StartLine = 7; RuleID = $Rule; Commit = $Commit; Secret = $script:Secret; Match = "token=$($script:Secret)" } }
}

AfterAll {
    $env:PATH = $script:SavedPath
    [Environment]::CurrentDirectory = $script:SavedCwd
    Remove-Item Env:KAGENTS_FAKE_GITLEAKS_STATE -ErrorAction SilentlyContinue
}

Describe 'Invoke-SecretScan -Staged' {
    It 'sauber: Exitcode 0, gitleaks mit den Pflichtoptionen' {
        $repo = New-Repo 'clean'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 0
        $run.Calls.Count | Should -Be 1
        $call = $run.Calls[0]
        $call[0..3] | Should -Be @('git', '--pre-commit', '--staged', '--redact')
        $call | Should -Contain '--ignore-gitleaks-allow'
        $call | Should -Contain '--exit-code'
        $call[[array]::IndexOf($call, '--exit-code') + 1] | Should -Be '0'
        $call[[array]::IndexOf($call, '--report-format') + 1] | Should -Be 'json'
        $call | Should -Not -Contain '--log-opts'
    }

    It '-Staged ausdrücklich angegeben verhält sich gleich' {
        (Invoke-Tool -Cwd (New-Repo 'clean2') -Arguments @('-Staged')).Exit | Should -Be 0
    }

    It 'Fund: Exitcode 1, Datei, Zeile und Regel stehen in der Ausgabe, das Geheimnis nicht' {
        $repo = New-Repo 'found'
        $run = Invoke-Tool -Cwd $repo -State @{ report = @(Get-Finding) } -Arguments @()
        $run.Exit | Should -Be 1
        $run.Output | Should -Match 'src/a\.txt'
        $run.Output | Should -Match '\b7\b'
        $run.Output | Should -Match 'github-pat'
        $run.Output | Should -Not -BeLike "*$($script:Secret)*"
        $run.Output | Should -Not -BeLike "*$($script:Secret.Substring(0, 12))*"
    }

    It 'kein Git-Repo: Exitcode 2, gitleaks wird nicht gestartet' {
        $dir = Join-Path $TestDrive 'nogit'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $run = Invoke-Tool -Cwd $dir -Arguments @('-Staged')
        $run.Exit | Should -Be 2
        $run.Output | Should -Match 'Git'
        $run.Calls.Count | Should -Be 0
    }

    It '.gitleaks.toml im Repo-Wurzelordner wird mit --config übergeben, auch aus einem Unterordner' {
        $repo = New-Repo 'withconfig'
        Set-Content -LiteralPath (Join-Path $repo '.gitleaks.toml') -Value 'title = "x"'
        New-Item -ItemType Directory -Path (Join-Path $repo 'sub') | Out-Null
        $run = Invoke-Tool -Cwd (Join-Path $repo 'sub') -Arguments @()
        $run.Exit | Should -Be 0
        $call = $run.Calls[0]
        $cfg = $call[[array]::IndexOf($call, '--config') + 1]
        (Get-Item -LiteralPath $cfg).Name | Should -Be '.gitleaks.toml'
        (Get-Item -LiteralPath $cfg).Directory.FullName | Should -Be (Get-Item -LiteralPath $repo).FullName
    }

    It 'ohne .gitleaks.toml: kein --config, Hinweis auf die Standardregeln' {
        $run = Invoke-Tool -Cwd (New-Repo 'noconfig') -Arguments @()
        $run.Calls[0] | Should -Not -Contain '--config'
        $run.Output | Should -Match 'Standardregeln'
    }

    It '.gitleaksignore im Repo: Exitcode 2, gitleaks wird nicht gestartet' {
        $repo = New-Repo 'ignore'
        Set-Content -LiteralPath (Join-Path $repo '.gitleaksignore') -Value 'abc:src/a.txt:github-pat:7'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 2
        $run.Output | Should -Match '\.gitleaksignore'
        $run.Calls.Count | Should -Be 0
    }

    It 'der JSON-Bericht liegt außerhalb des Repos und ist danach gelöscht' {
        $repo = New-Repo 'report'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $report = $run.Calls[0][[array]::IndexOf($run.Calls[0], '--report-path') + 1]
        $report | Should -Not -BeLike "$repo*"
        Test-Path -LiteralPath $report | Should -BeFalse
        Test-Path -LiteralPath (Split-Path $report) | Should -BeFalse
    }
}

Describe 'Invoke-SecretScan -Range' {
    It 'ruft gitleaks git mit --log-opts (--diff-merges=first-parent und dem Bereich)' {
        $repo = New-Repo 'range'
        $run = Invoke-Tool -Cwd $repo -Arguments @('-Range', 'origin/x..HEAD')
        $run.Exit | Should -Be 0
        $call = $run.Calls[0]
        $call[0] | Should -Be 'git'
        $call | Should -Not -Contain '--staged'
        $call | Should -Not -Contain '--pre-commit'
        $call[[array]::IndexOf($call, '--log-opts') + 1] | Should -Be '--diff-merges=first-parent origin/x..HEAD'
        $call | Should -Contain '--redact'
        $call | Should -Contain '--ignore-gitleaks-allow'
    }

    It 'Fund: Exitcode 1 mit Commit (gekürzt) in der Ausgabe, ohne Geheimnis' {
        $repo = New-Repo 'range-found'
        $commit = 'abcdef1234567890abcdef1234567890abcdef12'
        $run = Invoke-Tool -Cwd $repo -State @{ report = @(Get-Finding -Commit $commit) } -Arguments @('-Range', 'a..b')
        $run.Exit | Should -Be 1
        $run.Output | Should -Match 'abcdef1'
        $run.Output | Should -Not -BeLike "*$($script:Secret)*"
    }

    It 'kein Git-Repo: Exitcode 2' {
        $dir = Join-Path $TestDrive 'nogit-range'
        New-Item -ItemType Directory -Path $dir | Out-Null
        (Invoke-Tool -Cwd $dir -Arguments @('-Range', 'a..b')).Exit | Should -Be 2
    }

    It 'ein Bereich ohne ".." ist ein Aufruffehler: Exitcode 2' {
        (Invoke-Tool -Cwd (New-Repo 'range-bad') -Arguments @('-Range', 'nurein')).Exit | Should -Be 2
    }
}

Describe 'Invoke-SecretScan -Path' {
    It 'ruft gitleaks dir mit dem Ordner als Quelle' {
        $dir = Join-Path $TestDrive 'plain'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $run = Invoke-Tool -Cwd $TestDrive -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 0
        $call = $run.Calls[0]
        $call[0] | Should -Be 'dir'
        $call | Should -Not -Contain '--log-opts'
        $call | Should -Contain '--redact'
        $call | Should -Contain '--ignore-gitleaks-allow'
        $call[-1] | Should -Be (Get-Item -LiteralPath $dir).FullName
    }

    It 'nutzt eine .gitleaks.toml im Ordner' {
        $dir = Join-Path $TestDrive 'plain-config'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir '.gitleaks.toml') -Value 'title = "x"'
        $call = (Invoke-Tool -Cwd $TestDrive -Arguments @('-Path', $dir)).Calls[0]
        $call | Should -Contain '--config'
    }

    It 'Fund: Exitcode 1, ohne Geheimnis' {
        $dir = Join-Path $TestDrive 'plain-found'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $run = Invoke-Tool -Cwd $TestDrive -State @{ report = @(Get-Finding) } -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 1
        $run.Output | Should -Not -BeLike "*$($script:Secret)*"
    }

    It 'Ordner existiert nicht: Exitcode 2' {
        (Invoke-Tool -Cwd $TestDrive -Arguments @('-Path', (Join-Path $TestDrive 'gibt-es-nicht'))).Exit | Should -Be 2
    }

    It '.gitleaksignore im Ordner: Exitcode 2' {
        $dir = Join-Path $TestDrive 'plain-ignore'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $TestDrive -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 2
        $run.Output | Should -Match '\.gitleaksignore'
    }
}

Describe 'Invoke-SecretScan Betriebsart und Fehler' {
    It 'mehr als eine Betriebsart: Exitcode 2' {
        $repo = New-Repo 'modes'
        (Invoke-Tool -Cwd $repo -Arguments @('-Staged', '-Range', 'a..b')).Exit | Should -Be 2
        (Invoke-Tool -Cwd $repo -Arguments @('-Range', 'a..b', '-Path', $repo)).Exit | Should -Be 2
        (Invoke-Tool -Cwd $repo -Arguments @('-Staged', '-Path', $repo)).Exit | Should -Be 2
    }

    It 'gitleaks fehlt: Exitcode 3 mit Installationshinweisen' {
        $dir = Join-Path $TestDrive 'missing'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $run = Invoke-Tool -NoGitleaks -Cwd $TestDrive -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 3
        $run.Output | Should -Match 'winget install Gitleaks\.Gitleaks'
        $run.Output | Should -Match 'brew install gitleaks'
        $run.Output | Should -Match 'github\.com/gitleaks/gitleaks'
    }

    It 'gitleaks endet mit Fehler: Exitcode 3' {
        $run = Invoke-Tool -Cwd (New-Repo 'err-exit') -State @{ exit = 1; stderr = 'kaputt' } -Arguments @()
        $run.Exit | Should -Be 3
    }

    It 'Bericht <Name>: Exitcode 3' -ForEach @(
        @{ Name = 'fehlt'; State = @{ noReport = $true } }
        @{ Name = 'leer'; State = @{ reportRaw = '' } }
        @{ Name = 'nur Leerraum'; State = @{ reportRaw = "  `n" } }
        @{ Name = 'kein JSON'; State = @{ reportRaw = 'das ist kein json' } }
        @{ Name = 'Objekt'; State = @{ reportRaw = '{}' } }
        @{ Name = 'null'; State = @{ reportRaw = 'null' } }
        @{ Name = 'Zahl'; State = @{ reportRaw = '5' } }
    ) {
        $run = Invoke-Tool -Cwd (New-Repo ('err-' + ($Name -replace '\W', ''))) -State $State -Arguments @()
        $run.Exit | Should -Be 3
    }

    It 'leeres JSON-Array ist sauber: Exitcode 0' {
        (Invoke-Tool -Cwd (New-Repo 'emptyarr') -State @{ reportRaw = '[]' } -Arguments @()).Exit | Should -Be 0
    }
}
