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
| `plan-release.yml` | `workflow_dispatch` mit `target_version` | Draft-Intent + Milestone + `dev/v*`-Branch atomar |
| `auto-pr.yml` | Push auf `fix/**`, `feature/**` | Auto-PR gegen aktiven Train + Milestone-Binding |
| `branch-prefix-guard.yml` | PR-Events auf `dev/v*`, `release/v*`, `master`, `main` | Policy-Enforcement (erlaubte Prefixes) |
| `push-sentinel.yml` | Push auf `dev/v*`, `release/v*`, `master`, `main` | Detective-Control (unerwartete Pushes → Audit-Issue) |

## 2. Phase-Labels

`alpha-release.yml` und `beta-release.yml` parsen Closing-Keywords (`closes #N`, `fixes #N`, etc.) aus PR-Bodies und labeln die Issues:
- `phase:in-alpha` nach Alpha-Merge
- `phase:in-beta` nach Beta-Release

Issues bleiben **open** bis zum Stable-Merge — dann Bulk-Close via GitHub-Closing-Keywords im Stable-Promo-PR.

## 3. Milestone-Binding

`auto-pr.yml` erkennt Issue-Nummern aus Branch-Namen-Pattern `fix/N-slug` bzw. `feature/N-slug` und ruft `action: resolve-milestone` auf → Issue wird automatisch an den aktiven Train-Milestone gebunden (#200).

## 4. Branch-Prefix-Policy (enforced durch `branch-prefix-guard.yml`)

| Head | Base | Erlaubt? |
|------|------|----------|
| `feature/*`, `fix/*` | `dev/v*`, `release/v*` | ✅ Code-PR |
| `dev/v*` | `release/v*` | ✅ Promotion (Freeze) |
| `release/v*` | `master`, `main` | ✅ Stable-PR |
| `master`, `main` | `dev/v*`, `release/v*` | ✅ Backflow |
| alles andere | — | ❌ Block |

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
