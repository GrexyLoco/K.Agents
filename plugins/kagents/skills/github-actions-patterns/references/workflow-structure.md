# Workflow-Struktur

## Inhalt
1. Reusable Workflow oder Composite Action
2. Reusable + Direct Trigger (Quality-Gate-Stil)
3. Quality-Gate-Pipeline
4. Trigger-Design
5. Bedingte Jobs mit Source-Branch-Filter
6. Badge-Updates als eigener Job
7. Runner-Version und CI-Skripte
8. Concurrency

## 1. Reusable Workflow oder Composite Action

Quelle: docs.github.com, "Reusing workflow configurations".

| Aspekt | Reusable Workflow | Composite Action |
|--------|-------------------|------------------|
| Inhalt | Mehrere Jobs | Keine Jobs; Schritte laufen als ein Schritt im Aufrufer |
| Aufruf | `jobs.<id>.uses:` mit Trigger `workflow_call` | `steps[*].uses:` |
| Secrets | Über `secrets:` (benannt) oder `secrets: inherit` (gleiche Organisation) | Kann keine Secrets lesen; Werte als Inputs übergeben |
| Logs | Jeder Schritt in Echtzeit einzeln | Ein Schritt, auch bei vielen Schritten |
| Verschachtelung | Bis zu zehn Ebenen Workflows | Bis zu zehn Composite Actions je Workflow |
| Runner | Jeder Job legt `runs-on` fest | Runner des aufrufenden Jobs |
| Matrix | Ein Job mit `strategy.matrix` kann einen Reusable Workflow aufrufen | Matrix gehört zum aufrufenden Job |
| Ergebnisse | Outputs, Artefakte | Outputs |

- **Reusable Workflows:** Pipelines mit mehreren Jobs (Release, Deployment), Tests über mehrere Plattformen
- **Composite Actions:** Utility-Schritte (Setup, Build, Report), Duplikate innerhalb eines Jobs vermeiden
- Secrets gehen nur an den direkt aufgerufenen Workflow; jede Zwischenebene muss sie weitergeben

## 2. Reusable + Direct Trigger (Quality-Gate-Stil)

```yaml
# Kann als workflow_call UND direkt als pull_request genutzt werden
on:
  pull_request:
    branches: [master, main, 'dev/v*', 'release/v*']
    paths-ignore: ['**/*.md', 'examples/**']
  workflow_call:
    outputs:
      quality-success:
        description: "Quality Gate bestanden"
        value: ${{ jobs.quality-gate.outputs.quality-success }}
```

## 3. Quality-Gate-Pipeline

```yaml
jobs:
  quality-gate:
    runs-on: ${{ vars.UBUNTU_VERSION || 'ubuntu-24.04' }}
    outputs:
      quality-success: ${{ steps.evaluate.outputs.quality-success }}
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
      # 1. Security (GitLeaks)
      # 2. Strukturvalidierung
      # 3. Lint (PSScriptAnalyzer)
      # 4. Tests (Pester)
      # 5. Evaluation (aggregiert, eigene Gate-Logik)
      # 6. Summary

  release:
    needs: quality-gate
    if: needs.quality-gate.outputs.quality-success == 'true'
    # ...
```

Auswertung im Skript statt inline:

```yaml
- name: Quality Gate auswerten
  id: evaluate
  shell: pwsh
  run: |
    & "./.github/scripts/Invoke-QualityGateEvaluation.ps1" `
      -GitLeaksOutcome '${{ steps.gitleaks.outcome }}' `
      -LintSuccess     '${{ steps.lint.outputs.analysis-success }}'
```

## 4. Trigger-Design

| Trigger | Einsatz |
|---------|---------|
| `pull_request` | PR erstellt oder aktualisiert; Forks bekommen keine Secrets und nur ein lesendes `GITHUB_TOKEN` |
| `push` | Nur auf Branches, die wirklich bauen sollen; mit `paths:` eingrenzen |
| `release` | Nach Veröffentlichung eines GitHub Release, etwa für Artefakt-Uploads |
| `schedule` | Cron in UTC, z. B. nächtliche Security-Scans oder wöchentliche Tests |
| `workflow_dispatch` | Manuell, mit Inputs |
| `workflow_call` | Aufruf als Reusable Workflow |

```yaml
on:
  push:
    branches: [main]
    paths: ['src/**', '.github/workflows/**']
  pull_request:
    types: [opened, synchronize, reopened]
  release:
    types: [published]
```

In ReleaseFlow-Repos sind die Phasen-Workflows und ihre Trigger vorgegeben (releaseflow-domain, references/workflows.md, Workflow-Architektur); eigene Workflows hängen sich über Consumer-Hooks (`repository_dispatch`) an.

## 5. Bedingte Jobs mit Source-Branch-Filter

```yaml
release:
  if: |
    (
      github.event.pull_request.merged == true &&
      startsWith(github.head_ref, 'release/v')
    ) || github.event_name == 'workflow_dispatch'
```

## 6. Badge-Updates als eigener Job

```yaml
update-badges:
  needs: [quality-gate, release]
  if: always()             # Auch bei Release-Fehler Badges aktualisieren
  continue-on-error: true  # Darf Pipeline nicht blockieren
```

## 7. Runner-Version und CI-Skripte

```yaml
runs-on: ${{ vars.UBUNTU_VERSION || 'ubuntu-24.04' }}
```

- `vars.UBUNTU_VERSION` erlaubt Runner-Updates ohne Workflow-Änderung
- Skripte in `.github/scripts/`, nicht inline im YAML: wartbar, lokal testbar, versioniert
- `shell: pwsh`, nicht `powershell` (das ist Windows PowerShell und fehlt auf Linux)

## 8. Concurrency

Ohne `cancel-in-progress` läuft je Gruppe höchstens ein Run; ein neuer wartet, ein älterer wartender wird verworfen. `cancel-in-progress: true` bricht auch den laufenden Run ab.

```yaml
# CI auf PRs: veraltete Läufe abbrechen
concurrency:
  group: ${{ github.workflow }}-${{ github.head_ref || github.run_id }}
  cancel-in-progress: true
```

- `github.head_ref` gibt es nur bei PRs; sonst greift die eindeutige `run_id`, also kein Abbruch
- Release- und Deploy-Jobs: Gruppe je Ziel, aber `cancel-in-progress: false`. Ein abgebrochener Release oder Deploy hinterlässt halbe Zustände (vgl. `beta-release.yml` in ReleaseFlow)
