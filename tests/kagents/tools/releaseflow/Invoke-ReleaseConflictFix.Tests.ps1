#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Pester-Tests fuer Invoke-ReleaseConflictFix.ps1 (#283).
.DESCRIPTION
    Ende-zu-Ende mit echtem git in Wegwerf-Repos (lokales Bare-Repo als origin) und einer
    Fake-gh-Funktion, die alle Aufrufe aufzeichnet. Das Skript wird dot-sourced; die
    InvocationName-Pruefung verhindert dabei jede Ausfuehrung.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..' '..' 'PluginPath.ps1')
    $script:ScriptPath = Join-Path $script:KAgentsPlugin 'tools' 'releaseflow' 'Invoke-ReleaseConflictFix.ps1'
    $script:HookPath   = Join-Path $script:KAgentsPlugin 'hooks' 'commit-msg.ps1'
    . $script:ScriptPath

    . (Join-Path $PSScriptRoot 'ConflictFixTestHelpers.ps1')
}

AfterAll {
    # Nicht 'Function:/global:gh': der Pfad trifft nichts, und die Attrappe bliebe fuer alle weiteren Testdateien stehen (#306)
    Remove-Item -Path 'Function:gh' -ErrorAction Stop
    Remove-Variable -Name GhCalls, GhPrListJson, GhPrListQueue, GhCreateFails -Scope Global -ErrorAction SilentlyContinue
    Set-Location $PSScriptRoot
    if ($script:Root -and (Test-Path $script:Root)) { Remove-Item $script:Root -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'Invoke-ReleaseConflictFix Ende-zu-Ende' {

    BeforeEach {
        $global:GhCalls = @()
        $global:GhPrListJson = '[]'
        $global:GhPrListQueue = @()
        $global:GhCreateFails = $false
        $script:Repo = New-ConflictRepo
        Push-Location $script:Repo.Work
    }
    AfterEach { Pop-Location }

    Context '-Complete ohne -CreatePr' {
        It 'pusht den Branch, legt keinen PR an und nennt den naechsten Schritt' {
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = (Invoke-RepoGit $script:Repo.Work @('rev-parse', '--abbrev-ref', 'HEAD')) | Select-Object -First 1
            $branch | Should -Match '^fix/conflict-'
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline

            $out = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-String

            (Invoke-RepoGit $script:Repo.Origin @('rev-parse', '--verify', "refs/heads/$branch")) | Should -Not -BeNullOrEmpty
            (Get-GhCalls 'pr create').Count | Should -Be 0
            (Get-GhCalls 'pr merge').Count  | Should -Be 0
            $out | Should -Match 'auto-pr\.yml'
            $out | Should -Match '-CreatePr'
        }

        It 'erzeugt eine Commit-Nachricht, die den commit-msg-Hook besteht' {
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null

            $msgFile = Join-Path $script:Root 'msg.txt'
            (Invoke-RepoGit $script:Repo.Work @('log', '-1', '--format=%B')) -join "`n" | Set-Content -Path $msgFile -NoNewline
            (Get-Content $msgFile -Raw) | Should -Match '^fix\(release\): merge-konflikte release/v1\.0\.0 <- master'
            & $script:Pwsh -NoProfile -File $script:HookPath $msgFile 2>&1 | Out-Null
            $LASTEXITCODE | Should -Be 0
        }
    }

    Context '-Complete -CreatePr' {
        It 'legt genau einen PR gegen den Release-Branch an, ohne Auto-Merge' {
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline

            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr 6>&1 | Out-Null

            $creates = Get-GhCalls 'pr create'
            $creates.Count | Should -Be 1
            $c = $creates[0]
            $c[($c.IndexOf('--base')) + 1]  | Should -Be 'release/v1.0.0'
            $c[($c.IndexOf('--title')) + 1] | Should -Be 'fix(release): merge-konflikte release/v1.0.0 <- master'
            ($global:GhCalls | ForEach-Object { $_ -join ' ' }) -join "`n" | Should -Not -Match '--auto'
            (Get-GhCalls 'pr merge').Count | Should -Be 0
        }

        It 'meldet einen schon vorhandenen PR mit URL und legt keinen zweiten an' {
            $global:GhPrListJson = '[{"url":"https://example.test/pull/7","baseRefName":"release/v1.0.0"}]'
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline

            $out = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr 6>&1 3>&1 | Out-String

            (Get-GhCalls 'pr create').Count | Should -Be 0
            $out | Should -Match 'https://example\.test/pull/7'
        }

        It 'warnt deutlich, wenn der vorhandene PR eine andere Basis hat, und aendert ihn nicht' {
            $global:GhPrListJson = '[{"url":"https://example.test/pull/8","baseRefName":"dev/v1.0.0"}]'
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline

            $null = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr -WarningVariable warn 6>&1 3>$null

            ($warn -join ' ') | Should -Match 'dev/v1\.0\.0'
            ($warn -join ' ') | Should -Match 'release/v1\.0\.0'
            (Get-GhCalls 'pr create').Count | Should -Be 0
            (Get-GhCalls 'pr edit').Count   | Should -Be 0
        }
    }

    Context 'Sicherheitspruefungen' {
        It 'verweigert bei verbliebenen Konfliktmarkern, nennt die Datei und committet/pusht nichts' {
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = (Invoke-RepoGit $script:Repo.Work @('rev-parse', '--abbrev-ref', 'HEAD')) | Select-Object -First 1
            $headBefore = (Invoke-RepoGit $script:Repo.Work @('rev-parse', 'HEAD')) | Select-Object -First 1

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } |
                Should -Throw '*f.txt*'

            ((Invoke-RepoGit $script:Repo.Work @('rev-parse', 'HEAD')) | Select-Object -First 1) | Should -Be $headBefore
            { Invoke-RepoGit $script:Repo.Origin @('rev-parse', '--verify', "refs/heads/$branch") } | Should -Throw
            (Invoke-RepoGit $script:Repo.Work @('diff', '--name-only', '--diff-filter=U')) | Should -Contain 'f.txt'
        }

        It 'ignoriert Markdown-Unterstreichungen in Dateien ausserhalb des Konflikts' {
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Set-Content -Path (Join-Path $script:Repo.Work 'notes.md') -Value "Titel`n======="

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Not -Throw
        }

        It 'verweigert auf einem Branch ohne fix/-Praefix' {
            Set-Content -Path (Join-Path $script:Repo.Work 'f.txt') -Value 'aenderung' -NoNewline
            $headBefore = (Invoke-RepoGit $script:Repo.Work @('rev-parse', 'HEAD')) | Select-Object -First 1

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } |
                Should -Throw '*fix/*'

            ((Invoke-RepoGit $script:Repo.Work @('rev-parse', 'HEAD')) | Select-Object -First 1) | Should -Be $headBefore
            (Invoke-RepoGit $script:Repo.Work @('diff', '--cached', '--name-only')) | Should -BeNullOrEmpty
        }
    }
}

Describe 'Invoke-ReleaseConflictFix Nachbesserungen' {

    BeforeEach {
        $global:GhCalls = @()
        $global:GhPrListJson = '[]'
        $global:GhPrListQueue = @()
        $global:GhCreateFails = $false
    }
    AfterEach { Pop-Location }


    Context 'Dateinamen mit Umlauten' {
        It 'listet die Datei in -Prepare und verweigert bei Markern darin' {
            Enter-Repo -FileName 'grün.txt'
            $out = Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-String
            $out | Should -Match 'grün\.txt'
            $branch = Get-FixBranch
            $head = Get-Head

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Throw '*grün.txt*'

            Get-Head | Should -Be $head
            Test-OriginBranch $branch | Should -BeFalse
        }

        It 'committet und pusht die geloeste Datei' {
            Enter-Repo -FileName 'grün.txt'
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = Get-FixBranch
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'grün.txt') -Value 'geloest' -NoNewline
            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Test-OriginBranch $branch | Should -BeTrue
        }
    }

    Context 'Vorschlag fuer den naechsten Aufruf (#308)' {
        It 'Quelle <Source>: -Prepare und -Complete schlagen einen Aufruf vor, der dieselbe Quelle nutzt' -TestCases @(
            @{ Source = 'master'; Expected = '' }
            @{ Source = 'main'; Expected = " -SourceBranch 'main'" }
            @{ Source = "hotfix/it's"; Expected = " -SourceBranch 'hotfix/it''s'" }
        ) {
            Enter-Repo
            if ($Source -ne 'master') { Invoke-RepoGit $script:Repo.Work @('push', 'origin', "master:refs/heads/$Source") | Out-Null }
            $out = Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch $Source 6>&1 | Out-String -Width 4000
            $out | Should -Match ([regex]::Escape(".\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch 'release/v1.0.0'$Expected -Complete"))
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            $out = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch $Source 6>&1 | Out-String -Width 4000
            $out | Should -Match ([regex]::Escape(".\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch 'release/v1.0.0'$Expected -Complete -CreatePr"))
            # Der Vorschlag ist gueltiges PowerShell und nennt genau diese Quelle
            $line = @($out -split '\r?\n' | Where-Object { $_ -match 'Invoke-ReleaseConflictFix\.ps1' })[0].Trim()
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($line, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
            $values = @($ast.EndBlock.Statements[0].PipelineElements[0].CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] } | ForEach-Object Value)
            if ($Source -eq 'master') { $values | Should -Not -Contain 'master' } else { $values | Should -Contain $Source }
        }
    }

    Context 'Wiederholung und Zustandspruefung' {
        It '-Complete gefolgt von -Complete -CreatePr ueberspringt den Commit und legt den PR an' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $head = Get-Head

            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr 6>&1 | Out-Null

            Get-Head | Should -Be $head
            (Get-GhCalls 'pr create').Count | Should -Be 1
        }

        It 'ein Wiederholungslauf nach fehlgeschlagenem Push pusht ohne neuen Commit' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = Get-FixBranch
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Invoke-RepoGit $script:Repo.Work @('config', 'remote.origin.pushurl', (Join-Path $script:Root 'gibt-es-nicht.git')) | Out-Null
            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Throw
            $head = Get-Head
            Invoke-RepoGit $script:Repo.Work @('config', '--unset', 'remote.origin.pushurl') | Out-Null

            Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null

            Get-Head | Should -Be $head
            Test-OriginBranch $branch | Should -BeTrue
        }

        It 'verweigert, wenn der Branch keine Commits ueber den Release-Branch hinaus hat' {
            Enter-Repo
            Invoke-RepoGit $script:Repo.Work @('fetch', 'origin') | Out-Null
            Invoke-RepoGit $script:Repo.Work @('checkout', '-b', 'fix/leer', 'origin/release/v1.0.0') | Out-Null
            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Throw '*Commits*'
            Test-OriginBranch 'fix/leer' | Should -BeFalse
        }

        It 'verweigert fremde Aenderungen ohne laufenden Merge und committet nichts' {
            Enter-Repo
            Invoke-RepoGit $script:Repo.Work @('checkout', '-b', 'fix/fremd') | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'fremd' -NoNewline
            $head = Get-Head

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Throw '*Merge*'

            Get-Head | Should -Be $head
            Test-OriginBranch 'fix/fremd' | Should -BeFalse
        }

        It '-Prepare mit unbekanntem Source-Branch wirft mit der git-Meldung und nennt den Branch' {
            Enter-Repo
            { Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'gibtsnicht' 6>&1 | Out-Null } |
                Should -Throw '*gibtsnicht*fix/conflict-*'
        }

        It '-Prepare ohne Konflikt warnt, bricht den Merge ab und wirft nicht' {
            Enter-Repo -Clean
            $null = Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -WarningVariable warn 6>&1 3>$null
            ($warn -join ' ') | Should -Match 'nicht erforderlich'
            git -C $script:Repo.Work rev-parse -q --verify MERGE_HEAD 2>&1 | Out-Null
            $LASTEXITCODE | Should -Not -Be 0
        }
    }

    Context 'Marker in bereits gestageten Dateien' {
        It 'verweigert, laesst den Zustand fortsetzbar und committet nichts' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value "<<<<<<< HEAD`na`n=======`nb`n>>>>>>> origin/master" -NoNewline
            Invoke-RepoGit $script:Repo.Work @('add', 'f.txt') | Out-Null
            $head = Get-Head

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Throw '*f.txt*'

            Get-Head | Should -Be $head
            git -C $script:Repo.Work rev-parse -q --verify MERGE_HEAD 2>&1 | Out-Null
            $LASTEXITCODE | Should -Be 0

            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Not -Throw
        }

        It 'blockiert nicht wegen einer Markerzeile, die beide Seiten unveraendert enthalten' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Invoke-RepoGit $script:Repo.Work @('add', 'f.txt') | Out-Null
            (Get-Content -LiteralPath (Join-Path $script:Repo.Work 'doc.md') -Raw) | Should -Match 'legit-beispiel'
            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Not -Throw
        }
    }

    Context 'Konflikte ohne Marker' {
        It 'verweigert bei modify/delete ohne Entscheidung und nennt die Datei' {
            Enter-Repo -ModifyDelete
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            $head = Get-Head

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 3>$null | Out-Null } | Should -Throw '*del.txt*git rm*'

            Get-Head | Should -Be $head
            Invoke-RepoGit $script:Repo.Work @('rm', '-q', 'del.txt') | Out-Null
            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null } | Should -Not -Throw
        }
    }

    Context 'gh und unversionierte Dateien' {
        It '-CreatePr ohne gh bricht vor Commit und Push ab' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = Get-FixBranch
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            $head = Get-Head
            Mock Test-GhAvailable { $false }

            { Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr 6>&1 | Out-Null } | Should -Throw '*gh*'

            Get-Head | Should -Be $head
            Test-OriginBranch $branch | Should -BeFalse
        }

        It 'warnt vor unversionierten Dateien und nimmt sie nicht mit' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'streuner.txt') -Value 'x' -NoNewline

            $null = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -WarningVariable warn 6>&1 3>$null

            ($warn -join ' ') | Should -Match 'streuner\.txt'
            (Invoke-RepoGit $script:Repo.Work @('ls-tree', '-r', '--name-only', 'HEAD')) | Should -Not -Contain 'streuner.txt'
        }
    }

    Context 'Race mit auto-pr.yml' {
        It 'meldet den danach gefundenen PR, wenn das Anlegen fehlschlaegt' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo.Work 'f.txt') -Value 'geloest' -NoNewline
            $global:GhCreateFails = $true
            $global:GhPrListQueue = @('[]', '[{"url":"https://example.test/pull/9","baseRefName":"release/v1.0.0"}]')

            $out = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr 6>&1 3>&1 | Out-String

            (Get-GhCalls 'pr create').Count | Should -Be 1
            $out | Should -Match 'https://example\.test/pull/9'
        }
    }
}

Describe 'Invoke-ReleaseConflictFix Aufrufpruefung' {
    It 'laesst sich dot-sourcen ohne Seiteneffekt' {
        Get-Command Invoke-Complete -ErrorAction Stop | Should -Not -BeNullOrEmpty
    }

    It '-CreatePr ohne -Complete ist ein klarer Fehler mit Exitcode ungleich 0' {
        $out = & $script:Pwsh -NoProfile -File $script:ScriptPath -ReleaseBranch 'release/v1.0.0' -Prepare -CreatePr 2>&1 | Out-String
        $LASTEXITCODE | Should -Not -Be 0
        $out | Should -Match '-CreatePr'
        $out | Should -Match '-Complete'
    }

    It 'ohne Modus gibt es einen Fehler mit Exitcode ungleich 0' {
        $null = & $script:Pwsh -NoProfile -File $script:ScriptPath -ReleaseBranch 'release/v1.0.0' 2>&1
        $LASTEXITCODE | Should -Not -Be 0
    }

    It 'ohne -ReleaseBranch gibt es einen Fehler mit Exitcode ungleich 0' {
        $null = & $script:Pwsh -NoProfile -File $script:ScriptPath -Prepare 2>&1
        $LASTEXITCODE | Should -Not -Be 0
    }
}
