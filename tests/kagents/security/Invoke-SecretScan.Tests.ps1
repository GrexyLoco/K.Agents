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
        # natives Shim (gitleaks.cmd): das Werkzeug akzeptiert nur Anwendungen, keine .ps1-Skripte
        Set-Content -LiteralPath (Join-Path $script:FakeBin 'gitleaks.cmd') -Encoding ascii -Value @('@echo off', 'pwsh -NoProfile -NonInteractive -File "%~dp0Fake-Gitleaks.ps1" %*')
    } else {
        $shim = Join-Path $script:FakeBin 'gitleaks'
        Set-Content -LiteralPath $shim -Encoding utf8NoBOM -Value @('#!/bin/sh', 'exec pwsh -NoProfile -NonInteractive -File "$(dirname "$0")/Fake-Gitleaks.ps1" "$@"')
        chmod +x $shim
    }
    $script:SavedPath = $env:PATH
    $script:SavedCwd = [Environment]::CurrentDirectory
    $script:StateFile = Join-Path $TestDrive 'state.json'
    $env:KAGENTS_FAKE_GITLEAKS_STATE = $script:StateFile

    # Neues Git-Repo im TestDrive, leer oder mit der angegebenen Zahl leerer Commits
    function script:New-Repo {
        param([string]$Name, [int]$Commits = 0)
        $dir = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Path $dir | Out-Null
        & git -C $dir init --quiet 2>&1 | Out-Null
        for ($i = 1; $i -le $Commits; $i++) { & git -C $dir -c user.name=t -c user.email=t@example.test commit --allow-empty --quiet -m "c$i" 2>&1 | Out-Null }
        $dir
    }

    # Startet das Werkzeug als Prozess im Ordner Cwd. WithFake=$false: PATH ohne gitleaks.
    function script:Invoke-Tool {
        param([string[]]$Arguments, [hashtable]$State = @{}, [string]$Cwd, [switch]$NoGitleaks, [hashtable]$Env = @{})
        Set-Content -LiteralPath $script:StateFile -Value (ConvertTo-Json -InputObject $State -Depth 12) -Encoding utf8NoBOM
        if ($NoGitleaks) {
            $empty = Join-Path $TestDrive 'empty-bin'
            New-Item -ItemType Directory -Path $empty -Force | Out-Null
            $env:PATH = $empty
        } else {
            $env:PATH = $script:FakeBin + [System.IO.Path]::PathSeparator + $script:SavedPath
        }
        if ($Cwd) { [Environment]::CurrentDirectory = $Cwd; Push-Location -LiteralPath $Cwd }
        foreach ($k in $Env.Keys) { Set-Item -Path "Env:$k" -Value $Env[$k] }
        try {
            $output = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @Arguments 2>&1
            $code = $LASTEXITCODE
        } finally {
            foreach ($k in $Env.Keys) { Remove-Item -Path "Env:$k" -ErrorAction SilentlyContinue }
            $env:PATH = $script:SavedPath
            if ($Cwd) { Pop-Location }
            [Environment]::CurrentDirectory = $script:SavedCwd
        }
        $after = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json -AsHashtable
        [pscustomobject]@{ Exit = $code; Output = ($output -join "`n"); Calls = @($after['calls'] | Where-Object { $_ } | ForEach-Object { ,@($_) }); Cwd = $after['cwd']; EnvConfig = $after['envConfig'] }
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
        (Get-Item -LiteralPath $cfg -Force).Name | Should -Be '.gitleaks.toml'
        (Get-Item -LiteralPath $cfg -Force).Directory.FullName | Should -Be (Get-Item -LiteralPath $repo).FullName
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
    It 'löst den Bereich auf und übergibt gitleaks nur die SHAs (--diff-merges=first-parent)' {
        $repo = New-Repo 'range' -Commits 3
        $head = (& git -C $repo rev-parse HEAD).Trim()
        $base = (& git -C $repo rev-parse 'HEAD~2').Trim()
        $run = Invoke-Tool -Cwd $repo -Arguments @('-Range', 'HEAD~2..HEAD')
        $run.Exit | Should -Be 0
        $call = $run.Calls[0]
        $call[0] | Should -Be 'git'
        $call | Should -Not -Contain '--staged'
        $call | Should -Not -Contain '--pre-commit'
        $call[[array]::IndexOf($call, '--log-opts') + 1] | Should -Be "--diff-merges=first-parent $base..$head"
        $call | Should -Contain '--redact'
        $call | Should -Contain '--ignore-gitleaks-allow'
    }

    It 'Fund: Exitcode 1 mit Commit (gekürzt) in der Ausgabe, ohne Geheimnis' {
        $repo = New-Repo 'range-found' -Commits 2
        $commit = 'abcdef1234567890abcdef1234567890abcdef12'
        $run = Invoke-Tool -Cwd $repo -State @{ report = @(Get-Finding -Commit $commit) } -Arguments @('-Range', 'HEAD~1..HEAD')
        $run.Exit | Should -Be 1
        $run.Output | Should -Match 'abcdef1'
        $run.Output | Should -Not -BeLike "*$($script:Secret)*"
    }

    It 'Bereich <Range> nicht auflösbar: Exitcode 2, gitleaks wird nicht gestartet (fail-closed)' -ForEach @(
        @{ Range = 'origin/gibtsnicht..HEAD'; Hint = 'noch nicht gepusht' }
        @{ Range = 'HEAD~5..HEAD'; Hint = 'nicht auflösbar' }
        @{ Range = 'HEAD..gibtsnicht'; Hint = 'nicht auflösbar' }
    ) {
        $run = Invoke-Tool -Cwd (New-Repo ('range-unres-' + ($Range -replace '\W', '')) -Commits 2) -Arguments @('-Range', $Range)
        $run.Exit | Should -Be 2
        $run.Output | Should -Match $Hint
        $run.Calls.Count | Should -Be 0
    }

    It 'HEAD~1..HEAD auf dem ersten Commit: Exitcode 2' {
        $run = Invoke-Tool -Cwd (New-Repo 'range-root' -Commits 1) -Arguments @('-Range', 'HEAD~1..HEAD')
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
    }

    It 'leerer Bereich (0 Commits): Exitcode 0 mit Hinweis, gitleaks wird nicht gestartet' {
        $run = Invoke-Tool -Cwd (New-Repo 'range-empty' -Commits 2) -Arguments @('-Range', 'HEAD..HEAD')
        $run.Exit | Should -Be 0
        $run.Output | Should -Match 'keine Commits im Bereich'
        $run.Calls.Count | Should -Be 0
    }

    It 'Option-Einschleusung über -Range <Range>: Exitcode 2, keine Datei, gitleaks nicht gestartet' -ForEach @(
        @{ Range = '--output=pwned..HEAD' }
        @{ Range = 'HEAD~1..--output=pwned' }
        @{ Range = '--since=2099-01-01..HEAD' }
        @{ Range = '-x..HEAD' }
        @{ Range = 'HEAD~1...HEAD' }
        @{ Range = 'HEAD~1..HEAD --all' }
        @{ Range = 'a..b..c' }
    ) {
        $repo = New-Repo ('range-inj-' + ($Range -replace '\W', '')) -Commits 2
        $run = Invoke-Tool -Cwd $repo -Arguments @('-Range', $Range)
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
        Get-ChildItem -LiteralPath $repo -Force | Where-Object Name -Like 'pwned*' | Should -BeNullOrEmpty
    }

    It 'Revision @{u}: wird aufgelöst, gitleaks bekommt nur die SHAs (Zweig mit Upstream, ein Commit voraus)' {
        $repo = New-Repo 'range-upstream' -Commits 1
        $remote = Join-Path $TestDrive 'range-upstream-remote.git'
        & git init --bare --quiet $remote 2>&1 | Out-Null
        & git -C $repo remote add origin $remote 2>&1 | Out-Null
        & git -C $repo push --quiet --set-upstream origin HEAD 2>&1 | Out-Null
        & git -C $repo -c user.name=t -c user.email=t@example.test commit --allow-empty --quiet -m voraus 2>&1 | Out-Null
        $head = (& git -C $repo rev-parse HEAD).Trim()
        $base = (& git -C $repo rev-parse 'HEAD~1').Trim()
        $run = Invoke-Tool -Cwd $repo -Arguments @('-Range', '@{u}..HEAD')
        $run.Exit | Should -Be 0
        $run.Calls.Count | Should -Be 1
        $call = $run.Calls[0]
        $call[[array]::IndexOf($call, '--log-opts') + 1] | Should -Be "--diff-merges=first-parent $base..$head"
        ($call -join ' ') | Should -Not -Match '@\{u\}'
    }

    It 'Revision @ (kurz für HEAD): HEAD~1..@ wird aufgelöst' {
        $repo = New-Repo 'range-at' -Commits 2
        $head = (& git -C $repo rev-parse HEAD).Trim()
        $base = (& git -C $repo rev-parse 'HEAD~1').Trim()
        $run = Invoke-Tool -Cwd $repo -Arguments @('-Range', 'HEAD~1..@')
        $run.Exit | Should -Be 0
        $call = $run.Calls[0]
        $call[[array]::IndexOf($call, '--log-opts') + 1] | Should -Be "--diff-merges=first-parent $base..$head"
    }

    It '@{u}..HEAD ohne Upstream: Exitcode 2 "nicht auflösbar", gitleaks wird nicht gestartet' {
        $run = Invoke-Tool -Cwd (New-Repo 'range-no-upstream' -Commits 2) -Arguments @('-Range', '@{u}..HEAD')
        $run.Exit | Should -Be 2
        $run.Output | Should -Match 'nicht auflösbar'
        $run.Calls.Count | Should -Be 0
    }

    It 'kein Git-Repo: Exitcode 2' {
        $dir = Join-Path $TestDrive 'nogit-range'
        New-Item -ItemType Directory -Path $dir | Out-Null
        (Invoke-Tool -Cwd $dir -Arguments @('-Range', 'a..b')).Exit | Should -Be 2
    }

    It 'ein Bereich ohne ".." ist ein Aufruffehler: Exitcode 2' {
        (Invoke-Tool -Cwd (New-Repo 'range-bad' -Commits 1) -Arguments @('-Range', 'nurein')).Exit | Should -Be 2
    }
}

Describe 'Invoke-SecretScan leere Werte, Umgebung, Arbeitsordner' {
    It '<Param> mit leerem Wert: Exitcode 2, kein Rückfall auf -Staged' -ForEach @(
        @{ Param = '-Range' }, @{ Param = '-Path' }
    ) {
        $run = Invoke-Tool -Cwd (New-Repo ('empty' + $Param.TrimStart('-')) -Commits 1) -Arguments @($Param, '')
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
    }

    It 'gitleaks läuft im Wurzelordner, auch bei Aufruf aus einem Unterordner, und liest keine .gitleaksignore des Aufrufers' {
        $repo = New-Repo 'cwdroot'
        New-Item -ItemType Directory -Path (Join-Path $repo 'sub') | Out-Null
        $run = Invoke-Tool -Cwd (Join-Path $repo 'sub') -Arguments @()
        $run.Exit | Should -Be 0
        (Get-Item -LiteralPath $run.Cwd).FullName | Should -Be (Get-Item -LiteralPath $repo).FullName
        $call = $run.Calls[0]
        $ignoreDir = $call[[array]::IndexOf($call, '--gitleaks-ignore-path') + 1]
        $ignoreDir | Should -Be (Split-Path $call[[array]::IndexOf($call, '--report-path') + 1])
        $ignoreDir | Should -Not -BeLike "$repo*"
    }

    It '.gitleaksignore in einem Unterordner des Repos: Exitcode 2 (wie die CI)' {
        $repo = New-Repo 'ignore-sub'
        New-Item -ItemType Directory -Path (Join-Path $repo 'a' 'b') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'a' 'b' '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 2
        $run.Output | Should -Match '\.gitleaksignore'
        $run.Calls.Count | Should -Be 0
    }

    It '.gitleaksignore im Arbeitsordner des Aufrufers (-Path woanders): Exitcode 2' {
        $dir = Join-Path $TestDrive 'ign-target'
        $work = Join-Path $TestDrive 'ign-work'
        New-Item -ItemType Directory -Path $dir, $work | Out-Null
        Set-Content -LiteralPath (Join-Path $work '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $work -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
    }

    It '.gitleaksignore in .git/ führt nicht zum Abbruch (git-Verwaltungsdaten, nie gescannt)' {
        $repo = New-Repo 'ignore-in-dotgit'
        New-Item -ItemType Directory -Path (Join-Path $repo '.git' 'info'), (Join-Path $repo '.git' 'x') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $repo '.git' 'info' '.gitleaksignore') -Value 'x'
        Set-Content -LiteralPath (Join-Path $repo '.git' 'x' '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 0
        $run.Calls.Count | Should -Be 1
    }

    It 'per .gitignore ignorierte .gitleaksignore im Wurzelordner: Exitcode 2 (gitleaks liest sie trotzdem)' {
        $repo = New-Repo 'ignore-ignored'
        Set-Content -LiteralPath (Join-Path $repo '.gitignore') -Value '.gitleaksignore'
        Set-Content -LiteralPath (Join-Path $repo '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 2
        $run.Output | Should -Match '\.gitleaksignore'
        $run.Calls.Count | Should -Be 0
    }

    It 'nicht ignorierte, ungetrackte .gitleaksignore in einem Unterordner: Exitcode 2 (git-Dateiliste enthält sie)' {
        $repo = New-Repo 'ignore-untracked-sub'
        New-Item -ItemType Directory -Path (Join-Path $repo 'tief') | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'tief' '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $repo -Arguments @()
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
    }

    It 'Arbeitsordner = -Path in anderer Schreibweise (abschließender Trenner): .gitleaksignore wird abgelehnt (Schutznetz, Vergleich siehe Pfadnormalisierung)' {
        $dir = Join-Path $TestDrive 'ign-variant'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir '.gitleaksignore') -Value 'x'
        $variant = $dir + [System.IO.Path]::DirectorySeparatorChar
        if ($IsWindows) { $variant = $variant.ToUpperInvariant() }
        $run = Invoke-Tool -Cwd $dir -Arguments @('-Path', $variant)
        $run.Exit | Should -Be 2
        $run.Calls.Count | Should -Be 0
    }

    It '.gitleaksignore in einem fremden Unterordner des Arbeitsordners führt nicht zum Abbruch (nur flach geprüft)' {
        $work = Join-Path $TestDrive 'ign-flat-work'
        $dir = Join-Path $work 'target'
        $other = Join-Path $work 'other'
        New-Item -ItemType Directory -Path $dir, $other | Out-Null
        Set-Content -LiteralPath (Join-Path $other '.gitleaksignore') -Value 'x'
        $run = Invoke-Tool -Cwd $work -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 0
        $run.Calls.Count | Should -Be 1
    }

    It 'GITLEAKS_CONFIG aus der Umgebung erreicht gitleaks nicht' {
        $run = Invoke-Tool -Cwd (New-Repo 'envconfig') -Env @{ GITLEAKS_CONFIG = (Join-Path $TestDrive 'boese.toml') } -Arguments @()
        $run.Exit | Should -Be 0
        $run.EnvConfig | Should -BeNullOrEmpty
        $run.Output | Should -Match 'Standardregeln'
    }

    It 'der Temp-Ordner ist auch nach <Name> gelöscht' -ForEach @(
        @{ Name = 'einem Fund'; State = @{ report = @(@{ File = 'a'; StartLine = 1; RuleID = 'r' }) } }
        @{ Name = 'einem gitleaks-Fehler'; State = @{ exit = 1 } }
        @{ Name = 'einem kaputten Bericht'; State = @{ reportRaw = 'kein json' } }
        @{ Name = 'einem fehlenden Bericht'; State = @{ noReport = $true } }
    ) {
        $run = Invoke-Tool -Cwd (New-Repo ('tmp' + ($Name -replace '\W', ''))) -State $State -Arguments @()
        $run.Exit | Should -BeIn 1, 3
        $report = $run.Calls[0][[array]::IndexOf($run.Calls[0], '--report-path') + 1]
        Test-Path -LiteralPath (Split-Path $report) | Should -BeFalse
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

    It 'Fund: absoluter Dateipfad wird relativ zum Ordner gekürzt, unter Windows auch bei anderer Schreibweise' {
        $dir = Join-Path $TestDrive 'short-path'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $absolute = Join-Path $dir 'src' 'a.txt'
        if ($IsWindows) { $absolute = $absolute.ToUpperInvariant() }
        $finding = Get-Finding
        $finding['File'] = $absolute
        $run = Invoke-Tool -Cwd $TestDrive -State @{ report = @($finding) } -Arguments @('-Path', $dir)
        $run.Exit | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape(($IsWindows ? 'SRC/A.TXT' : 'src/a.txt')) + ':7')
        # Nur die Fundzeile prüfen: die Kopfzeile nennt den Ordner absichtlich vollständig.
        $findingLine = @(($run.Output -split '\r?\n') | Where-Object { $_ -like '*:7 Regel*' })
        $findingLine | Should -HaveCount 1
        $findingLine[0] | Should -Not -BeLike "*$($TestDrive.Replace('\', '/'))*"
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

Describe 'Invoke-SecretScan Pfadnormalisierung (ConvertTo-NormalizedPath, Test-SamePath, aus dem Skript geladen)' {
    BeforeAll {
        $script:ScriptUnderTest = $script:Tool
        # Helfer per AST aus dem Skript holen (kein Nachbau im Test): $pathComparison und die genannten Funktionen
        $parsed = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptUnderTest, [ref]$null, [ref]$null)
        $pieces = @($parsed.FindAll({ param($n) ($n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$pathComparison') -or ($n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('ConvertTo-NormalizedPath', 'Test-SamePath')) }, $true))
        $pieces.Count | Should -Be (1 + @('ConvertTo-NormalizedPath', 'Test-SamePath').Count)
        . ([scriptblock]::Create(($pieces | ForEach-Object { $_.Extent.Text }) -join "`n"))
    }

    It 'Wurzelordner behält den Trenner (C:\ bzw. /), nicht "C:" oder leer' {
        $root = [System.IO.Path]::GetPathRoot($TestDrive)
        ConvertTo-NormalizedPath $root | Should -Be $root
        Test-SamePath $root $root | Should -BeTrue
    }

    It 'abschließender Trenner entfällt bei einem Ordner, der keine Wurzel ist' {
        ConvertTo-NormalizedPath ($TestDrive + [System.IO.Path]::DirectorySeparatorChar) | Should -Not -Match '[\\/]$'
        Test-SamePath ($TestDrive + [System.IO.Path]::DirectorySeparatorChar) $TestDrive | Should -BeTrue
    }

    It 'verschiedene Ordner sind nicht gleich' {
        Test-SamePath $TestDrive (Join-Path $TestDrive 'sub') | Should -BeFalse
    }

    It 'Groß-/Kleinschreibung wird unter Windows ignoriert' -Skip:(-not $IsWindows) {
        Test-SamePath $TestDrive.ToUpperInvariant() $TestDrive.ToLowerInvariant() | Should -BeTrue
    }

    It 'Groß-/Kleinschreibung zählt außerhalb von Windows' -Skip:$IsWindows {
        Test-SamePath '/tmp/A' '/tmp/a' | Should -BeFalse
    }
}
