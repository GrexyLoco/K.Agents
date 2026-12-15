# Release Notes

Ergänzt Abschnitte 1.2 und 1.3 der [SKILL.md](../SKILL.md).

## Inhalt

1. Vorlage
2. Rollen
3. Breaking Changes kommunizieren
4. Verweis auf den Changelog

## 1. Vorlage

```markdown
# Release 1.5.0 – 2026-04-29

## Neue Features

- **CSV-Export:** Alle Listen können jetzt als CSV exportiert werden
  - Unterstützt eigene Spaltenauswahl
  - Anleitung: https://docs.example.com/csv-export
- **Dark Mode:** Neue optionale dunkle Darstellung
  - Unter Einstellungen > Darstellung
  - Gilt für Web-UI und Desktop-Client

## Verbesserungen

- Login-Seite antwortet dreimal schneller
- Fehlermeldungen jetzt auch auf Deutsch, Französisch und Italienisch
- Datei-Upload zeigt den Fortschritt genauer an
- Health-Check-Endpoint für Kubernetes-Liveness-Probes

## Bugfixes

- **Kritisch:** Doppelte Einträge wurden manchmal nicht erkannt (#123)
- Falsche Zeitzonen-Umrechnung für UTC-Zeiten behoben
- Mobile App stürzte beim Import großer Dateien ab

## Breaking Changes

- Endpoint `/api/v1/legacy` entfernt
  - **Migration:** https://docs.example.com/migration-v1-to-v2
  - Alle v2-Endpoints gibt es seit Release 1.4.0

## Sicherheit

- XSS-Lücke im Rich-Text-Editor geschlossen
- Abhängigkeit X auf die Version ohne CVE-2026-12345 aktualisiert

## Installation

Upgrade über NuGet oder PowerShell Gallery. Downloads:

- [Windows](https://github.com/OWNER/REPO/releases/download/v1.5.0/app-1.5.0-windows.msi)
- [macOS](https://github.com/OWNER/REPO/releases/download/v1.5.0/app-1.5.0-macos.dmg)
- [Linux](https://github.com/OWNER/REPO/releases/download/v1.5.0/app-1.5.0-linux.tar.gz)
```

## 2. Rollen

| Rolle | Fokus | Beispiel |
|-------|-------|----------|
| Endbenutzer | Was kann ich jetzt Neues tun? | „Der Export unterstützt jetzt das Excel-Format" |
| Admin | Was muss ich konfigurieren? | „Neue Umgebungsvariable `LDAP_SYNC_INTERVAL` ist Pflicht" |
| Entwickler | Welche APIs haben sich geändert? | „Signatur von `UserService.GetAsync()` geändert, siehe Migrationsanleitung" |
| Betrieb | Was braucht Deployment oder Upgrade? | „Benötigt .NET 10 und die Datenbankmigration `202604_v1.5`" |

## 3. Breaking Changes kommunizieren

Jede Änderung nennt Was, Warum, Migration und Frist:

```markdown
## Breaking Changes

### API: Format des Bearer-Tokens geändert
- **Bisher:** `Authorization: Bearer {token}`
- **Neu:** `Authorization: Bearer v2_{token}`
- **Grund:** Tokens lassen sich versionieren
- **Migration:**
  1. Client-Code anpassen: `token = "v2_" + token`
  2. Nach dem Update neu anmelden
- **Altes Format unterstützt bis:** 2026-07-29 (90 Tage)

### PowerShell: Befehl umbenannt
- **Bisher:** `Get-DataExport`
- **Neu:** `Export-Data`
- **Migration:** `Update-Module MyModule`, Skripte auf den neuen Namen umstellen
```

## 4. Verweis auf den Changelog

Release Notes fassen zusammen; am Ende auf die vollständige Liste verweisen:

```markdown
---

**Alle Änderungen:** [CHANGELOG.md](https://github.com/OWNER/REPO/blob/main/CHANGELOG.md)
**Release auf GitHub:** [v1.5.0](https://github.com/OWNER/REPO/releases/tag/v1.5.0)
```
