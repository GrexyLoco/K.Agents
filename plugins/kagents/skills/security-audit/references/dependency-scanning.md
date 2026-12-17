# Dependency Scanning (.NET)

## Inhalt
1. Verwundbare Pakete finden
2. NuGetAudit im Restore
3. NuGetAudit als CI-Gate
4. CVE-Analyse
5. GitHub Advisory Database
6. Behebung
7. Best Practices

Quellen: Microsoft Learn, "Auditing package dependencies for security vulnerabilities" und "dotnet package list".

## 1. Verwundbare Pakete finden

```bash
# Direkte Abhängigkeiten
dotnet list package --vulnerable

# Inklusive transitiver Abhängigkeiten (nicht Standard, immer mitnehmen)
dotnet list package --vulnerable --include-transitive

# Bestimmtes Projekt
dotnet list ./src/MyApp/MyApp.csproj package --vulnerable --include-transitive

# Maschinenlesbar für Tooling (ab SDK 7.0.200)
dotnet list package --vulnerable --include-transitive --format json > audit-results.json

# Veraltete Pakete (OWASP A03:2025, Software Supply Chain Failures)
dotnet list package --outdated
```

- Ab .NET 10 SDK lautet die neue Schreibweise `dotnet package list` mit denselben Optionen
- Ab SDK 9.0.300 nutzt `--vulnerable` die `auditSources` aus `NuGet.Config`, sonst die Paketquellen
- `dotnet audit` existiert nicht; die Prüfung läuft über `dotnet list package --vulnerable` und NuGetAudit

## 2. NuGetAudit im Restore

Jeder `dotnet restore` (auch implizit in `build`/`test`) prüft die Pakete gegen die Schwachstellendaten der Audit-Quellen. Konfiguration am besten repositoryweit in `Directory.Build.props`:

```xml
<PropertyGroup>
  <NuGetAudit>true</NuGetAudit>               <!-- Standard: true -->
  <NuGetAuditMode>all</NuGetAuditMode>        <!-- direct | all -->
  <NuGetAuditLevel>low</NuGetAuditLevel>      <!-- low | moderate | high | critical -->
</PropertyGroup>
```

| Eigenschaft | Standard | Hinweis |
|-------------|----------|---------|
| `NuGetAudit` | `true` | `false` schaltet die Prüfung ab, nicht empfohlen |
| `NuGetAuditMode` | `all` ab `net10.0`, sonst `direct` | Für ältere Zielframeworks explizit `all` setzen, sonst fehlen transitive Funde |
| `NuGetAuditLevel` | `low` | Mindest-Schweregrad der Meldungen |

| Warnung | Bedeutung |
|---------|-----------|
| NU1900 | Fehler beim Abruf der Schwachstellendaten |
| NU1901 / NU1902 / NU1903 / NU1904 | Paket mit niedrigem / mittlerem / hohem / kritischem Schweregrad |
| NU1905 | Audit-Quelle liefert keine Schwachstellendaten |

## 3. NuGetAudit als CI-Gate

Hohe und kritische Funde brechen den Build, niedrige bleiben Warnungen:

```xml
<PropertyGroup>
  <WarningsAsErrors>$(WarningsAsErrors);NU1903;NU1904</WarningsAsErrors>
</PropertyGroup>
```

Alternative: eigene Audit-Pipeline, damit neue Advisories nicht jeden Bugfix blockieren:

```xml
<PropertyGroup>
  <NuGetAuditCodes>NU1900;NU1901;NU1902;NU1903;NU1904;NU1905</NuGetAuditCodes>
  <WarningsAsErrors Condition=" '$(AuditPipeline)' == 'true' ">$(WarningsAsErrors);$(NuGetAuditCodes)</WarningsAsErrors>
  <WarningsNotAsErrors Condition=" '$(AuditPipeline)' != 'true' ">$(WarningsNotAsErrors);$(NuGetAuditCodes)</WarningsNotAsErrors>
</PropertyGroup>
```

```yaml
- name: Restore with NuGet Auditing
  run: dotnet restore -p:AuditPipeline=true
```

## 4. CVE-Analyse

| Feld | Zweck | Beispiel |
|------|-------|----------|
| CVE-ID | Eindeutige Kennung | CVE-2024-12345 |
| CVSS Score | Schweregrad (0–10) | 8.9 (High) |
| Affected Version | Betroffener Bereich | < 2.0.5 |
| Fixed Version | Version mit Fix | >= 2.0.5 |
| Exploitability | Praktisches Risiko | Proof of Concept verfügbar |
| Workaround | Abhilfe ohne Fix | Feature X abschalten |

CVSS-Einstufung und Reaktion (SLA-Tabelle in SKILL.md 1.4):
- **Critical (9.0–10.0):** sofort patchen
- **High (7.0–8.9):** Paket-Update mit verfügbarem Fix binnen Tagen, Team informieren; sonst innerhalb des Sprints
- **Medium (4.0–6.9):** Patch im nächsten Zyklus einplanen
- **Low (0.1–3.9):** beobachten, bei Gelegenheit patchen

Der CVSS-Wert ist der Startwert. Ist die verwundbare Funktion im Projekt nicht erreichbar (Plattform, Framework, nicht genutzte API), begründet herabstufen; ist sie aus dem Internet erreichbar, eher hochstufen.

## 5. GitHub Advisory Database

- Datenquelle der Schwachstellendaten von nuget.org: https://github.com/advisories?query=type%3Areviewed+ecosystem%3Anuget
- Paket nachschlagen: `https://github.com/advisories?query=ecosystem%3Anuget+Newtonsoft.Json`
- Auf die offizielle CVE- bzw. Advisory-Seite verlinken
- Kein Zugriff auf `api.nuget.org`: `https://data.nuget.org/v3/index.json` als reine Audit-Quelle in `auditSources`

## 6. Behebung

1. **Erkennen:** NuGetAudit-Warnungen oder `dotnet list package --vulnerable --include-transitive`
2. **Einordnen:** nach CVSS und Fixbarkeit gruppieren
3. **Patchen:** auf die Version mit Fix aktualisieren (`dotnet package update --vulnerable` ab .NET 10 SDK, sonst Version in `.csproj` bzw. `Directory.Packages.props`), sonst unterstützter Workaround
4. **Prüfen:** erneut auditieren
5. **Dokumentieren:** im PR und in den Release Notes

Transitive Funde:
- Herkunft mit `dotnet nuget why <Paket>` finden
- Zuerst das Paket aktualisieren, das den direkten Referenzen am nächsten liegt
- Hilft das nicht: verwundbares Paket als direkte Referenz mit Fix-Version aufnehmen oder Central Package Management mit Transitive Pinning; später wieder entfernen
- `NuGetAuditSuppress` nur als letztes Mittel, mit Begründung im PR

Ohne Fix: mildernde Umstände im Advisory prüfen, empfohlenes Ersatzpaket nutzen, Issue beim Paket öffnen oder Fix beitragen; den Workaround dokumentieren.

## 7. Best Practices

- **Regelmäßig prüfen:** NuGetAudit in jedem CI-Restore, zusätzlich geplanter Lauf (`schedule`), weil Advisories jederzeit dazukommen
- **Transitive Abhängigkeiten:** immer einbeziehen, sie sind genauso kritisch
- **Zero-Day:** Dependabot-Alerts bzw. Security Alerts des Repositorys abonnieren
- **Workarounds:** dokumentieren, wenn kein Patch verfügbar ist
- **Automatisierung:** Dependabot-Update-PRs plus NuGetAudit als Gate
