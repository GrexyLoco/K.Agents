# ReleaseFlow: Quality Gate und CI-Scripts

## Inhalt
1. Quality Gate Workflow-Pattern
2. Quality Gate Steps (Reihenfolge)
3. PSScriptAnalyzer-Konfiguration
4. CI-Script-Konventionen

## 1. Quality Gate Workflow-Pattern

```yaml
# Wiederverwendbar als workflow_call UND direkt als pull_request
on:
  pull_request:
    branches: [master, main, 'dev/v*', 'release/v*']
    paths-ignore: ['**/*.md', 'examples/**']
  workflow_call:
    outputs:
      quality-success:
        value: ${{ jobs.quality-gate.outputs.quality-success }}
```

## 2. Quality Gate Steps (Reihenfolge)
1. Checkout (fetch-depth: 0)
2. Action-Metadaten ermitteln
3. GitLeaks Security Scan
4. Strukturvalidierung
5. PSScriptAnalyzer Lint
6. Pester Tests
7. Quality Gate Evaluation (aggregiert alle Ergebnisse)
8. Summary schreiben

## 3. PSScriptAnalyzer-Konfiguration
```powershell
@{
    Severity = @('Error', 'Warning')  # Information ignorieren
    ExcludeRules = @()                # Keine Ausnahmen
}
```

## 4. CI-Script-Konventionen (.github/scripts/)

- Jedes Script hat Comment-Based Help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, `.OUTPUTS`, `.EXAMPLE`)
- `[CmdletBinding()]` + `param()` Block
- GitHub Outputs via `$env:GITHUB_OUTPUT`
- Keine `Write-Host` — verwende `Write-Information`, `Write-Verbose`, `Write-Output`
- Exit-Codes: `exit 0` (Erfolg), `exit 1` (Fehler)

