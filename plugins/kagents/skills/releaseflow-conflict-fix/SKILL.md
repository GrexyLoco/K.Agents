---
name: releaseflow-conflict-fix
description: "ReleaseFlow-spezifischen Merge-Konflikt-Workflow ausführen — fix/-Branch,
  Konflikt-Behebung, Push; PR nur mit -CreatePr und nie mit auto-merge. LOAD WHEN: PR
  zeigt DIRTY-Status, 'not mergeable', Merge-Konflikte zwischen release/* und master."
---

# 1. ReleaseFlow Merge-Konflikt-Fix

`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.

Zweistufiger Workflow — NIEMALS direkt auf `release/*` pushen.

## 1.1 Phase 1: Konflikte identifizieren

```powershell
& "${CLAUDE_PLUGIN_ROOT}/tools/releaseflow/Invoke-ReleaseConflictFix.ps1" `
    -ReleaseBranch "release/vX.Y.Z" `
    -Prepare
```

Das Script erstellt einen `fix/conflict-*`-Branch und zeigt die Konflikt-Dateien.

## 1.2 Phase 2: Konflikte beheben und pushen

1. Konflikt-Dateien mit Edit-Tool lösen
2. Dann:
```powershell
& "${CLAUDE_PLUGIN_ROOT}/tools/releaseflow/Invoke-ReleaseConflictFix.ps1" `
    -ReleaseBranch "release/vX.Y.Z" `
    -Complete
```

Das Script committet und pusht den `fix/`-Branch. Es legt **keinen PR** an und schaltet **kein Auto-Merge** ein. Den PR legt `auto-pr.yml` an.

Sicherheitsprüfungen vor Commit und Push: Das Script verweigert (ohne etwas zu ändern), wenn der Branch kein `fix/`-Branch ist, kein Merge läuft und der Branch keine Commits über `origin/release/vX.Y.Z` hat, geänderte Dateien (auch mit `git add` gestagte) Konfliktmarker enthalten oder Binär-/modify-delete-Konflikte ohne Entscheidung offen sind (`git add <datei>` oder `git rm <datei>`). Es staget nur verfolgte Änderungen und Konflikt-Dateien, nie `git add -A`; unversionierte Dateien nennt es in einer Warnung. Alle git-Aufrufe laufen vom Repo-Root (auch beim Start im Unterordner), und bereits committete Merge-Commits werden vor dem Push auf neue Konfliktmarker geprüft. Nach einem Push-Fehler oder bei `-Complete` gefolgt von `-Complete -CreatePr` überspringt es den schon vorhandenen Commit und pusht nur.

## 1.3 Wann `-CreatePr`?

| Situation | Vorgehen |
|-----------|----------|
| Nach dem Freeze | `-Complete` genügt: `auto-pr.yml` legt den PR gegen `release/vX.Y.Z` an |
| Vor dem Freeze | `auto-pr.yml` zielt auf `dev/vX.Y.Z`, der Fix käme nicht in den Release-Branch: `-Complete -CreatePr` |
| Repo ohne `auto-pr.yml` | `-Complete -CreatePr` |

```powershell
& "${CLAUDE_PLUGIN_ROOT}/tools/releaseflow/Invoke-ReleaseConflictFix.ps1" `
    -ReleaseBranch "release/vX.Y.Z" `
    -Complete -CreatePr
```

`-CreatePr` legt den PR gegen den Release-Branch an (Titel `fix(release): merge-konflikte <release> <- <source>`), nie mit Auto-Merge. Gibt es für den Branch schon einen PR (`auto-pr.yml` ist oft schneller), meldet das Script dessen URL und Basis; weicht die Basis vom Release-Branch ab, warnt es und ändert den PR nicht. `-CreatePr` ohne `-Complete` ist ein Fehler.

Gemergt wird nie automatisch und nie von der KI ohne ausdrücklichen Befehl des Users.

## 1.4 Anti-Pattern ⚠️

**NIEMALS:** `git push origin release/*` — release-Branches sind OFF-LIMITS für direkte Pushes.
