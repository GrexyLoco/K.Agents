# Claude-Baseline 03

```text
docs(install): duplikat-schutz für install und update dokumentieren

- bei installiertem copilot-plugin kopiert Install-KAgentsVS.ps1 keine agents und bereinigt nur bekannte legacy-dateien
- hinweis: pro ide nur eine agent-quelle verwenden
```

**Begründung:** `type=docs` (reine Doku-Ergänzung in INSTALLATION.md), `scope=install`, Imperativ „dokumentieren", Kopfzeile 67 Zeichen. Format nach `conventional-commits` und `hooks/commit-msg.ps1`: Beschreibung klein, Body mit `- `-Punkten, kein `Ref #`, weil der Diff keine Issue-Nummer zeigt.
