# ReleaseFlow: Workflows

## Inhalt
1. Workflow-Architektur (getrennte YMLs pro Phase)
2. Phase-Labels
3. Milestone-Binding
4. Branch-Prefix-Policy
5. Push-Sentinel (Defense-in-Depth)

## 1. Workflow-Architektur (getrennte YMLs pro Phase)

| Workflow | Trigger | Zweck |
|----------|---------|-------|
| `alpha-release.yml` | PR-close auf `dev/v*` (head=feature/* oder fix/*) + `workflow_dispatch` (Break-Glass) | Alpha-Tag + Pre-Release + `phase:in-alpha`-Label |
| `beta-release.yml` | PR-close auf `release/v*` (head=fix/*) + `workflow_dispatch` (Break-Glass) | Beta-Tag + Pre-Release + `phase:in-beta`-Label |
| `release.yml` | PR-close auf `main`, `master`, `release/v*` | Phase-Detection + Stable-Promo + Backflow |
| `plan-release.yml` | `workflow_dispatch` mit `target_version` | Draft-Intent, Milestone, `dev/v*`- und `release/v*`-Branch, Draft-Promotion-PR |
| `auto-pr.yml` | Push auf `fix/**`, `feature/**` | Auto-PR gegen aktiven Train (bei mehreren: laut Milestone des Vorgangs) + Milestone-Binding |
| `branch-prefix-guard.yml` | PR-Events auf `dev/v*`, `release/v*`, `master`, `main` | Policy-Enforcement (erlaubte Prefixes) |
| `push-sentinel.yml` | Push auf `dev/v*`, `release/v*`, `master`, `main` | Detective-Control (unerwartete Pushes → Audit-Issue) |

Die Promotion-PR `dev/v*` → `release/v*` (spätestens als Draft mit dem ersten Alpha) und die Stable-PR legt ReleaseFlow selbst an.

## 2. Phase-Labels

`alpha-release.yml` und `beta-release.yml` parsen Closing-Keywords (`closes #N`, `fixes #N`, etc.) aus PR-Bodies und labeln die Issues:
- `phase:in-alpha` nach Alpha-Merge
- `phase:in-beta` nach Beta-Release

Issues bleiben **open** bis zum Stable-Merge — dann Bulk-Close via GitHub-Closing-Keywords im Stable-Promo-PR.

## 3. Milestone-Binding

`auto-pr.yml` erkennt Issue-Nummern aus Branch-Namen-Pattern `fix/N-slug` bzw. `feature/N-slug` und ruft `action: resolve-milestone` auf → Issue wird automatisch an den aktiven Train-Milestone gebunden (#200).

Sind zwei Trains offen, zählt der vorhandene Milestone des Vorgangs. Ohne Milestone bekommt `feature/*` den Train in Alpha, `fix/*` bricht ab.

## 4. Branch-Prefix-Policy (enforced durch `branch-prefix-guard.yml`)

Der Guard läuft bei PRs auf `dev/v*`, `release/v*`, `master` und `main`.

| Head | Base | Erlaubt? |
|------|------|----------|
| `feature/*`, `fix/*` | jede (geprüft wird nur der Head) | ✅ Code-PR |
| `dev/v*` | `release/v*` | ✅ Promotion (Freeze) |
| `dev/vX.Y.Z` | `master`, `main` | ❌ Block mit Hinweis auf `release/vX.Y.Z` |
| `release/v*` | `master`, `main` | ✅ Stable-PR |
| `master`, `main` | jede | ✅ Backflow |
| `backflow/*` | `dev/v*`, `release/v*` | ✅ Backflow zwischen Trains (ab v1.19.0) |
| alles andere | — | ❌ Block |

Ein PR von `feature/*` auf `release/v*` kommt also durch den Guard. Die Action-Prüfung G5 verbietet ihn, aber kein Workflow ruft bei diesem Merge die Action auf (`beta-release.yml` nur bei Head `fix/*`, `release.yml` nur bei Head `dev/v*` oder `release/v*`). Der Code landet ohne Tag und Guardrail-Prüfung im Release-Branch.

Der **PR-Titel-Typ** (klein geschrieben: `feat:`, `fix:`, `docs:`, `refactor:` usw.) ist unabhängig vom Branch-Prefix. `auto-pr.yml` setzt ihn aus dem Issue-Titel oder aus dem Branch-Typ (`feature/*` → `feat:`, `fix/*` → `fix:`).

## 5. Push-Sentinel (Defense-in-Depth)

`push-sentinel.yml` klassifiziert jeden Push auf geschützte Branches:
- `pr-merge` — erkannte PR-Merge-Commits (silent)
- `bot-commit` — Allowlisted Bots (`k-releaseflow[bot]` default) oder `[skip ci]`-Commits (silent)
- `bot-commit-foreign` — Bot nicht in `push_sentinel.allowed_bots` → Audit-Issue
- `unknown` → Audit-Issue + Dispatch des Phase-Workflows

Allowlist konfigurierbar in `.github/releaseflow.json`:
```json
{
  "push_sentinel": {
    "allowed_bots": ["k-releaseflow[bot]", "dependabot[bot]"]
  }
}
```

## Texte und Labels schreiben

Issue-, PR- und Kommentartexte sowie Blocker und Labels schreibt man mit den Werkzeugen des Skills `github-text` (`tools/github/`). Sie prüfen vorab die Referenzregel (ein Schlüsselwort je Nummer; `beta-release.yml` labelt bei einer Aufzählung nur die erste Nummer) und sperren die Phasen-Labels, die nur ReleaseFlow setzt.
