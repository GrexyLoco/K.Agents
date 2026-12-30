# ReleaseFlow: Phasen, Guardrails, Tags

## Inhalt
1. Phase Detection (automatisch aus PR-Kontext)
2. Guardrails (G1–G5)
3. Release-Train-Planung (PO Dispatch)
4. Tagging-Strategie
5. Single-Freeze-Policy

## 1. Phase Detection (automatisch aus PR-Kontext)

| Source Branch | Target Branch | Phase | Aktion |
|---------------|---------------|-------|--------|
| `feature/*` | `dev/vX.Y.Z` | Alpha | Alpha-Tag (`vX.Y.Z-alphaN`) + Pre-Release |
| `fix/*` | `dev/vX.Y.Z` | Alpha | Alpha-Tag + Pre-Release |
| `dev/vX.Y.Z` | `release/vX.Y.Z` | Freeze | Freeze-Tag (`vX.Y.Z-freeze`) gesetzt |
| `fix/*` | `release/vX.Y.Z` | Beta | Beta-Tag (`vX.Y.Z-betaN`) + Pre-Release |
| `release/vX.Y.Z` | `master`/`main` | Stable | Draft veröffentlichen + Smart Tags + Backflow PRs |

### 1.1 Phase-Detection durch `auto-pr.yml`

`auto-pr.yml` wählt den Target-Branch basierend auf:
- **Draft-Intent** (`gh api releases` → Draft mit `vX.Y.Z` Tag; Teil der Train-Regel, siehe `train-status.md`)
- **Tags des Trains:** Phase=beta, wenn `vX.Y.Z-freeze` oder ein Beta-Tag existiert, sonst Phase=alpha (Tag-basiert, #410)
- **Branch-Typ + Phase-Mapping:**
  - `feature/*` → immer `dev/vX.Y.Z` (auch in Beta)
  - `fix/*` in Alpha → `dev/vX.Y.Z`
  - `fix/*` in Beta → `release/vX.Y.Z`, falls dieser Branch existiert, sonst `dev/vX.Y.Z`

Sind zwei Trains offen (ab v1.19.0), entscheidet der Milestone des Vorgangs, nicht der jüngste Draft.

Ein vorhandener `release/vX.Y.Z`-Branch allein täuscht keine Beta-Phase vor: Maßgeblich ist der Freeze- oder Beta-Tag, den nur ein erfolgreicher Freeze-Dispatch setzt.

## 2. Guardrails (G1–G5)

| ID | Name | Prüft | Blockiert |
|----|------|-------|-----------|
| **G1** | Dev-Gate | Draft-Intent existiert für Zielversion | Merge ohne Release-Plan |
| **G2** | Freeze-Gate | Tag `vX.Y.Z-freeze` existiert → keine `feature/*` mehr nach `dev/vX.Y.Z` (der Release-Branch allein zählt nicht, er existiert seit plan-release) | Feature-PRs nach Freeze |
| **G3** | Beta-Gate | Nur fix/* Commits seit Freeze | Nicht-autorisierte Änderungen |
| **G4** | Stable-Gate | CI grün, alle Betas erfolgreich | Broken Release |
| **G5** | Feature-Freeze-Enforcement | Freeze-Tag aktiv → nur Bugfixes | Feature-PRs während Freeze |

**Fail-Fast:** Orchestrator bricht beim ersten fehlgeschlagenen Guardrail ab.

## 3. Release-Train-Planung (PO Dispatch)

`New-ReleaseTrain -TargetVersion "2.0.0"` erstellt atomar:
1. Draft-Release (Intent) mit Tag `v2.0.0`
2. Dev-Branch `dev/v2.0.0` vom letzten Stable-Tag
3. Release-Branch `release/v2.0.0` von derselben Basis
4. Draft-Promotion-PR `dev/v2.0.0` → `release/v2.0.0`; sein Merge ist der Freeze

**PO-Guardrails:** PD-1 (Duplikat-Intent), PD-2 (Tag existiert), PD-3 (Branch existiert), PD-4 (Base existiert), PD-5 (Downgrade-Schutz), PD-6 (Release-Branch existiert)

## 4. Tagging-Strategie

| Tag-Typ | Format | Beispiel | Erstellt von |
|---------|--------|----------|-------------|
| Alpha | `vX.Y.Z-alphaN` (ohne Punkt) | `v1.2.0-alpha3` | New-AlphaRelease |
| Beta | `vX.Y.Z-betaN` (ohne Punkt) | `v1.2.0-beta1` | New-BetaRelease |
| Freeze-Marker | `vX.Y.Z-freeze` | `v1.2.0-freeze` | New-FreezeRelease |
| Stable | `vX.Y.Z` | `v1.2.0` | Publish-StableRelease |
| Smart (Major) | `vX` | `v1` | K.PSGallery.Smartagr |
| Smart (Minor) | `vX.Y` | `v1.2` | K.PSGallery.Smartagr |
| Latest | `latest` | `latest` | K.PSGallery.Smartagr |

## 5. Single-Freeze-Policy

Nur ein Release-Train darf gleichzeitig eingefroren sein. Neben dem eingefrorenen ist ein zweiter Train in Alpha erlaubt (ab v1.19.0).

**Freeze-Lifecycle:**
1. Freeze-Dispatch auf `dev/vX.Y.Z` → Tag `vX.Y.Z-freeze` gesetzt
2. G5 blockiert `feature/*`, G3 erlaubt nur `fix/*`
3. Stable Release → Freeze-Tag gelöscht, Draft veröffentlicht, Smart Tags, Backflow PRs
