---
name: releaseflow-push
description: "Sicherer git push für feature/* oder fix/* mit ReleaseFlow-Validierung.
  ALWAYS LOAD WHEN: vor jedem git push auf feature/* oder fix/*."
---

# 1. ReleaseFlow-sicherer Push

**IMMER vor `git push` auf `feature/*` oder `fix/*` ausführen.**

## 1.1 Schritt 1: Train-Status prüfen

`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.

```powershell
$train = & "${CLAUDE_PLUGIN_ROOT}/tools/releaseflow/Get-ReleaseTrain.ps1"
```

## 1.2 Schritt 2: Entscheidung

Zuerst `TrainState` lesen (`Active`, `None`, `Unknown`); `PushAllowed` und `Phase` folgen diesem Feld. `PushAllowed` = `YES` gilt nur für die Branches in `AllowedBranches`.

| `TrainState` | `PushAllowed` | `Phase` | Aktion |
|--------------|---------------|---------|--------|
| `Unknown` | `UNKNOWN` | Unknown | GitHub war nicht erreichbar (Netz, Anmeldung, API). Nicht blind pushen: kurz warten, Abfrage wiederholen, ggf. `gh auth status` prüfen |
| `None` | `NO` | Stable/None | Kein Train (auch bei verwaistem Alpha-Tag): neuen Train starten via `plan-release.yml` |
| `Active` | `YES` | Alpha | `git push -u origin <branch>` — PR geht nach `dev/vX.Y.Z` |
| `Active` | `YES` | Freeze, Beta | Nur `fix/*`: `git push -u origin <branch>`, PR geht nach `release/vX.Y.Z`. `feature/*` nicht pushen, sondern auf den nächsten Train warten; der Guardrail blockiert den Push |

## 1.3 Schritt 3: Push ausführen

```powershell
git push -u origin <branch-name>
```

**Erlaubte Branch-Prefixes:** `feature/*` (nur Alpha) und `fix/*` — andere Prefixes werden vom CI-Guard abgelehnt.
