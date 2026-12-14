#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Alles unter plugins/kagents wird mit jeder Installation ausgeliefert (#308). Tests gehoeren nach tests/kagents,
# Evals nach evals/kagents. Agents und Skills, deren Name nur 'test' enthaelt, sind erlaubt.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    # Liefert die Dateien eines Plugin-Ordners, die Tests, Testhelfer oder Evals sind, als relative Pfade.
    function script:Get-TestArtifact {
        param([Parameter(Mandatory)][string]$Root)
        $base = (Resolve-Path -LiteralPath $Root -ErrorAction Stop).ProviderPath
        foreach ($file in Get-ChildItem -LiteralPath $base -Recurse -File -Force) {
            $path = [System.IO.Path]::GetRelativePath($base, $file.FullName) -replace '\\', '/'
            $isTest = $path -match '(^|/)(tests?|evals?|fixtures|__tests__)/' -or
                $file.Name -match '\.(tests|cases|setup)\.\w+$|^fake-|testhelpers?\.|-scenarios\.|^run-evals\.|-baseline\.md$' -or
                ($file.Extension -eq '.ps1' -and (Get-Content -LiteralPath $file.FullName -Raw) -match '(?m)^\s*(Describe|BeforeAll|BeforeDiscovery)\b.*\{')
            if ($isTest) { $path }
        }
    }
}

Describe 'Inhalt des Plugin-Pakets (#308)' {

    It 'plugins/kagents enthaelt keine Test- und Eval-Dateien' {
        $plugin = Join-Path $script:RepoRoot 'plugins' 'kagents'
        @(Get-ChildItem -LiteralPath $plugin -Recurse -File).Count | Should -BeGreaterThan 50
        @(Get-TestArtifact -Root $plugin) | Should -BeNullOrEmpty
    }

    It 'die Tests und Evals liegen an ihrem neuen Ort' {
        @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'tests' 'kagents') -Recurse -File -Filter '*.Tests.ps1').Count | Should -BeGreaterOrEqual 20
        @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'evals' 'kagents') -Recurse -File -Filter 'run-evals.ps1').Count | Should -BeGreaterOrEqual 2
    }

    It 'erkennt <Path>' -ForEach @(
        @{ Path = 'hooks/neu.Tests.ps1'; Text = 'x' }
        @{ Path = 'hooks/tests/notiz.txt'; Text = 'x' }
        @{ Path = 'hooks/neu.cases.txt'; Text = 'x' }
        @{ Path = 'hooks/neu.setup.ps1'; Text = 'x' }
        @{ Path = 'tools/Fake-Gh.ps1'; Text = 'x' }
        @{ Path = 'tools/ConflictFixTestHelpers.ps1'; Text = 'x' }
        @{ Path = 'tools/train-scenarios.ps1'; Text = 'x' }
        @{ Path = 'evals/code-reviewer/README.md'; Text = 'x' }
        @{ Path = 'agents/evals/01-input.md'; Text = 'x' }
        @{ Path = 'tools/pruefung.ps1'; Text = "Describe 'x' {`n}" }
    ) {
        $root = Join-Path $TestDrive "p-$(New-Guid)"
        $file = Join-Path $root $Path
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force
        Set-Content -LiteralPath $file -Value $Text
        @(Get-TestArtifact -Root $root) | Should -Be @($Path)
    }

    It 'erlaubt <Path>' -ForEach @(
        @{ Path = 'agents/pester-tester.agent.md' }
        @{ Path = 'agents/tunit-tester.agent.md' }
        @{ Path = 'skills/aspire-integration-testing/SKILL.md' }
        @{ Path = 'skills/playwright-blazor-testing/SKILL.md' }
        @{ Path = 'hooks/pre_tool_use.ps1' }
    ) {
        $root = Join-Path $TestDrive "p-$(New-Guid)"
        $file = Join-Path $root $Path
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force
        Set-Content -LiteralPath $file -Value 'x'
        @(Get-TestArtifact -Root $root) | Should -BeNullOrEmpty
    }

    It 'wirft bei einem falschen Pfad, statt nichts zu finden' {
        { Get-TestArtifact -Root (Join-Path $TestDrive 'gibt-es-nicht') } | Should -Throw
    }
}
