#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Sicherheits-Tests fuer Invoke-ReleaseConflictFix.ps1 (#283): core.autocrlf, Unterordner,
    bereits committete Merge-Commits. Echtes git in Wegwerf-Repos, Fake-gh.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..' '..' 'PluginPath.ps1')
    $script:ScriptPath = Join-Path $script:KAgentsPlugin 'tools' 'releaseflow' 'Invoke-ReleaseConflictFix.ps1'
    . $script:ScriptPath
    . (Join-Path $PSScriptRoot 'ConflictFixTestHelpers.ps1')

    function script:Write-Lf {
        param([string]$Name, [string]$Text)
        [IO.File]::WriteAllText((Join-Path $script:Repo.Work $Name), $Text)
    }
    function script:Set-AutoCrlf {
        param([string]$Mode)
        if ($Mode -eq 'unset') {
            Invoke-RepoGit $script:Repo.Work @('config', '--unset', 'core.autocrlf') | Out-Null
        } else {
            Invoke-RepoGit $script:Repo.Work @('config', 'core.autocrlf', $Mode) | Out-Null
        }
    }
    function script:Invoke-CompleteQuiet {
        param([switch]$CreatePr)
        Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -CreatePr:$CreatePr 6>&1 3>$null | Out-Null
    }
    $script:Markers = "<<<<<<< HEAD`na`n=======`nb`n>>>>>>> origin/master`n"
}

AfterAll {
    # Nicht 'Function:/global:gh': der Pfad trifft nichts, und die Attrappe bliebe fuer alle weiteren Testdateien stehen (#306)
    Remove-Item -Path 'Function:gh' -ErrorAction Stop
    Remove-Variable -Name GhCalls, GhPrListJson, GhPrListQueue, GhCreateFails -Scope Global -ErrorAction SilentlyContinue
    Set-Location $script:Root
    if ($script:Root -and (Test-Path $script:Root)) { Remove-Item $script:Root -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'Invoke-ReleaseConflictFix Sicherheit' {

    BeforeEach {
        $global:GhCalls = @()
        $global:GhPrListJson = '[]'
        $global:GhPrListQueue = @()
        $global:GhCreateFails = $false
    }
    AfterEach { Set-Location $script:Root }

    Context 'core.autocrlf=<Mode>' -ForEach @(@{ Mode = 'unset' }, @{ Mode = 'true' }, @{ Mode = 'input' }) {

        It 'verweigert, wenn von zwei Konflikt-Dateien nur die eine geloest ist' {
            Enter-Repo -FileName 'a.txt' -SecondConflict
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-AutoCrlf $Mode
            $branch = Get-FixBranch
            $head = Get-Head
            Write-Lf 'g.txt' "geloest`n"

            { Invoke-CompleteQuiet } | Should -Throw '*a.txt*'

            Get-Head | Should -Be $head
            Test-OriginBranch $branch | Should -BeFalse
        }

        It 'verweigert eine einzelne Datei mit Markern, die mit LF gespeichert ist' {
            Enter-Repo -FileName 'a.txt'
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-AutoCrlf $Mode
            $head = Get-Head
            Write-Lf 'a.txt' $script:Markers

            { Invoke-CompleteQuiet } | Should -Throw '*a.txt*'

            Get-Head | Should -Be $head
        }

        It 'pusht, wenn alle Konflikt-Dateien mit LF geloest sind' {
            Enter-Repo -FileName 'a.txt' -SecondConflict
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Set-AutoCrlf $Mode
            $branch = Get-FixBranch
            Write-Lf 'a.txt' "geloest`n"
            Write-Lf 'g.txt' "geloest`n"

            Invoke-CompleteQuiet

            Test-OriginBranch $branch | Should -BeTrue
        }
    }

    Context 'Aufruf aus einem Unterordner' {
        BeforeEach { }

        It 'verweigert Marker in Textdateien' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $sub = Join-Path $script:Repo.Work 'unter'
            New-Item -ItemType Directory -Path $sub | Out-Null
            Set-Location $sub
            { Invoke-CompleteQuiet } | Should -Throw '*f.txt*'
        }

        It 'verweigert einen unentschiedenen Binaer-Konflikt' {
            Enter-Repo -Binary
            $sub = Join-Path $script:Repo.Work 'unter'
            New-Item -ItemType Directory -Path $sub | Out-Null
            Set-Location $sub
            $out = Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-String
            $out | Should -Match 'bin\.dat'
            Write-Lf 'f.txt' "geloest`n"
            $head = Get-Head

            { Invoke-CompleteQuiet } | Should -Throw '*bin.dat*'

            Get-Head | Should -Be $head
        }

        It 'verweigert einen unentschiedenen modify/delete-Konflikt' {
            Enter-Repo -ModifyDelete
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Write-Lf 'f.txt' "geloest`n"
            $sub = Join-Path $script:Repo.Work 'unter'
            New-Item -ItemType Directory -Path $sub | Out-Null
            Set-Location $sub
            { Invoke-CompleteQuiet } | Should -Throw '*del.txt*'
        }

        It 'nennt unversionierte Dateien des ganzen Repos in der Warnung' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            Write-Lf 'f.txt' "geloest`n"
            Write-Lf 'streuner.txt' 'x'
            $sub = Join-Path $script:Repo.Work 'unter'
            New-Item -ItemType Directory -Path $sub | Out-Null
            Set-Location $sub

            $null = Invoke-Complete -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' -WarningVariable warn 6>&1 3>$null

            ($warn -join ' ') | Should -Match 'streuner\.txt'
        }
    }

    Context 'Bereits committeter Merge' {
        It 'verweigert einen von Hand committeten Merge mit Markern und pusht nichts' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = Get-FixBranch
            Write-Lf 'f.txt' $script:Markers
            Invoke-RepoGit $script:Repo.Work @('add', '-A') | Out-Null
            Invoke-RepoGit $script:Repo.Work @('commit', '-q', '-m', 'merge von hand') | Out-Null

            { Invoke-CompleteQuiet } | Should -Throw '*f.txt*'

            Test-OriginBranch $branch | Should -BeFalse
        }

        It 'pusht einen von Hand committeten, sauberen Merge (Markerzeile der Quelle zaehlt nicht)' {
            Enter-Repo
            Invoke-Prepare -ReleaseBranch 'release/v1.0.0' -SourceBranch 'master' 6>&1 | Out-Null
            $branch = Get-FixBranch
            Write-Lf 'f.txt' "geloest`n"
            Invoke-RepoGit $script:Repo.Work @('add', '-A') | Out-Null
            Invoke-RepoGit $script:Repo.Work @('commit', '-q', '-m', 'merge von hand') | Out-Null

            Invoke-CompleteQuiet

            Test-OriginBranch $branch | Should -BeTrue
        }
    }

    Context 'Fail-closed' {
        It 'ein von git gemeldeter Pfad, der fehlt und nicht als geloescht gilt, ist ein Fehler' {
            { Read-WorktreeLine -Path 'gibt-es-nicht.txt' -DeletedPaths @() } | Should -Throw '*gibt-es-nicht.txt*'
        }
    }
}
