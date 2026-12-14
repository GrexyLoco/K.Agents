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
