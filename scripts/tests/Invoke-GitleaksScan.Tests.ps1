#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# #364: Bereichswahl, Exitcodes und Zusammenfassung des GitLeaks-Schritts der Quality Gate.
# Die gitleaks-CLI ist durch Fake-Gitleaks.ps1 ersetzt; Funde sind vorgefertigtes JSON.

BeforeAll {
    $script:Pwsh = (Get-Process -Id $PID).Path # absolut, damit Tests mit leerem PATH pwsh noch starten
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Invoke-GitleaksScan.ps1'
    # Gemeinsame Attrappe (auch von Invoke-SecretScan.Tests.ps1 genutzt)
    $script:FakePath = Join-Path $PSScriptRoot '..' '..' 'tests' 'kagents' 'security' 'Fake-Gitleaks.ps1'
    $script:Config = Join-Path ([IO.Path]::GetTempPath()) "gl-cfg-$([guid]::NewGuid().ToString('N')).toml"
    Set-Content -LiteralPath $script:Config -Value '[extend]'

    # Kleines Git-Repo mit drei Commits: Bereichswahl und Commit-Zaehlung laufen gegen echtes git.
    $script:Repo = Join-Path ([IO.Path]::GetTempPath()) "gl-scan-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $script:Repo | Out-Null
    git -C $script:Repo init -q 2>&1 | Out-Null
    $script:Shas = foreach ($n in 1..3) {
        Set-Content -LiteralPath (Join-Path $script:Repo "f$n.txt") -Value "inhalt $n"
        git -C $script:Repo add . 2>&1 | Out-Null
        git -C $script:Repo -c user.name=Test -c user.email=test@example.invalid commit -q -m "c$n" 2>&1 | Out-Null
        (git -C $script:Repo rev-parse HEAD).Trim()
    }

    # Startet das Skript in eigenem Prozess (Exitcode, Ausgabe, Zusammenfassung, Aufrufe der Attrappe).
    function script:Invoke-Scan {
        param(
            [hashtable]$Fake = @{},
            [hashtable]$Arguments = @{},
            [string]$Cwd
        )
        $dir = Join-Path ([IO.Path]::GetTempPath()) "gl-run-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir | Out-Null
        $state = Join-Path $dir 'state.json'
        $summary = Join-Path $dir 'summary.md'
        $report = Join-Path $dir 'report.json'
        Set-Content -LiteralPath $state -Value (ConvertTo-Json -InputObject $Fake -Depth 8) -Encoding utf8NoBOM
        $env:KAGENTS_FAKE_GITLEAKS_STATE = $state
        $savedCwd = [Environment]::CurrentDirectory
        $pushed = $false
        try {
            if ($Cwd) { Push-Location -LiteralPath $Cwd; $pushed = $true; [Environment]::CurrentDirectory = $Cwd } # Kindprozess erbt den Prozess-Arbeitsordner
            $params = @{ GitleaksPath = $script:FakePath; ConfigPath = $script:Config; RepoPath = $script:Repo; ReportPath = $report; SummaryPath = $summary }
            foreach ($key in $Arguments.Keys) { $params[$key] = $Arguments[$key] }
            $argList = @('-NoProfile', '-File', $script:ScriptPath)
            foreach ($key in $params.Keys) { $argList += @("-$key", $params[$key]) }
            $out = & $script:Pwsh @argList 2>&1 | ForEach-Object { "$_" }
            $code = $LASTEXITCODE
        } finally {
            if ($pushed) { Pop-Location }
            [Environment]::CurrentDirectory = $savedCwd
            Remove-Item Env:KAGENTS_FAKE_GITLEAKS_STATE -ErrorAction SilentlyContinue
        }
        $result = [pscustomobject]@{
            ExitCode = $code
            Output   = ($out -join "`n")
            Summary  = $(if (Test-Path $summary) { Get-Content -LiteralPath $summary -Raw } else { '' })
            Calls    = @((Get-Content -LiteralPath $state -Raw | ConvertFrom-Json -AsHashtable)['calls'] | Where-Object { $_ })
        }
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        $result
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
        It 'pull_request: scannt base..head inkl. Merge-Commits mit Konfiguration, --redact und Bericht' {
            $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            $r.ExitCode | Should -Be 0
            $line = $r.Calls[0] -join ' '
            $line | Should -Match '^git '
            $line | Should -Match ([regex]::Escape("--log-opts --diff-merges=first-parent $($script:Shas[0])..$($script:Shas[2])"))
            $line | Should -Match '--config \S+\.toml'
            $line | Should -Match '--redact'
            $line | Should -Match '--ignore-gitleaks-allow'
            $line | Should -Match '--report-format json'
            $line | Should -Match '--report-path '
            $r.Summary | Should -Match 'Geprüfte Commits.*\b2\b'
            $r.Summary | Should -Match ([regex]::Escape($script:Shas[0].Substring(0, 7)))
        }

        It 'pull_request: Warnungen von git auf stderr verfaelschen die Commit-Zaehlung nicht (kein Exit 1)' {
            # GIT_TRACE schreibt Zeilen auf stderr; sie duerfen nicht in den Zaehlwert gelangen
            $env:GIT_TRACE = '1'
            try {
                $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            } finally {
                Remove-Item Env:GIT_TRACE -ErrorAction SilentlyContinue
            }
            $r.ExitCode | Should -Be 0
            $r.Summary | Should -Match 'Geprüfte Commits.*\b2\b'
        }
        It 'gitleaks nicht gefunden: Exit 2 mit klarer Meldung (nicht Exit 1)' {
            $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2]; GitleaksPath = 'gibt-es-nicht-gitleaks-xyz' }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match 'gitleaks.*nicht'
        }

        It 'git nicht gefunden: Exit 2 mit klarer Meldung (nicht Exit 1)' {
            $emptyDir = Join-Path ([IO.Path]::GetTempPath()) "gl-nopath-$([guid]::NewGuid().ToString('N'))"
            New-Item -ItemType Directory -Path $emptyDir | Out-Null
            $oldPath = $env:PATH
            $env:PATH = $emptyDir
            try {
                $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            } finally {
                $env:PATH = $oldPath
                Remove-Item -LiteralPath $emptyDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match 'git.*nicht'
        }
        It 'push: scannt before..sha inkl. Merge-Commits' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = $script:Shas[1]; Sha = $script:Shas[2] }
            $r.ExitCode | Should -Be 0
            ($r.Calls[0] -join ' ') | Should -Match ([regex]::Escape("--log-opts --diff-merges=first-parent $($script:Shas[1])..$($script:Shas[2])"))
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
            $line | Should -Match '--ignore-gitleaks-allow'
            $r.Summary | Should -Match 'Arbeitsbaum'
        }
    }

    Context 'Fehler vor dem Scan (gitleaks wird nicht gestartet)' {
        It 'unbekanntes Ereignis: Exitcode 2' {
            $r = Invoke-Scan -Arguments @{ EventName = 'workflow_dispatch'; BaseSha = $script:Shas[0]; HeadSha = $script:Shas[2] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*nicht unterstützt'
            $r.Calls.Count | Should -Be 0
        }

        It 'pull_request ohne HeadSha: Exitcode 2' {
            $r = Invoke-Scan -Arguments @{ EventName = 'pull_request'; BaseSha = $script:Shas[0] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*HeadSha'
            $r.Calls.Count | Should -Be 0
        }

        It 'unbekannte SHA (rev-list schlägt fehl): Exitcode 2 statt stillem Erfolg' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = ('1' * 40); Sha = $script:Shas[2] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::Commit-Bereich'
            $r.Calls.Count | Should -Be 0
        }

        It 'fehlende Konfiguration: Exitcode 2' {
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1]; ConfigPath = (Join-Path $script:Repo 'gibt-es-nicht.toml') }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::Konfiguration'
            $r.Calls.Count | Should -Be 0
        }

        It 'eine .gitleaksignore im Quellordner: Exitcode 2, weil sie Funde still unterdrücken würde' {
            $src = Join-Path $TestDrive 'mit-ignore'
            New-Item -ItemType Directory -Path $src | Out-Null
            Set-Content -LiteralPath (Join-Path $src '.gitleaksignore') -Value 'x:y:z:1'
            $r = Invoke-Scan -Arguments @{ EventName = 'push'; Before = ('0' * 40); Sha = $script:Shas[2]; RepoPath = $src }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*\.gitleaksignore'
            $r.Calls.Count | Should -Be 0
        }

        It 'eine .gitleaksignore nur im Arbeitsordner (nicht im RepoPath): Exitcode 2 (gitleaks liest sie dort)' {
            $work = Join-Path $TestDrive 'arbeitsordner'
            New-Item -ItemType Directory -Path $work | Out-Null
            Set-Content -LiteralPath (Join-Path $work '.gitleaksignore') -Value 'x:y:z:1'
            $r = Invoke-Scan -Cwd $work -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[2] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*\.gitleaksignore'
            $r.Calls.Count | Should -Be 0
        }

        It 'Arbeitsordner = RepoPath in anderer Schreibweise (abschließender Trenner): .gitleaksignore wird abgelehnt (Schutznetz, Vergleich siehe Pfadnormalisierung)' {
            $src = Join-Path $TestDrive 'gleicher-ordner'
            New-Item -ItemType Directory -Path $src | Out-Null
            Set-Content -LiteralPath (Join-Path $src '.gitleaksignore') -Value 'x:y:z:1'
            $variant = $src + [IO.Path]::DirectorySeparatorChar
            if ($IsWindows) { $variant = $variant.ToUpperInvariant() }
            $r = Invoke-Scan -Cwd $src -Arguments @{ EventName = 'push'; Before = ('0' * 40); Sha = $script:Shas[2]; RepoPath = $variant }
            $r.ExitCode | Should -Be 2
            ([regex]::Matches($r.Output, '::error::')).Count | Should -Be 1
            $r.Calls.Count | Should -Be 0
        }
    }

    Context 'Pfadnormalisierung (ConvertTo-NormalizedPath, aus dem Skript geladen)' {
        BeforeAll {
            $script:ScriptUnderTest = $script:ScriptPath
            # Helfer per AST aus dem Skript holen (kein Nachbau im Test): $pathComparison und die genannten Funktionen
            $parsed = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptUnderTest, [ref]$null, [ref]$null)
            $pieces = @($parsed.FindAll({ param($n) ($n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$pathComparison') -or ($n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('ConvertTo-NormalizedPath')) }, $true))
            $pieces.Count | Should -Be (1 + @('ConvertTo-NormalizedPath').Count)
            . ([scriptblock]::Create(($pieces | ForEach-Object { $_.Extent.Text }) -join "`n"))
        }

        It 'Wurzelordner behält den Trenner (C:\ bzw. /), nicht "C:" oder leer' {
            $root = [IO.Path]::GetPathRoot($TestDrive)
            ConvertTo-NormalizedPath $root | Should -Be $root
        }

        It 'abschließender Trenner entfällt bei einem Ordner, der keine Wurzel ist' {
            ConvertTo-NormalizedPath ($TestDrive + [IO.Path]::DirectorySeparatorChar) | Should -Be (ConvertTo-NormalizedPath $TestDrive)
            ConvertTo-NormalizedPath ($TestDrive + [IO.Path]::DirectorySeparatorChar) | Should -Not -Match '[\\/]$'
        }

        It 'Vergleich ignoriert die Groß-/Kleinschreibung unter Windows' -Skip:(-not $IsWindows) {
            [string]::Equals((ConvertTo-NormalizedPath $TestDrive.ToUpperInvariant()), (ConvertTo-NormalizedPath $TestDrive.ToLowerInvariant()), $pathComparison) | Should -BeTrue
        }

        It 'Vergleich unterscheidet die Groß-/Kleinschreibung außerhalb von Windows' -Skip:$IsWindows {
            [string]::Equals('/a/B', '/a/b', $pathComparison) | Should -BeFalse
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

        It 'Fund: Sonderzeichen im Dateinamen werden in der Annotation nach den Workflow-Regeln escaped' {
            $finding = $script:Finding.Clone()
            $finding['File'] = 'a,b:c%d.txt'
            $r = Invoke-Scan -Fake @{ report = @($finding) } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match ([regex]::Escape('::error file=a%2Cb%3Ac%25d.txt,line=7::'))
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

        It 'fehlende Berichtsdatei trotz Exitcode 0: Exitcode 2 statt stiller Erfolg' {
            $r = Invoke-Scan -Fake @{ noReport = $true } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*keinen Bericht'
        }

        It 'leerer Bericht (0 Byte) trotz Exitcode 0: Exitcode 2 statt stiller Erfolg' {
            $r = Invoke-Scan -Fake @{ reportRaw = '' } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*Bericht.*leer'
        }

        It 'Bericht nur aus Leerraum: Exitcode 2' {
            $r = Invoke-Scan -Fake @{ reportRaw = "  `n " } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*Bericht.*leer'
        }

        It 'unlesbares JSON im Bericht: Exitcode 2' {
            $r = Invoke-Scan -Fake @{ reportRaw = '[{ kaputt' } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*nicht lesbar'
        }

        It 'gültiges JSON, das kein Array ist (<Raw>): Exitcode 2 mit klarer Meldung' -ForEach @(
            @{ Raw = '{}' }, @{ Raw = 'null' }, @{ Raw = '42' }
        ) {
            $r = Invoke-Scan -Fake @{ reportRaw = $Raw } -Arguments @{ EventName = 'push'; Before = $script:Shas[0]; Sha = $script:Shas[1] }
            $r.ExitCode | Should -Be 2
            $r.Output | Should -Match '::error::.*kein JSON-Array'
        }
    }
}
