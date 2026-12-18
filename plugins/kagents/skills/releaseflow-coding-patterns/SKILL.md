---
name: releaseflow-coding-patterns
description: "Code-Konventionen des Moduls K.Actions.ReleaseFlow: Result-Objekte, Version Handlers, GitHub-Actions-Output-Helfer, New-TestContext. Laden beim Ändern von K.Actions.ReleaseFlow-Code. Prozessfragen: releaseflow-domain verwenden."
---

# 1. ReleaseFlow Coding Patterns

## 1.1 PowerShell-Modul-Konventionen

### 1.1.1 Datei-Header (Pflicht an jeder .ps1 Datei)
```powershell
#Requires -Version 7.4
```

### 1.1.2 Strict Mode (Pflicht in Scripts und .psm1)
```powershell
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
```

### 1.1.3 Function-Pattern (Guardrail-Stil)
Jede Guardrail-Function gibt ein einheitliches Result-Object zurück:
```powershell
[PSCustomObject]@{
    Passed  = $true/$false
    Skipped = $true/$false
    Message = 'Beschreibung des Ergebnisses'
}
```

### 1.1.4 GitHub Actions Output-Pattern
```powershell
if ($env:GITHUB_OUTPUT) {
    "output-name=$value" | Out-File -FilePath $env:GITHUB_OUTPUT -Append
}
```

### 1.1.5 Version-Handler-Pattern
Separate Handler pro Projekttyp in `Functions/Private/Handlers/`:
- `Update-PowerShellVersion.ps1` → `.psd1` (ModuleVersion, Prerelease)
- `Update-DotNetVersion.ps1` → `.csproj` / `Directory.Build.props` (VersionPrefix, VersionSuffix)
- Commit mit `[skip ci]` um Endlosschleifen zu verhindern

## 1.2 Test- und CI-Regeln

- Tests: `New-TestContext` als Helper im Script Scope, Private Functions per `InModuleScope`, `gh` und `git` per `Mock`
- Dateinamen: `ModuleName.Feature.Tests.ps1`, `FunctionName.Tests.ps1`, `ScriptName.Tests.ps1`
- CI-Scripts (`.github/scripts/`): Comment-Based Help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, `.OUTPUTS`, `.EXAMPLE`), `[CmdletBinding()]` + `param()`, Outputs via `$env:GITHUB_OUTPUT`
- Keine `Write-Host` — verwende `Write-Information`, `Write-Verbose`, `Write-Output`
- Exit-Codes: `exit 0` (Erfolg), `exit 1` (Fehler)
- Consumer-Hooks: `client_payload` immer validieren (Version/Tag/Phase nicht leer); Commits zurück ins Repo mit Bot-Identität `k-releaseflow[bot]` (oder eigener Bot in `push_sentinel.allowed_bots`) und `[skip ci]`, damit keine Release-Pipeline neu startet

## 1.3 Referenzen

- [references/module-structure.md](references/module-structure.md): Ordnerstruktur, Dot-Sourcing-Reihenfolge im `.psm1`; lesen beim Anlegen oder Ändern der Modulstruktur
- [references/pester-conventions.md](references/pester-conventions.md): `New-TestContext`, `InModuleScope`, Mocks für `gh` und `git`, Dateibenennung, `BeforeAll`/`AfterAll`; lesen beim Schreiben von Tests
- [references/quality-gate.md](references/quality-gate.md): Quality-Gate-Workflow, Schrittfolge, PSScriptAnalyzer-Konfiguration, CI-Script-Konventionen; lesen bei Änderungen am Quality Gate oder an CI-Scripts
- [references/consumer-integration.md](references/consumer-integration.md): Action-Parameter, Cross-Repo-Checkout mit App-Token, `repository_dispatch`-Hook-Workflow; lesen bei Consumer-Workflows
