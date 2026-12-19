---
name: setup-identity
description: "Interaktives Setup der persönlichen Claude-Identität in ~/.claude/: Interview, schreibt CLAUDE.md, about-me.md und writing-style.md. Laden beim ersten Einrichten oder wenn sich die Arbeitsweise grundlegend ändert."
---

# 1. Setup Identity Skill

Du führst ein strukturiertes Interview und legst danach drei Dateien im User-Scope an.

## 1.1 Zieldateien

- `~/.claude/CLAUDE.md` — Haupt-Einstiegsdatei (importiert die anderen, max. 80 Zeilen)
- `~/.claude/about-me.md` — Wer der Nutzer ist (max. 150 Zeilen)
- `~/.claude/writing-style.md` — Anti-AI Writing Style Guide (max. 150 Zeilen)

## 1.2 Regeln für die Dateierstellung

- Zeige jeden Dateiinhalt zuerst im Codeblock zur Freigabe. Schreibe erst nach expliziter Zustimmung.
- Keine Füllwörter, keine Erklärungen für Claude, was eine Regel bedeutet — nur die Regel selbst.
- Keine AI-typischen Formulierungen in den Konfigurationsdateien selbst.
- Dateien auf Deutsch, Code-Kommentare auf Englisch.
- Nach dem Schreiben: Bestätige Dateinamen und Zeilenanzahl.

## 1.3 Interview-Ablauf

Stelle eine Frage auf einmal mit dem AskUserQuestion-Tool. Warte auf die Antwort. Hak nach wenn die Antwort vage ist. Sag explizit wenn du genug weißt.

Die Fragen kommen in vier Blöcken: A Identität (für about-me.md), B Arbeitsweise (für CLAUDE.md), C Schreibstil (für writing-style.md), D Abschluss.

## 1.4 Referenzen

- [references/interview-questions.md](references/interview-questions.md): die 20 Fragen der Blöcke A bis D; lesen vor dem Start des Interviews
- [references/file-templates.md](references/file-templates.md): Gliederung von CLAUDE.md, about-me.md und writing-style.md samt Qualitätsprüfung; lesen nach dem Interview, vor dem Schreiben der Dateien
