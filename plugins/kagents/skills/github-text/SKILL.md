---
name: github-text
description: "Texte, Relationen und Labels von GitHub-Issues, PRs und Kommentaren per Werkzeug schreiben und zurücklesen (UTF-8, Exitcodes, Phasen-Label-Sperre). Laden beim Anlegen oder Ändern von Issue-, PR- oder Kommentartext, beim Setzen von Blockern („blocked by“) und beim Setzen oder Entfernen von Labels, statt `gh issue create`, `gh pr comment` oder `gh issue edit` von Hand."
---

# 1. GitHub-Texte und -Relationen schreiben

`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.

Zwei Werkzeuge (`Set-GhText.ps1`, `Set-GhRelation.ps1`) im Ordner `tools/github` des Plugins schreiben nach GitHub und lesen das Ergebnis über einen zweiten `gh api`-Aufruf zurück. Ohne `-Repository` gilt das Repository des Arbeitsordners bzw. `GH_REPO`.

## 1.1 Text: Set-GhText.ps1

Der Text kommt immer aus einer UTF-8-Datei, nie aus einer Variable oder einem Argument.

```powershell
$t = "${CLAUDE_PLUGIN_ROOT}/tools/github/Set-GhText.ps1"
& $t -New -Title 'fix(api): Beispiel' -TextFile ./issue.md -Labels bug -Milestone v1.2.0
& $t -Comment -Number 12 -TextFile ./kommentar.md
& $t -Replace -Number 12 -TextFile ./text.md
& $t -Replace -Number 12 -TextFile ./text.md -Title ./titel.txt   # Titel zusätzlich ersetzen
& $t -InsertAfter -Number 12 -After '## Ziel' -Lines ./zusatz.md
& $t -ReplaceComment -CommentId 1234567890 -TextFile ./kommentar.md
```

- `-Title` ist eine Datei oder wörtlicher Text; ein nicht vorhandener Pfad auf `.md`/`.txt` bricht ab. Ein wörtlicher Titel mit Befehlstext (z. B. „gh pr merge“, „git push“) blockiert der Wächter in ReleaseFlow-Repos vorsichtshalber; dann den Titel als Datei übergeben (`-Title ./titel.txt`).
- `-InsertAfter` fügt nur ein, wenn die Ankerzeile (getrimmt) genau einmal im Text steht.
- Referenzlisten brauchen je Nummer ein Schlüsselwort (`Closes #1, Closes #2`): Das funktioniert in `alpha-release.yml` und `beta-release.yml`; `beta-release.yml` labelt bei einer Aufzählung (`Refs #1, #2`, `Closes #1, and #2`) nur die erste Nummer. Codespans und Zitate zählen nicht.
- `-New -Labels` sperrt wie Set-GhRelation die Labels aus `-ProtectedLabels` (Standard `phase:in-alpha`, `phase:in-beta`, Exitcode 2, nichts geschrieben) und liest die Labels zurück: Verwirft GitHub eines (z. B. ohne Push-Recht, ohne Meldung), endet das Werkzeug mit Exitcode 1.

## 1.2 Relationen und Labels: Set-GhRelation.ps1

```powershell
$r = "${CLAUDE_PLUGIN_ROOT}/tools/github/Set-GhRelation.ps1"
& $r -AddBlocker -Number 12 -Blocker 10      # #12 ist durch #10 blockiert
& $r -RemoveBlocker -Number 12 -Blocker 10
& $r -AddLabel -Number 12 -Label bug
& $r -RemoveLabel -Number 12 -Label phase:in-beta
```

Idempotent: ist der Zielzustand schon erreicht, wird nichts geschrieben. `-AddLabel` setzt nur Labels, die es im Repository gibt, und nie die Labels aus `-ProtectedLabels` (Standard `phase:in-alpha`, `phase:in-beta`): Phasen-Labels setzt nur ReleaseFlow. Entfernen ist erlaubt.

## 1.3 Exitcodes

| Code | Bedeutung |
|------|-----------|
| 0 | Ok: zurückgelesen identisch (oder Zielzustand schon vorhanden) |
| 1 | Abweichung: geschrieben, Rücklesen weicht ab (auch fehlende Labels). Auch: Parameter nicht bindbar, aber nur bei Aufruf über `pwsh -File`; mit `& $t` in einer Sitzung kommt stattdessen eine Ausnahme |
| 2 | Abgebrochen: Vorprüfung fehlgeschlagen, nichts geschrieben |
| 3 | Fehler: `gh` gescheitert (auch 404) oder unerwartet |

Bei 1 und 3 ist eventuell schon geschrieben: am Issue nachsehen, nicht blind wiederholen.

## 1.4 Fallen

- Mehrzeiliger Text in einer PowerShell-Variable oder als `--body` verliert Umlaute, Emoji und Zeilenumbrüche je nach Konsolenkodierung. Deshalb Datei plus Werkzeug.
- Dateien als UTF-8 speichern. UTF-16/32, ANSI und leere Dateien werden vor dem ersten `gh`-Aufruf abgelehnt.
- Deutsche Parameternamen (`-Neu`, `-Titel`, `-Text`, `-Nummer`, `-BlockerSetzen` …) sind Aliase der englischen.
- Jede Nummer braucht ihr eigenes Schlüsselwort (`Closes #1, Closes #2`). Bei einer Aufzählung labelt `beta-release.yml` nur die erste Nummer. Issues schließt ReleaseFlow erst mit dem Stable-PR (siehe `releaseflow-domain`, references/workflows.md).
