---
name: github-actions-patterns
description: "GitHub-Actions-Workflows und CI/CD: wiederverwendbare Workflows, Composite Actions, Matrix, Caching, Berechtigungen, OIDC, SHA-Pinning, Secrets, GitHub Packages. Laden beim Schreiben, Strukturieren oder Absichern von Workflows. Fehlgeschlagene Läufe: github-actions-debugging verwenden."
---

# 1. GitHub Actions Patterns

## 1.1 Struktur wählen

| Aspekt | Reusable Workflow | Composite Action |
|--------|-------------------|------------------|
| Inhalt | Mehrere Jobs | Schritte, laufen als ein Schritt |
| Secrets | `secrets:` oder `secrets: inherit` | Keine; nur als Inputs |
| Logs | Jeder Schritt einzeln | Ein Schritt |
| Runner | Je Job eigenes `runs-on` | Runner des Aufrufers |

Reusable Workflows für Pipelines mit mehreren Jobs (Quality Gate, Release), Composite Actions für wiederkehrende Schritte (Setup, Build, Report). Lösungen immer wiederverwendbar planen; Kosten der Runner (GitHub-hosted oder self-hosted) einbeziehen.

## 1.2 GitHub App Token (statt PAT)
```yaml
- name: Generate App Token
  id: app-token
  uses: actions/create-github-app-token@v3
  with:
    client-id: ${{ vars.RELEASEFLOW_APP_ID }}
    private-key: ${{ secrets.RELEASEFLOW_APP_PRIVATE_KEY }}

- uses: actions/checkout@v7
  with:
    fetch-depth: 0
    fetch-tags: true
    token: ${{ steps.app-token.outputs.token }}
```
Scoped Permissions, Audit Trail als Bot, Ruleset Bypass, löst `on: push`-Workflows aus, kein Risiko bei Mitarbeiterwechsel. `client-id` erwartet die Client-ID; die App-ID wird noch akzeptiert (die Repo-Variable `RELEASEFLOW_APP_ID` enthält die App-ID).

## 1.3 Sicherheit (immer)
- `permissions:` explizit und minimal; `write` nur für den Job, der schreibt
- Fremde Actions auf Commit-SHA pinnen, Version als Kommentar
- Kein `pull_request_target` mit Checkout des PR-Codes
- Secrets nie ausgeben (`echo`), nur über `env:` an Schritte geben; `::add-mask::` für abgeleitete Werte
- Untrusted Input (`github.event.*`, `github.head_ref`) über `env:` statt `${{ }}` im `run:`
- OIDC für Cloud-Zugänge statt statischer Keys; Produktion über `environment:` mit Reviewern
- GitLeaks als erster CI-Step

## 1.4 PowerShell in Actions
```yaml
- name: Quality Gate auswerten
  shell: pwsh   # NICHT 'powershell'!
  run: |
    $ErrorActionPreference = 'Stop'
    & "./.github/scripts/Invoke-QualityGateEvaluation.ps1" -LintSuccess '${{ steps.lint.outputs.analysis-success }}'
```
Komplexe Logik nach `.github/scripts/` auslagern (lokal testbar, versioniert). Outputs:
```powershell
if ($env:GITHUB_OUTPUT) { "quality-success=true" | Out-File -FilePath $env:GITHUB_OUTPUT -Append }
```

## 1.5 Leistung und Parallelität
- Matrix mit `fail-fast: false` für Windows, Linux, macOS
- Cache-Key aus Lock-Dateien (`hashFiles('**/*.csproj')`), `restore-keys` als Fallback; 10 GB je Repository
- `concurrency` mit `cancel-in-progress: true` nur für CI auf PRs, nie für Release- oder Deploy-Jobs
- Runner-Version über `vars.UBUNTU_VERSION || 'ubuntu-24.04'`

## 1.6 Referenzen
- [references/workflow-structure.md](references/workflow-structure.md): Quality Gate, Trigger, bedingte Jobs, Badges, Concurrency; lesen beim Entwurf eines Workflows
- [references/matrix-caching.md](references/matrix-caching.md): Matrix und Caching im Detail; lesen bei langsamen Builds
- [references/security.md](references/security.md): Secrets, Pinning, Permissions, OIDC, Environments, Checkliste; lesen bei jedem Security-Review eines Workflows
- [references/release-strategy.md](references/release-strategy.md): Release-Pipeline mit ReleaseFlow, Branching-Vergleich, Freigaben, Rollback, Architektur-Vorgehen; lesen bei Pipeline-Architektur
- [references/packages.md](references/packages.md): GitHub Packages als NuGet-Feed; lesen beim Einrichten eines Feeds
