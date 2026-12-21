#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# AGENTS.md laedt in jeder Sitzung mit (Claude Code und Copilot) und wird in andere Repos kopiert.
# Abschnitt 1.2 bleibt deshalb kurz (#336); die Regeln in 1.3 duerfen sich nicht unbemerkt aendern.

BeforeAll {
    Set-StrictMode -Version Latest

    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    # Zeilenenden normalisieren: Arbeitsbaum (CRLF unter Windows) und Index (LF) sollen gleich pruefen.
    $script:Text = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'AGENTS.md') -Raw -Encoding utf8) -replace "`r`n", "`n"

    $start12 = $script:Text.IndexOf('## 1.2 ')
    $start13 = $script:Text.IndexOf('## 1.3 ')
    $script:Section12 = $script:Text.Substring($start12, $start13 - $start12).TrimEnd()
    $script:Section13 = $script:Text.Substring($start13).TrimEnd()

    # SHA-256 von Abschnitt 1.3 (inkl. aller Unterpunkte) im Stand von #364 (zuvor #346), LF, ohne Schlussleerraum.
    # Neu berechnen nach einer gewollten Aenderung an 1.3 (Text ab '## 1.3 ' in $s, LF, TrimEnd):
    #   [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))) -replace '-', ''
    $script:Hash13 = '883F6EC135ADC750982F80B6398D624DCDF80BC863CF42359359FC79D1C92D8C'
}

Describe 'AGENTS.md (#336)' {
    It 'Abschnitt 1.2 hat hoechstens 600 Zeichen' {
        $script:Section12.Length | Should -BeLessOrEqual 600
    }

    It 'Abschnitt 1.2 nennt Orchestrator, das Namensschema und die Quellen der Zuordnung' {
        $script:Section12 | Should -Match 'Orchestrator'
        $script:Section12 | Should -Match 'kagents:<Name>'
        $script:Section12 | Should -Match 'agents/\*\.agent\.md'
        $script:Section12 | Should -Match 'orchestrator\.agent\.md'
    }

    It 'Abschnitt 1.3 ist unveraendert' {
        $bytes = [Text.Encoding]::UTF8.GetBytes($script:Section13)
        $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($bytes)) -replace '-', ''
        $hash | Should -Be $script:Hash13 -Because "Abschnitt 1.3 hat jetzt die Pruefsumme $hash (bei gewollter Aenderung als Hash13 eintragen)"
    }
}

Describe 'Quality-Gate-Angabe (#346)' {
    BeforeAll {
        $script:GateLines = foreach ($file in @('AGENTS.md', '.github/copilot-instructions.md')) {
            $line = (Get-Content -LiteralPath (Join-Path $script:RepoRoot $file) -Encoding utf8) |
                Where-Object { $_ -match 'Quality Gate' } | Select-Object -First 1
            [pscustomobject]@{ File = $file; Line = $line }
        }
    }

    It 'trennt die Quality Gate von ReleaseFlow von der dieses Repos: <File>' -ForEach @(
        @{ File = 'AGENTS.md' }
        @{ File = '.github/copilot-instructions.md' }
    ) {
        $line = ($script:GateLines | Where-Object File -EQ $File).Line
        $line | Should -Not -BeNullOrEmpty
        $line | Should -Match 'ReleaseFlow'
        $line | Should -Match 'GitLeaks → PSScriptAnalyzer → Pester → Evaluation'
        $line | Should -Match 'quality-gate\.yml'
        # Die Schritte dieses Repos stehen aus quality-gate.yml (Pester, PSScriptAnalyzer, Manifeste, Frontmatter, Version).
        $line | Should -Match 'Pester → PSScriptAnalyzer → Manifest.*Frontmatter.*Version'
    }

    It 'beide Dateien nennen dieselbe Angabe' {
        $norm = $script:GateLines | ForEach-Object { $_.Line -replace '[*`]', '' -replace '^\W*', '' }
        $norm[0] | Should -Be $norm[1]
    }
}
