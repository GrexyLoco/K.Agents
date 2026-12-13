#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeDiscovery {
    $script:BlockCases = @(); $script:AllowCases = @()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SecretPattern.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -in '[block]', '[allow]') { $section = $line; continue }
        if ($section -eq '[block]') { $script:BlockCases += @{ Cmd = $line } } else { $script:AllowCases += @{ Cmd = $line } }
    }
}

BeforeAll {
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $env:CLAUDE_PLUGIN_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-test-$(New-Guid)"
    $env:CLAUDE_PLUGIN_DATA = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-data-$(New-Guid)"
    $script:GuardPath = Join-Path $PSScriptRoot '..' 'secret-scanner.ps1'
    Remove-Item Env:KAGENTS_SECRET_BYPASS -ErrorAction SilentlyContinue

    function script:Invoke-Guard([hashtable]$HookData) {
        ($HookData | ConvertTo-Json -Compress -Depth 10) |
            pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null
    }

    . (Join-Path (Split-Path $script:GuardPath) 'HookHelpers.ps1')

    function script:New-Hex([int]$Length) { ('a1' * $Length).Substring(0, $Length) }

    # Ersetzt die Platzhalter aus SecretPattern.cases.txt
    function script:Expand-Case([string]$Text) {
        $Text = [regex]::Replace($Text, '<H(\d+)>', { param($m) New-Hex ([int]$m.Groups[1].Value) })
        $Text.Replace('<B40>', 'Qz/+' * 10).Replace('<GHP>', 'ghp_' + ('A' * 36)).Replace('<NL>', "`n")
    }

    # Pattern per Laufzeit-Verkettung — nie als Literal im Quellcode
    $script:FakeGhPat     = 'ghp_' + ('A' * 36)
    $script:FakeOpenAiKey = 'sk-' + ('a' * 48)
}

AfterAll {
    Remove-Item $env:CLAUDE_PLUGIN_ROOT, $env:CLAUDE_PLUGIN_DATA -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
}

Describe 'secret-scanner' {
    Context 'GitHub PAT erkannt' {
        It 'blockiert GitHub PAT im Bash-Kommando' {
            $output = Invoke-Guard @{
                tool_name  = 'Bash'
                session_id = 'test'
                tool_input = @{ command = "echo $($script:FakeGhPat)" }
            }
            $result = $output | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'GitHub PAT'
        }
    }
    Context 'OpenAI Key erkannt' {
        It 'blockiert OpenAI Key im Write-Content' {
            $output = Invoke-Guard @{
                tool_name  = 'Write'
                session_id = 'test'
                tool_input = @{ file_path = 'config.txt'; content = "KEY=$($script:FakeOpenAiKey)" }
            }
            $result = $output | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'OpenAI'
        }
    }
    Context 'Harmloser Input' {
        It 'laesst normales Bash-Kommando durch' {
            Invoke-Guard @{ tool_name = 'Bash'; session_id = 'test'
                tool_input = @{ command = 'git status' } } | Should -BeNullOrEmpty
        }
    }
    Context 'Break-Glass' {
        It 'laesst PAT durch wenn KAGENTS_SECRET_BYPASS=1' {
            $env:KAGENTS_SECRET_BYPASS = '1'
            try {
                Invoke-Guard @{ tool_name = 'Bash'; session_id = 'test'
                    tool_input = @{ command = "echo $($script:FakeGhPat)" } } | Should -BeNullOrEmpty
            } finally {
                Remove-Item Env:KAGENTS_SECRET_BYPASS -ErrorAction SilentlyContinue
            }
        }
    }
    Context 'Commit-Nummern (#278)' {
        It 'laesst im Werkzeug <Tool> durch: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                @{ Tool = $tool; Cmd = 'git show <H40>' }
                @{ Tool = $tool; Cmd = 'gh api repos/o/r/compare/<H40>...<H40>' }
            }
        ) {
            Invoke-Guard @{ tool_name = $Tool; session_id = 'test'; tool_input = @{ command = (Expand-Case $Cmd) } } | Should -BeNullOrEmpty
        }
        It 'blockiert im Werkzeug <Tool>, ohne den Wert zu nennen: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                @{ Tool = $tool; Cmd = 'token=<H40>' }
                @{ Tool = $tool; Cmd = 'tool --token <H40>' }
                @{ Tool = $tool; Cmd = 'curl -H "Authorization: Bearer <H40>" https://host' }
            }
        ) {
            $output = (Invoke-Guard @{ tool_name = $Tool; session_id = 'test'; tool_input = @{ command = (Expand-Case $Cmd) } }) -join ''
            ($output | ConvertFrom-Json).decision | Should -Be 'block'
            $output | Should -Match 'Generic Hex Token'
            $output | Should -Not -Match 'a1a1'
        }
        It 'prueft Werte vor der JSON-Umwandlung (AWS-Schluessel in doppelten Anfuehrungszeichen)' {
            $output = Invoke-Guard @{ tool_name = 'Write'; session_id = 'test'; tool_input = @{ content = (Expand-Case 'AWS_KEY="<B40>"') } }
            $output | Should -Not -BeNullOrEmpty
            ($output | ConvertFrom-Json).reason | Should -Match 'AWS Secret Key'
        }
        It 'liefert auch bei sehr tiefer Verschachtelung nur gueltiges JSON' {
            $json = '{"tool_name":"Write","session_id":"test","tool_input":' + ('{"a":' * 120) + '"' + $script:FakeGhPat + '"' + ('}' * 120) + '}'
            $output = ($json | pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null) -join "`n"
            ($output | ConvertFrom-Json).decision | Should -Be 'block'
        }
    }
}

Describe 'Find-SecretPattern' {
    It 'laesst durch: <Cmd>' -ForEach $script:AllowCases {
        foreach ($tool in 'Bash', 'PowerShell') {
            Find-SecretPattern -ToolName $tool -ToolInput @{ command = (Expand-Case $Cmd) } | Should -BeNullOrEmpty -Because $tool
        }
    }
    It 'erkennt: <Cmd>' -ForEach $script:BlockCases {
        foreach ($tool in 'Bash', 'PowerShell') {
            Find-SecretPattern -ToolName $tool -ToolInput @{ command = (Expand-Case $Cmd) } | Should -Not -BeNullOrEmpty -Because $tool
        }
    }
    It 'prueft die Hex-Regel nur in Shell-Werkzeugen' {
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = "token=$(New-Hex 40) $(New-Hex 50)" } | Should -BeNullOrEmpty
    }
    It 'findet Geheimnisse an jeder Stelle der Eingabe: <Name>' -TestCases @(
        @{ Name = 'verschachtelt'; Build = { @{ edits = @(@{ x = 1 }, @{ new_string = Expand-Case 'AWS_KEY="<B40>"' }) } } }
        @{ Name = 'Array'; Build = { @{ list = @('a', (Expand-Case '<GHP>')) } } }
        @{ Name = 'Schluesselname'; Build = { @{ (Expand-Case '<GHP>') = 1 } } }
        @{ Name = 'Schluesselname vor Objekt'; Build = { @{ (Expand-Case '<GHP>') = @{ a = 'b' } } } }
        @{ Name = 'Schluessel und Wert'; Build = { @{ env = @{ aws_key = Expand-Case '<B40>' } } } }
        @{ Name = 'Hex mit Schluessel'; Build = { @{ env = @{ token = New-Hex 40 } } } }
        @{ Name = 'Hex in Array mit Schluessel'; Build = { @{ tokens = @((New-Hex 40)) } } }
        @{ Name = 'Hex in Argumentliste'; Build = { @{ args = @('--token', (New-Hex 40)) } } }
        @{ Name = 'Eintrag namens Keys'; Build = { @{ Keys = 'x'; Count = 'y'; Values = Expand-Case '<GHP>' } } }
        @{ Name = 'Text als Eingabe'; Build = { Expand-Case 'echo <GHP>' } }
    ) {
        Find-SecretPattern -ToolName 'Bash' -ToolInput (& $Build) | Should -Not -BeNullOrEmpty
    }
    It 'haelt JSON-Maskierungen vor einer Commit-Nummer nicht fuer Hexzeichen' {
        foreach ($c in 8, 12, 27) {
            Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = "echo '$([char]$c)$(New-Hex 40)'" } | Should -BeNullOrEmpty
        }
    }
    It 'vertraegt leere Eingaben' {
        Find-SecretPattern -ToolName 'Bash' -ToolInput $null | Should -BeNullOrEmpty
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{} | Should -BeNullOrEmpty
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = ''; x = $null; y = @() } | Should -BeNullOrEmpty
    }
    It 'erkennt ein JWT auch hinter wiederholtem eyJ' {
        $part = 'ey' + 'J' + ('a' * 12)
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = "$part.$part" } | Should -Be 'JWT'
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = "x$('ey' + 'J')$part.$part" } | Should -Be 'JWT'
    }
    It 'bleibt bei 2 MB schnell: <Name>' -TestCases @(
        @{ Name = 'wiederholtes eyJ'; Unit = 'ey' + 'J' }
        @{ Name = 'Punkt und eyJ'; Unit = '.ey' + 'J' }
        @{ Name = 'Commit-Nummern'; Unit = 'git show <H40> ' }
        @{ Name = 'Leerraum vor Hex'; Unit = 'token' + (' ' * 45) + '<H40>g' }
        @{ Name = 'Schluesselwoerter vor Hex'; Unit = '-token-key-auth-token-key-auth-token-key-auth <H40>g ' }
    ) {
        $unit = Expand-Case $Unit
        $text = $unit * [int](2MB / $unit.Length)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $null = Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = $text }
        $null = Hide-SecretText -Text $text
        $sw.Stop()
        Write-Information "${Name}: $($sw.ElapsedMilliseconds) ms" -InformationAction Continue
        # Das alte JWT-Muster brauchte hier ueber eine Minute
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 20
    }
}
