# OWASP Top 10:2025 für .NET und PowerShell

Nummerierung nach der Ausgabe 2025 (https://top10.owasp.org/2025); im Report die Ausgabe mit angeben (z. B. "A05:2025"), damit die Kategorie eindeutig ist.
Umstellung von 2021: A06:2021 (Vulnerable Components) ist in A03:2025 (Software Supply Chain Failures) aufgegangen, A10:2021 (SSRF) in A01:2025; die übrigen Nummern wurden neu vergeben.

## Inhalt
- A01 Broken Access Control
- A02 Security Misconfiguration
- A03 Software Supply Chain Failures
- A04 Cryptographic Failures
- A05 Injection
- A06 Insecure Design
- A07 Authentication Failures
- A08 Software or Data Integrity Failures
- A09 Security Logging & Alerting Failures
- A10 Mishandling of Exceptional Conditions
- PowerShell-spezifisch

Beispiele mit Code: [code-patterns.md](code-patterns.md).

## A01 Broken Access Control
- [ ] `[Authorize]` auf allen nicht-öffentlichen Endpoints (Protected Resources)
- [ ] Policy-basierte Authorization statt hartcodierter Rollen-Checks
- [ ] Resource-Level Checks: User sieht nur eigene Daten (Object-based Access Control)
- [ ] JWT-/Cookie-Claims korrekt validieren
- [ ] CORS korrekt konfiguriert (nicht `AllowAnyOrigin`)
- **SSRF** (bis 2021 eigene Kategorie A10, seit 2025 hier):
  - [ ] URL-Parameter validiert (Schema, Host gegen Allowlist)
  - [ ] Server-seitige Redirects nur zu Allowlist-Zielen
  - [ ] Schutz gegen DNS Rebinding (aufgelöste IP prüfen, interne Netze sperren)

## A02 Security Misconfiguration
- [ ] `ASPNETCORE_ENVIRONMENT` in Produktion nicht `Development`
- [ ] Keine Debug-Endpoints in Produktion (Swagger/OpenAPI-UI nur in Dev)
- [ ] Fehlerdetails nicht an den Client
- [ ] Default-Credentials geändert bzw. entfernt
- [ ] CORS nicht zu offen (`Access-Control-Allow-Origin: *` mit Credentials)
- [ ] Security Headers gesetzt (HSTS, X-Frame-Options bzw. CSP `frame-ancestors`, X-Content-Type-Options)
- [ ] Keine statischen Secrets in Konfiguration oder Pipelines; Identity Federation (OIDC) oder kurzlebige Credentials

## A03 Software Supply Chain Failures
Erweitert die frühere Kategorie "Vulnerable Components" auf die ganze Lieferkette (Abhängigkeiten, Build, Verteilung).
- [ ] `dotnet list package --vulnerable --include-transitive` ohne Funde bzw. Funde bewertet
- [ ] NuGetAudit im CI aktiv, hohe und kritische Funde brechen den Build
- [ ] Veraltete Pakete geprüft (`dotnet list package --outdated`)
- [ ] Regelmäßige Audit-Läufe in CI
- [ ] .NET: `packages.lock.json` eingecheckt (`RestorePackagesWithLockFile`), CI restauriert mit `dotnet restore --locked-mode`; gilt für Anwendungen, nicht für Bibliotheken
- [ ] .NET: Package Source Mapping in `NuGet.Config`; jede Paket-ID, auch transitive, passt auf ein Muster (bevorzugt eine Quelle je ID; dasselbe Muster bei mehreren Quellen ist erlaubt, aber nicht empfohlen). Gilt nur bei Restore, Install und Update: `dotnet list package --outdated`/`--vulnerable` fragen alle konfigurierten Quellen ab
- [ ] .NET: Paketsignaturen prüfbar mit `dotnet nuget verify <paket>.nupkg`, wo SDK und Betriebssystem es unterstützen (nötig ist ein Root-Store für Codesignatur und Zeitstempel); unsignierte Pakete aus fremden Quellen bewusst bewerten
- [ ] SBOM für alle Komponenten inklusive transitiver Abhängigkeiten erzeugt und verwaltet
- [ ] CI/CD-Werkzeuge und Actions aktuell, Actions auf SHA gepinnt ([security.md](../../github-actions-patterns/references/security.md))
- [ ] PowerShell: `Install-PSResource -Version` auf eine Version oder einen Bereich festlegen; `-TrustRepository` nur für bewusst vertraute Repositories (ein nicht als vertrauenswürdig markiertes Repository fragt sonst nach)
- [ ] PowerShell: unter Windows `Install-PSResource -AuthenticodeCheck` für signierte Ressourcen
- Details: [dependency-scanning.md](dependency-scanning.md)

## A04 Cryptographic Failures
- [ ] Keine Secrets im Code (Passwörter, API-Keys, Connection Strings) — danach scannen
- [ ] Nur moderne Kryptographie (AES, SHA-256+); kein MD5/SHA1 für sicherheitsrelevante Hashes
- [ ] Passwörter mit bcrypt/Argon2 gehasht
- [ ] HTTPS überall erzwungen (`UseHttpsRedirection`, HSTS)
- [ ] Schlüssel sicher gespeichert (Azure Key Vault o. Ä., nicht `appsettings.json`)
- [ ] **PowerShell:** Keine Credentials im Klartext; Secrets aus SecretManagement oder CI-Secrets
- [ ] **PowerShell:** `PSCredential`/`SecureString` für Passwörter; `ConvertTo-SecureString -AsPlainText` nur mit Grund (z. B. Secret aus Umgebungsvariable)
- [ ] **PowerShell:** TLS 1.2+ erzwingen: in PowerShell 7 `Invoke-RestMethod -SslProtocol Tls12, Tls13`. `[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12` stammt aus Windows PowerShell; in PowerShell 7 wirkt es nicht auf `Invoke-RestMethod`/`Invoke-WebRequest` (HttpClient ignoriert ServicePointManager) und schließt TLS 1.3 aus

## A05 Injection
- [ ] **SQL:** keine String-Interpolation oder -Verkettung in Raw SQL; `FromSqlRaw` nur mit Parametern oder `FromSqlInterpolated`/`FromSql`; LINQ-Abfragen in EF Core sind parametrisiert
- [ ] **XSS (Blazor):** kein `MarkupString` mit User-Input; Markup in Components sanitizen
- [ ] **Command:** kein `Process.Start` mit User-Input
- [ ] **PowerShell:** kein `Invoke-Expression` mit User-Input

## A06 Insecure Design
- [ ] Rate Limiting vorhanden (Missbrauch, DoS)
- [ ] Input-Validation auf API-Ebene
- [ ] IDOR: `/users/123` prüft, ob der Aufrufer User 123 sehen darf
- [ ] Business-Logic validiert (Grenzen, Zustandsübergänge)

## A07 Authentication Failures
- [ ] Passwort-Policy vorhanden (Mindestlänge, Komplexität oder Sperrliste bekannter Passwörter)
- [ ] MFA für privilegierte Konten
- [ ] Session-Management: Timeout, Invalidierung beim Logout
- [ ] Schutz gegen Password Spraying und Brute Force (Rate Limiting, Lockout)

## A08 Software or Data Integrity Failures
- [ ] Unsichere Deserialisierung vermeiden: keine polymorphe Typauflösung aus Eingaben (`TypeNameHandling` in Newtonsoft.Json, `BinaryFormatter`); feste Zieltypen
- [ ] Signaturprüfung für wichtige Daten (Updates, Pakete, Webhooks)
- [ ] Tamper-Detection bei sensiblen Objekten (Signatur, HMAC)

## A09 Security Logging & Alerting Failures
- [ ] Keine sensiblen Daten in Logs (Passwörter, Tokens, PII)
- [ ] Audit-Trails für kritische Operationen
- [ ] Fehlerbehandlung ohne Information Disclosure
- [ ] Fehlgeschlagene Logins, Zugriffs- und Validierungsfehler werden geloggt und lösen bei Häufung einen Alarm aus (Alarmregel im Log-Backend, z. B. Azure Monitor oder das im Projekt eingesetzte Backend); ein Log ohne Alarm gilt als Befund
- [ ] .NET: feste Message-Templates statt String-Interpolation (`logger.LogWarning("... {UserId}", id)`, Analyzer CA2254), damit Werte als Felder und nicht als Text im Log landen
- [ ] .NET: sensible Werte klassifizieren und schwärzen: `Microsoft.Extensions.Compliance.Redaction`, Redactor je Klassifizierung registrieren (`AddRedaction`) und im Logging aktivieren (`EnableRedaction()`); `EnableSensitiveDataLogging` (EF Core) nur lokal
- [ ] .NET: ab .NET 10 schreibt die Exception-Middleware für von `IExceptionHandler` behandelte Fehler keine Logs und Metriken mehr; der Handler loggt selbst oder `SuppressDiagnosticsCallback` liefert `false`
- [ ] PowerShell Script Block Logging bzw. Module Logging auf Servern und Runnern aktiv; bei Einsatz über Diagnose hinaus mit Protected Event Logging. Windows: Event-Log (about_Logging_Windows); Linux und macOS: journald/syslog bzw. Unified Logging, Konfiguration in `powershell.config.json` (about_Logging_Non-Windows)

## A10 Mishandling of Exceptional Conditions
Neu in 2025. Leitregel: bei einem Fehler nie "fail open" (kein Zugriff, keine Freigabe, keine Teil-Transaktion).
- [ ] Kein leerer `catch` und kein `catch`, das den Fehler verschluckt und weiter als Erfolg arbeitet; Sicherheitsentscheidungen (Auth, Validierung, Signatur) liefern im Fehlerfall "verweigert"
- [ ] Mehrschrittige Operationen laufen in einer Transaktion und werden bei einem Fehler ganz zurückgerollt
- [ ] .NET: zentrale Behandlung mit `AddExceptionHandler<T>()` **und** `UseExceptionHandler()` (ohne die Middleware laufen die Handler nie) plus `AddProblemDetails()`; keine Stacktraces oder Details an den Client
- [ ] .NET: ein `IExceptionHandler`, der `true` liefert, schreibt die vollständige Antwort samt Statuscode, sonst endet sie als 404
- [ ] .NET: Rate Limiting und Limits gegen Fehler durch Überlast; wiederholte Fehler sind ein Alarmkriterium (A09)
- [ ] PowerShell: `$ErrorActionPreference = 'Stop'`; Fehler nicht-terminierender Cmdlets lösen sonst kein `catch` aus, einzelne Aufrufe mit `-ErrorAction Stop`
- [ ] PowerShell: kein `-ErrorAction SilentlyContinue`/`Ignore` oder `$ErrorActionPreference = 'SilentlyContinue'` vor Sicherheitsprüfungen; es unterdrückt auch `throw`
- [ ] PowerShell: `catch` verschluckt nicht; entweder behandeln und loggen oder mit `throw` weitergeben

## PowerShell-spezifisch
- [ ] Keine unkontrollierten URLs in `Invoke-RestMethod`/`Invoke-WebRequest` (SSRF, A01)
- [ ] Kein `Invoke-Expression` mit User-Input (A05)
