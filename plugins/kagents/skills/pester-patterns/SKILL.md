---
name: pester-patterns
description: "Pester-5-Tests für PowerShell: Describe/It, Mock, InModuleScope, Should, Mocken von gh und Exitcodes. Laden beim Schreiben oder Reparieren von PowerShell-Tests. .NET-Tests: tunit-patterns verwenden."
---

# 1. Pester 5.6.x Patterns

## 1.1 Grundstruktur
```powershell
#Requires -Version 7.4
#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'ModuleName.psd1'
    $script:TestModule = Import-Module $modulePath -Force -PassThru
}

AfterAll {
    if ($script:TestModule) {
        Remove-Module $script:TestModule.Name -Force -ErrorAction SilentlyContinue
    }
}

Describe 'FunctionName' {
    Context 'Erfolgsfälle' {
        It 'Beschreibung des erwarteten Verhaltens' {
            $result = Do-Something
            $result | Should -Be 'Expected'
        }
    }
}
```

## 1.2 gh mocken (Kurzform)
```powershell
Mock gh {
    $script:LASTEXITCODE = 0
    return '{"name":"release/v1.0.0"}'
}

# Fehler / Not Found simulieren
Mock gh {
    $script:LASTEXITCODE = 1
    return 'Not Found'
}
```

## 1.3 Wichtige Regeln
- **Discovery Phase:** Code außerhalb von `BeforeAll`/`It` läuft in Discovery
- **Mocks in `BeforeAll`** oder `BeforeEach`, nie auf Top-Level
- **`InModuleScope`** für Private Functions — sonst nicht erreichbar
- **`$script:LASTEXITCODE`** für Exit-Code-Simulation bei CLI-Mocks
- **Kein Pester 4:** Keine `Assert-*` Cmdlets, keine Legacy-Syntax
- Tests müssen cross-platform laufen (pwsh auf Windows/Linux/macOS)

## 1.4 Referenzen

- [references/mocking.md](references/mocking.md): gh nach Aufruf unterscheiden, git mocken, `Should -Invoke`, `InModuleScope`, Test-Helper (Factory-Functions); lesen beim Mocken und beim Testen von Private Functions
- [references/assertions-and-setup.md](references/assertions-and-setup.md): `Should`-Operatoren, Tags, `TestDrive:`, Umgebungsvariablen, `New-PesterConfiguration` für CI; lesen beim Formulieren von Assertions und beim Einrichten von Tests und CI
