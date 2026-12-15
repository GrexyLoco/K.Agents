#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Statische Pruefung (#282): Die Tabelle "Was die KI TUN DARF" in releaseflow-domain
# nennt fuer feature/* und fix/* auto-pr.yml und fuehrt gh pr create nur mit Bedingung.
Describe 'releaseflow-domain: Tabelle der erlaubten KI-Aktionen' {
    BeforeAll {
        $skill = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'releaseflow-domain' 'SKILL.md'
        $lines = Get-Content -LiteralPath $skill -Encoding utf8
        $start = [array]::FindIndex($lines, [Predicate[string]] { param($l) $l -match '^###\s+\S+\s+Was die KI TUN DARF' })
        $script:TableRows = @()
        if ($start -ge 0) {
            for ($i = $start + 1; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match '^#{1,3}\s') { break }
                if ($lines[$i] -match '^\|') { $script:TableRows += $lines[$i] }
            }
        }
    }

    It 'findet die Tabelle' {
        $script:TableRows.Count | Should -BeGreaterThan 2
    }

    It 'nennt auto-pr.yml in der Zeile fuer feature/* und fix/*' {
        $row = @($script:TableRows | Where-Object { $_ -match 'feature/\*' -and $_ -match 'fix/\*' })
        $row.Count | Should -BeGreaterOrEqual 1
        $row[0] | Should -Match 'auto-pr\.yml'
    }

    It 'nennt zu jeder Zeile mit gh pr create die Ausnahme-Bedingung' {
        $withCmd = @($script:TableRows | Where-Object { $_ -match 'gh pr create' })
        foreach ($row in $withCmd) {
            $row | Should -Match 'Ausnahme'
            $row | Should -Match 'ohne `auto-pr\.yml`'
            $row | Should -Match 'Befehl'
        }
    }
}

Describe 'releaseflow-domain: Tabelle der Workflows (#330)' {
    It 'kennzeichnet workflow_dispatch in beta-release.yml als Break-Glass' {
        $skill = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'releaseflow-domain' 'SKILL.md'
        $row = @(Get-Content -LiteralPath $skill -Encoding utf8 | Where-Object { $_ -match '^\|\s*`beta-release\.yml`' })
        $row.Count | Should -Be 1
        $row[0] | Should -Match 'workflow_dispatch` \(Break-Glass\)'
    }
}