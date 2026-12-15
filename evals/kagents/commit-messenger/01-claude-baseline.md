# Claude-Baseline 01

```text
fix(switchboard): /config-endpoint auf development-umgebung beschränken

- /config gab die optionen bisher in jeder umgebung aus, jetzt nur noch unter IsDevelopment()
```

**Begründung:** `type=fix` (Verhalten korrigiert: Endpoint vorher immer aktiv), `scope=switchboard` (Program.cs der .NET-App), Imperativ „beschränken", Kopfzeile 71 Zeichen. Format nach `conventional-commits` und `hooks/commit-msg.ps1`: Beschreibung klein, Body mit `- `-Punkten, kein `Ref #`, weil der Diff keine Issue-Nummer zeigt.
