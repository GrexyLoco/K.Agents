# Changelog

Ergänzt Abschnitt 1.4 der [SKILL.md](../SKILL.md). Format: [Keep a Changelog 1.1.0](https://keepachangelog.com/de/1.1.0/), Commits: [Conventional Commits](https://www.conventionalcommits.org/de/).

## Inhalt

1. Vorlage
2. Commit-Typ → Abschnitt
3. Commits sammeln
4. Breaking Changes in Commits
5. Issue-Referenzen

## 1. Vorlage

```markdown
# Changelog

Alle wesentlichen Änderungen an diesem Projekt werden in dieser Datei dokumentiert.

Das Format basiert auf [Keep a Changelog](https://keepachangelog.com/de/1.1.0/),
das Projekt folgt [Semantic Versioning](https://semver.org/lang/de/).

## [Unreleased]

## [1.2.0] - 2026-03-21

### Breaking Changes
- `/api/v1/legacy` entfernt (#40)
  - Migration: `/api/v2/` statt `/api/v1/` verwenden

### Added
- Benutzer-Export als CSV (#42)
- Health-Check-Endpoint für das Monitoring (#45)

### Changed
- API-Fehler im Format RFC 7807 Problem Details (#43)

### Deprecated
- `GET /api/v2/users?all=true`, wird in 2.0.0 entfernt (#46)

### Removed
- Veralteter Endpoint `/api/v1/legacy` (#40)

### Fixed
- Datumsformat in der Benutzeransicht (#44)

### Security
- Verwundbares NuGet-Paket X aktualisiert (CVE-2026-12345)

## [1.1.0] - 2026-03-01

[Unreleased]: https://github.com/OWNER/REPO/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/OWNER/REPO/compare/v1.1.0...v1.2.0
```

Regeln aus Keep a Changelog: neueste Version zuerst, Datum nach ISO 8601, `[Unreleased]` immer oben, Versionen als Vergleichslinks, zurückgezogene Versionen als `## [0.0.5] - 2014-12-13 [YANKED]`. Die Abschnittsnamen sind die sechs englischen Typen; der Text darunter folgt der Projektsprache. `Breaking Changes` ist eine verbreitete Ergänzung und steht immer zuerst.

## 2. Commit-Typ → Abschnitt

| Commit | Abschnitt | Hinweis |
|--------|-----------|---------|
| `feat` | Added | neue Funktion |
| `fix` | Fixed | Bugfix |
| `perf` | Changed | nur, wenn für Nutzer sichtbar; Keep a Changelog kennt kein „Improved" |
| `refactor` | Changed | nur, wenn für Nutzer sichtbar |
| `!` oder `BREAKING CHANGE:` | Breaking Changes | mit Migration; darf zusätzlich unter Changed oder Removed stehen |
| Abkündigung | Deprecated | aus dem PR-Text, kein eigener Commit-Typ |
| Entfernen | Removed | aus dem PR-Text |
| Sicherheitsfix | Security | meist `fix` mit CVE oder Advisory |
| `docs`, `style`, `test`, `chore`, `ci` | — | weglassen (optional eigener Abschnitt Documentation) |

## 3. Commits sammeln

Bereich ab dem letzten Stable-Tag `vX.Y.Z`. Das Muster überspringt Smart Tags wie `v1` oder `v1.2`, `--exclude '*-*'` Pre-Release-Tags wie `v1.2.0-alpha3`; `--no-merges` blendet Merge-Commits aus, deren Text die PR-Titel wiederholt:

```bash
last=$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' --exclude '*-*')

# Features
git log "$last..HEAD" --no-merges -E --grep='^feat(\(.+\))?!?:' --format='%h %s'

# Fixes und Performance
git log "$last..HEAD" --no-merges -E --grep='^(fix|perf)(\(.+\))?!?:' --format='%h %s'

# Umbauten (nur für Nutzer sichtbare übernehmen; chore bleibt draußen)
git log "$last..HEAD" --no-merges -E --grep='^refactor(\(.+\))?!?:' --format='%h %s'
```

`-E` schaltet erweiterte reguläre Ausdrücke ein; die Alternative `\|` in Basis-Ausdrücken ist eine GNU-Erweiterung und nicht überall verfügbar. `--grep` prüft jede Zeile der Nachricht; `^` verankert am Zeilenanfang.

## 4. Breaking Changes in Commits

Erkennbar am `!` vor dem Doppelpunkt oder am Footer `BREAKING CHANGE:`:

<!-- commit-msg-example -->
```
feat(api)!: status-feld in state umbenannt

- antwortformat der api vereinheitlicht

BREAKING CHANGE: Clients lesen `state` statt `status`.
Ref #84
```

```bash
git log "$last..HEAD" --no-merges -E --grep='^[a-z]+(\(.+\))?!:' --grep='^BREAKING[ -]CHANGE:' --format='%h %s'
```

Mehrere `--grep` verknüpft git mit ODER. Der Changelog-Eintrag übernimmt den Migrationshinweis aus dem Footer.

## 5. Issue-Referenzen

Nummern stehen im Body (`Ref #84`), nicht nur in der Kopfzeile; deshalb den ganzen Text lesen (`%B`):

```bash
git log "$last..HEAD" --format=%B | grep -oE '#[0-9]+' | sort -u
```

```powershell
$last = git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' --exclude '*-*'
git log "$last..HEAD" --format=%B |
    Select-String -Pattern '#\d+' -AllMatches |
    ForEach-Object { $_.Matches.Value } | Sort-Object -Unique
```

Format im Changelog: `[#84](https://github.com/OWNER/REPO/issues/84)`; GitHub verlinkt `#84` in Release-Texten auch selbst.
