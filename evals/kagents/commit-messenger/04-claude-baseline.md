# Claude-Baseline 04

```text
fix(switchboard): korrekten fehlerstatus statt 200 im fallback liefern

- scheitern primär- und fallback-modell, gibt FallbackService den letzten fehlerstatus und body zurück statt 200
- tests für den fehlerpfad ohne falsches 200
```

**Begründung:** `type=fix` (falscher 200-Status im Fehlerpfad behoben), `scope=switchboard` (FallbackService), Imperativ „liefern". Tests gehören zum selben Fix — kein eigener `test`-Commit. Kopfzeile 70 Zeichen. Format nach `conventional-commits` und `hooks/commit-msg.ps1`: Beschreibung klein, Body mit `- `-Punkten, kein `Ref #`, weil der Diff keine Issue-Nummer zeigt.
