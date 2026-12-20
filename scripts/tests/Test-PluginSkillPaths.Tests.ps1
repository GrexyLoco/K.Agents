#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Skills und Agents duerfen den Plugin-Pfad nur als ${CLAUDE_PLUGIN_ROOT} schreiben (#276):
# Claude Code ersetzt beim Laden nur diese Form; die Umgebungsvariable gibt es nicht.

BeforeDiscovery {
    $root  = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $plugin = Join-Path $root 'plugins' 'kagents'
    $script:Files = foreach ($dir in 'skills', 'agents') {
        $d = Join-Path $plugin $dir
        if (Test-Path -LiteralPath $d) {
            Get-ChildItem -LiteralPath $d -Recurse -File -Filter '*.md' |
                ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($plugin.Length + 1) -replace '\\', '/' } }
        }
    }
}

BeforeAll {
    $script:PluginDir = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'plugins' 'kagents'

    # Zur Laufzeit gezaehlt: $script:Files aus BeforeDiscovery gibt es in den Tests nicht mehr.
    function Get-CheckedPluginFile {
        param([Parameter(Mandatory)][string]$Plugin, [Parameter(Mandatory)][string]$Dir)
        $d = Join-Path $Plugin $Dir
        if (Test-Path -LiteralPath $d) { @(Get-ChildItem -LiteralPath $d -Recurse -File -Filter '*.md') }
    }
}

Describe 'Plugin-Pfade in Skills und Agents (#276)' {

    It 'findet Skills und Agents zum Pruefen' {
        # mindestens 31 Skills (zuletzt 32), je eine SKILL.md; Dateien unter references/ zaehlen zusaetzlich
        @(Get-CheckedPluginFile -Plugin $script:PluginDir -Dir 'skills').Count | Should -BeGreaterOrEqual 31
        @(Get-CheckedPluginFile -Plugin $script:PluginDir -Dir 'agents').Count | Should -BeGreaterOrEqual 15
    }

    It 'zaehlt in einem leeren Ordner keine Dateien (die Pruefung oben schluege dort fehl)' {
        $empty = Join-Path ([IO.Path]::GetTempPath()) "kagents-leer-$([guid]::NewGuid())"
        $null = New-Item -ItemType Directory -Path $empty
        try {
            @(Get-CheckedPluginFile -Plugin $empty -Dir 'skills').Count | Should -Be 0
            { @(Get-CheckedPluginFile -Plugin $empty -Dir 'skills').Count | Should -BeGreaterOrEqual 31 } | Should -Throw
        } finally {
            Remove-Item -LiteralPath $empty -Recurse
        }
    }

    It '<Name> enthaelt keine Umgebungsvariablen-Form von CLAUDE_PLUGIN_ROOT' -ForEach $script:Files {
        $text = Get-Content -LiteralPath $Path -Raw
        $text | Should -Not -Match '\$\{env:CLAUDE_PLUGIN_ROOT\}'
        $text | Should -Not -Match '\$env:CLAUDE_PLUGIN_ROOT'
    }

    It '<Name>: jedes ${CLAUDE_PLUGIN_ROOT}/-Ziel existiert im Plugin' -ForEach $script:Files {
        $text = Get-Content -LiteralPath $Path -Raw
        $missing = foreach ($m in [regex]::Matches($text, '\$\{CLAUDE_PLUGIN_ROOT\}/([^\s"''`)]+)')) {
            $rel = $m.Groups[1].Value
            if (-not (Test-Path -LiteralPath (Join-Path $script:PluginDir $rel) -PathType Leaf)) { $rel }
        }
        @($missing) | Should -BeNullOrEmpty
    }
}
