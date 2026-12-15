# Claude-Baseline 02

```text
fix(ci): release-asset-upload auf stable-tags beschränken

- pre-release-tags (-alpha, -beta, -freeze) haben kein github release und scheiterten mit "release not found"
```

**Begründung:** `type=fix` (verhindert „release not found" bei Pre-Release-Tags), `scope=ci` (Workflow), Imperativ „beschränken", Kopfzeile 57 Zeichen. Format nach `conventional-commits` und `hooks/commit-msg.ps1`: Beschreibung klein, Body mit `- `-Punkten, kein `Ref #`, weil der Diff keine Issue-Nummer zeigt.
