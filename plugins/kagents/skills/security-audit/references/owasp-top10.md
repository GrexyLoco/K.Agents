# OWASP Top 10:2021 für .NET und PowerShell

Nummerierung nach der Ausgabe 2021; im Report die Ausgabe mit angeben (z. B. "A03:2021"), damit die Kategorie eindeutig ist.

## Inhalt
- A01 Broken Access Control
- A02 Cryptographic Failures
- A03 Injection
- A04 Insecure Design
- A05 Security Misconfiguration
- A06 Vulnerable Components
- A07 Authentication Failures
- A08 Data Integrity Failures
- A09 Logging & Monitoring Failures
- A10 SSRF
- PowerShell-spezifisch

Beispiele mit Code: [code-patterns.md](code-patterns.md).

## A01 Broken Access Control
- [ ] `[Authorize]` auf allen nicht-öffentlichen Endpoints (Protected Resources)
- [ ] Policy-basierte Authorization statt hartcodierter Rollen-Checks
- [ ] Resource-Level Checks: User sieht nur eigene Daten (Object-based Access Control)
- [ ] JWT-/Cookie-Claims korrekt validieren
- [ ] CORS korrekt konfiguriert (nicht `AllowAnyOrigin`)

## A02 Cryptographic Failures
- [ ] Keine Secrets im Code (Passwörter, API-Keys, Connection Strings) — danach scannen
- [ ] Nur moderne Kryptographie (AES, SHA-256+); kein MD5/SHA1 für sicherheitsrelevante Hashes
- [ ] Passwörter mit bcrypt/Argon2 gehasht
- [ ] HTTPS überall erzwungen (`UseHttpsRedirection`, HSTS)
- [ ] Schlüssel sicher gespeichert (Azure Key Vault o. Ä., nicht `appsettings.json`)

## A03 Injection
- [ ] **SQL:** keine String-Interpolation oder -Verkettung in Raw SQL; `FromSqlRaw` nur mit Parametern oder `FromSqlInterpolated`/`FromSql`; LINQ-Abfragen in EF Core sind parametrisiert
- [ ] **XSS (Blazor):** kein `MarkupString` mit User-Input; Markup in Components sanitizen
- [ ] **Command:** kein `Process.Start` mit User-Input
- [ ] **PowerShell:** kein `Invoke-Expression` mit User-Input

## A04 Insecure Design
- [ ] Rate Limiting vorhanden (Missbrauch, DoS)
- [ ] Input-Validation auf API-Ebene
- [ ] IDOR: `/users/123` prüft, ob der Aufrufer User 123 sehen darf
- [ ] Business-Logic validiert (Grenzen, Zustandsübergänge)

## A05 Security Misconfiguration
- [ ] `ASPNETCORE_ENVIRONMENT` in Produktion nicht `Development`
- [ ] Keine Debug-Endpoints in Produktion (Swagger/OpenAPI-UI nur in Dev)
- [ ] Fehlerdetails nicht an den Client
- [ ] Default-Credentials geändert bzw. entfernt
- [ ] CORS nicht zu offen (`Access-Control-Allow-Origin: *` mit Credentials)
- [ ] Security Headers gesetzt (HSTS, X-Frame-Options bzw. CSP `frame-ancestors`, X-Content-Type-Options)

## A06 Vulnerable Components
- [ ] `dotnet list package --vulnerable --include-transitive` ohne Funde bzw. Funde bewertet
- [ ] NuGetAudit im CI aktiv, hohe und kritische Funde brechen den Build
- [ ] Veraltete Pakete geprüft (`dotnet list package --outdated`)
- [ ] Regelmäßige Audit-Läufe in CI
- Details: [dependency-scanning.md](dependency-scanning.md)

## A07 Authentication Failures
- [ ] Passwort-Policy vorhanden (Mindestlänge, Komplexität oder Sperrliste bekannter Passwörter)
- [ ] MFA für privilegierte Konten
- [ ] Session-Management: Timeout, Invalidierung beim Logout
- [ ] Schutz gegen Password Spraying und Brute Force (Rate Limiting, Lockout)

## A08 Data Integrity Failures
- [ ] Unsichere Deserialisierung vermeiden: keine polymorphe Typauflösung aus Eingaben (`TypeNameHandling` in Newtonsoft.Json, `BinaryFormatter`); feste Zieltypen
- [ ] Signaturprüfung für wichtige Daten (Updates, Pakete, Webhooks)
- [ ] Tamper-Detection bei sensiblen Objekten (Signatur, HMAC)

## A09 Logging & Monitoring Failures
- [ ] Keine sensiblen Daten in Logs (Passwörter, Tokens, PII)
- [ ] Audit-Trails für kritische Operationen
- [ ] Fehlerbehandlung ohne Information Disclosure

## A10 SSRF (Server-Side Request Forgery)
- [ ] URL-Parameter validiert (Schema, Host gegen Allowlist)
- [ ] Server-seitige Redirects nur zu Allowlist-Zielen
- [ ] Schutz gegen DNS Rebinding (aufgelöste IP prüfen, interne Netze sperren)

## PowerShell-spezifisch
- [ ] Keine Credentials im Klartext; Secrets aus SecretManagement oder CI-Secrets
- [ ] `PSCredential`/`SecureString` für Passwörter; `ConvertTo-SecureString -AsPlainText` nur mit Grund (z. B. Secret aus Umgebungsvariable)
- [ ] TLS 1.2+ erzwingen: in PowerShell 7 `Invoke-RestMethod -SslProtocol Tls12, Tls13`. `[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12` stammt aus Windows PowerShell; in PowerShell 7 wirkt es nicht auf `Invoke-RestMethod`/`Invoke-WebRequest` (HttpClient ignoriert ServicePointManager) und schließt TLS 1.3 aus
- [ ] Keine unkontrollierten URLs in `Invoke-RestMethod`/`Invoke-WebRequest`
- [ ] Kein `Invoke-Expression` mit User-Input
