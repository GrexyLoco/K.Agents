# Release-Strategie und Pipeline-Architektur

## Inhalt
1. Release-Pipeline mit ReleaseFlow
2. Branching-Modelle im Vergleich
3. Versionierung und Changelog
4. Freigaben und Environments
5. Rollback-Strategien
6. Vorgehen beim Architektur-Entwurf
7. Regeln

## 1. Release-Pipeline mit ReleaseFlow

Standard in diesem Ökosystem ist K.Actions.ReleaseFlow. Branches, Phasen, Tags und die Phasen-Workflows legt ReleaseFlow fest (releaseflow-domain); die eigene Pipeline ergänzt nur:

```
PR → Quality Gate (GitLeaks, PSScriptAnalyzer, Pester, Evaluation)
   ↓ Merge
ReleaseFlow-Phasen-Workflow (setzt Tag und Pre-Release bzw. veröffentlicht den Draft)
   ↓ repository_dispatch (releaseflow-alpha | -beta | -stable)
Consumer-Workflow (Artefakte, Paket-Push, Deployment, Badges)
```

- Quality Gate als Reusable Workflow mit Trigger `workflow_call` + `pull_request` ([workflow-structure.md](workflow-structure.md))
- Tags und GitHub Releases nie in der eigenen Pipeline anlegen: das macht ReleaseFlow
- Badges in einem eigenen Job, der die Pipeline nicht blockiert
- Onboarding: GitHub App installieren; Rulesets, `.github/releaseflow.json` und die Phasen-Workflows kommen automatisch (releaseflow-domain, references/consumer-setup.md, Consumer-Onboarding)

## 2. Branching-Modelle im Vergleich

| Modell | Kern | Passt, wenn |
|--------|------|-------------|
| Trunk-based | Alle Features auf `main`, schnelle Integration | sehr gute Testabdeckung, Feature Flags |
| GitFlow | `develop` + `main`, isolierte Release-Branches | lange Release-Zyklen |
| GitHub Flow | `main` + Feature-Branches, Release über Tags | kleine Projekte, kontinuierliches Deployment |
| ReleaseFlow | `feature/*` → `dev/vX.Y.Z` → `release/vX.Y.Z` → `main`, Phasen Alpha/Freeze/Beta/Stable | Standard hier; Regeln in releaseflow-domain |

## 3. Versionierung und Changelog

- SemVer `MAJOR.MINOR.PATCH`; welcher Commit-Typ welchen Teil erhöht: conventional-commits
- In ReleaseFlow legt der PO die Version mit dem Train fest; Pre-Release-Formate `vX.Y.Z-alphaN`, `-betaN` (ohne Punkt): releaseflow-domain
- Changelog und Release Notes aus Commits: release-notes-patterns

## 4. Freigaben und Environments

- Produktions-Deployments erfordern eine Freigabe (Environment mit Required Reviewers, [security.md](security.md))
- Audit Trail aller Deployments über die Environment-Historie
- Automatische Rollback-Trigger, z. B. ein fehlgeschlagener Health-Check nach dem Deployment startet das Rollback

## 5. Rollback-Strategien

| Strategie | Prinzip |
|-----------|---------|
| Blue-Green | Zwei identische Umgebungen, Umschalten des Traffics |
| Canary | Schrittweiser Rollout an einen wachsenden Anteil |
| Feature Flags | Funktion ohne Deployment abschalten |
| Git Revert | Code-Rollback über einen neuen Commit (in ReleaseFlow als `fix/*` über den Train) |

## 6. Vorgehen beim Architektur-Entwurf

1. **Ist-Zustand erfassen:** vorhandene Workflows, Skripte, Release-Prozesse
2. **Anforderung verstehen:** was soll automatisiert werden, welche Gates
3. **Architektur entwerfen:** Pipeline mit konkreten Jobs
4. **Schätzung:** Aufwand für Implementierung und Wartung
5. **Delegation:** Handoff an PowerShell Engineer oder Azure Specialist

## 7. Regeln

- Wiederverwendbare Lösungen empfehlen (Reusable Workflows, Composite Actions)
- Kosten der Runner berücksichtigen (self-hosted oder GitHub-hosted)
- Security First: Secrets nie in Logs, OIDC statt statischer Keys
- Architektur-Rolle: entscheiden und begründen, nicht implementieren
