# Code Security Review: Muster

## Inhalt
1. .NET: Risiko-Schnellliste
2. .NET: Secrets und Authorization
3. .NET: IDOR und Ressourcenzugriff
4. .NET: Path Traversal
5. .NET: CSRF und Zertifikate
6. PowerShell: Risiko-Schnellliste
7. PowerShell: Command Injection und URLs
8. PowerShell: Credentials und TLS
9. Checkliste

## 1. .NET: Risiko-Schnellliste

```csharp
// ❌ RISIKO: Secrets im Code
const string connectionString = "Server=db;Password=secret123";

// ❌ RISIKO: Anonym ohne Begründung
[AllowAnonymous]
[HttpGet("sensitive")]

// ❌ RISIKO: new HttpClient() je Aufruf (Socket-Erschöpfung), Standard-Timeout 100 s
//    → IHttpClientFactory und bewusst gesetzter Timeout
var client = new HttpClient();

// ❌ RISIKO: Format String aus User-Input
string.Format(userInput, value)

// ❌ RISIKO: Unkontrollierte Command Execution
Process.Start(userInput)

// ❌ RISIKO: Path Traversal
File.ReadAllText(userSuppliedPath)

// ❌ RISIKO: CSRF nicht geschützt (Cookie-Authentifizierung, MVC/Razor Pages)
[HttpPost]
public IActionResult Create(Model m) { }

// ❌ RISIKO: Zertifikatsprüfung abgeschaltet (Connection String)
TrustServerCertificate=true
```

## 2. .NET: Secrets und Authorization

```csharp
// ❌ BAD: Hardcoded Secret + fehlendes [Authorize]
var apiKey = "sk-1234567890";
[HttpPost("/api/users/{id}")]
public async Task<IActionResult> UpdateUser(int id, UserDto dto) { }

// ✅ GOOD: Configuration + explizite Authorization
var apiKey = configuration["ApiKeys:External"];
[Authorize]
[HttpPost("/api/users/{id}")]
public async Task<IActionResult> UpdateUser(int id, UserDto dto) { }
```

## 3. .NET: IDOR und Ressourcenzugriff

```csharp
// ❌ BAD: keine Prüfung des Besitzers
[Authorize]
public async Task<IActionResult> GetOrder(int orderId)
{
    return Ok(await db.Orders.FindAsync(orderId));
}

// ✅ GOOD: Besitz prüfen
var userId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
var order = await db.Orders.FirstOrDefaultAsync(
    o => o.Id == orderId && o.UserId == userId);
return order is null ? NotFound() : Ok(order);
```

## 4. .NET: Path Traversal

```csharp
// ❌ BAD: User-Input direkt im Pfad
public IActionResult DownloadFile(string filename) =>
    PhysicalFile(Path.Combine("/uploads", filename), "application/octet-stream");

// ✅ GOOD: vollständigen Pfad bilden und gegen das Basisverzeichnis prüfen
var basePath = Path.GetFullPath("/uploads") + Path.DirectorySeparatorChar;
var filePath = Path.GetFullPath(Path.Combine(basePath, filename));
if (!filePath.StartsWith(basePath, StringComparison.Ordinal)) return Forbid();
return PhysicalFile(filePath, "application/octet-stream");
```

- Das abschließende Trennzeichen verhindert, dass `/uploads-evil/...` als innerhalb von `/uploads` gilt
- Auf Windows (Groß-/Kleinschreibung egal) `StringComparison.OrdinalIgnoreCase`
- Besser noch: Downloads über eine Allowlist (ID → gespeicherter Dateiname aus der Datenbank) statt freier Namen

## 5. .NET: CSRF und Zertifikate

```csharp
// CSRF: Antiforgery-Token bei zustandsändernden Requests mit Cookie-Authentifizierung
[HttpPost]
[ValidateAntiForgeryToken]
public async Task<IActionResult> DeleteUser(int id) { }

// Zertifikate: HttpClientHandler prüft standardmäßig; nie abschalten
// (kein ServerCertificateCustomValidationCallback, der immer true liefert)
var client = new HttpClient(new HttpClientHandler());
```

## 6. PowerShell: Risiko-Schnellliste

```powershell
# ❌ RISIKO: Unkontrollierte Code-Ausführung
Invoke-Expression $userInput

# ❌ RISIKO: Unkontrollierte URL
Invoke-RestMethod -Uri $userUrl

# ❌ RISIKO: Credentials im Klartext
$password = "MyPassword123"

# ❌ RISIKO: Untypisierter Credential-Parameter (keine Validierung)
function Invoke-Something { param($Credential) ... }
# ✅ param([Parameter(Mandatory)][pscredential]$Credential)

# ❌ RISIKO: AsPlainText ohne Grund
ConvertTo-SecureString -AsPlainText "secret"
```

## 7. PowerShell: Command Injection und URLs

```powershell
# ❌ BAD: Invoke-Expression (Code Injection)
Invoke-Expression $userInput

# ✅ GOOD: direkter Aufruf mit Argumenten
& $commandName @arguments

# ❌ BAD: nicht validierte URL
Invoke-RestMethod -Uri $userProvidedUrl

# ✅ GOOD: Allowlist prüfen
if ($url -notmatch '^https://trusted-domain\.com/') { throw "URL nicht erlaubt: $url" }
```

`$commandName` selbst muss aus einer festen Liste stammen, nicht aus User-Input.

## 8. PowerShell: Credentials und TLS

```powershell
# ❌ BAD: Klartext-Passwort
$cred = [pscredential]::new('user', (ConvertTo-SecureString 'MyPassword123' -AsPlainText -Force))

# ✅ GOOD: interaktiv oder aus einem Secret
$password = Read-Host -AsSecureString
$password = $env:DB_PASSWORD | ConvertTo-SecureString -AsPlainText -Force   # Secret aus CI

# ✅ GOOD: TLS 1.2+ in PowerShell 7
Invoke-RestMethod -Uri $url -SslProtocol Tls12, Tls13
```

## 9. Checkliste

- [ ] `[Authorize]` auf allen nicht-öffentlichen Endpoints
- [ ] Resource-Level Checks (User besitzt die Ressource)
- [ ] Keine hartcodierten Secrets (Configuration nutzen)
- [ ] Nur parametrisierte SQL-Abfragen
- [ ] Datei-Uploads validiert (Größe, Endung, Typ)
- [ ] Datei-Downloads über Allowlist
- [ ] CSRF-Token bei zustandsändernden Operationen
- [ ] HTTPS erzwungen
- [ ] Input-Validation (Länge, Typ)
- [ ] Logs ohne PII
