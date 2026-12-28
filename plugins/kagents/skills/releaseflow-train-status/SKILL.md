---
name: releaseflow-train-status
description: "Aktuellen ReleaseFlow-Train abfragen: Phase, erlaubte Branches, Milestone, blockierende Issues. IMMER LADEN BEI: Fragen nach dem aktuellen Train oder Zug, der Phase, ob ein Push erlaubt ist, oder Freeze-Readiness."
---

# 1. ReleaseFlow Train-Status

`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.

Führe aus:
```powershell
& "${CLAUDE_PLUGIN_ROOT}/tools/releaseflow/Get-ReleaseTrain.ps1"
```

Ohne Parameter gilt die höchste Version; laufen weitere Trains, nennt sie eine Warnung. `-Version X.Y.Z`
fragt genau einen Train ab und weicht nie auf einen anderen aus, `-All` liefert alle aktiven. Maßgeblich
ist der Milestone des Vorgangs.

Ein Train ist aktiv, wenn offener Milestone `vX.Y.Z`, Draft-Release `vX.Y.Z` sowie die Branches
`dev/vX.Y.Z` und `release/vX.Y.Z` vorhanden sind. Ein frisch geplanter Train ohne Alpha-Tag zählt
als aktiv (Phase `Alpha`); ein Stable-Release ohne offenen Milestone nicht. Das Feld `TrainState`
nennt das Ergebnis: `Active`, `None` oder `Unknown` (API-, Anmelde- oder Netzwerkfehler).
Die Felder folgen `TrainState`: bei `None` sind `PushAllowed` = `NO`, `AllowedBranches` = `none` und
`AllowedTarget` leer (Phase `Stable` oder `None`, auch bei einem verwaisten Alpha-Tag); bei `Unknown`
sind `PushAllowed` = `UNKNOWN`, `AllowedBranches` = `unknown`, `Phase` = `Unknown`. Bei `UNKNOWN` war GitHub
nicht erreichbar: später erneut abfragen, nicht blind pushen.
Draft-Releases sehen nur Nutzer mit Schreibrecht: ohne sie ist `DraftVisible` = `False`, und der
Train wird aus Milestone und Branches erkannt. Der Push-Guardrail nutzt dieselbe Regel und blockiert nach
dem Freeze zusätzlich `feature/*`.

Interpretiere den Output:

| Phase | Bedeutung | Erlaubte Branches | Nächster Schritt |
|-------|-----------|-------------------|-----------------|
| `None` | Kein Train aktiv | — | `plan-release.yml` dispatchen |
| `Alpha` | Alpha-Phase | `feature/*, fix/*` → `dev/vX.Y.Z` | Feature-Branches mergen |
| `Freeze` | Feature-Freeze (Tag `vX.Y.Z-freeze`, dazu gibt es kein Release) | nur `fix/*` → `release/vX.Y.Z` | Nur Bugfixes |
| `Beta` | Beta-Phase | nur `fix/*` → `release/vX.Y.Z` | Nur Bugfixes |
| `Stable` | Kein aktiver Train | — | Neues `plan-release` starten |
| `Unknown` | GitHub nicht erreichbar (`PushAllowed` = `UNKNOWN`) | — | Erneut abfragen, nicht blind pushen |

**BlockingIssues vorhanden?** → Freeze noch nicht möglich (alle Issues brauchen Label `phase:in-alpha`).

**PushAllowed = YES?** → Gilt nur für `AllowedBranches`. In `Freeze` und `Beta` steht dort `fix/* only`: kein `feature/*` pushen, der Guardrail blockiert es.

**PushAllowed = NO?** → Kein Train aktiv: Ursache aus `TrainReason` lesen, korrigieren, erneut prüfen. Mit `-Version` gilt `None` nur für diese Version: `TrainReason` lesen, deswegen keinen neuen Train starten.
