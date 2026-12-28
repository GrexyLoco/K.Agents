---
name: releaseflow-domain
description: "K.Actions.ReleaseFlow-Prozess: Branching (feature → dev → release → main), Phasen Alpha, Freeze, Beta, Stable, Guardrails G1–G5, Grenzen der KI. IMMER LADEN BEI: Aufträgen, die ReleaseFlow, Release Train, Alpha, Freeze, Beta, Stable, Promotion-PR, Guardrail, auto-pr, plan-release, Phasenerkennung oder Tag-Strategie erwähnen. Release Notes: release-notes-patterns verwenden."
---

# 1. ReleaseFlow – Domänenwissen

## 1.1 Branching, Phasen, erlaubte Branches

```
feature/*, fix/* → dev/vX.Y.Z → release/vX.Y.Z → master/main
fix/* → release/vX.Y.Z; nach Stable: Backflow-PRs → offene dev/* + release/*
```

Aktiver Train: offener Milestone `vX.Y.Z` + Draft-Release `vX.Y.Z` + `dev/`- und `release/`-Branch, nicht der letzte Tag. Phase nach seinem letzten Tag: `vX.Y.Z-alphaN` Alpha, `vX.Y.Z-freeze` Freeze abgeschlossen (Beta bereit), `vX.Y.Z-betaN` Beta; `vX.Y.Z` ist Stable. Alpha und Beta ohne Punkt.

Ab `vX.Y.Z-freeze` nimmt der Train kein `feature/*` mehr an, nur `fix/*`.

**Versetzte Trains** (K.Actions.ReleaseFlow ab v1.19.0): Neben dem eingefrorenen Train A darf B (höhere Version) in Alpha laufen; höchstens einer ist eingefroren, A geht zuerst auf Stable. `auto-pr.yml` wählt nach dem Milestone des Vorgangs; `fix/*` ohne Milestone bekommt keinen PR (Meldung nennt die offenen Trains). Jede Beta von A kommt per Draft-PR `backflow/vA-to-dev-vB` nach `dev/vB`: nur Merge-Commit (nie Squash), Konflikte im `backflow/*`-Branch lösen, nie in `dev/vB`.

`branch-prefix-guard.yml` lässt durch: `feature/*`, `fix/*` mit jeder Base (nur der Head zählt), `dev/v*` → `release/v*`, `release/v*` → `master`/`main`, Head `master`/`main` (Backflow), `backflow/*` → `dev/v*`, `release/v*`; alles andere blockiert.

## 1.2 KI-Verhalten

### 1.2.1 Was ReleaseFlow AUTOMATISCH erledigt

Bot = `k-releaseflow[bot]`.

| Aktion | Trigger | Wer |
|---|---|---|
| Alpha-Tag + Pre-Release | PR-Merge auf `dev/v*` | Bot |
| Freeze-Tag | Merge `dev/v*` → `release/v*` | Bot |
| Beta-Tag + Pre-Release | PR-Merge `fix/*` → `release/v*` | Bot |
| Stable-Release | Merge `release/v*` → `master` | Bot |
| Smart Tags (vX, vX.Y, latest) | Stable-Merge | K.PSGallery.Smartagr |
| Backflow PRs | Stable-Merge; ab v1.19.0 auch Beta bei neuerem Train | Bot |
| Plugin-JSON-Bump | Stable-Release | `consumer-hooks.yml` |
| Dev- und Release-Branch, Draft-Promotion-PR, Milestone | `plan-release.yml` Dispatch | Bot |
| Labels `phase:in-alpha`, `phase:in-beta` | Alpha-, Beta-Release | Phasen-Workflow |
| Auto-PR auf Train laut Milestone | Push auf `feature/**` oder `fix/**` | `auto-pr.yml` |

### 1.2.2 Was die KI TUN DARF

| Aktion | Befehl |
|---|---|
| Guardrail-Fehler fixen | Fix-Commit auf bestehendem Branch |
| PR für `feature/*`, `fix/*` | Nichts tun: `auto-pr.yml` legt ihn beim Push an. Retry: `gh workflow run auto-pr.yml --ref <branch>` |
| Ausnahme: PR per CLI | `gh pr create --base dev/vX.Y.Z` (bei einem Beta-Fix `release/vX.Y.Z`) — Ausnahme nur in Repos ohne `auto-pr.yml` und nur auf ausdrücklichen Befehl des Users |
| Anomalien melden | Audit-Issue öffnen, User informieren |
| Wenn `releaseflow-guardrail` Push blockiert | Fehlermeldung lesen → `plan-release.yml` dispatchen → erneut pushen |

### 1.2.3 Was die KI NIEMALS tun darf

| Verbotene Aktion | Konsequenz |
|---|---|
| Manuell Tags erstellen (`git tag`, `gh release create`) | Korrumpiert Tag-Sequenz, bricht Smart Tags |
| Promo-PR (dev→release oder release→master) selbst anlegen oder mergen | ReleaseFlow legt sie selbst an; Merge nur auf ausdrücklichen Befehl des Users, sonst Phase-Gate übersprungen |
| Direkt auf `master`, `release/*` pushen | Push-Sentinel → Audit-Issue |
| PR von `feature/*` auf `release/v*` | Kein Guard blockiert; G5 (Action) verbietet ihn, läuft dabei aber nicht; Code landet ohne Tag und Guardrail-Prüfung im Release-Branch |
| Branch ohne Prefix `feature/` oder `fix/` erstellen | branch-prefix-guard blockiert PR |
| Auf `feature/*` oder `fix/*` pushen ohne aktiven Train | `releaseflow-guardrail`-Hook blockiert; Fehlermeldung enthält Fix-Befehl |

## 1.3 Referenzen

- [Phasen und Guardrails](references/phases-and-guardrails.md): bei Guardrail-Fehlern, Tag-Fragen
- [Workflows](references/workflows.md): vor Workflow-Änderungen, bei Audit-Issues
- [Train-Status](references/train-status.md): vor Train-Prüfungen, Polling
- [Consumer](references/consumer-setup.md): beim Consumer-Setup
- [Action](references/action-interface.md): beim Aufruf der Action
