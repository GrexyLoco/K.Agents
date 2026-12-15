---
name: conventional-commits
description: "Conventional Commits — type/scope/description format (feat, fix, docs, refactor, perf, test, chore, ci), breaking changes, scopes (.NET, CI/CD, PowerShell), SemVer mapping. USE FOR: writing commit messages, validating commit format, understanding version-bump rules. DO NOT USE FOR: release process or branching (use releaseflow-domain) or changelogs (use release-notes-patterns)."
---

# 1. Conventional Commits

## 1.1 Format (prüft hooks/commit-msg.ps1)
```
<type>(<scope>): <beschreibung>

- <was geändert, warum>

Ref #<issue>
```

## 1.2 Types
| Type | SemVer | Beschreibung |
|------|--------|-------------|
| `feat` | MINOR | Neues Feature |
| `fix` | PATCH | Bugfix |
| `docs` | — | Dokumentation |
| `style` | — | Formatierung |
| `refactor` | — | Code-Umbau |
| `perf` | PATCH | Performance |
| `test` | — | Tests |
| `chore` | — | Build/Deps |
| `ci` | — | CI-Konfiguration |

## 1.3 Scopes
- `.NET:` `blazor`, `maui`, `api`, `efcore`, `aspire`
- `CI/CD:` `ci`, `cd`, `actions`
- `PowerShell:` `ps`, `pwsh`
- `Infra:` `infra`, `azure`

## 1.4 Breaking Changes (MAJOR)
`!` vor dem Doppelpunkt oder Footer `BREAKING CHANGE: <Migrationspfad>`.

## 1.5 Verboten
- Generische Texte: „fix", „update", „changes", „stuff", „wip"
- Fehlender Type oder (im Monorepo) Scope
- Beschreibung mit Großbuchstabe am Anfang
- Body ohne Leerzeile davor oder ohne `- `-Punkte
- `Closes #`/`Fixes #`: nur `Ref #`

## 1.6 Beispiel
<!-- commit-msg-example -->
```
feat(blazor): benutzer-tabelle mit sortierung

- spalten per klick auf- und absteigend sortierbar

Ref #42
```
