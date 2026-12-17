# Git-Forensics: Analysemethoden

## Inhalt
1. „Wann kam diese Änderung rein?"
2. „Seit wann existiert dieser Bug?"
3. „Welches Issue/PR hat das eingeführt?"
4. „Was hat sich zwischen Releases geändert?"
5. „Wer hat zuletzt an dieser Datei gearbeitet?"

## 1. „Wann kam diese Änderung rein?"

**Pickaxe (Suche nach Code-Änderung):**
```bash
git log --all -S "searchtext" --oneline --date=short --format="%h %ad %s"
```

Findet alle Commits, die die Zeile hinzugefügt oder entfernt haben.

**Log mit Commit-Messages:**
```bash
git log --all --grep="suchtext" --oneline
```

Sucht in Commit-Message nach Keyword.

**Blame für spezifische Zeile:**
```bash
git blame -L 42,42 path/to/file.cs
```

Zeigt wer zuletzt diese Zeile geändert hat.

**Follow mit Renames:**
```bash
git log --follow -p path/to/file.cs
```

Trackt Datei auch wenn sie umbenannt wurde.

## 2. „Seit wann existiert dieser Bug?"

**Automatischer Bisect:**
```bash
git bisect start
git bisect bad HEAD
git bisect good v1.0.0
git bisect run dotnet test --filter "TestName"
```

Bisect findet automatisch den ersten Bad-Commit durch Binärsuche.

**Manueller Bisect:**
```bash
git bisect start
git bisect bad
git bisect good abc123
# Test und prüfen
git bisect good  # oder git bisect bad
# ... bis Commit gefunden
```

## 3. „Welches Issue/PR hat das eingeführt?"

1. Commit via `git blame` oder `git log -S` finden
2. Commit-Message auf Issue-Referenzen prüfen (`#42`, `fixes #42`)
3. PR suchen, der diesen Commit enthält: `gh pr list --search <sha> --state merged` oder `gh api "repos/{owner}/{repo}/commits/<sha>/pulls"` (Endpunkt in Anführungszeichen, sonst scheitert PowerShell an den Klammern)
4. Issue aus PR-Beschreibung oder Linked Issues extrahieren

## 4. „Was hat sich zwischen Releases geändert?"

```bash
# Commits zwischen Tags
git log --oneline v1.0.0..v1.1.0

# Nur Dateien die geändert wurden
git diff --stat v1.0.0..v1.1.0

# Änderungen gruppiert nach Autor
git shortlog v1.0.0..v1.1.0

# Nur feat und fix Commits
git log --oneline v1.0.0..v1.1.0 --grep="^feat"
git log --oneline v1.0.0..v1.1.0 --grep="^fix"
```

## 5. „Wer hat zuletzt an dieser Datei gearbeitet?"

```bash
# Letzte 10 Änderungen an einer Datei
git log --follow --oneline -10 path/to/file.cs

# Autoren-Statistik
git shortlog -sn --all -- path/to/file.cs
```

