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
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Invoke-ReleaseConflictFix.ps1'
    $script:HookPath   = Join-Path $PSScriptRoot '..' '..' '..' 'hooks' 'commit-msg.ps1'
    . $script:ScriptPath

    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("rcf-tests-" + [guid]::NewGuid().ToString('N').Substring(0, 12))
    New-Item -ItemType Directory -Path $script:Root | Out-Null
    $script:Counter = 0
    $script:Pwsh = (Get-Process -Id $PID).Path

    function global:gh {
        $global:GhCalls += , @($args)
        $global:LASTEXITCODE = 0
        if ($args[0] -eq 'pr' -and $args[1] -eq 'list')   { return $global:GhPrListJson }
        if ($args[0] -eq 'pr' -and $args[1] -eq 'create') { return 'https://example.test/pull/42' }
        return ''
    }

    function script:Invoke-RepoGit {
        param([string]$Dir, [string[]]$GitArgs)
        $out = git -C $Dir @GitArgs 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') fehlgeschlagen: $out" }
        return $out
    }

    # Baut origin (bare) + Arbeitsklon mit Konflikt zwischen release/v1.0.0 und master.
    function script:New-ConflictRepo {
        $script:Counter++
        $base   = Join-Path $script:Root "r$($script:Counter)"
        $origin = Join-Path $base 'origin.git'
        $work   = Join-Path $base 'work'
        New-Item -ItemType Directory -Path $base | Out-Null
        git init --bare -b master $origin 2>&1 | Out-Null
        git init -b master $work 2>&1 | Out-Null
        $hooks = Join-Path $base 'nohooks'
        New-Item -ItemType Directory -Path $hooks | Out-Null
        Invoke-RepoGit $work @('config', 'user.email', 'test@example.test') | Out-Null
        Invoke-RepoGit $work @('config', 'user.name', 'Test') | Out-Null
        Invoke-RepoGit $work @('config', 'core.autocrlf', 'false') | Out-Null
        Invoke-RepoGit $work @('config', 'commit.gpgsign', 'false') | Out-Null
        Invoke-RepoGit $work @('config', 'core.hooksPath', $hooks) | Out-Null
        Invoke-RepoGit $work @('remote', 'add', 'origin', $origin) | Out-Null
        Set-Content -Path (Join-Path $work 'f.txt') -Value 'basis' -NoNewline
        Invoke-RepoGit $work @('add', '-A') | Out-Null
        Invoke-RepoGit $work @('commit', '-m', 'base') | Out-Null
        Invoke-RepoGit $work @('push', '-u', 'origin', 'master') | Out-Null
        Invoke-RepoGit $work @('checkout', '-b', 'release/v1.0.0') | Out-Null
        Set-Content -Path (Join-Path $work 'f.txt') -Value 'release-seite' -NoNewline
        Invoke-RepoGit $work @('commit', '-am', 'release change') | Out-Null
        Invoke-RepoGit $work @('push', 'origin', 'release/v1.0.0') | Out-Null
        Invoke-RepoGit $work @('checkout', 'master') | Out-Null
        Set-Content -Path (Join-Path $work 'f.txt') -Value 'master-seite' -NoNewline
        Invoke-RepoGit $work @('commit', '-am', 'master change') | Out-Null
        Invoke-RepoGit $work @('push', 'origin', 'master') | Out-Null
        return [pscustomobject]@{ Origin = $origin; Work = $work }
    }

    function script:Get-GhCalls {
        param([string]$Verb)
        $found = @($global:GhCalls | Where-Object { "$($_[0]) $($_[1])" -eq $Verb })
        Write-Output -NoEnumerate $found
    }
}

AfterAll {
    Remove-Item -Path 'Function:/global:gh' -ErrorAction SilentlyContinue
    Remove-Variable -Name GhCalls, GhPrListJson -Scope Global -ErrorAction SilentlyContinue
    Set-Location $PSScriptRoot
    if ($script:Root -and (Test-Path $script:Root)) { Remove-Item $script:Root -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'Invoke-ReleaseConflictFix Ende-zu-Ende' {

    BeforeEach {
        $global:GhCalls = @()
        $global:GhPrListJson = '[]'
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
