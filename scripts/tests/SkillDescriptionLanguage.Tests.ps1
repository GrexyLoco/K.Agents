#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Sprachregel fuer Skills (#332): 'description' im Frontmatter jeder SKILL.md ist
# deutsch und enthaelt keine englischen Ausloesewendungen. Agents sind nicht betroffen.

BeforeDiscovery {
    $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:SkillCases = foreach ($dir in Get-ChildItem -LiteralPath (Join-Path $root 'plugins' 'kagents' 'skills') -Directory) {
        $file = Join-Path $dir.FullName 'SKILL.md'
        $line = Get-Content -LiteralPath $file -Encoding utf8 | Where-Object { $_ -match '^description:' } | Select-Object -First 1
        @{ Name = $dir.Name; Description = "$line" }
    }
}

Describe 'Skill-description ist deutsch (#332)' {
    BeforeAll {
        $script:EnglishTrigger = @('Load when', 'Use when', 'USE FOR', 'DO NOT USE', 'ALWAYS LOAD WHEN')
    }

    It 'description von <Name> hat keine englische Ausloesewendung' -ForEach $script:SkillCases {
        $Description | Should -Not -BeNullOrEmpty
        $found = @($script:EnglishTrigger | Where-Object { $Description -match [regex]::Escape($_) })
        $found | Should -BeNullOrEmpty -Because "englische Wendung(en): $($found -join ', ')"
    }
}
