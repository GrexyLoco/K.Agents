#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Tests fuer #306: pre_tool_use.ps1 fuehrt alle Pruefungen vor einem Werkzeugaufruf in einem Prozess aus.
.DESCRIPTION
    Jeder Aufruf startet den echten Prozess auf einer Kopie der Hooks im Temp-Ordner. Die Zug-Abfrage antwortet dort fest
    'kein Zug', gh ist eine Attrappe ohne Antwort. Es werden nur Zeichenketten geprueft, nie Befehle ausgefuehrt.
#>

BeforeDiscovery {
    $script:Guards = @(
        @{ Guard = 'secret-scanner'; Bypass = 'KAGENTS_SECRET_BYPASS' }
        @{ Guard = 'destructive-command-guard'; Bypass = 'KAGENTS_DESTRUCTIVE_BYPASS' }
        @{ Guard = 'releaseflow-guardrail'; Bypass = 'RELEASEFLOW_BYPASS' }
        @{ Guard = 'crossplatform-lint-guard'; Bypass = 'KAGENTS_LINT_BYPASS' }
    )
}

BeforeAll { . (Join-Path $PSScriptRoot 'pre_tool_use.setup.ps1') }

AfterAll { Clear-HookTest }

Describe 'hooks.json: ein Prozess vor jedem Aufruf (#306)' {
    BeforeAll { $script:Config = Get-Content (Join-Path $script:HooksDir 'hooks.json') -Raw | ConvertFrom-Json }
    It 'hat genau einen PreToolUse-Hook fuer alle Werkzeuge' {
        @($script:Config.hooks.PreToolUse).Count | Should -Be 1
        @($script:Config.hooks.PreToolUse[0].hooks).Count | Should -Be 1
        $script:Config.hooks.PreToolUse[0].PSObject.Properties['matcher'] | Should -BeNullOrEmpty
    }
    It 'startet auf jeder Plattform pre_tool_use.ps1' {
        $hook = $script:Config.hooks.PreToolUse[0].hooks[0]
        foreach ($key in 'command', 'windows', 'linux', 'osx') { $hook.$key | Should -Match '^pwsh -NoProfile .*-File .\$\{CLAUDE_PLUGIN_ROOT\}/hooks/pre_tool_use\.ps1.$' }
    }
    It 'blockiert den Aufruf, wenn der Hook selbst ausfaellt, und begrenzt ihn auf 180 Sekunden (#317)' {
        $hook = $script:Config.hooks.PreToolUse[0].hooks[0]
        $hook.onFailure | Should -BeExactly 'block'
        # Zahl, nicht Text: Copilot CLI lehnt sonst die ganze Datei ab
        $hook.timeout | Should -BeOfType [long]
        $hook.timeout | Should -Be 180
    }
    It 'Sitzungsstart und Protokoll sperren nichts, wenn sie ausfallen (#317)' {
        foreach ($hookEvent in 'SessionStart', 'PostToolUse') {
            foreach ($hook in @($script:Config.hooks.$hookEvent | ForEach-Object { $_.hooks })) {
                $hook.PSObject.Properties['onFailure'] | Should -BeNullOrEmpty -Because $hookEvent
            }
        }
    }
    It 'startet aus dem Hook heraus kein weiteres PowerShell, auch nicht mit Protokoll' {
        $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true'
        try { Invoke-Shell $script:ThreeBlocks | Should -Not -BeNullOrEmpty } finally { $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = $null }
        Test-Path -LiteralPath $script:PwshTrace | Should -BeFalse
    }
}

Describe 'Eine Antwort (#306)' {
    It '<Guard>: eine Antwort mit derselben Begruendung wie der Waechter allein' -ForEach $script:Guards {
        $alone = Get-Reason (Invoke-Hook $script:OneBlock[$Guard] $script:Plugin "$Guard.ps1")
        $alone | Should -Match $script:Mark[$Guard]
        Get-Reason (Invoke-Hook $script:OneBlock[$Guard]) | Should -BeExactly $alone
    }
    It 'nennt alle Begruendungen in einer Antwort, wenn mehrere Waechter blockieren (<_>)' -ForEach 'Bash', 'PowerShell' {
        $json = ConvertTo-HookInput $_ @{ command = $script:ThreeBlocks }
        $alone = foreach ($guard in 'secret-scanner', 'destructive-command-guard', 'releaseflow-guardrail') { Get-Reason (Invoke-Hook $json $script:Plugin "$guard.ps1") }
        Get-Reason (Invoke-Hook $json) | Should -BeExactly ($alone -join "`n`n")
    }
    It 'laesst harmlose Aufrufe ohne Ausgabe durch: <Tool>' -TestCases @(
        @{ Tool = 'Bash'; Data = @{ command = 'ls -la' } }
        @{ Tool = 'PowerShell'; Data = @{ command = 'Get-ChildItem' } }
        @{ Tool = 'Write'; Data = @{ file_path = 'x.md'; content = 'git reset --hard' } }
        @{ Tool = 'Edit'; Data = @{ file_path = 'x.ps1'; old_string = 'a'; new_string = 'Get-Item C:' } }
        @{ Tool = 'Read'; Data = @{ file_path = 'x.md' } }
    ) {
        $result = Invoke-Hook (ConvertTo-HookInput $Tool $Data)
        $result.Exit | Should -Be 0
        $result.Out | Should -BeNullOrEmpty
    }
    It 'liest UTF-8, auch im Pfad des Arbeitsordners' {
        $repo = New-Repo "pr$([char]0xFC)fung"
        Get-Reason (Invoke-Hook (ConvertTo-HookInput 'Bash' @{ command = 'git push' } $repo)) | Should -Match "Branch 'feature/x'"
    }
}

Describe 'Werkzeuge und Waechter (#306)' {
    BeforeAll {
        # Jeder Waechter nennt nur seinen Namen und das Werkzeug, das er sieht
        $script:Recorder = New-Plugin
        foreach ($entry in @{
                'secret-scanner' = 'Invoke-SecretScannerGuard'; 'destructive-command-guard' = 'Invoke-DestructiveCommandGuard'
                'releaseflow-guardrail' = 'Invoke-ReleaseFlowGuard'; 'crossplatform-lint-guard' = 'Invoke-LintGuard'
            }.GetEnumerator()) {
            Set-Content -LiteralPath (Join-Path $script:Recorder "$($entry.Key).ps1") -Value "param([switch]`$DefineOnly)`nfunction $($entry.Value) { param(`$HookData) `"$($entry.Key)=`$(`$HookData['tool_name'])`" }"
        }
    }
    It '<Tool>: <Expect>' -TestCases @(
        @{ Tool = 'Bash'; Expect = 'secret-scanner=Bash destructive-command-guard=Bash releaseflow-guardrail=Bash' }
        @{ Tool = 'PowerShell'; Expect = 'secret-scanner=PowerShell destructive-command-guard=PowerShell releaseflow-guardrail=PowerShell' }
        @{ Tool = 'Write'; Expect = 'secret-scanner=Write crossplatform-lint-guard=Write' }
        @{ Tool = 'Edit'; Expect = 'secret-scanner=Edit crossplatform-lint-guard=Edit' }
        @{ Tool = 'NotebookEdit'; Expect = 'secret-scanner=NotebookEdit crossplatform-lint-guard=NotebookEdit' }
        @{ Tool = 'Read'; Expect = 'secret-scanner=Read' }
        @{ Tool = 'mcp__server__Bash'; Expect = 'secret-scanner=mcp__server__Bash' }
        # Ein Matcher Bash bekommt Befehle des Monitor-Werkzeugs als Bash-Aufruf, ein Hook ohne Matcher das Original
        @{ Tool = 'Monitor'; Expect = 'secret-scanner=Monitor destructive-command-guard=Bash releaseflow-guardrail=Bash' }
    ) {
        # Ein Befehl mit Hinweis fuer beide Shell-Waechter, sonst laedt der Hook sie nicht
        (Invoke-Shell 'git push; rm x' $Tool $script:Recorder) -replace "`n`n", ' ' | Should -BeExactly $Expect
    }
    It 'prueft Monitor ohne Befehl (WebSocket) nur auf Geheimnisse' {
        Get-Reason (Invoke-Hook (ConvertTo-HookInput 'Monitor' @{ ws = 'wss://host' }) $script:Recorder) | Should -BeExactly 'secret-scanner=Monitor'
    }
    It 'blockiert einen destruktiven Befehl im Monitor-Werkzeug' {
        Invoke-Shell 'git reset --hard' 'Monitor' | Should -Match 'Destructive Command Guard'
    }
}

Describe 'Umgehungsvariablen (#306)' {
    It '<Bypass> schaltet nur <Guard> ab' -ForEach $script:Guards {
        [Environment]::SetEnvironmentVariable($Bypass, '1')
        try {
            $reason = Invoke-Shell $script:ThreeBlocks
            foreach ($other in 'secret-scanner', 'destructive-command-guard', 'releaseflow-guardrail') {
                if ($other -eq $Guard) { $reason | Should -Not -Match $script:Mark[$other] } else { $reason | Should -Match $script:Mark[$other] }
            }
            $lint = Get-Reason (Invoke-Hook $script:OneBlock['crossplatform-lint-guard'])
            if ($Guard -eq 'crossplatform-lint-guard') { $lint | Should -BeNullOrEmpty } else { $lint | Should -Match $script:Mark['crossplatform-lint-guard'] }
        } finally { [Environment]::SetEnvironmentVariable($Bypass, $null) }
    }
}

Describe 'Protokoll (#306)' {
    BeforeEach { $env:CLAUDE_PLUGIN_DATA = Join-Path $script:TempRoot "data-$(New-Guid)" }
    AfterEach { $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = $null }
    It 'schreibt ohne Einstellung keinen Aufruf, aber die Blockaden' {
        $null = Invoke-Shell 'ls -la'
        Test-Path -LiteralPath $env:CLAUDE_PLUGIN_DATA | Should -BeFalse
        $null = Invoke-Shell $script:ThreeBlocks
        (Get-Event).event | Should -Be @('secret_scanner_block', 'destructive_guard_block', 'releaseflow_guardrail_block')
    }
    It 'schreibt mit Einstellung einen Eintrag je Aufruf: <Tool>=<Logged>' -TestCases @(
        @{ Tool = 'Bash'; Logged = 'Bash' }, @{ Tool = 'PowerShell'; Logged = 'PowerShell' }, @{ Tool = 'Write'; Logged = 'Write' }
        @{ Tool = 'Edit'; Logged = 'Edit' }, @{ Tool = 'NotebookEdit'; Logged = 'NotebookEdit' }
        @{ Tool = 'Monitor'; Logged = 'Bash' }, @{ Tool = 'Read'; Logged = '' }
    ) {
        $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true'
        Invoke-Shell 'ls' $Tool | Should -BeNullOrEmpty
        $entries = @(Get-Event)
        if (-not $Logged) { $entries.Count | Should -Be 0; return }
        $entries.Count | Should -Be 1
        $entries[0].event | Should -Be 'pre_tool_use'
        $entries[0].tool_name | Should -Be $Logged
        $entries[0].session_id | Should -Be 'test'
    }
    It 'ein Fehler im Protokoll blockiert nicht und verhindert keine Blockade: <_>' -ForEach 'throw 1', 'exit 2', 'break' {
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'pre_tool_call.ps1') -Value "param([switch]`$DefineOnly)`nfunction Write-PreToolLog { param(`$HookData) 'Muell'; $_ }"
        $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true'
        Invoke-Shell 'ls' 'Bash' $hooks | Should -BeNullOrEmpty
        Invoke-Shell 'git reset --hard' 'Bash' $hooks | Should -Match 'Destructive Command Guard'
    }
    It 'eine fehlende Protokolldatei oder ein nicht anlegbarer Ordner blockiert nicht' {
        $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true'
        $hooks = New-Plugin
        Remove-Item -LiteralPath (Join-Path $hooks 'pre_tool_call.ps1')
        Invoke-Shell 'ls' 'Bash' $hooks | Should -BeNullOrEmpty
        Set-Content -LiteralPath $env:CLAUDE_PLUGIN_DATA -Value 'Datei statt Ordner'
        Invoke-Shell 'ls' | Should -BeNullOrEmpty
        Invoke-Shell 'git reset --hard' | Should -Match 'Destructive Command Guard'
    }
    It 'post_tool_call und pre_tool_call laden ohne Protokoll keine Hilfsdatei: <_>' -ForEach 'post_tool_call.ps1', 'pre_tool_call.ps1' {
        $hooks = Join-Path $script:TempRoot "allein-$(New-Guid)"
        $null = New-Item -ItemType Directory -Path $hooks
        Copy-Item -LiteralPath (Join-Path $script:HooksDir $_) -Destination $hooks
        $result = Invoke-Hook $script:OneBlock['secret-scanner'] $hooks $_
        $result.Exit | Should -Be 0
        $result.Out | Should -BeNullOrEmpty
    }
}

Describe 'Laufzeit (#306)' {
    It 'prueft 2000 Zeilen mit git push und rm in vertretbarer Zeit' {
        $lines = foreach ($i in 1..2000) { "git add datei$i.txt && git status" }
        $command = ($lines -join "`n") + "`nrm -rf ./bin`ngit push"
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Invoke-Shell $command | Should -Match 'ReleaseFlow-Guardrail'
        Write-Information "2000 Zeilen: $($sw.ElapsedMilliseconds) ms (inkl. pwsh-Start)" -InformationAction Continue
        # Ziel sind 5 s auf einem Entwicklerrechner, hier mit Reserve fuer langsame CI-Rechner
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
}
