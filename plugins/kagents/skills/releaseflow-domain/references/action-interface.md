# ReleaseFlow: Action-Interface

## Inhalt
1. Action-Interface
2. Outputs der Action

## 1. Action-Interface

`./.releaseflow` Composite Action akzeptiert:
- `action`: `release` (Default, Phase-Detection) | `plan-release` | `resolve-milestone`
- `github-token`: App-Token (Pflicht)
- `target-version` (nur für `plan-release`)
- `base` (nur für `plan-release`, default `latest-stable`)
- `issue-number` + `branch-name` (nur für `resolve-milestone`)

## 2. Outputs der Action

| Output | Beschreibung | Verfügbar bei |
|--------|-------------|---------------|
| `tag` | Erstellter Git-Tag | release |
| `version` | SemVer ohne v-Prefix | release |
| `phase` | alpha/beta/stable/freeze | release |
| `release-url` | URL des GitHub Release | release |
| `release-created` | `true`/`false` — Tag neu erstellt? | release |
| `is-prerelease` | true bei alpha/beta | release |
| `backflow-prs` | PR-URLs (komma-separiert) | Nur Stable |
| `dev-branch` | erstellter dev/v*-Branch | plan-release |
| `intent-url` | URL des Draft-Release | plan-release |
| `base-commit` | Commit-SHA des Train-Start | plan-release |
| `milestone-url` | URL des Milestones | plan-release |
| `milestone-title` | Milestone-Titel | plan-release |
| `error-message` | Fehlermeldung bei Guardrail-Fehler | Bei Fehler |
