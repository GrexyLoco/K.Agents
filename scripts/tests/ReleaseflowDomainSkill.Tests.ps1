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

# Seit #327 steht die Workflow-Tabelle in references/workflows.md.
Describe 'releaseflow-domain: Tabelle der Workflows (#330)' {
    It 'kennzeichnet workflow_dispatch in beta-release.yml als Break-Glass' {
        $skill = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'releaseflow-domain' 'references' 'workflows.md'
        $row = @(Get-Content -LiteralPath $skill -Encoding utf8 | Where-Object { $_ -match '^\|\s*`beta-release\.yml`' })
        $row.Count | Should -Be 1
        $row[0] | Should -Match 'workflow_dispatch` \(Break-Glass\)'
    }
}
# #327: Vier Agents laden nur SKILL.md, nie references/. Jedes Verbot aus der Tabelle
# "Was die KI NIEMALS tun darf" muss deshalb im Kern stehen, mit seiner Konsequenz.
Describe 'releaseflow-domain: Verbote stehen im Kern (#327)' {
    BeforeDiscovery {
        # Je Verbot: Muster, die alle in derselben Tabellenzeile stehen muessen.
        $script:Prohibitions = @(
            @{ Name = 'keine Tags oder Releases von Hand'; Patterns = @('`git tag`', '`gh release create`', 'Tag-Sequenz', 'Smart Tags') }
            @{ Name = 'Promo-PR nicht selbst anlegen oder mergen'; Patterns = @('Promo-PR', 'dev.*release.*master', 'anlegen', 'mergen', 'ausdr\u00fccklichen Befehl', 'Phase-Gate') }
            @{ Name = 'nicht direkt auf master oder release/* pushen'; Patterns = @('`master`', '`release/\*`', 'push', 'Push-Sentinel', 'Audit-Issue') }
            @{ Name = 'kein PR von feature/* auf release/v*'; Patterns = @('PR', '`feature/\*`', '`release/v\*`', 'G5', 'ohne Tag') }
            @{ Name = 'kein Branch ohne Prefix feature/ oder fix/'; Patterns = @('ohne Prefix', '`feature/`', '`fix/`', 'branch-prefix-guard') }
            @{ Name = 'kein Push ohne aktiven Train'; Patterns = @('`feature/\*`', '`fix/\*`', 'ohne aktiven Train', 'releaseflow-guardrail', 'Fix-Befehl') }
        )
    }

    BeforeAll {
        $skill = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'releaseflow-domain' 'SKILL.md'
        $lines = Get-Content -LiteralPath $skill -Encoding utf8
        $start = [array]::FindIndex($lines, [Predicate[string]] { param($l) $l -match '^###\s+\S+\s+Was die KI NIEMALS tun darf' })
        $script:ForbiddenRows = @()
        if ($start -ge 0) {
            for ($i = $start + 1; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match '^#{1,3}\s') { break }
                if ($lines[$i] -match '^\|') { $script:ForbiddenRows += $lines[$i] }
            }
        }
    }

    It 'findet die Tabelle mit sechs Verboten' {
        # Kopf + Trennzeile + sechs Verbote
        $script:ForbiddenRows.Count | Should -Be 8
    }

    It 'enthaelt das Verbot: <Name>' -ForEach $script:Prohibitions {
        $hit = @($script:ForbiddenRows | Where-Object {
                $row = $_
                @($Patterns | Where-Object { $row -notmatch $_ }).Count -eq 0
            })
        $hit.Count | Should -Be 1 -Because "eine Zeile enthaelt alle Muster: $($Patterns -join ', ')"
    }
}

# #327, Korrekturrunde 1: Regeln, die die vier Agents ohne references/ brauchen.
Describe 'releaseflow-domain: Train-Regeln stehen im Kern (#327)' {
    BeforeAll {
        $skill = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'releaseflow-domain' 'SKILL.md'
        $script:Core = Get-Content -LiteralPath $skill -Raw -Encoding utf8
    }

    It 'bestimmt den aktiven Train ueber Milestone, Draft und Branches, nicht ueber den letzten Tag' {
        $script:Core | Should -Match 'Aktiver Train: offener Milestone `vX\.Y\.Z` \+ Draft-Release `vX\.Y\.Z` \+ `dev/`[^\n]*nicht der letzte Tag'
    }

    It 'nimmt ab dem Freeze-Tag kein feature/* mehr an' {
        $script:Core | Should -Match 'Ab `vX\.Y\.Z-freeze` nimmt der Train kein `feature/\*` mehr an'
    }

    It 'nennt die Phase-Labels als Aufgabe der Workflows' {
        $script:Core | Should -Match '\| Labels `phase:in-alpha`, `phase:in-beta` \|'
    }
}
