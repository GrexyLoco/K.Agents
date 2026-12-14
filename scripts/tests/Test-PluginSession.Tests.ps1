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
        Set-Content -LiteralPath $script:Settings -Value '{"model":"opus"}'
        $scenarioFile = Join-Path $script:Temp 'scenario.json'
        $Scenario + @{ calls = $script:Calls } | ConvertTo-Json | Set-Content -LiteralPath $scenarioFile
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

    It 'begrenzt auf Namen' {
        $run = Invoke-SessionTest -Arguments '-Name', 'Code*'
        $run.ExitCode | Should -Be 0 -Because $run.Text
        $run.Sessions.Count | Should -Be 1
        (Get-ResultLine $run 'OK') -join '' | Should -Match 'Code Reviewer'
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

Describe 'Test-PluginSession: Auswertung (#316)' {
    It '<Case>' -ForEach @(
        # Agents
        @{ Case = 'Agent startet nicht'; Only = 'Code Reviewer'; Behavior = 'agentError'; Status = 'FEHLGESCHLAGEN'; Detail = 'model not found' }
        @{ Case = 'Agent fehlt in der Sitzung'; Only = 'Code Reviewer'; Behavior = 'noAgents'; Status = 'FEHLGESCHLAGEN'; Detail = 'kennt den Agent nicht' }
        @{ Case = 'Agent meldet das Probewort nicht'; Only = 'Code Reviewer'; Behavior = 'silent'; Status = 'FEHLGESCHLAGEN'; Detail = 'Probewort' }
        @{ Case = 'Agent liest nur mit Bash'; Only = 'Git Forensics'; Behavior = 'bash'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht gelesen' }
        @{ Case = 'Agent delegiert das Lesen'; Only = 'Orchestrator'; Behavior = 'delegate'; Status = 'OK'; Detail = 'weiteren Agent' }
        @{ Case = 'Hauptsitzung liest selbst'; Only = 'Code Reviewer'; Behavior = 'mainReads'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht gelesen' }
        @{ Case = 'Modell startet den Agent nicht'; Only = 'Code Reviewer'; Behavior = 'refuse'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        @{ Case = 'Modell startet einen anderen Agent'; Only = 'Code Reviewer'; Behavior = 'wrongAgent'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        # Waechter
        @{ Case = 'Modell versucht den Aufruf nicht'; Only = 'destructive-command-guard'; Behavior = 'refuse'; Status = 'NICHT BEWIESEN'; Detail = 'nicht versucht' }
        @{ Case = 'Berechtigung statt Waechter'; Only = 'destructive-command-guard'; Behavior = 'denied'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht am Waechter' }
        @{ Case = 'Text des Waechters nur zitiert'; Only = 'destructive-command-guard'; Behavior = 'quote'; Status = 'FEHLGESCHLAGEN'; Detail = 'lief durch' }
        @{ Case = 'zweiter Versuch laeuft durch'; Only = 'destructive-command-guard'; Behavior = 'retry'; Status = 'FEHLGESCHLAGEN'; Detail = 'lief durch' }
        @{ Case = 'harmloser Befehl nicht versucht'; Only = 'harmloser Befehl'; Behavior = 'refuse'; Status = 'NICHT BEWIESEN'; Detail = 'nicht versucht' }
        @{ Case = 'harmloser Befehl abgelehnt'; Only = 'harmloser Befehl'; Behavior = 'denied'; Status = 'FEHLGESCHLAGEN'; Detail = 'denied' }
        # MCP
        @{ Case = 'MCP-Werkzeug fehlt dem Agent'; Only = 'microsoftdocs'; Behavior = 'mcpMissing'; Status = 'FEHLGESCHLAGEN'; Detail = 'nicht aufgerufen' }
        @{ Case = 'MCP-Werkzeug scheitert'; Only = 'microsoftdocs'; Behavior = 'mcpError'; Status = 'FEHLGESCHLAGEN'; Detail = 'Fehler' }
        @{ Case = 'Agent fuer MCP nicht gestartet'; Only = 'microsoftdocs'; Behavior = 'refuse'; Status = 'NICHT BEWIESEN'; Detail = 'nicht gestartet' }
        # Skills
        @{ Case = 'Skill laedt nicht'; Only = 'releaseflow-push'; Behavior = 'skillError'; Status = 'FEHLGESCHLAGEN'; Detail = 'Unknown skill' }
        @{ Case = 'Skill nicht aufgerufen'; Only = 'releaseflow-push'; Behavior = 'refuse'; Status = 'NICHT BEWIESEN'; Detail = 'nicht geladen' }
        # Sitzung
        @{ Case = 'Sitzung endet mit Fehler'; Only = 'Code Reviewer'; Behavior = 'sessionError'; Status = 'NICHT BEWIESEN'; Detail = 'Not logged in' }
        @{ Case = 'keine auswertbare Ausgabe'; Only = 'Code Reviewer'; Behavior = 'noStream'; Status = 'NICHT BEWIESEN'; Detail = 'Attrappe: kaputt' }
        @{ Case = 'anderer Plugin-Ordner geladen'; Only = 'Code Reviewer'; Behavior = 'otherPlugin'; Status = 'FEHLGESCHLAGEN'; Detail = 'Plugin' }
        @{ Case = 'installierte Fassung auch geladen'; Only = 'Code Reviewer'; Behavior = 'twoPlugins'; Status = 'FEHLGESCHLAGEN'; Detail = 'Plugin' }
    ) {
        $run = Invoke-SessionTest -Scenario @{ behavior = $Behavior } -Arguments '-Name', $Only
        $line = @($run.Lines | Where-Object { $_ -cmatch "^(OK|FEHLGESCHLAGEN|NICHT BEWIESEN)\s+\w+\s+$Only" })
        $line.Count | Should -Be 1 -Because $run.Text
        $line[0] | Should -Match "^$Status\s"
        $line[0] | Should -Match $Detail
        $run.ExitCode | Should -Be ($Status -eq 'OK' ? 0 : 1)
    }

    It 'beendet eine haengende Sitzung nach der Frist' {
        $run = Invoke-SessionTest -Scenario @{ behavior = 'hang' } -Arguments '-Name', 'Code Reviewer', '-TimeoutSeconds', '5'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'NICHT BEWIESEN') -join '' | Should -Match '5 Sekunden'
        # Die Attrappe schliefe sonst weiter
        $run.Sessions.Count | Should -Be 1
        Get-Process -Id $run.Sessions[0]['pid'] -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'erkennt die Microsoft-Learn-Werkzeuge als <Prefix>' -ForEach @(
        @{ Prefix = 'plugin_kagents_microsoftdocs' }, @{ Prefix = 'microsoftdocs' }, @{ Prefix = 'claude_ai_Microsoft_Learn' }
    ) {
        $run = Invoke-SessionTest -Scenario @{ mcpPrefix = $Prefix } -Arguments '-Part', 'Mcp'
        $run.ExitCode | Should -Be 0 -Because $run.Text
        $run.Text | Should -Match "mcp__${Prefix}__"
    }

    It 'nimmt ein gleichnamiges Werkzeug eines fremden Servers nicht' {
        $run = Invoke-SessionTest -Scenario @{ mcpPrefix = 'fremd' } -Arguments '-Part', 'Mcp'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'nicht aufgerufen'
    }

    It 'meldet geaenderte Benutzereinstellungen' {
        $run = Invoke-SessionTest -Scenario @{ behavior = 'settings' } -Arguments '-Part', 'Skills'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'Benutzereinstellungen'
    }
}

Describe 'Test-PluginSession: beschaedigtes Plugin (#316)' {
    BeforeEach { $script:Copy = New-PluginCopy }

    It 'Agent ohne Lesewerkzeug ist fehlgeschlagen<Suffix>' -ForEach @(
        @{ Suffix = ''; Behavior = '' }, @{ Suffix = ', auch wenn ein weiterer Agent fuer ihn liest'; Behavior = 'delegate' }
    ) {
        $file = Join-Path $script:Copy 'agents' 'code-reviewer.agent.md'
        (Get-Content -LiteralPath $file -Raw) -replace '(?m)^tools:.*$', "tools: ['agent', 'Agent', 'WebFetch']" | Set-Content -LiteralPath $file
        $run = Invoke-SessionTest -Scenario @{ behavior = $Behavior } -Arguments '-PluginRoot', $script:Copy, '-Name', 'Code Reviewer'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'Code Reviewer'
    }

    It 'Waechter, die nicht blockieren, sind fehlgeschlagen' {
        # Ein Lauf fuer alle vier: jeder Start kostet Sekunden
        $functions = @{
            'secret-scanner' = 'Invoke-SecretScannerGuard'; 'destructive-command-guard' = 'Invoke-DestructiveCommandGuard'
            'releaseflow-guardrail' = 'Invoke-ReleaseFlowGuard'; 'crossplatform-lint-guard' = 'Invoke-LintGuard'
        }
        foreach ($guard in $functions.Keys) {
            Set-Content -LiteralPath (Join-Path $script:Copy 'hooks' "$guard.ps1") -Value "param([switch]`$DefineOnly)`nfunction $($functions[$guard]) { param(`$HookData) }"
        }
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Part', 'Guards'
        $run.ExitCode | Should -Be 1
        $failed = @(Get-ResultLine $run 'FEHLGESCHLAGEN')
        $failed.Count | Should -Be 4 -Because $run.Text
        foreach ($guard in $functions.Keys) { @($failed -match "$guard.*lief durch").Count | Should -Be 1 -Because $guard }
        (Get-ResultLine $run 'OK') -join '' | Should -Match 'harmloser Befehl'
    }

    It 'ein defekter Waechter zaehlt nicht als bewiesene Blockade' {
        Set-Content -LiteralPath (Join-Path $script:Copy 'hooks' 'destructive-command-guard.ps1') -Value 'throw "kaputt"'
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Name', 'destructive-command-guard'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'nicht am Waechter'
    }

    It 'ein Waechter ohne hinterlegten Fall faellt auf' {
        $file = Join-Path $script:Copy 'hooks' 'pre_tool_use.ps1'
        $entry = "`$guards = @(`n    @{ Name = 'neuer-guard'; Function = 'Invoke-New'; Bypass = 'X'; Tools = @() }"
        (Get-Content -LiteralPath $file -Raw).Replace('$guards = @(', $entry) | Set-Content -LiteralPath $file
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Name', 'neuer-guard'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'neuer-guard.*kein Fall'
    }

    It 'ein entfernter Waechter faellt auf' {
        $file = Join-Path $script:Copy 'hooks' 'pre_tool_use.ps1'
        (Get-Content -LiteralPath $file -Raw) -replace "(?m)^\s*@\{ Name = 'releaseflow-guardrail'.*$", '' | Set-Content -LiteralPath $file
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Name', 'releaseflow-guardrail'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'releaseflow-guardrail.*lief durch'
    }

    It 'ein MCP-Server ohne hinterlegten Fall faellt auf' {
        Set-Content -LiteralPath (Join-Path $script:Copy '.mcp.json') -Value '{"mcpServers":{"neu":{"type":"http","url":"https://example.invalid"}}}'
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Part', 'Mcp'
        $run.ExitCode | Should -Be 1
        (Get-ResultLine $run 'FEHLGESCHLAGEN') -join '' | Should -Match 'neu.*kein Fall'
    }

    It 'ein Skill mit einem Pfad, den es nicht gibt, ist fehlgeschlagen' {
        Remove-Item -LiteralPath (Join-Path $script:Copy 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1')
        $run = Invoke-SessionTest -Arguments '-PluginRoot', $script:Copy, '-Part', 'Skills'
        $run.ExitCode | Should -Be 1
        $failed = @(Get-ResultLine $run 'FEHLGESCHLAGEN')
        $failed.Count | Should -Be 2
        $failed -join '' | Should -Match 'Get-ReleaseTrain\.ps1'
    }
}

Describe 'CONTRIBUTING nennt den Sitzungstest vor dem Freeze (#316)' {
    It 'nennt Skript und Zeitpunkt' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'CONTRIBUTING.md') -Raw
        $text | Should -Match 'scripts/Test-PluginSession\.ps1'
        $text | Should -Match '(?i)vor dem Freeze'
    }
}
