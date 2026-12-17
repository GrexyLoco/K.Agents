# ReleaseFlow: Consumer-Repos

## Inhalt
1. Überblick
2. Token-Strategie
3. Consumer-Onboarding
4. Consumer-Hook-Pattern

## 1. Überblick

K.Actions.ReleaseFlow ist eine GitHub App + Composite Action + PowerShell-Modul für automatisierte Release-Orchestrierung. Phase-Detection erfolgt automatisch aus dem Branch-Kontext, verteilt auf separate Workflow-YMLs (Option A / getrennte Workflows, empfohlen).

**Abhängigkeit:** K.PSGallery.Smartagr (Tagging-Backend, separates Modul auf PSGallery)

**App-Version-Referenz:** Das Action-Repo ist privat (`GrexyLoco/K.Actions.ReleaseFlow@v1`). Consumer beziehen die Action per Cross-Repo-Checkout mit App-Token (siehe Skill `releaseflow-coding-patterns`, `references/consumer-integration.md`, Abschnitt 2).

## 2. Token-Strategie

**Immer GitHub App Token** (nie PATs):
- Scoped Permissions pro Repo
- Audit Trail als `k-releaseflow[bot]` (wichtig für die Allowlist `push_sentinel.allowed_bots` des Workflows `push-sentinel.yml`)
- Ruleset Bypass als Integration-Actor
- Downstream-Trigger für `on: push` Workflows

```yaml
- uses: actions/create-github-app-token@v3
  id: app-token
  with:
    client-id: ${{ vars.RELEASEFLOW_APP_ID }}
    private-key: ${{ secrets.RELEASEFLOW_APP_PRIVATE_KEY }}
    owner: <owner>
    repositories: >
      ${{ github.event.repository.name }},K.Actions.ReleaseFlow
```

Der zweite Repo (`K.Actions.ReleaseFlow`) im `repositories`-Scope ist für den Cross-Repo-Checkout der privaten Action nötig (#390).

## 3. Consumer-Onboarding

1. GitHub App installieren → **4 Rulesets** werden automatisch deployed: `dev`, `release`, `main`, `tags`
2. Config wird unter **`.github/releaseflow.json`** auto-seeded (`statusCheck.enabled`, `statusCheck.context`, `push_sentinel.allowed_bots`)
3. **7 Workflows** werden ins Consumer-Repo geschrieben: `alpha-release.yml`, `beta-release.yml`, `release.yml`, `plan-release.yml`, `auto-pr.yml`, `branch-prefix-guard.yml`, `push-sentinel.yml`. Alte consumer-owned Workflows landen in `.github/workflows/_releaseflow_backup/consumer-owned/`
4. Consumer setzt eigene `repository_dispatch`-Handler für Plugin-Metadata/Deployments (siehe Consumer-Hook-Pattern unten)
5. Ersten Train via `Plan Release (PO Dispatch)` Workflow anlegen

## 4. Consumer-Hook-Pattern

Die Phasen-Workflows dispatchen nach jedem Release ein `repository_dispatch` Event mit `client_payload`. Consumer-Workflows reagieren darauf — typisch für:
- Plugin-Metadata-Updates (JSON-Bump)
- Deployments (Nuget-Push, Container-Image, Website-Deploy)
- Notifications (Slack, Teams, Discord)

| Event-Type | Dispatched von | Payload |
|------------|----------------|---------|
| `releaseflow-alpha` | `alpha-release.yml` | `version`, `tag`, `release-url`, `phase` |
| `releaseflow-beta` | `beta-release.yml` | dito |
| `releaseflow-{phase}` | `release.yml` | dito, phase ∈ {alpha, beta, stable} |
| `releaseflow-plan` | `plan-release.yml` | `version`, `intent-url`, `phase` |
| `releaseflow-auto-pr` | `auto-pr.yml` | `pr-url`, `branch`, `phase` |

```yaml
# Consumer-Workflow
on:
  repository_dispatch:
    types: [releaseflow-stable]

jobs:
  deploy:
    if: github.event.action == 'releaseflow-stable'
    steps:
      - run: echo "Deploying ${{ github.event.client_payload.tag }}"
```
