#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Prueft Measure-SkillSelection.ps1 (#319) mit der nachgestellten CLI Fake-Claude.ps1 (Szenario 'skillFor') und die Auftraege.

BeforeAll {
    $script:Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Script = Join-Path $script:Root 'scripts' 'Measure-SkillSelection.ps1'
    $script:Fake = Join-Path $PSScriptRoot 'Fake-Claude.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path

    $script:Temp = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-auswahltest-$(New-Guid)"
    foreach ($name in 'home/.claude', 'calls', 'tmp') { $null = New-Item -ItemType Directory -Path (Join-Path $script:Temp $name) -Force }
    $script:HomeDir = Join-Path $script:Temp 'home'
    $script:SessionTemp = Join-Path $script:Temp 'tmp'
    $script:Projects = Join-Path $script:HomeDir '.claude' 'projects'
    $script:ForeignProject = 'C--Temp-kagents-auswahl-00000000-0000-0000-0000-000000000000-s001'
    $script:Calls = Join-Path $script:Temp 'calls'
    # Im Temp-Ordner der Laeufe zaehlt nur der eigene kagents-auswahl-Ordner: unter Linux hinterlaesst ein nach der Frist
    # beendeter pwsh-Prozess seine .NET-Diagnose-Pipes (clr-debug-pipe-*, dotnet-diagnostic-*) dort

    # Zwei Fassungen: 'neu' hat tunit-patterns, 'alt' nicht
    $script:New = Join-Path $script:Temp 'neu' 'kagents'
    $script:Old = Join-Path $script:Temp 'alt' 'kagents'
    foreach ($target in $script:New, $script:Old) {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force
        Copy-Item -LiteralPath (Join-Path $script:Root 'plugins' 'kagents') -Destination $target -Recurse
    }
    Remove-Item -LiteralPath (Join-Path $script:Old 'skills' 'tunit-patterns') -Recurse -Force

    $script:PromptFile = Join-Path $script:Temp 'auftraege.json'
    @{ prompts = @(
            @{ id = 'pester'; prompt = 'Schreib Pester-Tests'; expected = @('pester-patterns') }
            @{ id = 'tunit'; prompt = 'Schreib TUnit-Tests'; expected = @('tunit-patterns') }
            @{ id = 'frage'; prompt = 'Hauptstadt von Australien?'; expected = @() }
            @{ id = 'falsch'; prompt = 'Hauptstadt von Peru?'; expected = @() }
        ) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:PromptFile -Encoding utf8NoBOM
    $script:Choice = @{ 'Pester-Tests' = 'pester-patterns'; 'TUnit-Tests' = 'tunit-patterns'; 'Australien' = ''; 'Peru' = 'csharp-patterns' }

    function script:Invoke-Selection {
        # Startet das Skript in einem eigenen Prozess mit umgelenktem Heimatverzeichnis
        param([hashtable]$Scenario = @{}, [string[]]$Arguments = @())

        Get-ChildItem -LiteralPath $script:Calls -File | Remove-Item
        if (Test-Path -LiteralPath $script:Projects) { Remove-Item -LiteralPath $script:Projects -Recurse -Force }
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Projects $script:ForeignProject)
        $scenarioFile = Join-Path $script:Temp 'scenario.json'
        $values = @{ skillFor = $script:Choice; calls = $script:Calls }
        foreach ($key in $Scenario.Keys) { $values[$key] = $Scenario[$key] }
        $values | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $scenarioFile
        if ($Arguments -notcontains '-PromptFile') { $Arguments += '-PromptFile', $script:PromptFile }
        $start = [System.Diagnostics.ProcessStartInfo]::new($script:Pwsh)
        foreach ($argument in @('-NoProfile', '-File', $script:Script, '-ClaudePath', $script:Fake) + $Arguments) { $start.ArgumentList.Add($argument) }
        $start.RedirectStandardOutput = $start.RedirectStandardError = $start.RedirectStandardInput = $true
        $values = @{
            HOME = $script:HomeDir; USERPROFILE = $script:HomeDir; CLAUDE_CONFIG_DIR = $null
            TEMP = $script:SessionTemp; TMP = $script:SessionTemp; TMPDIR = $script:SessionTemp
            CLAUDE_CODE_PLUGIN_CACHE_DIR = $null; CLAUDE_PLUGIN_DATA = $null; KAGENTS_FAKE_CLAUDE_DATA = $scenarioFile
        }
        foreach ($name in $values.Keys) {
            if ($null -eq $values[$name]) { $null = $start.Environment.Remove($name) } else { $start.Environment[$name] = $values[$name] }
        }
        $process = [System.Diagnostics.Process]::Start($start)
        $process.StandardInput.Close()
        $errors = $process.StandardError.ReadToEndAsync()
        $text = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $all = @(Get-ChildItem -LiteralPath $script:Calls -File | ForEach-Object { Get-Content -LiteralPath $_ -Raw | ConvertFrom-Json -AsHashtable })
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            Text     = "$text`n$($errors.Result)"
            Lines    = @($text -split '\r?\n')
            Sessions = @($all | Where-Object { $_['args'][0] -ne 'auth' })
        }
    }
}

AfterAll { Remove-Item -LiteralPath $script:Temp -Recurse -Force }

Describe 'Measure-SkillSelection: Vergleich zweier Fassungen (#319)' {
    BeforeAll {
        $script:Run = Invoke-Selection -Arguments '-PluginRoot', "$($script:Old),$($script:New)", '-Label', 'alt,neu', '-Repeat', '2', '-ThrottleLimit', '4'
    }

    It 'endet mit 0 und startet je Auftrag, Fassung und Lauf eine Sitzung' {
        $script:Run.ExitCode | Should -Be 0 -Because $script:Run.Text
        $script:Run.Sessions.Count | Should -Be 16
        $script:Run.Text | Should -Match '16 Claude-Sitzungen \(4 Auftraege x 2 Fassungen x 2 Laeufe\)'
    }

    It 'wertet den gewaehlten Skill je Fassung und Lauf als Markdown-Tabelle' {
        $script:Run.Lines | Should -Contain '| Auftrag | erwartet | alt #1 | alt #2 | neu #1 | neu #2 |'
        $script:Run.Lines | Should -Contain '| pester | pester-patterns | pester-patterns (+) | pester-patterns (+) | pester-patterns (+) | pester-patterns (+) |'
        $script:Run.Lines | Should -Contain '| tunit | tunit-patterns | (keiner) (-) | (keiner) (-) | tunit-patterns (+) | tunit-patterns (+) |'
        $script:Run.Lines | Should -Contain '| frage | (keiner) | (keiner) (+) | (keiner) (+) | (keiner) (+) | (keiner) (+) |'
        $script:Run.Lines | Should -Contain '| falsch | (keiner) | csharp-patterns (-) | csharp-patterns (-) | csharp-patterns (-) | csharp-patterns (-) |'
        $script:Run.Lines | Should -Contain '| Trefferquote | | **2/4** | **2/4** | **3/4** | **3/4** |'
        $script:Run.Text | Should -Match 'alt: 4 von 8 Sitzungen Treffer'
        $script:Run.Text | Should -Match 'neu: 6 von 8 Sitzungen Treffer'
    }

    It 'startet jede Sitzung abgeschottet aus einer Kopie des Plugins mit dem Auftrag auf stdin' {
        foreach ($session in $script:Run.Sessions) {
            $arguments = @($session['args'])
            $plugin = $arguments[[array]::IndexOf($arguments, '--plugin-dir') + 1]
            $plugin | Should -BeLike (Join-Path $script:SessionTemp 'kagents-auswahl-*')
            foreach ($flag in '-p', '--no-session-persistence', '--strict-mcp-config', '--verbose') { $arguments | Should -Contain $flag }
            $arguments[[array]::IndexOf($arguments, '--model') + 1] | Should -Be 'haiku'
            $arguments[[array]::IndexOf($arguments, '--setting-sources') + 1] | Should -Be 'project'
            $arguments[[array]::IndexOf($arguments, '--output-format') + 1] | Should -Be 'stream-json'
            $arguments[[array]::IndexOf($arguments, '--allowedTools') + 1] | Should -Be 'Skill'
            foreach ($tool in 'Agent', 'Bash', 'PowerShell', 'Write', 'Edit') { $arguments | Should -Contain $tool }
            $session['env']['ENABLE_CLAUDEAI_MCP_SERVERS'] | Should -Be 'false'
            $session['env']['CLAUDE_CODE_PLUGIN_CACHE_DIR'] | Should -BeLike (Join-Path $script:SessionTemp 'kagents-auswahl-*')
            $session['env']['GH_TOKEN'] | Should -Be 'ungueltig'
            $session['cwd'] | Should -BeLike (Join-Path $script:SessionTemp 'kagents-auswahl-*')
            $session['prompt'] | Should -BeIn 'Schreib Pester-Tests', 'Schreib TUnit-Tests', 'Hauptstadt von Australien?', 'Hauptstadt von Peru?'
        }
        @($script:Run.Sessions | ForEach-Object { $_['cwd'] } | Select-Object -Unique).Count | Should -Be 16
    }

    It 'entfernt genau die eigenen Projektordner und den Temp-Ordner, fremde bleiben' {
        @(Get-ChildItem -LiteralPath $script:Projects -Directory | ForEach-Object Name | Where-Object { $_ -notlike '*-fremd' }) | Should -Be @($script:ForeignProject)
        @(Get-ChildItem -LiteralPath $script:Projects -Directory | Where-Object Name -Like '*-fremd').Count | Should -Be 16
        @(Get-ChildItem -LiteralPath $script:SessionTemp -Force -Filter 'kagents-auswahl-*') | Should -BeNullOrEmpty
        $script:Run.Text | Should -Match 'Ordner unter ~/.claude/projects: vorher 1, nachher 17\.'
        $script:Run.Text | Should -Match 'Benutzereinstellungen und Plugin-Daten im Benutzerordner: unveraendert'
    }

    It 'Tabelle und Trefferquoten enthalten keine Pfade' {
        # Die Attrappe legt je Sitzung einen zweiten Projektordner an, den das Skript mit Pfad meldet und stehen laesst
        $result = @($script:Run.Lines | Where-Object { $_ -match '^\|' -or $_ -match 'Sitzungen Treffer' })
        $result.Count | Should -Be 9
        ($result -join "`n") | Should -Not -Match ([regex]::Escape($script:Temp))
        ($result -join "`n") | Should -Not -Match '[A-Za-z]:\\|/tmp/'
    }
}

Describe 'Measure-SkillSelection: Sonderfaelle (#319)' {
    It '-WhatIf nennt die Zahl der Sitzungen und startet keine' {
        $r = Invoke-Selection -Arguments '-PluginRoot', $script:New, '-Repeat', '3', '-WhatIf'
        $r.ExitCode | Should -Be 0
        $r.Sessions.Count | Should -Be 0
        $r.Text | Should -Match '12 Claude-Sitzungen \(4 Auftraege x 1 Fassungen x 3 Laeufe\)'
    }

    It 'zaehlt eine Sitzung mit einem anderen Plugin-Ordner als ungueltig und endet mit 1' {
        $r = Invoke-Selection -Scenario @{ behaviors = @{ 'Pester-Tests' = 'otherPlugin' } } -Arguments '-PluginRoot', $script:New, '-Label', 'neu', '-Repeat', '1'
        $r.ExitCode | Should -Be 1
        $r.Lines | Should -Contain '| pester | pester-patterns | ungueltig |'
        $r.Text | Should -Match 'Ungueltig: pester, neu #1: Die Sitzung hat einen anderen Plugin-Ordner geladen'
        $r.Text | Should -Match 'neu: 2 von 4 Sitzungen Treffer'
    }

    It 'zaehlt nur kagents-Skills der Hauptsitzung, auch ohne Praefix, und nur solche der geladenen Kopie' {
        $choice = @{
            'Pester-Tests' = @('sub|kagents:pester-patterns')
            'TUnit-Tests'  = @('superpowers:brainstorming', 'tunit-patterns')
            'Australien'   = @('kagents:gibt-es-nicht')
            'Peru'         = @('anderes:csharp-patterns', 'kagents:csharp-patterns')
        }
        $r = Invoke-Selection -Scenario @{ skillFor = $choice } -Arguments '-PluginRoot', $script:New, '-Label', 'neu', '-Repeat', '1'
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Lines | Should -Contain '| pester | pester-patterns | (keiner) (-) |'
        $r.Lines | Should -Contain '| tunit | tunit-patterns | tunit-patterns (+) |'
        $r.Lines | Should -Contain '| frage | (keiner) | (keiner) (+) |'
        $r.Lines | Should -Contain '| falsch | (keiner) | csharp-patterns (-) |'
    }

    It 'zaehlt eine Sitzung, die mit Erfolg meldet, aber mit Exitcode ungleich 0 endet, als ungueltig' {
        $r = Invoke-Selection -Scenario @{ behaviors = @{ 'Pester-Tests' = 'exitCode' } } -Arguments '-PluginRoot', $script:New, '-Label', 'neu', '-Repeat', '1'
        $r.ExitCode | Should -Be 1
        $r.Lines | Should -Contain '| pester | pester-patterns | ungueltig |'
        $r.Text | Should -Match 'Ungueltig: pester, neu #1: mit einem Fehler beendet \(Exitcode 3\)'
    }

    It 'beendet eine Sitzung nach der Frist und zaehlt sie als ungueltig' {
        $r = Invoke-Selection -Scenario @{ behaviors = @{ 'Peru' = 'hang' } } -Arguments '-PluginRoot', $script:New, '-Label', 'neu', '-Repeat', '1', '-TimeoutSeconds', '5'
        $r.ExitCode | Should -Be 1
        $r.Lines | Should -Contain '| falsch | (keiner) | ungueltig |'
        $r.Text | Should -Match 'Ungueltig: falsch, neu #1: Frist von 5 Sekunden abgelaufen'
        $r.Text | Should -Match 'neu: 3 von 4 Sitzungen Treffer'
    }

    It 'zaehlt eine abgebrochene Sitzung als ungueltig' {
        $r = Invoke-Selection -Scenario @{ behaviors = @{ 'Peru' = 'noStream' } } -Arguments '-PluginRoot', $script:New, '-Label', 'neu', '-Repeat', '1'
        $r.ExitCode | Should -Be 1
        $r.Lines | Should -Contain '| falsch | (keiner) | ungueltig |'
    }

    It 'startet nichts, wenn die CLI nicht angemeldet ist' {
        $r = Invoke-Selection -Scenario @{ auth = 'out' } -Arguments '-PluginRoot', $script:New
        $r.ExitCode | Should -Be 2
        $r.Sessions.Count | Should -Be 0
        $r.Text | Should -Match 'nicht angemeldet'
        @(Get-ChildItem -LiteralPath $script:SessionTemp -Force -Filter 'kagents-auswahl-*') | Should -BeNullOrEmpty
    }

    It 'lehnt eine Auftragsdatei mit doppelter id ab' {
        $file = Join-Path $script:Temp 'doppelt.json'
        '{"prompts":[{"id":"a","prompt":"x","expected":[]},{"id":"a","prompt":"y","expected":[]}]}' | Set-Content -LiteralPath $file
        $r = Invoke-Selection -Arguments '-PluginRoot', $script:New, '-PromptFile', $file
        $r.ExitCode | Should -Be 2
        $r.Text | Should -Match "Auftrag 'a' doppelt"
    }

    It 'vergleicht mit -BaseRef den Stand eines Commits (git archive) mit dem Arbeitsstand' {
        $repo = Join-Path $script:Temp 'repo'
        $plugin = Join-Path $repo 'plugins' 'kagents'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $plugin) -Force
        Copy-Item -LiteralPath $script:Old -Destination $plugin -Recurse
        $git = @('-C', $repo, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false')
        & git init --quiet $repo
        & git @git -c core.autocrlf=false add --all
        & git @git commit --quiet -m 'alt'
        Copy-Item -LiteralPath (Join-Path $script:New 'skills' 'tunit-patterns') -Destination (Join-Path $plugin 'skills') -Recurse
        $r = Invoke-Selection -Arguments '-PluginRoot', $plugin, '-BaseRef', 'HEAD', '-Repeat', '1'
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Lines | Should -Contain '| tunit | tunit-patterns | (keiner) (-) | tunit-patterns (+) |'
        $r.Lines | Should -Contain '| Trefferquote | | **2/4** | **3/4** |'
    }
}

Describe 'Auftraege fuer den Auswahl-Vergleich (#319)' {
    BeforeAll {
        $data = Get-Content -LiteralPath (Join-Path $script:Root 'scripts' 'Measure-SkillSelection.prompts.json') -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        $script:Prompts = @($data['prompts'])
        $script:Skills = @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'plugins' 'kagents' 'skills') -Directory | ForEach-Object Name)
    }

    It 'jeder erwartete Skill existiert, jede id ist eindeutig' {
        $script:Prompts.Count | Should -BeGreaterOrEqual 20
        @($script:Prompts | ForEach-Object { $_['id'] } | Select-Object -Unique).Count | Should -Be $script:Prompts.Count
        foreach ($skill in @($script:Prompts | ForEach-Object { $_['expected'] })) { $script:Skills | Should -Contain $skill }
    }

    It 'enthaelt Auftraege ohne passenden Skill und je einen fuer Zug, Freeze und Push' {
        @($script:Prompts | Where-Object { @($_['expected']).Count -eq 0 }).Count | Should -BeGreaterOrEqual 2
        foreach ($word in 'Train', 'Freeze', 'Pushe') {
            @($script:Prompts | Where-Object { $_['prompt'] -match $word -and @($_['expected'] | Where-Object { $_ -like 'releaseflow-*' }).Count -gt 0 }).Count | Should -BeGreaterOrEqual 1 -Because $word
        }
    }

    It 'deckt maui-blazor-hybrid, playwright-blazor-testing und einen npm-Release-Auftrag ab (#330)' {
        foreach ($skill in 'maui-blazor-hybrid', 'playwright-blazor-testing') {
            @($script:Prompts | Where-Object { @($_['expected']) -contains $skill }).Count | Should -BeGreaterOrEqual 1 -Because $skill
        }
        @($script:Prompts | Where-Object { @($_['expected']).Count -eq 0 -and $_['prompt'] -match 'npm' -and $_['prompt'] -match 'Release' }).Count | Should -BeGreaterOrEqual 1
    }
}
