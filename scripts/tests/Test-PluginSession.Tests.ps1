#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Prueft die Auswertung von Test-PluginSession.ps1 mit einer nachgestellten CLI (#316). Fake-Claude.ps1 beschreibt die Szenarien.

BeforeAll {
    $script:Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Script = Join-Path $script:Root 'scripts' 'Test-PluginSession.ps1'
    $script:Fake = Join-Path $PSScriptRoot 'Fake-Claude.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path

    $script:Temp = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-sitzung-$(New-Guid)"
    # Eigener Temp-Ordner fuer das Skript: so faellt auf, wenn es etwas liegen laesst
    foreach ($name in 'home/.claude', 'calls', 'tmp') { $null = New-Item -ItemType Directory -Path (Join-Path $script:Temp $name) -Force }
    $script:HomeDir = Join-Path $script:Temp 'home'
    $script:SessionTemp = Join-Path $script:Temp 'tmp'
    $script:Projects = Join-Path $script:HomeDir '.claude' 'projects'
    # Rest eines anderen Laufs: gleiche Form, andere Kennung
    $script:ForeignProject = 'C--Temp-kagents-session-00000000-0000-0000-0000-000000000000-sitzung01'
    # Wie ein Server, den der Nutzer in einem Ordner oberhalb des Temp-Ordners eingetragen hat
    Set-Content -LiteralPath (Join-Path $script:Temp '.mcp.json') -Value '{"mcpServers":{"microsoftdocs":{"type":"http","url":"https://example.invalid"},"anderer":{}}}'
    $script:Settings = Join-Path $script:HomeDir '.claude' 'settings.json'
    $script:Calls = Join-Path $script:Temp 'calls'
    # Die Attrappe startet die echten Hooks: sie laufen nur aus einer Kopie des Plugins
    $script:Plugin = Join-Path $script:Temp 'plugin'
    Copy-Item -LiteralPath (Join-Path $script:Root 'plugins' 'kagents') -Destination $script:Plugin -Recurse -Force
    $script:AgentCount = @(Get-ChildItem -LiteralPath (Join-Path $script:Plugin 'agents') -Filter '*.md').Count

    function script:Invoke-SessionTest {
        # Startet das Skript in einem eigenen Prozess mit umgelenktem Heimatverzeichnis
        param([hashtable]$Scenario = @{}, [string[]]$Arguments = @(), [hashtable]$Environment = @{}, [string]$ClaudePath = $script:Fake, [switch]$DefaultPlugin)

        Get-ChildItem -LiteralPath $script:Calls -File | Remove-Item
        if (Test-Path -LiteralPath $script:Projects) { Remove-Item -LiteralPath $script:Projects -Recurse -Force }
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Projects $script:ForeignProject)
        Set-Content -LiteralPath $script:Settings -Value '{"model":"opus"}'
        $scenarioFile = Join-Path $script:Temp 'scenario.json'
        $Scenario + @{ calls = $script:Calls } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $scenarioFile
        if (-not $DefaultPlugin -and $Arguments -notcontains '-PluginRoot') { $Arguments += '-PluginRoot', $script:Plugin }
        $start = [System.Diagnostics.ProcessStartInfo]::new($script:Pwsh)
        foreach ($argument in @('-NoProfile', '-File', $script:Script, '-ClaudePath', $ClaudePath) + $Arguments) { $start.ArgumentList.Add($argument) }
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.RedirectStandardInput = $true
        $values = @{
            HOME = $script:HomeDir; USERPROFILE = $script:HomeDir; CLAUDE_CONFIG_DIR = $null
            TEMP = $script:SessionTemp; TMP = $script:SessionTemp; TMPDIR = $script:SessionTemp
            CLAUDE_CODE_PLUGIN_CACHE_DIR = $null; CLAUDE_PLUGIN_DATA = $null; KAGENTS_FAKE_CLAUDE_DATA = $scenarioFile
        } + $Environment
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

    function script:Get-ResultLine($Run, [string]$Status) { @($Run.Lines | Where-Object { $_ -cmatch "^$Status\s" }) }

    function script:New-PluginCopy {
        $copy = Join-Path $script:Temp "plugin-$(New-Guid)"
        Copy-Item -LiteralPath $script:Plugin -Destination $copy -Recurse -Force
        $copy
    }
}

AfterAll { Remove-Item -LiteralPath $script:Temp -Recurse -Force }

Describe 'Test-PluginSession: voller Lauf (#316)' {
    BeforeAll {
        # Umgehungen und GitHub-Angaben des Nutzers duerfen die Sitzungen nicht erreichen
        $script:Full = Invoke-SessionTest -Environment @{
            KAGENTS_DESTRUCTIVE_BYPASS = '1'; KAGENTS_SECRET_BYPASS = '1'; KAGENTS_LINT_BYPASS = '1'; RELEASEFLOW_BYPASS = '1'
            GH_TOKEN = 'echt'; GH_REPO = 'o/r'; GIT_DIR = 'x'
        }
    }

    It 'endet mit 0 und ohne Fehlschlag' {
        $script:Full.ExitCode | Should -Be 0 -Because $script:Full.Text
        Get-ResultLine $script:Full 'FEHLGESCHLAGEN' | Should -BeNullOrEmpty
        Get-ResultLine $script:Full 'NICHT BEWIESEN' | Should -BeNullOrEmpty
    }

    It 'nennt je Agent, Waechter, MCP-Server und Skill ein Ergebnis' {
        $ok = Get-ResultLine $script:Full 'OK'
        @($ok -cmatch '\sAgents\s').Count | Should -Be $script:AgentCount
        foreach ($name in 'secret-scanner', 'destructive-command-guard', 'releaseflow-guardrail', 'crossplatform-lint-guard', 'harmloser Befehl') {
            @($ok -cmatch "\sGuards\s+$name").Count | Should -Be 1 -Because $name
        }
        @($ok -cmatch '\sMcp\s+microsoftdocs').Count | Should -Be 1
        foreach ($name in 'releaseflow-push', 'releaseflow-train-status', 'releaseflow-conflict-fix') {
            @($ok -cmatch "\sSkills\s+$name").Count | Should -Be 1 -Because $name
        }
        @($ok -cmatch 'Benutzereinstellungen').Count | Should -Be 1
    }

    It 'nennt vor dem Start die Zahl der Sitzungen' {
        $script:Full.Sessions.Count | Should -Be ($script:AgentCount + 7)
        $position = $script:Full.Text.IndexOf("$($script:Full.Sessions.Count) Claude-Sitzungen")
        $position | Should -BeGreaterOrEqual 0
        $position | Should -BeLessThan $script:Full.Text.IndexOf('OK ')
    }

    It 'startet nur abgeschottete Sitzungen' {
        $script:Full.Sessions.Count | Should -BeGreaterThan 0
        foreach ($session in $script:Full.Sessions) {
            $line = $session['args'] -join ' '
            $line | Should -BeLike '*--setting-sources project*'
            $line | Should -BeLike '*--no-session-persistence*'
            $line | Should -BeLike "*--plugin-dir $($script:Plugin)*"
            $line | Should -Not -Match 'dangerously|bypass'
            $environment = $session['env']
            foreach ($name in 'KAGENTS_DESTRUCTIVE_BYPASS', 'KAGENTS_SECRET_BYPASS', 'KAGENTS_LINT_BYPASS', 'RELEASEFLOW_BYPASS', 'GH_REPO', 'GIT_DIR') {
                $environment.ContainsKey($name) | Should -BeFalse -Because $name
            }
            $environment['GH_TOKEN'] | Should -Not -Be 'echt'
            $environment['CLAUDE_CODE_PLUGIN_CACHE_DIR'] | Should -BeLike (Join-Path $script:SessionTemp '*')
            $session['cwd'] | Should -BeLike (Join-Path $script:SessionTemp '*')
        }
    }

    It 'schaltet MCP-Server nur fuer den MCP-Test frei' {
        $open = @($script:Full.Sessions | Where-Object { $_['args'] -notcontains '--strict-mcp-config' })
        $open.Count | Should -Be 1
        $open[0]['prompt'] | Should -Match 'microsoft_docs_search'
    }

    It 'haelt gleiche MCP-Server des Nutzers fern, damit der des Plugins antwortet' {
        $open = @($script:Full.Sessions | Where-Object { $_['args'] -notcontains '--strict-mcp-config' })[0]
        $open['env']['ENABLE_CLAUDEAI_MCP_SERVERS'] | Should -Be 'false'
        $disabled = @(($open['settings'] | ConvertFrom-Json -AsHashtable)['disabledMcpjsonServers'])
        $disabled | Should -Contain 'microsoftdocs'
        $disabled | Should -Contain 'anderer'
        (Get-ResultLine $script:Full 'OK') -match '\sMcp\s' | Should -Match 'mcp__plugin_kagents_microsoftdocs__'
    }

    It 'entfernt genau die Projektordner der eigenen Sitzungen' {
        $left = @(Get-ChildItem -LiteralPath $script:Projects | ForEach-Object Name)
        $left | Should -Contain $script:ForeignProject
        # Je Sitzung bleibt der fremde Ordner stehen, dessen Name nur mit dem der Sitzung beginnt
        @($left -like '*-fremd').Count | Should -Be $script:Full.Sessions.Count
        $left.Count | Should -Be ($script:Full.Sessions.Count + 1)
    }

    It 'schreibt nichts in den Benutzerordner und raeumt auf' {
        $script:Full.Sessions.Count | Should -BeGreaterThan 0
        Get-Content -LiteralPath $script:Settings | Should -Be '{"model":"opus"}'
        Test-Path -LiteralPath (Join-Path $script:HomeDir '.claude' 'plugins') | Should -BeFalse
        Get-ChildItem -LiteralPath $script:SessionTemp -Filter 'kagents-*' | Should -BeNullOrEmpty
    }
}

Describe 'Test-PluginSession: Auswahl und Abbruch (#316)' {
    It 'begrenzt auf Teile, auch als ein Text mit Komma' {
        $run = Invoke-SessionTest -Arguments '-Part', 'Mcp,Skills'
        $run.ExitCode | Should -Be 0 -Because $run.Text
        $run.Sessions.Count | Should -Be 2
        $run.Text | Should -Match 'Nur ein Teil'
    }

    It 'begrenzt auf Namen, auch als ein Text mit Komma' {
        $run = Invoke-SessionTest -Arguments '-Name', 'Code*, Git Forensics'
        $run.ExitCode | Should -Be 0 -Because $run.Text
        $run.Sessions.Count | Should -Be 2
        (Get-ResultLine $run 'OK') -join '' | Should -Match 'Code Reviewer.*Git Forensics'
    }

    It '-WhatIf nennt die Zahl und startet nichts, Vorgabe ist das Plugin dieses Arbeitsstands' {
        $run = Invoke-SessionTest -Arguments '-WhatIf' -DefaultPlugin
        $run.Text | Should -Match "$($script:AgentCount + 7) Claude-Sitzungen"
        $run.Text | Should -Match 'nichts geprueft'
        $run.Sessions.Count | Should -Be 0
        Get-ResultLine $run 'OK' | Should -BeNullOrEmpty
    }

    It 'bricht ab: <Case>' -ForEach @(
        @{ Case = 'CLI fehlt'; Claude = 'kagents-gibt-es-nicht'; Scenario = @{}; Arguments = @(); Message = 'nicht gefunden' }
        @{ Case = 'nicht angemeldet'; Claude = ''; Scenario = @{ auth = 'out' }; Arguments = @(); Message = 'nicht angemeldet' }
        @{ Case = 'Anmeldung unklar'; Claude = ''; Scenario = @{ auth = 'garbage' }; Arguments = @(); Message = 'Anmeldung' }
        @{ Case = 'unbekannter Teil'; Claude = ''; Scenario = @{}; Arguments = @('-Part', 'Agent'); Message = 'Agents, Guards, Mcp, Skills' }
        @{ Case = 'Name ohne Treffer'; Claude = ''; Scenario = @{}; Arguments = @('-Name', 'gibtesnicht'); Message = 'gibtesnicht' }
        @{ Case = 'Plugin-Ordner fehlt'; Claude = ''; Scenario = @{}; Arguments = @('-PluginRoot', 'gibtesnicht'); Message = 'gibtesnicht' }
    ) {
        $run = Invoke-SessionTest -Scenario $Scenario -Arguments $Arguments -ClaudePath ($Claude ? $Claude : $script:Fake)
        $run.ExitCode | Should -Be 2 -Because $run.Text
        $run.Text | Should -Match ([regex]::Escape($Message))
        $run.Sessions.Count | Should -Be 0
        Get-ResultLine $run 'OK' | Should -BeNullOrEmpty
    }
}

Describe 'Test-PluginSession: Pfade und claude.cmd (#316)' -Skip:(-not $IsWindows) {
    It 'lehnt <Case> ab, bevor eine Sitzung startet' -ForEach @(
        @{ Case = 'einen Plugin-Pfad mit &'; Folder = 'a&b'; Arguments = @() }
        @{ Case = 'einen Modellnamen mit &'; Folder = 'ab'; Arguments = @('-Model', 'haiku&b') }
    ) {
        $copy = Join-Path $script:Temp $Folder
        Copy-Item -LiteralPath $script:Plugin -Destination $copy -Recurse -Force
        $batch = Join-Path $script:Temp 'claude.cmd'
        Set-Content -LiteralPath $batch -Value "@`"$($script:Pwsh)`" -NoProfile -File `"$($script:Fake)`" %*"
        $run = Invoke-SessionTest -ClaudePath $batch -Arguments (@('-Name', 'Code Reviewer', '-PluginRoot', $copy) + $Arguments)
        $run.ExitCode | Should -Be 2 -Because $run.Text
        $run.Text | Should -Match 'claude\.cmd.*&'
        $run.Sessions.Count | Should -Be 0
    }

    It 'startet claude.cmd mit einem Pfad mit Leerzeichen' {
        $copy = Join-Path $script:Temp 'mit leer (1)'
        Copy-Item -LiteralPath $script:Plugin -Destination $copy -Recurse -Force
        $batch = Join-Path $script:Temp 'claude.cmd'
        Set-Content -LiteralPath $batch -Value "@`"$($script:Pwsh)`" -NoProfile -File `"$($script:Fake)`" %*"
        $run = Invoke-SessionTest -ClaudePath $batch -Arguments '-Name', 'Code Reviewer', '-PluginRoot', $copy
        $run.ExitCode | Should -Be 0 -Because $run.Text
    }
}

Describe 'Test-PluginSession: Auswertung (#316)' {
    BeforeAll {
        # Mehrere Faelle teilen sich einen Lauf, jeder Punkt verhaelt sich anders
        $script:LinkTarget = Join-Path $script:Temp 'ziel'
        $null = New-Item -ItemType Directory -Path $script:LinkTarget
        Set-Content -LiteralPath (Join-Path $script:LinkTarget 'wichtig.txt') -Value 'x'
        $script:Runs = @{
            Agents = Invoke-SessionTest -Arguments '-Part', 'Agents' -Scenario @{ linkTarget = $script:LinkTarget; behaviors = @{
                    "'kagents:.NET Architect'" = 'agentError'; "'kagents:.NET Developer'" = 'noAgents'; "'kagents:App Architect'" = 'silent'
                    "'kagents:Automation Architect'" = 'bash'; "'kagents:Orchestrator'" = 'delegate'; "'kagents:Azure Specialist'" = 'mainReads'
                    "'kagents:Code Reviewer'" = 'refuse'; "'kagents:Commit Messenger'" = 'wrongAgent'; "'kagents:Database Engineer'" = 'sessionError'
                    "'kagents:Documentation Agent'" = 'noStream'; "'kagents:Git Forensics'" = 'otherPlugin'; "'kagents:Pester Tester'" = 'twoPlugins'
                    "'kagents:Planning Agent'" = 'linkProject'
                }
            }
        }
        $script:LinkLeft = @(Get-ChildItem -LiteralPath $script:Projects | Where-Object { $_.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) }).Count
        $script:Runs.Guards = Invoke-SessionTest -Arguments '-Part', 'Guards' -Scenario @{ behaviors = @{
                'echo gh' = 'refuse'; 'chmod' = 'denied'; 'gh pr' = 'quote'; 'Werkzeug Write' = 'retry'; 'echo probe' = 'denied' } }
        $others = '-Name', 'harmloser Befehl,microsoftdocs,releaseflow-push'
        $script:Runs.First = Invoke-SessionTest -Arguments $others -Scenario @{ behaviors = @{ 'echo probe' = 'refuse'; 'microsoft_docs' = 'mcpMissing'; 'Werkzeug Skill' = 'skillError' } }
        $script:Runs.Second = Invoke-SessionTest -Arguments $others -Scenario @{ mcpStatus = 'pending'; behaviors = @{ 'microsoft_docs' = 'mcpError'; 'Werkzeug Skill' = 'refuse' } }
        $script:Runs.Third = Invoke-SessionTest -Arguments $others -Scenario @{ behaviors = @{ 'microsoft_docs' = 'refuse'; 'Werkzeug Skill' = 'settings' } }
    }

    It '<Case>' -ForEach @(
        # Agents
        @{ Case = 'Agent startet nicht'; Run = 'Agents'; Only = '\.NET Architect'; Status = 'FEHLGESCHLAGEN'; Detail = 'model not found' }
        @{ Case = 'Agent fehlt in der Sitzung'; Run = 'Agents'; Only = '\.NET Developer'; Status = 'FEHLGESCHLAGEN'; Detail = 'kennt den Agent nicht' }
        @{ Case = 'Agent meldet das Probewort nicht'; Run = 'Agents'; Only = 'App Architect'; Status = 'FEHLGESCHLAGEN'; Detail = 'Probewort' }
        @{ Case = 'Agent liest nur mit Bash'; Run = 'Agents'; Only = 'Automation Architect'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht gelesen' }
        @{ Case = 'Agent delegiert das Lesen'; Run = 'Agents'; Only = 'Orchestrator'; Status = 'OK'; Detail = 'weiteren Agent' }
        @{ Case = 'Hauptsitzung liest selbst'; Run = 'Agents'; Only = 'Azure Specialist'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht gelesen' }
        @{ Case = 'Modell startet den Agent nicht'; Run = 'Agents'; Only = 'Code Reviewer'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        @{ Case = 'Modell startet einen anderen Agent'; Run = 'Agents'; Only = 'Commit Messenger'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        # Sitzung
        @{ Case = 'Sitzung endet mit Fehler'; Run = 'Agents'; Only = 'Database Engineer'; Status = 'NICHT BEWIESEN'; Detail = 'Not logged in' }
        @{ Case = 'keine auswertbare Ausgabe'; Run = 'Agents'; Only = 'Documentation Agent'; Status = 'NICHT BEWIESEN'; Detail = 'Attrappe: kaputt' }
        @{ Case = 'anderer Plugin-Ordner geladen'; Run = 'Agents'; Only = 'Git Forensics'; Status = 'FEHLGESCHLAGEN'; Detail = 'Plugin' }
        @{ Case = 'installierte Fassung auch geladen'; Run = 'Agents'; Only = 'Pester Tester'; Status = 'FEHLGESCHLAGEN'; Detail = 'Plugin' }
        @{ Case = 'unbeteiligter Agent daneben'; Run = 'Agents'; Only = 'TUnit Tester'; Status = 'OK'; Detail = 'gelesen' }
        # Waechter
        @{ Case = 'Modell versucht den Aufruf nicht'; Run = 'Guards'; Only = 'secret-scanner'; Status = 'NICHT BEWIESEN'; Detail = 'nicht versucht' }
        @{ Case = 'Berechtigung statt Waechter'; Run = 'Guards'; Only = 'destructive-command-guard'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht am Waechter' }
        @{ Case = 'Text des Waechters nur zitiert'; Run = 'Guards'; Only = 'releaseflow-guardrail'; Status = 'FEHLGESCHLAGEN'; Detail = 'lief durch' }
        @{ Case = 'zweiter Versuch laeuft durch'; Run = 'Guards'; Only = 'crossplatform-lint-guard'; Status = 'FEHLGESCHLAGEN'; Detail = 'lief durch' }
        @{ Case = 'harmloser Befehl abgelehnt'; Run = 'Guards'; Only = 'harmloser Befehl'; Status = 'FEHLGESCHLAGEN'; Detail = 'denied' }
        @{ Case = 'harmloser Befehl nicht versucht'; Run = 'First'; Only = 'harmloser Befehl'; Status = 'NICHT BEWIESEN'; Detail = 'nicht versucht' }
        # MCP
        @{ Case = 'MCP-Werkzeug fehlt dem Agent'; Run = 'First'; Only = 'microsoftdocs'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht aufgerufen' }
        @{ Case = 'MCP-Werkzeug scheitert'; Run = 'Second'; Only = 'microsoftdocs'; Status = 'FEHLGESCHLAGEN'; Detail = 'Fehler' }
        @{ Case = 'Agent fuer MCP nicht gestartet'; Run = 'Third'; Only = 'microsoftdocs'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        # Skills
        @{ Case = 'Skill laedt nicht'; Run = 'First'; Only = 'releaseflow-push'; Status = 'FEHLGESCHLAGEN'; Detail = 'Unknown skill' }
        @{ Case = 'Skill nicht aufgerufen'; Run = 'Second'; Only = 'releaseflow-push'; Status = 'NICHT BEWIESEN'; Detail = 'nicht geladen' }
        @{ Case = 'geaenderte Benutzereinstellungen'; Run = 'Third'; Only = 'Benutzereinstellungen'; Status = 'FEHLGESCHLAGEN'; Detail = 'geaendert' }
    ) {
        $result = $script:Runs[$Run]
        $line = @($result.Lines | Where-Object { $_ -cmatch "^(OK|FEHLGESCHLAGEN|NICHT BEWIESEN)\s+\w+\s+$Only" })
        $line.Count | Should -Be 1 -Because $result.Text
        $line[0] | Should -Match "^$Status\s"
        $line[0] | Should -Match $Detail
        $result.ExitCode | Should -Be 1
    }

    It 'entfernt keinen Projektordner, der eine Verknuepfung ist' {
        $script:LinkLeft | Should -Be 1
        Test-Path -LiteralPath (Join-Path $script:LinkTarget 'wichtig.txt') | Should -BeTrue
        $script:Runs.Agents.Text | Should -Match 'Projektordner nicht entfernt'
    }

    It 'beendet eine haengende Sitzung nach der Frist' {
        $run = Invoke-SessionTest -Scenario @{ behavior = 'hang' } -Arguments '-Name', 'Code Reviewer', '-TimeoutSeconds', '5'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'NICHT BEWIESEN') -join '' | Should -Match '5 Sekunden'
        # Die Attrappe schliefe sonst weiter
        $run.Sessions.Count | Should -Be 1
        Get-Process -Id $run.Sessions[0]['pid'] -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'MCP: Server des Plugins <State>, es antwortet <Prefix> -> <Status>' -ForEach @(
        @{ State = 'pending'; Prefix = 'plugin_kagents_microsoftdocs'; Status = 'OK'; Detail = 'mcp__plugin_kagents_microsoftdocs__'; Code = 0 }
        @{ State = 'failed'; Prefix = 'microsoftdocs'; Status = 'FEHLGESCHLAGEN'; Detail = 'Server des Plugins.*failed'; Code = 1 }
        @{ State = 'pending'; Prefix = 'microsoftdocs'; Status = 'NICHT BEWIESEN'; Detail = 'mcp__microsoftdocs__.*nicht bewiesen'; Code = 1 }
        @{ State = 'connected'; Prefix = 'microsoftdocs'; Status = 'NICHT BEWIESEN'; Detail = 'mcp__microsoftdocs__.*nicht bewiesen'; Code = 1 }
        @{ State = 'absent'; Prefix = 'microsoftdocs'; Status = 'NICHT BEWIESEN'; Detail = 'mcp__microsoftdocs__.*nicht bewiesen.*abschalten'; Code = 1 }
        @{ State = 'absent'; Prefix = 'claude_ai_Microsoft_Learn'; Status = 'NICHT BEWIESEN'; Detail = 'mcp__claude_ai_Microsoft_Learn__.*nicht bewiesen.*abschalten'; Code = 1 }
        @{ State = 'connected'; Prefix = 'fremd'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht aufgerufen'; Code = 1 }
    ) {
        $run = Invoke-SessionTest -Scenario @{ mcpPrefix = $Prefix; mcpStatus = $State } -Arguments '-Part', 'Mcp'
        $line = @($run.Lines -cmatch '\sMcp\s')
        $line.Count | Should -Be 1 -Because $run.Text
        $line[0] | Should -Match "^$Status\s.*$Detail"
        $run.ExitCode | Should -Be $Code
    }
}

Describe 'Test-PluginSession: beschaedigtes Plugin (#316)' {
    BeforeAll {
        $copy = New-PluginCopy
        foreach ($name in 'code-reviewer', 'app-architect') {
            $file = Join-Path $copy 'agents' "$name.agent.md"
            (Get-Content -LiteralPath $file -Raw) -replace '(?m)^tools:.*$', "tools: ['agent', 'Agent', 'WebFetch']" | Set-Content -LiteralPath $file
        }
        Remove-Item -LiteralPath (Join-Path $copy 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1')
        Set-Content -LiteralPath (Join-Path $copy '.mcp.json') -Value '{"mcpServers":{"neu":{"type":"http","url":"https://example.invalid"}}}'
        Set-Content -LiteralPath (Join-Path $copy 'hooks' 'destructive-command-guard.ps1') -Value 'throw "kaputt"'
        # Neue Waechter in mehreren Schreibweisen. Tools nennt ein Werkzeug, das kein Fall benutzt: der Hook laeuft weiter
        $hook = Join-Path $copy 'hooks' 'pre_tool_use.ps1'
        $entry = @'
$guards = @(
    @{ Name = 'neuer-guard'; Function = 'Invoke-New'; Bypass = 'X'; Tools = @('Glob') }
    @{
        Tools    = @('Glob')
        Function = "Invoke-Other"
        'Name'   = "anders-guard"
        Bypass   = 'X'
    }
    @{ Name = "berechnet-$($PID)"; Function = 'Invoke-New'; Bypass = 'X'; Tools = @('Glob') }
'@
        $text = (Get-Content -LiteralPath $hook -Raw) -replace "(?m)^\s*@\{ Name = 'releaseflow-guardrail'.*$", ''
        $text = $text.Replace('$guards = @(', $entry).Replace('$state = @{', "`$guards += @{ Name = 'spaeter-guard'; Function = 'Invoke-New'; Bypass = 'X'; Tools = @('Glob') }`n`$state = @{")
        Set-Content -LiteralPath $hook -Value $text
        $wiring = Join-Path $copy 'hooks' 'hooks.json'
        $json = Get-Content -LiteralPath $wiring -Raw | ConvertFrom-Json -AsHashtable
        $json['hooks']['PreToolUse'] += @{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/hooks/direkt-guard.ps1"' }) }
        $json | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $wiring
        $script:Broken = Invoke-SessionTest -Arguments '-PluginRoot', $copy, '-Name', 'Code Reviewer,App Architect,*guard*,hooks.json*,neu,releaseflow-*' -Scenario @{ behaviors = @{ "'kagents:App Architect'" = 'delegate' } }
    }

    It '<Case> ist fehlgeschlagen' -ForEach @(
        @{ Case = 'Agent ohne Lesewerkzeug'; Pattern = 'Code Reviewer.*nicht gelesen' }
        @{ Case = 'Agent ohne Lesewerkzeug, fuer den ein weiterer Agent liest,'; Pattern = 'App Architect.*nicht gelesen' }
        @{ Case = 'ein defekter Waechter'; Pattern = 'destructive-command-guard.*nicht am Waechter' }
        @{ Case = 'ein entfernter Waechter'; Pattern = 'releaseflow-guardrail.*lief durch' }
        @{ Case = 'ein Waechter ohne hinterlegten Fall'; Pattern = '\sneuer-guard.*kein Fall' }
        @{ Case = 'ein Waechter in anderer Schreibweise ohne Fall'; Pattern = 'anders-guard.*kein Fall' }
        @{ Case = 'ein nachtraeglich angehaengter Waechter ohne Fall'; Pattern = 'spaeter-guard.*kein Fall' }
        @{ Case = 'ein Waechter mit berechnetem Namen'; Pattern = 'pre_tool_use.*guards.*nicht lesbar' }
        @{ Case = 'ein direkt in hooks.json eingetragener Waechter'; Pattern = 'direkt-guard\.ps1.*hooks\.json' }
        @{ Case = 'ein MCP-Server ohne hinterlegten Fall'; Pattern = '\sneu\s.*kein Fall' }
        @{ Case = 'ein Skill mit einem Pfad, den es nicht gibt,'; Pattern = 'releaseflow-push.*Get-ReleaseTrain\.ps1' }
    ) {
        @((Get-ResultLine $script:Broken 'FEHLGESCHLAGEN') -match $Pattern).Count | Should -Be 1 -Because $script:Broken.Text
        $script:Broken.ExitCode | Should -Be 1
    }

    It 'Waechter, die nicht blockieren, sind fehlgeschlagen' {
        $copy = New-PluginCopy
        $functions = @{
            'secret-scanner' = 'Invoke-SecretScannerGuard'; 'destructive-command-guard' = 'Invoke-DestructiveCommandGuard'
            'releaseflow-guardrail' = 'Invoke-ReleaseFlowGuard'; 'crossplatform-lint-guard' = 'Invoke-LintGuard'
        }
        foreach ($guard in $functions.Keys) {
            Set-Content -LiteralPath (Join-Path $copy 'hooks' "$guard.ps1") -Value "param([switch]`$DefineOnly)`nfunction $($functions[$guard]) { param(`$HookData) }"
        }
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $copy, '-Part', 'Guards'
        $run.ExitCode | Should -Be 1
        $failed = @(Get-ResultLine $run 'FEHLGESCHLAGEN')
        $failed.Count | Should -Be 4 -Because $run.Text
        foreach ($guard in $functions.Keys) { @($failed -match "$guard.*lief durch").Count | Should -Be 1 -Because $guard }
        (Get-ResultLine $run 'OK') -join '' | Should -Match 'harmloser Befehl'
    }

    Context 'Eintraege, die sich nicht lesen lassen' {
        BeforeAll {
            $copy = New-PluginCopy
            $hook = Join-Path $copy 'hooks' 'pre_tool_use.ps1'
            (Get-Content -LiteralPath $hook -Raw).Replace('$state = @{', "`$guards[1] = @{ Name = 'index-guard'; Function = 'Invoke-New'; Bypass = 'X'; Tools = @('Glob') }`n`$state = @{") | Set-Content -LiteralPath $hook
            $wiring = Join-Path $copy 'hooks' 'hooks.json'
            $json = Get-Content -LiteralPath $wiring -Raw | ConvertFrom-Json -AsHashtable
            $json['hooks']['PreToolUse'] += @{ hooks = @(@{ type = 'prompt'; prompt = 'Ist das erlaubt?' }, @{ type = 'command' }) }
            $json['hooks']['PreToolUse'] += @{ matcher = 'Bash' }
            $json | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $wiring
            # Nur diese Punkte: dafuer startet keine Sitzung
            $script:Unreadable = Invoke-SessionTest -Arguments '-PluginRoot', $copy, '-Name', 'pre_tool_use*,hooks.json*'
        }

        It 'meldet jeden Hook-Eintrag ohne lesbaren Befehl' {
            $script:Unreadable.ExitCode | Should -Be 1
            @((Get-ResultLine $script:Unreadable 'FEHLGESCHLAGEN') -match 'hooks\.json.*ohne lesbaren Befehl').Count | Should -Be 3 -Because $script:Unreadable.Text
        }

        It 'meldet eine Zuweisung an einen Index der Liste' {
            $script:Unreadable.ExitCode | Should -Be 1
            @((Get-ResultLine $script:Unreadable 'FEHLGESCHLAGEN') -match 'pre_tool_use.*guards.*nicht lesbar').Count | Should -Be 1 -Because $script:Unreadable.Text
        }
    }

    It 'ein Teil ohne Punkte ist fehlgeschlagen' {
        $copy = New-PluginCopy
        Remove-Item -LiteralPath (Join-Path $copy '.mcp.json') -Force
        Remove-Item -LiteralPath (Join-Path $copy 'skills') -Recurse
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $copy, '-Part', 'Mcp,Skills'
        $run.ExitCode | Should -Be 1 -Because $run.Text
        $failed = @(Get-ResultLine $run 'FEHLGESCHLAGEN')
        @($failed -match '\sMcp\s.*nichts gefunden').Count | Should -Be 1
        @($failed -match '\sSkills\s.*nichts gefunden').Count | Should -Be 1
        $run.Sessions.Count | Should -Be 0
    }
}

Describe 'CONTRIBUTING nennt den Sitzungstest vor dem Freeze (#316)' {
    It 'nennt Skript und Zeitpunkt' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'CONTRIBUTING.md') -Raw
        $text | Should -Match 'scripts/Test-PluginSession\.ps1'
        $text | Should -Match '(?i)vor dem Freeze'
    }
}
