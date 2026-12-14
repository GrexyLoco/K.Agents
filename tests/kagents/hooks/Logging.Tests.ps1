#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer #280: Protokolle liegen unter CLAUDE_PLUGIN_DATA, Werkzeug-Protokoll ist per
# Einstellung zuschaltbar, Guard-Ereignisse ohne Befehlstext, Aufbewahrung beim Sitzungsstart.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:HooksDir = Join-Path $script:KAgentsPlugin 'hooks'
    $script:PluginDir = $script:KAgentsPlugin
    $script:Today = Get-Date -Format 'yyyy-MM-dd'
    $script:EnvNames = 'CLAUDE_PLUGIN_ROOT', 'CLAUDE_PLUGIN_DATA', 'CLAUDE_PLUGIN_OPTION_TOOL_LOGGING',
        'CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS', 'KAGENTS_SECRET_BYPASS', 'KAGENTS_DESTRUCTIVE_BYPASS',
        'KAGENTS_LINT_BYPASS', 'RELEASEFLOW_BYPASS'

    function script:New-TempDir {
        $p = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-log-$(New-Guid)"
        $null = New-Item -ItemType Directory -Path $p
        $p
    }

    # Startet ein Hook-Skript in einem eigenen pwsh-Prozess mit exakt der angegebenen Umgebung.
    function script:Invoke-HookScript {
        param([string]$Script, [hashtable]$HookData, [hashtable]$EnvVars = @{})
        $saved = @{}
        foreach ($n in $script:EnvNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
        try {
            foreach ($k in $EnvVars.Keys) { [Environment]::SetEnvironmentVariable($k, $EnvVars[$k]) }
            $out = ($HookData | ConvertTo-Json -Compress -Depth 10) |
                pwsh -NoProfile -NonInteractive -File (Join-Path $script:HooksDir $Script) 2>$null
            [pscustomobject]@{ Output = ($out -join "`n"); ExitCode = $LASTEXITCODE }
        } finally {
            foreach ($n in $script:EnvNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
        }
    }

    function script:Get-LogLines([string]$Data) {
        $dir = Join-Path $Data 'logs'
        if (-not (Test-Path $dir)) { return @() }
        @(Get-ChildItem $dir -Filter '*.jsonl' -File | ForEach-Object { Get-Content $_.FullName -Encoding utf8 } |
            Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    }

    function script:Get-AllFiles([string]$Dir) { @(Get-ChildItem $Dir -Recurse -Force -File -ErrorAction SilentlyContinue) }

    function script:New-AgedFile([string]$Path, [int]$DaysOld) {
        Set-Content $Path 'x'
        (Get-Item $Path).LastWriteTime = (Get-Date).AddDays(-$DaysOld)
    }

    $script:Secret = 'ghp_' + ('B' * 36)
    # Zur Laufzeit zusammengesetzt, damit der Lint-Guard den Testtext nicht selbst trifft
    $script:Wh = 'Write-' + 'Host'
}

Describe 'Manifest und hooks.json' {
    It 'plugin.json deklariert userConfig tool_logging (boolean, false) und log_retention_days (number, 14, min 1)' {
        $m = Get-Content (Join-Path $script:PluginDir '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json
        $m.userConfig.tool_logging.type | Should -Be 'boolean'
        $m.userConfig.tool_logging.default | Should -Be $false
        $m.userConfig.log_retention_days.type | Should -Be 'number'
        $m.userConfig.log_retention_days.default | Should -Be 14
        $m.userConfig.log_retention_days.min | Should -Be 1
    }
    It 'hooks.json registriert einen SessionStart-Hook' {
        $h = Get-Content (Join-Path $script:HooksDir 'hooks.json') -Raw | ConvertFrom-Json
        $h.hooks.SessionStart | Should -Not -BeNullOrEmpty
        ($h.hooks.SessionStart | ConvertTo-Json -Depth 10) | Should -Match 'session_start\.ps1'
    }
    It 'hooks.json deckt Bash und PowerShell bei Waechtern und Protokoll-Hooks ab (#279)' {
        $h = Get-Content (Join-Path $script:HooksDir 'hooks.json') -Raw | ConvertFrom-Json
        $matcherOf = {
            param($Entries, $Script)
            @($Entries | Where-Object { ($_.hooks.command -join ' ') -match [regex]::Escape($Script) }).matcher
        }
        # Vor dem Aufruf entscheidet pre_tool_use.ps1 nach dem Werkzeug (#306), siehe pre_tool_use.Tests.ps1
        @($h.hooks.PreToolUse | Where-Object { ($_.hooks.command -join ' ') -match 'pre_tool_use\.ps1' }).Count | Should -Be 1
        $m = & $matcherOf $h.hooks.PostToolUse 'post_tool_call.ps1'
        ($m -split '\|') | Should -Contain 'Bash'
        ($m -split '\|') | Should -Contain 'PowerShell'
    }
}

Describe 'Werkzeug-Protokoll (pre/post)' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    Context 'Option aus' {
        It 'pre schreibt nichts, auch nicht den Sitzungsstatus (<Value>)' -ForEach @(@{ Value = $null }, @{ Value = 'false' }, @{ Value = '0' }, @{ Value = '' }, @{ Value = 'yes' }, @{ Value = 'TRUEISH' }) {
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data }
            if ($null -ne $Value) { $e['CLAUDE_PLUGIN_OPTION_TOOL_LOGGING'] = $Value }
            $r = Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e
            $r.ExitCode | Should -Be 0
            Get-AllFiles $script:Data | Should -BeNullOrEmpty
            Get-AllFiles $script:Root | Should -BeNullOrEmpty
        }
        It 'post schreibt nichts' {
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data }
            Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e | Out-Null
            Get-AllFiles $script:Data | Should -BeNullOrEmpty
        }
    }

    Context 'Option an' {
        It 'pre/post schreiben nach CLAUDE_PLUGIN_DATA/logs, nicht in den Plugin-Ordner (<_>)' -ForEach @('true', 'TRUE', '1') {
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data; CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = $_ }
            Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e | Out-Null
            Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e | Out-Null
            (Get-LogLines $script:Data).event | Should -Contain 'pre_tool_use'
            (Get-LogLines $script:Data).event | Should -Contain 'post_tool_use'
            Test-Path (Join-Path $script:Data 'logs' '.last-session') | Should -BeTrue
            Get-AllFiles $script:Root | Should -BeNullOrEmpty
        }
    }

    Context 'Ohne CLAUDE_PLUGIN_DATA (z. B. Copilot)' {
        It 'schreibt nirgends etwas, auch nicht bei eingeschalteter Option' {
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true' }
            $r1 = Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e
            $r2 = Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e
            $r1.ExitCode | Should -Be 0
            $r2.ExitCode | Should -Be 0
            Get-AllFiles $script:Root | Should -BeNullOrEmpty
            Test-Path (Join-Path $script:PluginDir 'logs') | Should -BeFalse
        }
    }

    Context 'Protokollfehler' {
        It 'blockiert nichts und bricht nicht ab, wenn der Logordner nicht anlegbar ist' {
            $blocker = Join-Path $script:Data 'blocker'
            Set-Content $blocker 'x'
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $blocker; CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true' }
            $r = Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e
            $r.ExitCode | Should -Be 0
            $r.Output | Should -BeNullOrEmpty
            $r2 = Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'ls' } } $e
            $r2.ExitCode | Should -Be 0
        }
    }
}

Describe 'Guard-Ereignisse' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
        $script:Env = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data }
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    Context 'destructive-command-guard' {
        It 'notiert Block ohne Befehlstext, auch bei ausgeschaltetem Werkzeug-Protokoll' {
            $r = Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's9'; tool_input = @{ command = 'git reset --hard HEAD~3' } } $script:Env
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
            $lines = Get-LogLines $script:Data
            $lines.Count | Should -Be 1
            $lines[0].event | Should -Be 'destructive_guard_block'
            $lines[0].session_id | Should -Be 's9'
            $lines[0].tool_name | Should -Be 'Bash'
            $lines[0].pattern_name | Should -Be 'git reset --hard'
            $lines[0].timestamp | Should -Not -BeNullOrEmpty
            $lines[0].PSObject.Properties.Name | Should -Not -Contain 'command'
            (Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw) | Should -Not -Match 'HEAD~3'
        }
        It 'notiert Bypass ohne Befehlstext' {
            $e = $script:Env + @{ KAGENTS_DESTRUCTIVE_BYPASS = '1' }
            Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's9'; tool_input = @{ command = 'git reset --hard HEAD~3' } } $e | Out-Null
            $l = Get-LogLines $script:Data
            $l[0].event | Should -Be 'destructive_guard_bypass'
            (Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw) | Should -Not -Match 'HEAD~3'
        }
        It 'blockiert trotz nicht beschreibbarem Logordner weiterhin' {
            $blocker = Join-Path $script:Data 'blocker'
            Set-Content $blocker 'x'
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $blocker }
            $r = Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's9'; tool_input = @{ command = 'git reset --hard' } } $e
            $r.ExitCode | Should -Be 0
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
        }
        It 'laesst harmlosen Befehl trotz Logfehler und Bypass durch' {
            $blocker = Join-Path $script:Data 'blocker'
            Set-Content $blocker 'x'
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $blocker; KAGENTS_DESTRUCTIVE_BYPASS = '1' }
            $r = Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's9'; tool_input = @{ command = 'git status' } } $e
            $r.ExitCode | Should -Be 0
            $r.Output | Should -BeNullOrEmpty
        }
        It 'schreibt ohne CLAUDE_PLUGIN_DATA nirgends hin, blockiert aber' {
            $r = Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's9'; tool_input = @{ command = 'git reset --hard' } } @{ CLAUDE_PLUGIN_ROOT = $script:Root }
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
            Get-AllFiles $script:Root | Should -BeNullOrEmpty
        }
    }

    Context 'secret-scanner' {
        It 'notiert Block mit Mustername, ohne das Geheimnis' {
            $r = Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = 'Bash'; session_id = 's8'; tool_input = @{ command = "echo $($script:Secret)" } } $script:Env
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
            $l = Get-LogLines $script:Data
            $l[0].event | Should -Be 'secret_scanner_block'
            $l[0].pattern_name | Should -Be 'GitHub Token'
            $l[0].session_id | Should -Be 's8'
            (Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw) | Should -Not -Match 'BBBB'
        }
        It 'blockiert lange Hex-Folgen auch im PowerShell-Werkzeug (#279)' {
            $hex = 'ab' * 20
            foreach ($tool in 'Bash', 'PowerShell') {
                $r = Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = $tool; session_id = 's8'; tool_input = @{ command = "echo $hex" } } $script:Env
                ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
            }
            $r = Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = 'Write'; session_id = 's8'; tool_input = @{ content = $hex } } $script:Env
            $r.Output | Should -BeNullOrEmpty
        }
        It 'notiert Bypass' {
            $e = $script:Env + @{ KAGENTS_SECRET_BYPASS = '1' }
            Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = 'Bash'; session_id = 's8'; tool_input = @{ command = "echo $($script:Secret)" } } $e | Out-Null
            (Get-LogLines $script:Data)[0].event | Should -Be 'secret_scanner_bypass'
        }
        It 'blockiert trotz Logfehler weiterhin' {
            $blocker = Join-Path $script:Data 'blocker'
            Set-Content $blocker 'x'
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $blocker }
            $r = Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = 'Bash'; session_id = 's8'; tool_input = @{ command = "echo $($script:Secret)" } } $e
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
        }
        It 'laesst harmlosen Aufruf bei Logfehler durch' {
            $blocker = Join-Path $script:Data 'blocker'
            Set-Content $blocker 'x'
            $e = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $blocker; KAGENTS_SECRET_BYPASS = '1' }
            $r = Invoke-HookScript 'secret-scanner.ps1' @{ tool_name = 'Bash'; session_id = 's8'; tool_input = @{ command = 'ls' } } $e
            $r.ExitCode | Should -Be 0
            $r.Output | Should -BeNullOrEmpty
        }
    }

    Context 'crossplatform-lint-guard' {
        It 'notiert Bypass ohne Dateipfad' {
            $e = $script:Env + @{ KAGENTS_LINT_BYPASS = '1' }
            Invoke-HookScript 'crossplatform-lint-guard.ps1' @{ tool_name = 'Write'; session_id = 's7'; tool_input = @{ file_path = 'geheim-name.ps1'; content = "$($script:Wh) x" } } $e | Out-Null
            $l = Get-LogLines $script:Data
            $l[0].event | Should -Be 'lint_guard_bypass'
            $l[0].PSObject.Properties.Name | Should -Not -Contain 'file_path'
        }
    }

    Context 'releaseflow-guardrail' {
        It 'notiert Bypass ohne Befehlstext und ohne cwd' {
            $repo = New-TempDir
            try {
                Set-Content (Join-Path $repo '.releaseflow') ''
                $e = $script:Env + @{ RELEASEFLOW_BYPASS = '1' }
                Invoke-HookScript 'releaseflow-guardrail.ps1' @{ tool_name = 'Bash'; session_id = 's6'; cwd = $repo; tool_input = @{ command = 'git push origin zweig-xyz' } } $e | Out-Null
                $l = Get-LogLines $script:Data
                $l[0].event | Should -Be 'releaseflow_guardrail_bypass'
                $l[0].session_id | Should -Be 's6'
                (Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw) | Should -Not -Match 'zweig-xyz'
            } finally { Remove-Item $repo -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe 'Aufbewahrung beim Sitzungsstart' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
        $script:LogDir = Join-Path $script:Data 'logs'
        $null = New-Item -ItemType Directory -Path $script:LogDir
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    It 'loescht nur alte jsonl-Dateien im eigenen Logordner, standardmaessig nach 14 Tagen' {
        New-AgedFile (Join-Path $script:LogDir '2020-01-01.jsonl') 400
        New-AgedFile (Join-Path $script:LogDir '2020-01-02.jsonl') 15
        New-AgedFile (Join-Path $script:LogDir '2020-01-03.jsonl') 13
        New-AgedFile (Join-Path $script:LogDir 'notiz.txt') 400
        $null = New-Item -ItemType Directory (Join-Path $script:LogDir 'sub')
        New-AgedFile (Join-Path $script:LogDir 'sub' 'alt.jsonl') 400
        New-AgedFile (Join-Path $script:Data 'daneben.jsonl') 400
        $r = Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data }
        $r.ExitCode | Should -Be 0
        Test-Path (Join-Path $script:LogDir '2020-01-01.jsonl') | Should -BeFalse
        Test-Path (Join-Path $script:LogDir '2020-01-02.jsonl') | Should -BeFalse
        Test-Path (Join-Path $script:LogDir '2020-01-03.jsonl') | Should -BeTrue
        Test-Path (Join-Path $script:LogDir 'notiz.txt') | Should -BeTrue
        Test-Path (Join-Path $script:LogDir 'sub' 'alt.jsonl') | Should -BeTrue
        Test-Path (Join-Path $script:Data 'daneben.jsonl') | Should -BeTrue
    }

    It 'loescht die Datei von heute nie, auch wenn sie alt aussieht' {
        New-AgedFile (Join-Path $script:LogDir "$($script:Today).jsonl") 400
        Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $script:Data } | Out-Null
        Test-Path (Join-Path $script:LogDir "$($script:Today).jsonl") | Should -BeTrue
    }

    It 'nutzt log_retention_days (<Value>)' -ForEach @(
        @{ Value = '3'; Gone = $true },
        @{ Value = '30'; Gone = $false },
        @{ Value = 'abc'; Gone = $true },
        @{ Value = '0'; Gone = $true },
        @{ Value = '-5'; Gone = $true },
        @{ Value = ''; Gone = $true }
    ) {
        New-AgedFile (Join-Path $script:LogDir '2020-02-01.jsonl') 20
        New-AgedFile (Join-Path $script:LogDir '2020-02-02.jsonl') 0
        Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $script:Data; CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS = $Value } | Out-Null
        Test-Path (Join-Path $script:LogDir '2020-02-01.jsonl') | Should -Be (-not $Gone)
        Test-Path (Join-Path $script:LogDir '2020-02-02.jsonl') | Should -BeTrue
    }

    It 'loescht bei unset oder leerem CLAUDE_PLUGIN_DATA nichts, auch nicht im Arbeitsordner' {
        $work = New-TempDir
        try {
            $wl = Join-Path $work 'logs'
            $null = New-Item -ItemType Directory $wl
            New-AgedFile (Join-Path $wl 'alt.jsonl') 400
            foreach ($e in @(@{ CLAUDE_PLUGIN_ROOT = $work }, @{ CLAUDE_PLUGIN_ROOT = $work; CLAUDE_PLUGIN_DATA = '' })) {
                Push-Location $work
                try {
                    $r = Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } $e
                    $r.ExitCode | Should -Be 0
                } finally { Pop-Location }
                Test-Path (Join-Path $wl 'alt.jsonl') | Should -BeTrue
            }
        } finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'cleanup-logs.ps1 loescht ohne CLAUDE_PLUGIN_DATA nichts und meldet das' {
        New-AgedFile (Join-Path $script:LogDir 'a.jsonl') 400
        $saved = $env:CLAUDE_PLUGIN_DATA
        $env:CLAUDE_PLUGIN_DATA = $null
        try {
            $out = pwsh -NoProfile -NonInteractive -File (Join-Path $script:PluginDir 'tools' 'cleanup-logs.ps1') -RetentionDays 1
        } finally { $env:CLAUDE_PLUGIN_DATA = $saved }
        Test-Path (Join-Path $script:LogDir 'a.jsonl') | Should -BeTrue
        ($out -join ' ') | Should -Match 'CLAUDE_PLUGIN_DATA'
    }

    It 'bricht bei nicht lesbarem Logordner nicht mit Fehler ab' {
        $blocker = Join-Path $script:Data 'blocker'
        Set-Content $blocker 'x'
        $r = Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $blocker }
        $r.ExitCode | Should -Be 0
    }
}

Describe 'Guard-Blockaden von releaseflow-guardrail und lint-guard' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
        $script:Env = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data }
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    It 'lint-guard notiert Block mit festem Regelnamen, ohne Inhalt und Pfad' {
        $r = Invoke-HookScript 'crossplatform-lint-guard.ps1' @{ tool_name = 'Write'; session_id = 's7'; tool_input = @{ file_path = 'pfad-geheim.ps1'; content = "$($script:Wh) inhalt-geheim" } } $script:Env
        ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
        $l = @(Get-LogLines $script:Data)
        $l[0].event | Should -Be 'lint_guard_block'
        $l[0].pattern_name | Should -Be $script:Wh
        $l[0].session_id | Should -Be 's7'
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw
        $raw | Should -Not -Match 'inhalt-geheim'
        $raw | Should -Not -Match 'pfad-geheim'
    }

    It 'releaseflow-guardrail notiert Block mit Checknamen, ohne Befehlstext' {
        $repo = New-TempDir
        try {
            Set-Content (Join-Path $repo '.releaseflow') ''
            git -C $repo init -q -b feature/x 2>$null
            $r = Invoke-HookScript 'releaseflow-guardrail.ps1' @{ tool_name = 'Bash'; session_id = 's6'; cwd = $repo; tool_input = @{ command = 'gh pr create --base master --title zweig-xyz' } } $script:Env
            ($r.Output | ConvertFrom-Json).decision | Should -Be 'block'
            $l = @(Get-LogLines $script:Data)
            $l[0].event | Should -Be 'releaseflow_guardrail_block'
            $l[0].pattern_name | Should -Match 'gh pr create'
            $l[0].PSObject.Properties.Name | Should -Not -Contain 'command'
            (Get-ChildItem (Join-Path $script:Data 'logs') | Get-Content -Raw) | Should -Not -Match 'zweig-xyz'
        } finally { Remove-Item $repo -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Aufraeumen bleibt im eigenen Logordner' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Work = New-TempDir
    }
    AfterEach { Remove-Item $script:Root, $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

    It 'loescht bei relativem CLAUDE_PLUGIN_DATA (<Value>) nichts' -ForEach @(@{ Value = '.' }, @{ Value = 'rel' }, @{ Value = './x' }) {
        $wl = Join-Path $script:Work 'logs'
        $null = New-Item -ItemType Directory $wl -Force
        New-AgedFile (Join-Path $wl 'alt.jsonl') 400
        $nested = Join-Path $script:Work 'rel' 'logs'
        $null = New-Item -ItemType Directory $nested -Force
        New-AgedFile (Join-Path $nested 'alt.jsonl') 400
        $blockCmd = 'git reset ' + '--hard'
        Push-Location $script:Work
        try {
            Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $Value } | Out-Null
            Invoke-HookScript 'destructive-command-guard.ps1' @{ tool_name = 'Bash'; session_id = 's'; tool_input = @{ command = $blockCmd } } @{ CLAUDE_PLUGIN_DATA = $Value } | Out-Null
        } finally { Pop-Location }
        Test-Path (Join-Path $wl 'alt.jsonl') | Should -BeTrue
        Test-Path (Join-Path $nested 'alt.jsonl') | Should -BeTrue
        @(Get-ChildItem $script:Work -Recurse -File).Count | Should -Be 2
    }

    It 'folgt keinem Link als logs-Ordner' {
        $target = Join-Path $script:Work 'ziel'
        $null = New-Item -ItemType Directory $target
        New-AgedFile (Join-Path $target 'alt.jsonl') 400
        $link = Join-Path $script:Root 'logs'
        $type = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        New-Item -ItemType $type -Path $link -Target $target | Out-Null
        $r = Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $script:Root }
        $r.ExitCode | Should -Be 0
        Test-Path (Join-Path $target 'alt.jsonl') | Should -BeTrue
        # Link selbst entfernen, ohne das Ziel anzufassen
        (Get-Item $link -Force).Delete()
    }
}

Describe 'Aufbewahrung ueber dem Maximum' {
    BeforeEach {
        $script:Data = New-TempDir
        $script:LogDir = Join-Path $script:Data 'logs'
        $null = New-Item -ItemType Directory $script:LogDir
    }
    AfterEach { Remove-Item $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    It 'kuerzt <Value> auf das Maximum statt auf 14 zurueckzufallen' -ForEach @(@{ Value = '1000' }, @{ Value = '99999999999' }) {
        New-AgedFile (Join-Path $script:LogDir '2020-03-01.jsonl') 100
        New-AgedFile (Join-Path $script:LogDir '2020-03-02.jsonl') 400
        Invoke-HookScript 'session_start.ps1' @{ session_id = 's' } @{ CLAUDE_PLUGIN_DATA = $script:Data; CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS = $Value } | Out-Null
        Test-Path (Join-Path $script:LogDir '2020-03-01.jsonl') | Should -BeTrue
        Test-Path (Join-Path $script:LogDir '2020-03-02.jsonl') | Should -BeFalse
    }
    It 'Manifest nutzt dasselbe Maximum' {
        $m = Get-Content (Join-Path $script:PluginDir '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json
        $m.userConfig.log_retention_days.max | Should -Be 365
    }
}

Describe 'Schwaerzung von Geheimnissen im Werkzeug-Protokoll' {
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
        $script:Env = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data; CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true' }
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    It 'pre protokolliert kein Geheimnis im Klartext' {
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = "echo $($script:Secret)" } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match 'BBBB'
        $raw | Should -Match 'REDACTED'
    }
    It 'schwaerzt vor dem Kuerzen (Geheimnis ueber der 200-Zeichen-Grenze)' {
        $cmd = ('x' * 170) + " $($script:Secret)"
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = $cmd } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match 'ghp_'
        $raw | Should -Not -Match 'BBBB'
    }
    It 'post schwaerzt den Fehlertext' {
        Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'x' }; tool_response = @{ is_error = $true; error = "auth failed $($script:Secret)" } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match 'BBBB'
        $raw | Should -Match 'auth failed'
    }
    It 'Manifest-Beschreibung weist auf Eingabe-Auszuege hin' {
        $m = Get-Content (Join-Path $script:PluginDir '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json
        $m.userConfig.tool_logging.description | Should -Match 'Auszüge|Auszuege'
    }
}

Describe 'Schreibkonflikte' {
    It 'wiederholt kurz, damit ein Ereignis bei kurzer Sperre nicht verloren geht' {
        $dir = New-TempDir
        try {
            $script = @'
param([string]$Helpers, [string]$File)
. $Helpers
$fs = [System.IO.File]::Open($File, 'OpenOrCreate', 'Write', 'None')
$null = Start-ThreadJob -ScriptBlock { param($s) Start-Sleep -Milliseconds 40; $s.Dispose() } -ArgumentList $fs
Write-HookLogEntry -LogFile $File -Entry ([ordered]@{ event = 'konflikt' })
'@
            $sp = Join-Path $dir 'lock.ps1'
            Set-Content $sp $script
            $f = Join-Path $dir 'x.jsonl'
            pwsh -NoProfile -NonInteractive -File $sp (Join-Path $script:HooksDir 'HookHelpers.ps1') $f 2>$null | Out-Null
            Start-Sleep -Milliseconds 100
            (Get-Content $f -Raw) | Should -Match 'konflikt'
        } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Schwaerzung: Schluesselbloecke, JSON-Escapes und verschachtelte Werte' {
    BeforeAll {
        function script:New-Dummy([int]$Len, [string]$Alphabet = 'QRSTUVWXYZ') {
            -join (1..$Len | ForEach-Object { $Alphabet[(Get-Random -Maximum $Alphabet.Length)] })
        }
        function script:Invoke-Hide([string]$Text) {
            $dir = New-TempDir
            try {
                Set-Content (Join-Path $dir 'in.txt') $Text -NoNewline
                Set-Content (Join-Path $dir 'run.ps1') @'
param([string]$Helpers, [string]$In)
. $Helpers
Hide-SecretText -Text (Get-Content $In -Raw)
'@
                (pwsh -NoProfile -NonInteractive -File (Join-Path $dir 'run.ps1') (Join-Path $script:HooksDir 'HookHelpers.ps1') (Join-Path $dir 'in.txt') 2>$null) -join "`n"
            } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
        }
        $script:Begin = '-----BEGIN RSA ' + 'PRIVATE KEY-----'
        $script:End = '-----END RSA ' + 'PRIVATE KEY-----'
    }
    BeforeEach {
        $script:Root = New-TempDir
        $script:Data = New-TempDir
        $script:Env = @{ CLAUDE_PLUGIN_ROOT = $script:Root; CLAUDE_PLUGIN_DATA = $script:Data; CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true' }
    }
    AfterEach { Remove-Item $script:Root, $script:Data -Recurse -Force -ErrorAction SilentlyContinue }

    It 'Hide-SecretText entfernt den Schluesselkoerper (echte Zeilenumbrueche)' {
        $body = New-Dummy 60
        $out = Invoke-Hide "vorher`n$($script:Begin)`n$body`n$($script:End)`nnachher"
        $out | Should -Not -Match $body
        $out | Should -Match 'vorher'
        $out | Should -Match 'nachher'
    }
    It 'Hide-SecretText entfernt den Schluesselkoerper (JSON-escaped \n)' {
        $body = New-Dummy 60
        $out = Invoke-Hide ('vorher\n' + $script:Begin + '\n' + $body + '\n' + $script:End + '\nnachher')
        $out | Should -Not -Match $body
        $out | Should -Match 'nachher'
    }
    It 'Hide-SecretText entfernt mehrere Schluessel und Koerper ohne END bis zum Textende' {
        $b1 = New-Dummy 50; $b2 = New-Dummy 50; $b3 = New-Dummy 50
        $out = Invoke-Hide "$($script:Begin)`n$b1`n$($script:End)`nmitte`n$($script:Begin)`n$b2`n$($script:End)"
        $out | Should -Not -Match $b1
        $out | Should -Not -Match $b2
        $out | Should -Match 'mitte'
        $out3 = Invoke-Hide "anfang`n$($script:Begin)`n$b3"
        $out3 | Should -Not -Match $b3
        $out3 | Should -Match 'anfang'
    }
    It 'pre schwaerzt AWS-Schluessel in Anfuehrungszeichen (Befehl)' {
        $secret = New-Dummy 40
        $cmd = 'export AWS_KEY="' + $secret + '"'
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = $cmd } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match $secret
        $raw | Should -Match 'REDACTED'
    }
    It 'pre schwaerzt verschachtelte Werte (Hashtable in Array in Hashtable)' {
        $secret = New-Dummy 40
        $body = New-Dummy 60
        $nested = @{ edits = @( @{ new_string = 'AWS_KEY="' + $secret + '"' }, @{ new_string = "$($script:Begin)`n$body`n$($script:End)" } ) }
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Edit'; session_id = 's1'; tool_input = $nested } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match $secret
        $raw | Should -Not -Match $body
    }
    It 'post schwaerzt Fehlertext (Schluesselkoerper, AWS in Anfuehrungszeichen) und kuerzt ihn' {
        $secret = New-Dummy 40
        $body = New-Dummy 60
        $err = "fehler AWS_KEY=`"$secret`" $($script:Begin)`n$body`n$($script:End) " + ('e' * 400)
        Invoke-HookScript 'post_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = @{ command = 'x' }; tool_response = @{ is_error = $true; error = $err } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match $secret
        $raw | Should -Not -Match $body
        $entry = (Get-LogLines $script:Data) | Where-Object { $_.event -eq 'post_tool_use_failure' }
        $entry.error.Length | Should -BeLessOrEqual 203
    }
    It 'schwaerzt Hexfolgen nach derselben Regel wie der Scanner (#278): <Tool>, <Cmd>' -TestCases @(
        @{ Tool = 'Bash'; Cmd = 'git show {0}'; Redact = $false }
        @{ Tool = 'PowerShell'; Cmd = 'git show {0}'; Redact = $false }
        @{ Tool = 'Bash'; Cmd = 'BASE_SHA={0}'; Redact = $false }
        @{ Tool = 'Bash'; Cmd = 'echo {0}'; Redact = $true }
        @{ Tool = 'Bash'; Cmd = 'git commit -m "token={0}"'; Redact = $true }
        @{ Tool = 'Bash'; Cmd = 'echo {0}a1'; Redact = $true }
        @{ Tool = 'Write'; Cmd = 'git show {0}'; Redact = $true }
    ) {
        $sha = 'a1' * 20
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = $Tool; session_id = 's1'; tool_input = @{ command = ($Cmd -f $sha) } } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        if ($Redact) { $raw | Should -Not -Match 'a1a1'; $raw | Should -Match 'REDACTED:Generic Hex Token' } else { $raw | Should -Match $sha }
    }
    It 'schwaerzt AWS-Zugangsdaten ohne Anfuehrungszeichen' {
        $secret = 'Qz/+' * 10
        Invoke-Hide "aws_secret_access_key = $secret" | Should -Be 'aws_[REDACTED:AWS Secret Key]'
        Invoke-Hide "irgendein_wert = $secret" | Should -Be "irgendein_wert = $secret"
    }
    It 'schwaerzt Schluesselnamen, Werte unter einem Schluesselwort und Eintraege namens Keys: <Name>' -TestCases @(
        @{ Name = 'Keys'; Build = { @{ Keys = $script:Secret; b = 'wert1' } } }
        @{ Name = 'token'; Build = { @{ token = 'a1' * 20; b = 'wert1' } } }
        @{ Name = 'lange Zahl'; Build = { @{ zahl = [System.Numerics.BigInteger]::Parse('12345678' * 5); b = 'wert1' } } }
        @{ Name = 'zwei gleiche Namen nach der Schwaerzung'; Build = { [ordered]@{ $script:Secret = 'wert1'; $script:Secret.Replace('B', 'C') = 'wert2' } } }
    ) {
        Invoke-HookScript 'pre_tool_call.ps1' @{ tool_name = 'Bash'; session_id = 's1'; tool_input = (& $Build) } $script:Env | Out-Null
        $raw = Get-ChildItem (Join-Path $script:Data 'logs') -Filter '*.jsonl' | Get-Content -Raw
        $raw | Should -Not -Match 'BBBB|CCCC|a1a1|1234567812'
        $raw | Should -Match 'REDACTED'
        $raw | Should -Match 'wert1'
        if ($Name -like 'zwei*') { $raw | Should -Match 'wert2' }
    }
    It 'Format-InputPreview veraendert die Eingabedaten nicht' {
        $dir = New-TempDir
        try {
            Set-Content (Join-Path $dir 'run.ps1') @'
param([string]$Helpers)
. $Helpers
$d = @{ tool_input = @{ command = 'AWS_KEY="' + ('Q' * 40) + '"' } }
$null = Format-InputPreview -HookData $d
$d['tool_input']['command']
'@
            $out = (pwsh -NoProfile -NonInteractive -File (Join-Path $dir 'run.ps1') (Join-Path $script:HooksDir 'HookHelpers.ps1') 2>$null) -join ''
            $out | Should -Match ('Q' * 40)
        } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
