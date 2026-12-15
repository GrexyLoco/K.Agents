# Claude-Baseline 05

```text
chore(plugin): manifest-versionen auf striktes semver migrieren

- version in den vier manifest-dateien ohne v-präfix (1.18.0 statt v1.17.0)
```

**Begründung:** `type=chore` (Wartung, keine Verhaltensänderung), `scope=plugin` (4 Manifest-JSONs), Imperativ „migrieren", Kopfzeile 63 Zeichen. Format nach `conventional-commits` und `hooks/commit-msg.ps1`: Beschreibung klein, Body mit `- `-Punkten, kein `Ref #`, weil der Diff keine Issue-Nummer zeigt.
