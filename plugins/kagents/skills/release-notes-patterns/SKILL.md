---
name: release-notes-patterns
description: "Release Notes und Changelogs — user-fokussierte Release Notes, Audience-Perspektive, Breaking-Change-Kommunikation, Keep-a-Changelog-Format, Changelog aus Conventional Commits (feat → Added, fix → Fixed), Issue-Referenzen. USE FOR: writing release notes, planning user communication, understanding user-centric documentation, generating or structuring changelogs from commits, extracting issue references. DO NOT USE FOR: commit format validation (use conventional-commits) or tags, versions and release process (use releaseflow-domain)."
---

# 1. Release-Notes-Muster

## 1.1 Zwei Texte, zwei Leser

| | Release Notes | Changelog (`CHANGELOG.md`) |
|---|---|---|
| Leser | Benutzer, Admins, Betrieb | Entwickler, Paketnutzer |
| Inhalt | was sich für den Leser ändert | jede nennenswerte Änderung je Version |
| Quelle | Changelog und PRs, umformuliert | Conventional Commits und PRs |

## 1.2 Release Notes

**Kernfrage:** Was hat sich für den Benutzer geändert? Nicht: wie es umgesetzt wurde.

- Gut: „Exports können jetzt als ZIP-Datei heruntergeladen werden", „Datumsangaben in der API folgen jetzt ISO 8601 (bisher nur Ticks)", „Listenseiten laden 40 % schneller"
- Nicht: „Refactored DbContext factory", „Updated System.Collections.Immutable to 9.0", „Reduced allocations in query parser", „Refactored authentication service"

Abschnitte: Neue Features, Verbesserungen, Bugfixes, Breaking Changes, Sicherheit, Installation/Downloads. Je Rolle schreiben: Endbenutzer (was kann ich Neues?), Admin (was muss ich konfigurieren?), Entwickler (welche API ändert sich?), Betrieb (was braucht Deployment oder Upgrade?).

## 1.3 Breaking Changes (immer vollständig)

1. **Was** ändert sich, kurz und klar
2. **Warum:** fachlicher oder technischer Grund
3. **Migration:** Schritt für Schritt oder Link
4. **Frist:** bis wann die alte Variante unterstützt wird

Im Changelog stehen sie ganz oben in der Version.

## 1.4 Changelog nach Keep a Changelog

- Neueste Version zuerst, darüber immer `## [Unreleased]`; Kopf `## [1.2.0] - 2026-03-21` (ISO 8601)
- Nur die sechs Abschnitte `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`; dazu `Breaking Changes` als erster Abschnitt
- Commit → Abschnitt: `feat` → Added, `fix` → Fixed, sichtbares `perf`/`refactor` → Changed, `!` oder `BREAKING CHANGE:` → Breaking Changes, `docs`/`style`/`test`/`chore`/`ci` meist weglassen
- Jede Zeile mit Issue- oder PR-Link (`#42`)
- Zurückgezogene Version bleibt mit `[YANKED]` stehen

## 1.5 ReleaseFlow-Repos

Tags, Versionen und GitHub-Releases legt ReleaseFlow an (Skill `releaseflow-domain`): keine Tags oder Releases von Hand. Pre-Release-Tags (`-alphaN`, `-betaN`, `-freeze`) sind keine Changelog-Versionen; Commits ab dem letzten Stable-Tag sammeln. Versionsnummern nach [SemVer](https://semver.org/lang/de/): MAJOR = Breaking Change, MINOR = neue Funktion, abwärtskompatibel, PATCH = Bugfix ohne API-Änderung.

## 1.6 Checkliste

- [ ] Kein leerer Abschnitt
- [ ] Keine Buzzwords („Enhanced", „Improved") ohne Details
- [ ] Breaking Changes mit Migrationsanleitung und Frist
- [ ] Alle Links funktionieren (Doku, Issues, Downloads)
- [ ] Für jede betroffene Rolle verständlich

## 1.7 Referenzen

- [references/release-notes.md](references/release-notes.md): beim Schreiben von Release Notes (Vorlage, Rollen-Tabelle, Breaking-Change-Beispiel, Verweis auf den Changelog)
- [references/changelog.md](references/changelog.md): beim Anlegen oder Generieren eines Changelogs (Vorlage, Zuordnung, git-Befehle, Breaking-Change-Commits, Issue-Links)
