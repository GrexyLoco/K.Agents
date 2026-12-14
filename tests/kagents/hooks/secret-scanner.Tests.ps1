#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeDiscovery {
    $script:BlockCases = @(); $script:AllowCases = @()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SecretPattern.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -match '^\[(?:bash-|ps-)?(?:block|allow)\]$') { $section = $line.Trim('[', ']'); continue }
        $tools = if ($section.StartsWith('bash-')) { 'Bash' } elseif ($section.StartsWith('ps-')) { 'PowerShell' } else { 'Bash', 'PowerShell' }
        foreach ($tool in $tools) {
            if ($section.EndsWith('block')) { $script:BlockCases += @{ Cmd = $line; Tool = $tool } } else { $script:AllowCases += @{ Cmd = $line; Tool = $tool } }
        }
    }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $env:CLAUDE_PLUGIN_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-test-$(New-Guid)"
    $env:CLAUDE_PLUGIN_DATA = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-data-$(New-Guid)"
    $script:GuardPath = Join-Path $script:KAgentsPlugin 'hooks' 'secret-scanner.ps1'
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
        $Text.Replace('<B40>', 'Qz/+' * 10).Replace('<GHP>', 'ghp_' + ('A' * 36)).Replace('<NL>', "`n").
            Replace('<GHO>', 'gho_' + ('A' * 36)).Replace('<GHU>', 'ghu_' + ('A' * 36)).Replace('<GHR>', 'ghr_' + ('A' * 36)).
            Replace('<GHS>', 'ghs_' + ('A' * 36)).Replace('<GHSL>', 'ghs_' + ('Ab_-.9' * 87)).Replace('<GHSX>', 'ghs_' + ('x' * 8)).
            Replace('<GHSN>', 'ghs_' + 'installation_access_token_validator_service_name')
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
    Context 'GitHub Token erkannt' {
        It 'blockiert GitHub Token im Bash-Kommando' {
            $output = Invoke-Guard @{
                tool_name  = 'Bash'
                session_id = 'test'
                tool_input = @{ command = "echo $($script:FakeGhPat)" }
            }
            $result = $output | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'GitHub Token'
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
                @{ Tool = $tool; Cmd = 'echo <H40>' }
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
        It 'blockiert, wenn die Pruefung selbst scheitert' {
            $dir = Join-Path $env:CLAUDE_PLUGIN_DATA "hooks-$(New-Guid)"
            $null = New-Item -ItemType Directory -Path $dir -Force
            $hooks = Split-Path $script:GuardPath
            Copy-Item (Join-Path $hooks 'secret-scanner.ps1') $dir
            $helpers = Get-Content (Join-Path $hooks 'HookHelpers.ps1') -Raw
            Set-Content (Join-Path $dir 'HookHelpers.ps1') ($helpers + "`nfunction Get-SecretPatternMap { throw 'Testfehler' }")
            $output = '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | pwsh -NoProfile -NonInteractive -File (Join-Path $dir 'secret-scanner.ps1') 2>$null
            $LASTEXITCODE | Should -Be 0
            ($output | ConvertFrom-Json).decision | Should -Be 'block'
            $output | Should -Not -Match 'Testfehler'
        }
        It 'liefert auch bei sehr tiefer Verschachtelung nur gueltiges JSON' {
            $json = '{"tool_name":"Write","session_id":"test","tool_input":' + ('{"a":' * 120) + '"' + $script:FakeGhPat + '"' + ('}' * 120) + '}'
            $output = ($json | pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null) -join "`n"
            ($output | ConvertFrom-Json).decision | Should -Be 'block'
        }
    }
}

Describe 'Find-SecretPattern' {
    It 'laesst durch (<Tool>): <Cmd>' -ForEach $script:AllowCases {
        Find-SecretPattern -ToolName $Tool -ToolInput @{ command = (Expand-Case $Cmd) } | Should -BeNullOrEmpty
    }
    It 'erkennt (<Tool>): <Cmd>' -ForEach $script:BlockCases {
        Find-SecretPattern -ToolName $Tool -ToolInput @{ command = (Expand-Case $Cmd) } | Should -Not -BeNullOrEmpty
    }
    It 'zerlegt auch Befehle mit CRLF' {
        $cmd = (Expand-Case "git commit -F - <<'EOF'<NL>siehe <H40><NL>EOF<NL>").Replace("`n", "`r`n")
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = $cmd } | Should -BeNullOrEmpty
    }
    It 'blockiert, wenn der Zerleger scheitert oder der Befehl sehr lang ist' {
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = (Expand-Case 'git show <H40> $(') } | Should -Not -BeNullOrEmpty
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = (Expand-Case 'git show <H40> ') + ('x' * 100000) } | Should -Not -BeNullOrEmpty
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
        @{ Name = 'Hex ohne Bezug'; Build = { @{ description = New-Hex 40 } } }
        @{ Name = 'Hex als Schluesselname'; Build = { @{ (New-Hex 40) = 1 } } }
        @{ Name = 'lange Zahl'; Build = { @{ x = [System.Numerics.BigInteger]::Parse('12345678' * 5) } } }
        @{ Name = 'Text als Eingabe'; Build = { Expand-Case 'echo <GHP>' } }
    ) {
        Find-SecretPattern -ToolName 'Bash' -ToolInput (& $Build) | Should -Not -BeNullOrEmpty
    }
    It 'haelt JSON-Maskierungen vor einer Commit-Nummer nicht fuer Hexzeichen' {
        foreach ($c in 8, 12, 27) {
            Find-SecretPattern -ToolName 'Bash' -ToolInput @{ command = "git show '$([char]$c)$(New-Hex 40)'" } | Should -BeNullOrEmpty
        }
    }
    It 'wertet den Namen eines Eintrags als Kennung' {
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ sha = New-Hex 40 } | Should -BeNullOrEmpty
        Find-SecretPattern -ToolName 'Bash' -ToolInput @{ tokenSha = New-Hex 40 } | Should -Not -BeNullOrEmpty
    }
    It 'gibt die Musterliste nicht zum Aendern heraus' {
        { (Get-SecretPatternMap)['GitHub Token'] = [regex]'x' } | Should -Throw
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = Expand-Case '<GHP>' } | Should -Be 'GitHub Token'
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
    It 'schwaerzt das ganze GitHub-Token samt Rest: <Name>' -TestCases @(
        @{ Name = 'langes ghs_'; Token = 'ghs_' + ('Ab_-.9' * 87) }
        @{ Name = 'altes ghp_ mit Rest'; Token = 'ghp_' + ('A' * 36) + 'Rest_x.y-z' }
        @{ Name = 'gho_'; Token = 'gho_' + ('A' * 36) }
    ) {
        foreach ($tool in 'Bash', 'Write') {
            $clean = Hide-SecretText -Text "a $Token b" -ToolName $tool
            $clean | Should -Be 'a [REDACTED:GitHub Token] b'
        }
    }
    It 'blockiert GitHub-Token ohne linke Wortgrenze (<Tool>): <Pre><Tok>' -TestCases @(
        foreach ($tool in 'Write', 'Bash') {
            foreach ($tok in '<GHP>', '<GHO>', '<GHS>', '<GHSL>') {
                foreach ($pre in 'a%3D', 'a%20', 'Bearer%20', 'a\n', 'token_', 'x', '1', 'my') {
                    @{ Tool = $tool; Tok = $tok; Pre = $pre }
                }
            }
        }
    ) {
        Find-SecretPattern -ToolName $Tool -ToolInput @{ content = $Pre + (Expand-Case $Tok); command = $Pre + (Expand-Case $Tok) } | Should -Be 'GitHub Token'
        Find-SecretPattern -ToolName $Tool -ToolInput @{ content = "{`"a`":`"$Pre$(Expand-Case $Tok)`"}" } | Should -Be 'GitHub Token'
    }
    It 'laesst lange snake_case-Namen mit ghs_ durch' {
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = Expand-Case 'x <GHSN> y' } | Should -BeNullOrEmpty
        Find-SecretPattern -ToolName 'Write' -ToolInput @{ content = 'my' + (Expand-Case '<GHSN>') } | Should -BeNullOrEmpty
    }
    It 'bleibt linear: <Name>' -TestCases @(
        @{ Name = 'ghs_ ohne Ziffer und Grossbuchstaben'; Unit = 'ghs_' + ('a' * 40) + '-'; Small = 500000; Tool = 'Write' }
        @{ Name = 'wiederholtes ghs_'; Unit = 'ghs_-'; Small = 500000; Tool = 'Write' }
        @{ Name = 'ghs_ mit Punkt und Strich'; Unit = 'ghs_.a-'; Small = 500000; Tool = 'Write' }
        @{ Name = 'ghp_ mit Rest'; Unit = 'ghp_' + ('b' * 35) + ' '; Small = 500000; Tool = 'Write' }
        @{ Name = 'wiederholtes eyJ'; Unit = 'ey' + 'J'; Small = 500000; Tool = 'Write' }
        @{ Name = 'Punkt und eyJ'; Unit = '.ey' + 'J'; Small = 500000; Tool = 'Write' }
        @{ Name = 'Commit-Nummern mit Kennung'; Unit = 'sha=<H40> '; Small = 500000; Tool = 'Bash' }
        @{ Name = 'Leerraum vor Hex'; Unit = 'sha=' + (' ' * 39) + '<H40>g'; Small = 250000; Tool = 'Bash' }
        @{ Name = 'Schluesselwoerter vor Hex'; Unit = '-token-key-auth-token-key-auth-token-key-auth.sha1:<H40>g '; Small = 250000; Tool = 'Bash' }
        @{ Name = 'Befehle mit Commit-Nummer'; Unit = 'git show <H40>; '; Small = 24000; Tool = 'Bash' }
    ) {
        $unit = Expand-Case $Unit
        $measure = {
            param([int]$Size)
            $text = $unit * [int]($Size / $unit.Length)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Find-SecretPattern -ToolName $Tool -ToolInput @{ command = $text }
            $null = Hide-SecretText -Text $text -ToolName $Tool
            $sw.Elapsed.TotalMilliseconds
        }
        $null = & $measure $Small
        $one = & $measure $Small
        $four = & $measure ($Small * 4)
        Write-Information "${Name}: $([int]$one) ms, vierfache Menge $([int]$four) ms" -InformationAction Continue
        # Vierfache Menge: linear etwa 4, quadratisch etwa 16. Sehr kurze Zeiten schwanken, daher die Untergrenze.
        ($four / [math]::Max($one, 25)) | Should -BeLessThan 10
    }
}
