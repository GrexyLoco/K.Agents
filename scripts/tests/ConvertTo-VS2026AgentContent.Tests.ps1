#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

Describe 'ConvertTo-VS2026AgentContent' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
        $script:AgentsSource = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'agents'
    }

    It 'entfernt die Claude-Code-Namen und behaelt die gleich lautenden Copilot-Namen' {
        $content = "---`nname: X`ntools: ['search', 'read', 'edit', 'execute', 'web', 'Read', 'Grep', 'Glob', 'Edit', 'Write', 'Bash', 'PowerShell', 'WebFetch', 'WebSearch']`n---`n# Body`n"
        ConvertTo-VS2026AgentContent -Content $content |
            Should -BeExactly "---`nname: X`ntools: ['search', 'read', 'edit', 'execute', 'web']`n---`n# Body`n"
    }

    It 'entfernt MCP-Werkzeuge in Claude-Code-Schreibweise (#308)' {
        ConvertTo-VS2026AgentContent -Content "---`nname: X`ntools: ['read', 'Read', 'mcp__plugin_kagents_microsoftdocs__microsoft_docs_search', 'mcp__microsoftdocs__microsoft_docs_fetch']`n---`n" |
            Should -BeExactly "---`nname: X`ntools: ['read']`n---`n"
    }

    It 'entfernt die Modellzeile nur aus dem Kopf (Zeilenende <Name>)' -ForEach @(
        @{ Name = 'LF'; Nl = "`n" }
        @{ Name = 'CRLF'; Nl = "`r`n" }
    ) {
        $content = @('---', 'name: X', "tools: ['read', 'Read']", 'model: sonnet', '---', 'model: im Text', '') -join $Nl
        $expected = @('---', 'name: X', "tools: ['read']", '---', 'model: im Text', '') -join $Nl
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $expected
    }

    It 'entfernt bei einer Modellliste auch die Folgezeilen' {
        $content = "---`nname: X`nmodel:`n  - local-coder`n  - sonnet`ntools: ['read', 'Read']`n---`n- Liste im Text`n"
        ConvertTo-VS2026AgentContent -Content $content |
            Should -BeExactly "---`nname: X`ntools: ['read']`n---`n- Liste im Text`n"
    }

    It 'laesst eine Modellzeile im Text stehen, wenn der Kopf keine hat' {
        $content = "---`nname: X`n---`nmodel: im Text`n"
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $content
    }

    It 'laesst in echten Agents nur Copilot-Namen und kein Modell uebrig' {
        $files = @(Get-ChildItem -LiteralPath $script:AgentsSource -Filter '*.agent.md' -File)
        $files.Count | Should -BeGreaterThan 0
        foreach ($file in $files) {
            $head = ((ConvertTo-VS2026AgentContent -Content (Get-Content -LiteralPath $file.FullName -Raw)) -split '(?m)^---\r?$')[1]
            $head | Should -MatchExactly "(?m)^tools: \['(search|read|edit|execute|web|agent)'(, '(search|read|edit|execute|web|agent)')*\]" -Because $file.Name
            $head | Should -Not -Match '(?m)^model:' -Because $file.Name
        }
    }
}

Describe 'ConvertTo-VS2026PluginRootContent und Get-VS2026PluginRoot (#363)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
    }

    It 'ersetzt jeden Platzhalter und entfernt den Erklaersatz samt Leerzeile (LF und CRLF)' -ForEach @(
        @{ Nl = "`n" }
        @{ Nl = "`r`n" }
    ) {
        $sentence = '`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.'
        $content = @('# Titel', '', $sentence, '', '& "${CLAUDE_PLUGIN_ROOT}/tools/a.ps1"', '& "${CLAUDE_PLUGIN_ROOT}/tools/b.ps1"', '') -join $Nl
        $expected = @('# Titel', '', '& "C:/x/kagents/tools/a.ps1"', '& "C:/x/kagents/tools/b.ps1"', '') -join $Nl
        ConvertTo-VS2026PluginRootContent -Content $content -PluginRoot 'C:/x/kagents' | Should -BeExactly $expected
    }

    It 'entfernt den Erklaersatz auch als letzte Zeile ohne Zeilenumbruch (LF und CRLF)' -ForEach @(
        @{ Nl = "`n" }
        @{ Nl = "`r`n" }
    ) {
        $sentence = '`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.'
        $content = "# Titel$Nl$Nl$sentence"
        $result = ConvertTo-VS2026PluginRootContent -Content $content -PluginRoot 'C:/x/kagents'
        $result | Should -Not -Match 'setzt Claude Code beim Laden des Skills ein'
        $result | Should -BeExactly "# Titel$Nl$Nl"
    }

    It 'Copy-VS2026Skill ersetzt den Platzhalter auch in Punkt-Dateien' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-dot-$(New-Guid)"
        try {
            $src = Join-Path $tmp 'quelle'
            New-Item -ItemType Directory -Path $src -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $src '.versteckt.md') -Value 'Pfad ${CLAUDE_PLUGIN_ROOT}/tools/a.ps1' -NoNewline
            $dst = Join-Path $tmp 'ziel'
            Copy-VS2026Skill -Source $src -Destination $dst -PluginRoot 'C:/x/kagents'
            Get-Content -LiteralPath (Join-Path $dst '.versteckt.md') -Raw | Should -BeExactly 'Pfad C:/x/kagents/tools/a.ps1'
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    It 'laesst Text ohne Platzhalter unveraendert' {
        ConvertTo-VS2026PluginRootContent -Content "Nur Text`n" -PluginRoot 'C:/x' | Should -BeExactly "Nur Text`n"
    }

    It 'ConvertTo-VS2026AgentContent ersetzt den Platzhalter nur mit -PluginRoot' {
        $content = "---`nname: X`n---`nPfad `${CLAUDE_PLUGIN_ROOT}/tools/y.ps1`n"
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $content
        ConvertTo-VS2026AgentContent -Content $content -PluginRoot 'D:/k' |
            Should -BeExactly "---`nname: X`n---`nPfad D:/k/tools/y.ps1`n"
    }

    It 'Get-VS2026PluginRoot liefert den Elternordner mit Schraegstrichen' {
        # Pfade unter dem Temp-Ordner: kein Laufwerksbuchstabe, laeuft auf Windows und Linux
        $base = Join-Path ([System.IO.Path]::GetTempPath()) 'a'
        $expected = (Join-Path $base 'kagents') -replace '\\', '/'
        Get-VS2026PluginRoot -ToolsPath (Join-Path $base 'kagents' 'tools') | Should -Be $expected
        Get-VS2026PluginRoot -ToolsPath ((Join-Path $base 'kagents' 'tools') + [System.IO.Path]::DirectorySeparatorChar) | Should -Be $expected
    }

    It 'Get-VS2026PluginRoot weist Pfade ohne Ordnernamen tools ab' {
        { Get-VS2026PluginRoot -ToolsPath (Join-Path ([System.IO.Path]::GetTempPath()) 'a' 'werkzeuge') } | Should -Throw
    }
}
