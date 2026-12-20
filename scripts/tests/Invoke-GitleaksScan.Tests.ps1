#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# #364: Bereichswahl, Exitcodes und Zusammenfassung des GitLeaks-Schritts der Quality Gate.
# Die gitleaks-CLI ist durch Fake-Gitleaks.ps1 ersetzt; Funde sind vorgefertigtes JSON.

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Invoke-GitleaksScan.ps1'
    $script:FakePath = Join-Path $PSScriptRoot 'Fake-Gitleaks.ps1'
    $script:Config = Join-Path ([IO.Path]::GetTempPath()) "gl-cfg-$([guid]::NewGuid().ToString('N')).toml"
    Set-Content -LiteralPath $script:Config -Value '[extend]'

    # Kleines Git-Repo mit drei Commits: Bereichswahl und Commit-Zaehlung laufen gegen echtes git.
    $script:Repo = Join-Path ([IO.Path]::GetTempPath()) "gl-scan-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $script:Repo | Out-Null
    $env:GIT_AUTHOR_NAME = $env:GIT_COMMITTER_NAME = 'Test'
    $env:GIT_AUTHOR_EMAIL = $env:GIT_COMMITTER_EMAIL = 'test@example.invalid'
    git -C $script:Repo init -q 2>&1 | Out-Null
    $script:Shas = foreach ($n in 1..3) {
        Set-Content -LiteralPath (Join-Path $script:Repo "f$n.txt") -Value "inhalt $n"
        git -C $script:Repo add . 2>&1 | Out-Null
        git -C $script:Repo commit -q -m "c$n" 2>&1 | Out-Null
        (git -C $script:Repo rev-parse HEAD).Trim()
    }

    # Startet das Skript in eigenem Prozess (Exitcode, Ausgabe, Zusammenfassung, Aufrufe der Attrappe).
    function script:Invoke-Scan {
        param(
            [hashtable]$Fake = @{},
            [hashtable]$Arguments = @{}
        )
        $dir = Join-Path ([IO.Path]::GetTempPath()) "gl-run-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir | Out-Null
        $state = Join-Path $dir 'state.json'
        $summary = Join-Path $dir 'summary.md'
        $report = Join-Path $dir 'report.json'
        Set-Content -LiteralPath $state -Value (ConvertTo-Json -InputObject $Fake -Depth 8) -Encoding utf8NoBOM
        $env:KAGENTS_FAKE_GITLEAKS_STATE = $state
        try {
            $argList = @('-NoProfile', '-File', $script:ScriptPath,
                '-GitleaksPath', $script:FakePath, '-ConfigPath', $script:Config,
                '-RepoPath', $script:Repo, '-ReportPath', $report, '-SummaryPath', $summary)
            foreach ($key in $Arguments.Keys) { $argList += @("-$key", $Arguments[$key]) }
            $out = & pwsh @argList 2>&1 | ForEach-Object { "$_" }
            $code = $LASTEXITCODE
        } finally {
            Remove-Item Env:KAGENTS_FAKE_GITLEAKS_STATE -ErrorAction SilentlyContinue
        }
        [pscustomobject]@{
            ExitCode = $code
            Output   = ($out -join "`n")
            Summary  = $(if (Test-Path $summary) { Get-Content -LiteralPath $summary -Raw } else { '' })
            Calls    = @((Get-Content -LiteralPath $state -Raw | ConvertFrom-Json -AsHashtable)['calls'] | Where-Object { $_ })
            Dir      = $dir
        }
    }

    # Ein Fund wie ihn gitleaks mit --redact liefert; das 'Geheimnis' ist ein erkennbar erfundener Platzhalter.
    $script:FakeSecret = 'NICHT-ECHT-' + ('x' * 12)
    $script:Finding = @{
        RuleID = 'generic-api-key'; File = 'src/config.txt'; StartLine = 7
        Commit = 'abcdef0123456789abcdef0123456789abcdef01'
        Match = 'apiKey = "REDACTED"'; Secret = 'REDACTED'
    }
}

AfterAll {
    Remove-Item -LiteralPath $script:Repo -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:Config -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-GitleaksScan (#364)' {
    Context 'Bereichswahl' {
        It 'pull_request: scannt base..head mit Konfiguration, --redact und Bericht' {
            $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            $r.ExitCode | Should -Be 0
            $line = $r.Calls[0] -join ' '
            $line | Should -Match '^git '
            $line | Should -Match ([regex]::Escape("--log-opts $($script:Shas[0])..$($script:Shas[2])"))
            $line | Should -Match '--config \S+\.toml'
            $line | Should -Match '--redact'
            $line | Should -Match '--report-format json'
            $line | Should -Match '--report-path '
            $r.Summary | Should -Match 'Geprüfte Commits.*\b2\b'
            $r.Summary | Should -Match ([regex]::Escape($script:Shas[0].Substring(0, 7)))
        }

        It 'push: scannt before..sha' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = $script:Shas[1]; Sha = $script:Shas[2] }
            $r.ExitCode | Should -Be 0
            ($r.Calls[0] -join ' ') | Should -Match ([regex]::Escape("--log-opts $($script:Shas[1])..$($script:Shas[2])"))
            $r.Summary | Should -Match 'Geprüfte Commits.*\b1\b'
        }

        It 'push mit Null-Before (neuer Branch): scannt das Verzeichnis statt der Historie' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = ('0' * 40); Sha = $script:Shas[2] }
            $r.ExitCode | Should -Be 0
            $line = $r.Calls[0] -join ' '
            $line | Should -Match '^dir '
            $line | Should -Not -Match '--log-opts'
            $line | Should -Match '--config \S+\.toml'
            $line | Should -Match '--redact'
            $r.Summary | Should -Match 'Arbeitsbaum'
        }

        It 'unbekanntes Ereignis oder fehlende SHAs: eigener Fehler, gitleaks wird nicht gestartet' {
            $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::'
            $r.Calls.Count | Should -Be 0
        }
    }

    Context 'Ergebnis' {
        It 'Fund: Exitcode 1, Zusammenfassung nennt Datei, Zeile, Regel und Commit, nicht das Geheimnis' {
            $finding = $script:Finding.Clone()
            $finding['Match'] = "apiKey = `"$script:FakeSecret`""   # falls gitleaks doch Klartext lieferte
            $finding['Secret'] = $script:FakeSecret
            $r = Invoke-Scan -Fake @{ report = @($finding) } -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            $r.ExitCode | Should -Be 1
            $r.Summary | Should -Match 'src/config\.txt'
            $r.Summary | Should -Match '\b7\b'
            $r.Summary | Should -Match 'generic-api-key'
            $r.Summary | Should -Match 'abcdef0'
            $r.Output | Should -Match '::error::.*1 Fund'
            ($r.Summary + $r.Output) | Should -Not -Match ([regex]::Escape($script:FakeSecret))
        }

        It 'kein Fund: Exitcode 0 und Zusammenfassung meldet saubere Prüfung' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 0
            $r.Summary | Should -Match 'Keine Funde'
        }

        It 'Fehler von gitleaks (Exitcode > 0 ohne Fund): Exitcode 2 mit eigener Meldung' {
            $r = Invoke-Scan -Fake @{ exit = 1; stderr = 'unable to load gitleaks config' } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*gitleaks.*fehlgeschlagen'
            $r.Summary | Should -Match 'Fehler'
        }

        It 'fehlende Berichtsdatei trotz Exitcode 0: Fehler statt stiller Erfolg' {
            $r = Invoke-Scan -Fake @{ noReport = $true } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*Bericht'
        }
    }
}
