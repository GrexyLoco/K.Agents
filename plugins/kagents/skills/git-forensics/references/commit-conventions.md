# Git-Forensics: Commit-Konventionen prüfen

## Inhalt
1. Types und SemVer
2. Scopes
3. Breaking Changes
4. Qualität der Commit-Message

Abschnitt in Changelogs: [release-notes-patterns/references/changelog.md](../../release-notes-patterns/references/changelog.md), Abschnitt 2. Dort steht die Zuordnung Commit-Typ zu Abschnitt nur einmal.

## 1. Types und SemVer

| Type | Beschreibung | SemVer |
|------|-------------|--------|
| `feat` | Neues Feature | MINOR |
| `fix` | Bugfix | PATCH |
| `docs` | Nur Dokumentation | — |
| `style` | Formatierung, kein Code-Change | — |
| `refactor` | Weder Feature noch Fix | — |
| `perf` | Performance-Verbesserung | PATCH |
| `test` | Tests hinzufügen/ändern | — |
| `chore` | Build, Dependencies | — |
| `ci` | CI/CD Konfiguration | — |

## 2. Scopes (projektspezifisch)

- **Modules:** `blazor`, `maui`, `api`, `efcore`, `aspire`
- **Automation:** `ci`, `cd`, `actions`, `github`
- **Scripting:** `ps`, `pwsh` (PowerShell)
- **Infrastructure:** `infra`, `azure`, `docker`
- **Documentation:** `docs`

## 3. Breaking Changes

<!-- commit-msg-example -->
```
feat(api)!: fehlerformat auf rfc 7807 umgestellt

- /api/users liefert ProblemDetails statt ErrorResponse

BREAKING CHANGE: Client-Code auf ProblemDetails umstellen.
```

Nutze `!` vor dem Doppelpunkt oder `BREAKING CHANGE:` Footer für MAJOR-Version.

## 4. Commit-Message-Qualität Validierung

**Verboten:**
- „fix", „update", „changes", „stuff", „wip" als alleinige Message
- Commits ohne Type-Prefix
- Scope fehlt bei Monorepo-Änderungen
- Breaking Changes ohne `!` oder `BREAKING CHANGE:` Footer

**Gut** (Kopfzeilen):
- `feat(blazor): benutzer-tabelle mit sortierung`
- `fix(api): null-reference bei leerem query-parameter`
- `chore(ci): build-cache für nuget-pakete aktiviert`

