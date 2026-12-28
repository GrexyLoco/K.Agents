# ReleaseFlow: Train-Status prüfen

## Inhalt
1. Train-Status prüfen (konkrete Befehle)

## 1. Train-Status prüfen (konkrete Befehle)

```powershell
# Aktive Releases / Phase bestimmen
gh release list --repo OWNER/REPO --limit 10

# Aktiven Train ermitteln: eine Regel für Guardrail und Get-ReleaseTrain.ps1
# (offener Milestone vX.Y.Z + Draft-Release vX.Y.Z + dev/- und release/-Branch).
# Draft-Releases sehen nur Nutzer mit Schreibrecht; ohne sie entscheiden Milestone und Branches.
# Plugin-Skript tools/releaseflow/Get-ReleaseTrain.ps1 (Parameter -Repo OWNER/REPO, optional -ActiveOnly)
# -Version X.Y.Z: genau dieser Train, ohne Ausweichen; -All: alle aktiven Trains, aufsteigend nach Version

# Freeze-Status prüfen (Tag vorhanden?)
gh api repos/OWNER/REPO/git/refs/tags --jq '.[].ref' | grep freeze

# Offene PRs im Train
gh pr list --repo OWNER/REPO --state open

# CI-Status letzter Workflows
gh run list --repo OWNER/REPO --limit 5
```

**Phase erkennen:**

| Letzter Tag-Suffix | Aktuelle Phase |
|--------------------|----------------|
| `-alphaN` | Alpha läuft |
| `-freeze` | Freeze abgeschlossen, Beta bereit |
| `-betaN` | Beta läuft |
| (clean, z.B. `v1.2.0`) | Stable; ob schon ein neuer Train läuft, zeigt nur die Regel für den aktiven Train oben |

**Polling:** CI ~2 Min nach Commit prüfen, dann alle ≥ 5 Min; Phase-Progression ~1 Min nach Merge, dann alle ≥ 3 Min.
