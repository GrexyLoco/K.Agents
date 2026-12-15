---
name: security-audit
description: "Sicherheitsanalyse für .NET und PowerShell — Dependency Scanning (NuGetAudit, dotnet list package --vulnerable, CVE, GitHub Advisory Database), OWASP Top 10:2021, Code Security Review (Secrets, IDOR, Injection, Path Traversal, CSRF), Severity-Klassifizierung. USE FOR: reviewing code for security vulnerabilities, scanning and auditing dependencies, analyzing CVE severity and exploitability, recommending security patches, checking OWASP compliance, auditing endpoint authorization, validating input handling. DO NOT USE FOR: general code quality review (use code-reviewer agent), general dependency updates (use dotnet-build-diagnosis) or dependency architecture review (use app-architecture)."
---

# 1. Security-Audit

## 1.1 Workflow

1. **Codebase scannen:** Dependencies, Secrets, Access Control, Workflows
2. **Prüfen:** `dotnet list package --vulnerable --include-transitive`, NuGetAudit-Warnungen NU1901–NU1904, GitLeaks, Code-Review nach OWASP
3. **Findings dokumentieren:** Severity, Auswirkung, Exploitability, Referenz
4. **Report erstellen:** strukturiert und priorisiert (1.5)
5. **Delegation:** Handoff an Developer für Fixes, nie selbst implementieren

## 1.2 Abhängigkeiten

```bash
dotnet list package --vulnerable --include-transitive   # transitive nicht Standard
```

- `dotnet audit` gibt es nicht. NuGetAudit prüft bei jedem Restore; `NuGetAuditMode` ist ab `net10.0` `all`, davor `direct`
- Je Fund: CVE, Schweregrad, Paket und Version, Fix-Version, Workaround ohne Fix, Exploitability

## 1.3 Kurzcheck Code und Konfiguration

- `[Authorize]` oder Policy auf allen nicht-öffentlichen Endpoints; Ressourcen-Prüfung gegen IDOR
- Keine Secrets im Code oder in `appsettings.json` (Key Vault, Configuration)
- SQL nur parametrisiert; kein `MarkupString`, `Process.Start`, `Invoke-Expression` mit User-Input
- Pfade gegen ein Basisverzeichnis prüfen; CSRF-Schutz bei zustandsändernden Requests
- Kein MD5/SHA1 für Sicherheit, Passwörter mit bcrypt/Argon2, HTTPS erzwingen, Zertifikatsprüfung nie abschalten
- Keine Secrets oder PII in Logs, keine Fehlerdetails an Clients, CORS nicht offen
- GitHub Actions: Actions auf SHA, `permissions:` minimal, kein `pull_request_target` mit PR-Checkout, Secrets nie ausgeben, OIDC statt statischer Keys

## 1.4 Severity

| Severity | Beschreibung | SLA | Beispiel |
|----------|-------------|-----|---------|
| 🔴 Critical | Aktiv ausnutzbar, Datenverlust/RCE möglich | Sofort fixen | Unauthentifizierte SQL Injection |
| 🟠 High | Ausnutzbar unter bestimmten Bedingungen | 1 Sprint; Paket mit Fix binnen Tagen | Hardcoded Secret, fehlendes Rate Limit |
| 🟡 Medium | Theoretisches Risiko, Hardening | Nächstes Epic | Veraltetes Paket ohne bekannten Exploit |
| 🔵 Low | Best-Practice-Verstoß, kein direktes Risiko | Backlog | Fehlender Security Header |

CVSS als Startwert (9.0–10 Critical, 7.0–8.9 High, 4.0–6.9 Medium, 0.1–3.9 Low); die Exploitability im Projekt entscheidet.

## 1.5 Report-Format

```markdown
## Security Audit Report – [Datum]
### Zusammenfassung
- Kritisch: X · Hoch: Y · Mittel: Z · Niedrig: W
### Findings
#### 🔴 [Titel]
- **Datei:** `path/to/file.cs:42`
- **Problem:** Beschreibung des Risikos
- **Auswirkung:** Was kann passieren?
- **Empfehlung:** Wie fixen?
- **Referenz:** OWASP-Kategorie oder CVE-Link
```

## 1.6 Regeln

- Keine False Positives — nur echte Risiken
- Severity **ehrlich** einschätzen — nicht alles ist Critical
- Exploitability realistisch bewerten
- Konkrete Datei und Zeile nennen
- Fixes immer delegieren, nie selbst implementieren

## 1.7 Referenzen

- [references/dependency-scanning.md](references/dependency-scanning.md): Befehle, NuGetAudit, CI-Gate, CVE-Analyse, Behebung; lesen bei jedem Abhängigkeits-Audit
- [references/owasp-top10.md](references/owasp-top10.md): Checkliste OWASP Top 10:2021 für .NET und PowerShell; lesen beim OWASP-Review
- [references/code-patterns.md](references/code-patterns.md): Schlecht/Gut-Beispiele .NET und PowerShell; lesen beim Code-Review
- [github-actions-patterns/references/security.md](../github-actions-patterns/references/security.md): Details zur Workflow-Härtung; lesen bei Workflow-Audits
