#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Das Plugin liefert nur den Microsoft-Learn-MCP mit (#284). Den GitHub-MCP richtet
# jeder selbst ein; die Doku beschreibt wie. Die Texte duerfen ihn nicht mehr als
# mitgeliefert ausgeben.

BeforeDiscovery {
    $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:DocFiles = foreach ($rel in 'README.md', 'INSTALLATION.md', 'plugins/kagents/README.md', 'plugins/kagents/templates/copilot-instructions.md') {
        @{ Name = $rel; Path = Join-Path $root $rel }
    }
}

BeforeAll {
    $script:Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}

Describe 'MCP-Server des Plugins (#284)' {

    It '.mcp.json enthaelt genau einen Server namens microsoftdocs' {
        $json = Get-Content -LiteralPath (Join-Path $script:Root 'plugins' 'kagents' '.mcp.json') -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        @($json['mcpServers'].Keys) | Should -BeExactly @('microsoftdocs')
    }

    It '<Name> behauptet keine zwei MCP-Server' -ForEach $script:DocFiles {
        $text = Get-Content -LiteralPath $Path -Raw -Encoding utf8
        $text | Should -Not -Match '(?i)(?<![\d.])(2|zwei)\s+MCP-Server'
        $text | Should -Not -Match '(?i)MCP-Server\s+\(2\)'
    }

    It '<Name> nennt keinen mitgelieferten GitHub-MCP' -ForEach $script:DocFiles {
        $text = Get-Content -LiteralPath $Path -Raw -Encoding utf8
        $text | Should -Not -Match '(?m)^\|\s*\*\*GitHub\*\*\s*\|'
        $text | Should -Not -Match 'Microsoft Learn,\s*GitHub'
    }

    It 'der Planning Agent hat Ausfuehrungswerkzeuge, aber keine Schreibwerkzeuge' {
        $head = (Get-Content -LiteralPath (Join-Path $script:Root 'plugins' 'kagents' 'agents' 'planning.agent.md') -Raw -Encoding utf8)
        $line = ($head -split '\r?\n' | Where-Object { $_ -match '^tools:' } | Select-Object -First 1)
        $line | Should -Match "'execute'"
        $line | Should -Match "'Bash'"
        $line | Should -Match "'PowerShell'"
        $line | Should -Not -Match "'(edit|Edit|Write)'"
    }

    It 'der Planning Agent nutzt keinen GitHub-MCP mehr' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'plugins' 'kagents' 'agents' 'planning.agent.md') -Raw -Encoding utf8
        $text | Should -Not -Match 'GitHub MCP'
    }
}
