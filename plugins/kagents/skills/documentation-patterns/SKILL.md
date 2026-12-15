---
name: documentation-patterns
description: "Technische Dokumentation — README (Struktur, Quick Start, Badges), XML-Doc Comments (C#), Comment-Based Help (PowerShell), Parameter-Doku, Inline-Kommentare (Workarounds, Business Rules, wann/wann nicht). USE FOR: writing project READMEs and README best practices, documenting public APIs and method signatures, adding XML-Doc or Comment-Based Help, deciding when to add code comments, enforcing comment discipline. DO NOT USE FOR: changelogs or release notes (use release-notes-patterns)."
---

# 1. Documentation-Patterns

## 1.1 Welches Format wofür

| Ziel | Format |
|------|--------|
| Projekt erklären, Einstieg | `README.md` |
| Public C#-API | XML-Doc (`///`) |
| PowerShell-Funktion oder -Skript | Comment-Based Help (`<# … #>`) |
| Warum der Code so ist | Inline-Kommentar |
| Änderungen je Version | Changelog, Release Notes → Skill `release-notes-patterns` |

## 1.2 Grundregeln

- **Sprache:** Deutsch, in englischsprachigen Projekten Englisch; je Datei einheitlich
- **Code-Beispiele** müssen kompilieren bzw. laufen, kein Pseudocode
- **Technisch präzise:** keine Marketing-Sprache, keine Prosa-Wüsten, nicht akademisch
- **Neben dem Code:** nicht in ein separates Wiki; versioniert mit den Releases
- **Aktuell halten:** Doku ändert sich im selben PR wie der Code, bei Breaking Changes Pflicht
- **Review:** Doku wird wie Code reviewt
- **Verlinken statt kopieren:** Issues, PRs, weiterführende Doku

## 1.3 README

Reihenfolge: Titel mit einem Satz → Badges → Inhaltsverzeichnis (nur bei langen READMEs) → Beschreibung (Problem, Lösung, Zielgruppe) → Voraussetzungen → Quick Start (kopierbar, in 5 Minuten lauffähig) → Konfiguration → Verwendung mit 2–3 lauffähigen Beispielen → Architektur kurz → Contributing → Lizenz. Details gehören in verlinkte Dokumente, nicht ins README.

## 1.4 XML-Doc (C#)

- Jeder öffentliche Typ und Member hat mindestens `<summary>`: beginnt mit einem Verb, ganze Sätze
- `<param>` für jeden Parameter mit Einheit, gültigem Bereich und Default
- `<returns>` außer bei `void` und `Task` ohne Ergebnis
- `<exception cref="…">` mit der Bedingung, unter der sie fliegt
- `<example>` mit `<code>` bei nicht trivialen APIs: 3–5 Zeilen, lauffähig
- `<GenerateDocumentationFile>true</GenerateDocumentationFile>` im Projekt; dann meldet CS1591 jeden undokumentierten öffentlichen Member

## 1.5 Comment-Based Help (PowerShell)

- Block `<# … #>` am Anfang des Funktionsrumpfs (oder direkt vor `function`)
- `.SYNOPSIS` (eine Zeile), `.DESCRIPTION`, `.PARAMETER` je Parameter, mindestens ein `.EXAMPLE` mit Erklärung, `.OUTPUTS`; bei Bedarf `.INPUTS`, `.NOTES`, `.LINK`
- Prüfen mit `Get-Help <Name> -Full`

## 1.6 Inline-Kommentare: Warum, nicht Was

**Ja:** Workaround mit Issue-Link und Bedingung zum Entfernen; nicht offensichtliche Business-Regel mit Quelle; Reihenfolge- oder Zustands-Invariante; Begründung einer Performance-Abwägung.

**Nein:** Offensichtliches (`counter++; // erhöhen`); auskommentierter Code (löschen, Git hat die Historie); `TODO` ohne Issue (stattdessen `// TODO(#1234): …`).

1–3 Zeilen, über dem erklärten Block. Braucht die Erklärung mehr, Methode mit sprechendem Namen extrahieren.

## 1.7 Vorgehen

1. Kontext klären: welcher Code, welches Issue
2. Zielgruppe: Entwickler, Endbenutzer oder Betrieb
3. Format nach 1.1 wählen und schreiben
4. Konsistenz mit der vorhandenen Doku prüfen

## 1.8 Referenzen

- [references/readme.md](references/readme.md): beim Schreiben oder Umbauen eines READMEs (Gliederung, Quick Start, Badges, Konfiguration, Beispiele)
- [references/xml-doc.md](references/xml-doc.md): beim Dokumentieren einer C#-API (vollständiges Beispiel, Tags, Parameter, Beispielcode, Checkliste)
- [references/comment-based-help.md](references/comment-based-help.md): beim Dokumentieren einer PowerShell-Funktion (Vorlage, Schlüsselwörter, Get-Help)
- [references/inline-comments.md](references/inline-comments.md): wenn unklar ist, ob und wie kommentiert wird (Beispiele gut und schlecht, Dichte, Pflege)
