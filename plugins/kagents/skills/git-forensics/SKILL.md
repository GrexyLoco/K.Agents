---
name: git-forensics
description: "Git-Historie mit blame, bisect und pickaxe. Laden bei der Frage, wann, warum oder von wem eine Änderung kam."
---

# 1. Git-Forensics Skill

## 1.1 Übersicht

Dieses Skill behandelt systematische Git-Analyse um herauszufinden, wann Änderungen eingeführt wurden, welche Issues sie betreffen und wie sie zusammenhängen. Es umfasst Conventional Commits Enforcement und automatische Changelog-Generierung.

## 1.2 Workflow

1. **Frage verstehen:** Wann? Wer? Warum? Welches Issue?
2. **Passende Methode:** blame, log, bisect, diff wählen
3. **Analyse:** Git-Befehle ausführen
4. **Ergebnis:** Commit, Autor, Datum, Issue-Referenz dokumentieren
5. **Bei Bedarf:** Handoff an Developer für Fix

## 1.3 Kernbefehle

```bash
# Wann kam der Text rein? (Pickaxe)
git log --all -S "searchtext" --oneline --date=short --format="%h %ad %s"

# Wer änderte diese Zeile zuletzt?
git blame -L 42,42 path/to/file.cs

# Seit wann existiert der Bug? (automatischer Bisect)
git bisect start
git bisect bad HEAD
git bisect good v1.0.0
git bisect run dotnet test --filter "TestName"
```

## 1.4 Conventional Commits

Vorlage (Pflicht, Hook commit-msg.ps1):
```
<type>(<scope>): <beschreibung, klein beginnend>

- <was geändert, warum>

Ref #<issue>
```

Beispiel:
<!-- commit-msg-example -->
```
feat(api): benutzer-endpoint mit pagination

- pagination über limit und offset

Ref #42
```

**Verboten:**
- „fix", „update", „changes", „stuff", „wip" als alleinige Message
- Commits ohne Type-Prefix
- Scope fehlt bei Monorepo-Änderungen
- Breaking Changes ohne `!` oder `BREAKING CHANGE:` Footer

## 1.5 Changelog-Generierung

Regeln, Tag-Muster und git-Befehle stehen nur im Skill `release-notes-patterns`, [references/changelog.md](../release-notes-patterns/references/changelog.md). Hier nicht wiederholen.

## 1.6 Regeln

- Ergebnisse immer mit **konkreten Commits** belegen (SHA, Datum, Autor)
- Keine Vermutungen — nur Git-Historie zeigen
- Bisect: Reproduzierbaren Test-Befehl dokumentieren
- Conventional Commits durchsetzen in Code Reviews
- Keine Code-Fixes selbst implementieren

## 1.7 Referenzen

- [references/analysis-methods.md](references/analysis-methods.md): Pickaxe, Log, Blame, Rename-Follow, manueller Bisect, Issue/PR zum Commit, Diff zwischen Releases, Autoren-Statistik; lesen bei jeder Analyse über den Kernbefehlen hinaus
- [references/release-train.md](references/release-train.md): ReleaseFlow-Branches, Tag-Typen, Release-Train-Analyse; lesen bei Fragen zu Branches, Tags oder Freeze
- [references/commit-conventions.md](references/commit-conventions.md): Types mit SemVer, Scopes, Breaking Changes, Qualitätsprüfung; lesen beim Prüfen von Commits
- [release-notes-patterns/references/changelog.md](../release-notes-patterns/references/changelog.md): Changelog aus Commits erzeugen; lesen vor jedem Changelog
- Verwandte Skills: `conventional-commits`, `releaseflow-domain`, `release-notes-patterns`
