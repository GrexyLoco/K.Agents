# ReleaseFlow: Pester-Konventionen

## Inhalt
1. Test-Helper-Pattern
2. InModuleScope-Pattern für Private Functions
3. Mock-Pattern für GitHub CLI (gh)
4. Mock-Pattern für Git-Befehle
5. Test-Datei-Benennung
6. BeforeAll/AfterAll-Pattern

Allgemeine Pester-Muster: Skill `pester-patterns`.

## 1. Test-Helper-Pattern
```powershell
#region Helper Functions (Script Scope)

function script:New-TestContext {
    param(
        [string]$Phase = 'alpha',
        [string]$Version = 'v1.0.0',
        [string]$SourceBranch = 'feature/test',
        [string]$TargetBranch = 'dev/v1.0.0',
        [object]$Intent = $null,
        [string]$Repository = 'TestOwner/TestRepo',
        [int]$PullRequest = 42
    )
    [PSCustomObject]@{
        Phase        = $Phase
        Version      = $Version
        SourceBranch = $SourceBranch
        TargetBranch = $TargetBranch
        Intent       = $Intent
        Repository   = $Repository
        PullRequest  = $PullRequest
    }
}

#endregion
```

## 2. InModuleScope-Pattern für Private Functions
```powershell
InModuleScope $script:TestModule.Name -Parameters @{ Context = $ctx } {
    param($Context)
    $result = Test-G1DevGate -Context $Context
    $result.Passed | Should -BeTrue
}
```

## 3. Mock-Pattern für GitHub CLI (`gh`)
```powershell
Mock gh {
    $script:LASTEXITCODE = 0
    return '{"name":"release/v1.0.0"}'
}

# Mit ParameterFilter für unterschiedliche gh-Aufrufe
Mock gh {
    if (($args -join ' ') -match 'pr view.*statusCheckRollup') {
        $script:LASTEXITCODE = 0
        return '{"statusCheckRollup":[{"name":"test","conclusion":"SUCCESS"}]}'
    }
    if (($args -join ' ') -match 'api.*releases') {
        $script:LASTEXITCODE = 0
        return '[]'
    }
}
```

## 4. Mock-Pattern für Git-Befehle
```powershell
Mock git { return 'v1.0.0-freeze' } -ParameterFilter { $args[0] -eq 'tag' -and $args[1] -eq '-l' }
```

## 5. Test-Datei-Benennung
- `ModuleName.Feature.Tests.ps1` (z.B. `K.Actions.ReleaseFlow.Guardrails.Tests.ps1`)
- `FunctionName.Tests.ps1` (z.B. `New-FreezeRelease.Tests.ps1`)
- `ScriptName.Tests.ps1` (z.B. `Invoke-QualityGateEvaluation.Tests.ps1`)

## 6. BeforeAll/AfterAll-Pattern
```powershell
BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'K.Actions.ReleaseFlow.psd1'
    $script:TestModule = Import-Module $modulePath -Force -PassThru
}

AfterAll {
    if ($script:TestModule) {
        Remove-Module $script:TestModule.Name -Force -ErrorAction SilentlyContinue
    }
}
```

