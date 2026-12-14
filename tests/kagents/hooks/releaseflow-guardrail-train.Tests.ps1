#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Tests fuer Check 0 des Guardrails (git push ohne Zug) und die gemeinsame Zug-Erkennung (#285).
.DESCRIPTION
    gh wird durch Fake-Gh.ps1 ersetzt (Temp-Ordner am Anfang von PATH). Das echte GitHub wird nie
    angesprochen. Die Szenarien laufen fuer Bash und PowerShell sowie gegen Get-ReleaseTrain.ps1.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-train-$(New-Guid)"
    New-Item -ItemType Directory -Path $script:TempRoot | Out-Null
    $env:CLAUDE_PLUGIN_ROOT = Join-Path $script:TempRoot 'plugin-root'
    $env:CLAUDE_PLUGIN_DATA = Join-Path $script:TempRoot 'plugin-data'
    Remove-Item Env:RELEASEFLOW_BYPASS -ErrorAction SilentlyContinue

    $script:HooksDir = (Resolve-Path (Join-Path $script:KAgentsPlugin 'hooks')).Path
    $script:GuardPath = Join-Path $script:HooksDir 'releaseflow-guardrail.ps1'
    $script:TrainTool = Join-Path $script:HooksDir '..' 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1'

    # Fake-gh: unter Windows als gh.ps1, sonst ueber einen sh-Aufrufer namens gh
    $script:FakeBin = Join-Path $script:TempRoot 'bin'
    New-Item -ItemType Directory -Path $script:FakeBin | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'Fake-Gh.ps1') (Join-Path $script:FakeBin 'Fake-Gh.ps1')
    if ($IsWindows) {
        Copy-Item (Join-Path $PSScriptRoot 'Fake-Gh.ps1') (Join-Path $script:FakeBin 'gh.ps1')
    } else {
        $shim = Join-Path $script:FakeBin 'gh'
        Set-Content -LiteralPath $shim -Encoding utf8NoBOM -Value @(
            '#!/bin/sh'
            'exec pwsh -NoProfile -NonInteractive -File "$(dirname "$0")/Fake-Gh.ps1" "$@"'
        )
        chmod +x $shim
    }

    # Repo mit origin-Remote und Feature-Branch
    $script:Repo = Join-Path $script:TempRoot 'repo'
    New-Item -ItemType Directory -Path (Join-Path $script:Repo '.github') | Out-Null
    Set-Content -Path (Join-Path $script:Repo '.github' 'releaseflow.json') -Value '{}' -Encoding utf8
    git -C $script:Repo init --quiet 2>$null | Out-Null
    git -C $script:Repo config user.email 'test@test.com' 2>$null | Out-Null
    git -C $script:Repo config user.name 'Test' 2>$null | Out-Null
    Set-Content -Path (Join-Path $script:Repo 'README.md') -Value '# test' -Encoding utf8
    git -C $script:Repo add . 2>$null | Out-Null
    git -C $script:Repo commit -m 'init' --quiet 2>$null | Out-Null
    git -C $script:Repo checkout -b 'feature/x' --quiet 2>$null | Out-Null
    git -C $script:Repo remote add origin 'https://github.com/Owner/Repo.git' 2>$null | Out-Null

    $script:Scenarios = . (Join-Path $PSScriptRoot train-scenarios.ps1)

    # Fuehrt $Body mit Fake-gh im PATH und Szenario-Datei aus
    function script:Use-FakeGh([hashtable]$Data, [scriptblock]$Body) {
        $dataFile = Join-Path $script:TempRoot "scenario-$(New-Guid).json"
        $callsFile = Join-Path $script:TempRoot "calls-$(New-Guid).log"
        $Data['calls'] = $callsFile
        $Data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $dataFile -Encoding utf8
        $prevPath = $env:PATH
        $env:PATH = $script:FakeBin + [System.IO.Path]::PathSeparator + $env:PATH
        $env:KAGENTS_FAKE_GH_DATA = $dataFile
        try { & $Body $callsFile }
        finally {
            $env:PATH = $prevPath
            Remove-Item Env:KAGENTS_FAKE_GH_DATA -ErrorAction SilentlyContinue
        }
    }

    function script:Invoke-Guard([string]$Command, [string]$ToolName = 'Bash', [string]$GuardPath = $script:GuardPath) {
        @{
            tool_name  = $ToolName
            session_id = 'test'
            cwd        = $script:Repo
            tool_input = @{ command = $Command }
        } | ConvertTo-Json -Compress -Depth 10 |
            pwsh -NoProfile -NonInteractive -File $GuardPath 2>$null
    }

    function script:Test-Blocked($Output) {
        $text = (@($Output) -join '')
        if (-not $text) { return $false }
        ($text | ConvertFrom-Json).decision -eq 'block'
    }

    # Get-ReleaseTrain.ps1 als eigenstaendiges Skript (volle Ausgabe), letzte Zeile = JSON
    function script:Get-TrainAnswer {
        $cmd = '$r = & $env:KAGENTS_TRAIN_TOOL -Repo "Owner/Repo" 6>$null; $r | Select-Object Phase, Version, TrainState, DraftVisible, PushAllowed, AllowedBranches, AllowedTarget, DevBranch, ReleaseBranch | ConvertTo-Json -Compress'
        $env:KAGENTS_TRAIN_TOOL = $script:TrainTool
        try { $out = pwsh -NoProfile -NonInteractive -Command $cmd 2>$null } finally { Remove-Item Env:KAGENTS_TRAIN_TOOL -ErrorAction SilentlyContinue }
        (@($out)[-1]) | ConvertFrom-Json
    }
}

AfterAll {
    Remove-Item $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
}

Describe 'Check 0: git push und Zug-Erkennung (#285)' {

    Context 'Guardrail-Entscheidung' {
        # Bash laeuft in 'Konsistenz' ueber alle Szenarien; hier PowerShell (haelt die Laufzeit kurz)
        It 'PowerShell, Szenario <Name>: Block ohne Zug und fuer feature/* ab dem Freeze' -ForEach (. (Join-Path $PSScriptRoot 'train-scenarios.ps1')) {
            $blocked = Use-FakeGh $Data {
                Test-Blocked (Invoke-Guard 'git push -u origin feature/x' 'PowerShell')
            }
            $blocked | Should -Be ($Expect -eq 'None' -or $Name -match '^(Freeze|Beta)')
        }
    }

    Context 'Blocktext' {
        It 'nennt die Regel und den plan-release-Aufruf' {
            $out = Use-FakeGh $script:Scenarios[4].Data { Invoke-Guard 'git push origin feature/x' }
            $reason = ($out | ConvertFrom-Json).reason
            $reason | Should -Match 'plan-release\.yml'
            $reason | Should -Match 'Milestone'
            $reason | Should -Match 'Draft'
            $reason | Should -Match 'RELEASEFLOW_BYPASS'
        }
    }

    Context 'Nach dem Freeze (#308)' {
        It '<Scenario>: feature/* wird blockiert, fix/* nicht' -TestCases @(
            @{ Scenario = 'Freeze' }, @{ Scenario = 'Beta (Freeze- und Beta-Tag)' }, @{ Scenario = 'Beta mit Punkt im Tag' }
        ) {
            $data = ($script:Scenarios | Where-Object { $_.Name -eq $Scenario }).Data
            $out = Use-FakeGh $data { Invoke-Guard 'git push origin feature/x' }
            $out | Should -Not -BeNullOrEmpty
            $reason = ($out | ConvertFrom-Json).reason
            $reason | Should -Match "Branch 'feature/x'"
            $reason | Should -Match 'fix/\*'
            $reason | Should -Match 'RELEASEFLOW_BYPASS'
            git -C $script:Repo checkout -B 'fix/x' --quiet 2>$null | Out-Null
            try { Use-FakeGh $data { Invoke-Guard 'git push origin fix/x' } | Should -BeNullOrEmpty }
            finally { git -C $script:Repo checkout 'feature/x' --quiet 2>$null | Out-Null }
        }
        It 'Get-ReleaseTrain.ps1 erlaubt im Freeze den Push und grenzt auf fix/* ein' {
            $answer = Use-FakeGh ($script:Scenarios | Where-Object { $_.Name -eq 'Freeze' }).Data { Get-TrainAnswer }
            $answer.Phase | Should -Be 'Freeze'
            $answer.PushAllowed | Should -Be 'YES'
            $answer.AllowedBranches | Should -Be 'fix/* only'
            $answer.AllowedTarget | Should -Be 'release/v1.22.0'
        }
        It '<Scenario>: Phase <Phase>' -TestCases @(
            @{ Scenario = 'Alpha'; Phase = 'Alpha' }
            @{ Scenario = 'Beta (Freeze- und Beta-Tag)'; Phase = 'Beta' }
            @{ Scenario = 'Beta mit Punkt im Tag'; Phase = 'Beta' }
            @{ Scenario = 'API-Fehler bei Tags'; Phase = 'Unknown' }
        ) {
            (Use-FakeGh ($script:Scenarios | Where-Object { $_.Name -eq $Scenario }).Data { Get-TrainAnswer }).Phase | Should -Be $Phase
        }
    }

    Context 'Aufrufe der GitHub-API pro Push-Pruefung' {
        It 'braucht bei aktivem Zug genau 5 Aufrufe' {
            $calls = @(Use-FakeGh $script:Scenarios[0].Data {
                param($callsFile)
                Invoke-Guard 'git push origin feature/x' | Out-Null
                @(Get-Content -LiteralPath $callsFile)
            })
            $calls.Count | Should -Be 5
            @($calls -match 'matching-refs').Count | Should -Be 1
        }
        It 'braucht ohne Zug genau 3 Aufrufe' {
            $calls = @(Use-FakeGh $script:Scenarios[4].Data {
                param($callsFile)
                Invoke-Guard 'git push origin feature/x' | Out-Null
                @(Get-Content -LiteralPath $callsFile)
            })
            $calls.Count | Should -Be 3
        }
        It 'fragt bei einem harmlosen Befehl nichts ab' {
            $calls = @(Use-FakeGh $script:Scenarios[0].Data {
                param($callsFile)
                Invoke-Guard 'git status' | Out-Null
                if (Test-Path -LiteralPath $callsFile) { Get-Content -LiteralPath $callsFile }
            })
            $calls.Count | Should -Be 0
        }
    }

    Context 'Fehlende oder defekte Zug-Quelle' {
        It 'blockiert nicht, wenn Get-ReleaseTrain.ps1 fehlt (unbekannt)' {
            $copy = Join-Path $script:TempRoot "hooks-copy-$(New-Guid)"
            New-Item -ItemType Directory -Path $copy | Out-Null
            Copy-Item (Join-Path $script:HooksDir 'releaseflow-guardrail.ps1') $copy
            Copy-Item (Join-Path $script:HooksDir 'HookHelpers.ps1') $copy
            foreach ($tool in 'Bash', 'PowerShell') {
                $out = Use-FakeGh $script:Scenarios[4].Data {
                    Invoke-Guard 'git push origin feature/x' $tool (Join-Path $copy 'releaseflow-guardrail.ps1')
                }
                $out | Should -BeNullOrEmpty
            }
        }
        It 'blockiert nicht, wenn Get-ReleaseTrain.ps1 wirft (unbekannt)' {
            $pluginCopy = Join-Path $script:TempRoot "plugin-broken-$(New-Guid)"
            New-Item -ItemType Directory -Path (Join-Path $pluginCopy 'hooks') -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $pluginCopy 'tools' 'releaseflow') -Force | Out-Null
            Copy-Item (Join-Path $script:HooksDir 'releaseflow-guardrail.ps1') (Join-Path $pluginCopy 'hooks')
            Copy-Item (Join-Path $script:HooksDir 'HookHelpers.ps1') (Join-Path $pluginCopy 'hooks')
            Set-Content -LiteralPath (Join-Path $pluginCopy 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1') -Encoding utf8 -Value @(
                '#Requires -Version 7.4'
                "throw 'kaputt'"
            )
            $out = Use-FakeGh $script:Scenarios[4].Data {
                Invoke-Guard 'git push origin feature/x' 'Bash' (Join-Path $pluginCopy 'hooks' 'releaseflow-guardrail.ps1')
            }
            $out | Should -BeNullOrEmpty
        }
    }

    Context 'Konsistenz: Guardrail und Get-ReleaseTrain.ps1 antworten gleich' {
        It 'Szenario <Name>: gleiche Antwort' -ForEach (. (Join-Path $PSScriptRoot 'train-scenarios.ps1')) {
            $expect = $Expect
            $answers = Use-FakeGh $Data {
                [pscustomobject]@{
                    Blocked = Test-Blocked (Invoke-Guard 'git push origin feature/x')
                    Train   = Get-TrainAnswer
                }
            }
            $t = $answers.Train
            $t | Should -Not -BeNullOrEmpty -Because 'Get-ReleaseTrain.ps1 darf nie werfen'
            $t.TrainState | Should -Be $expect
            # feature/x: blockiert genau dann, wenn kein Zug laeuft oder er nur noch fix/* annimmt
            $answers.Blocked | Should -Be ($t.TrainState -eq 'None' -or $t.AllowedBranches -eq 'fix/* only')
            switch ($t.TrainState) {
                'None' {
                    # Blockiert <=> PushAllowed NO; None nie mit YES, Ziel oder Phase Alpha
                    $t.PushAllowed | Should -Be 'NO'
                    $t.AllowedBranches | Should -Be 'none'
                    $t.AllowedTarget | Should -BeNullOrEmpty
                    $t.Phase | Should -BeIn @('None', 'Stable')
                }
                'Unknown' {
                    $answers.Blocked | Should -BeFalse
                    $t.PushAllowed | Should -Be 'UNKNOWN'
                    $t.AllowedBranches | Should -Be 'unknown'
                    $t.AllowedTarget | Should -BeNullOrEmpty
                    $t.Phase | Should -Be 'Unknown'
                }
                'Active' {
                    # Ein laufender Zug nimmt immer etwas an, AllowedBranches sagt was
                    $t.PushAllowed | Should -Be 'YES'
                    $t.AllowedBranches | Should -BeIn @('feature/*, fix/*', 'fix/* only')
                    $t.AllowedTarget | Should -Not -BeNullOrEmpty
                }
            }
        }
        It 'ohne Schreibrecht: DraftVisible ist false, Zug aus Milestone und Branches erkannt' {
            $answer = Use-FakeGh $script:Scenarios[7].Data { Get-TrainAnswer }
            $answer.TrainState | Should -Be 'Active'
            $answer.DraftVisible | Should -BeFalse
            $answer.Phase | Should -Be 'Alpha'
        }
        It 'frischer Zug aktiv, Stable ohne Milestone kein Zug (Akzeptanzkriterien)' {
            (Use-FakeGh $script:Scenarios[0].Data { Get-TrainAnswer }).Phase | Should -Be 'Alpha'
            $stable = Use-FakeGh $script:Scenarios[3].Data { Get-TrainAnswer }
            $stable.TrainState | Should -Be 'None'
            $stable.Phase | Should -Be 'Stable'
        }
    }
}
