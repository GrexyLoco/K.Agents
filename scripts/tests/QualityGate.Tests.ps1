#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Schutz fuer den PSScriptAnalyzer-Schritt in .github/workflows/quality-gate.yml (#380):
# scripts/ wird mitgeprueft, die Zusammenfassung nennt es, und es kommen keine
# neuen Regel-Ausnahmen dazu.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Workflow = Get-Content -LiteralPath (Join-Path $script:RepoRoot '.github' 'workflows' 'quality-gate.yml') -Raw
}

Describe 'Quality Gate: PSScriptAnalyzer' {
    It 'prueft plugins/kagents, tests/kagents, evals/kagents und scripts' {
        $m = [regex]::Match($script:Workflow, "\`$results = foreach \(\`$path in ([^)]*)\)")
        $m.Success | Should -BeTrue
        $paths = @([regex]::Matches($m.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
        $paths | Should -Be @('plugins/kagents', 'tests/kagents', 'evals/kagents', 'scripts')
    }

    It 'nennt scripts in der Summary-Zeile' {
        $line = @($script:Workflow -split "`n" | Where-Object { $_ -match '\| PSScriptAnalyzer \(' })
        $line.Count | Should -Be 1
        $line[0] | Should -Match 'PSScriptAnalyzer \(plugins/kagents, tests/kagents, evals/kagents, scripts\)'
    }

    It 'nimmt genau zwei Regeln aus' {
        $m = [regex]::Match($script:Workflow, '-ExcludeRule (\S+)')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Be 'PSAvoidUsingWriteHost,PSUseShouldProcessForStateChangingFunctions'
    }
}
