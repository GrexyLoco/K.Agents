# Inline-Kommentare

Ergänzt Abschnitt 1.6 der [SKILL.md](../SKILL.md). Issue-Nummern und URLs in den Beispielen sind Platzhalter (`<org>/<repo>`, `#1234`), keine echten Fundstellen.

## Inhalt

1. Wann kommentieren
2. Wann nicht kommentieren
3. Warum statt Was
4. Richtwerte und Pflege

## 1. Wann kommentieren

### 1.1 Workaround mit Bug-Referenz und Bedingung zum Entfernen

```csharp
// WORKAROUND: Bibliothek X wirft bei leeren Listen statt leer zurückzugeben.
// Issue: https://github.com/<org>/<repo>/issues/1234
// Entfernen, sobald Version 3.2 mit dem Fix eingebunden ist.
if (items.Count == 0) return [];
```

### 1.2 Nicht offensichtliche Business-Regel mit Quelle

```csharp
// Rechnungen an Behörden brauchen die USt-IdNr., nicht die Steuernummer
// (Vorgabe Buchhaltung, Issue #567). Bewusst explizit gehalten.
if (customer.IsGovernmentAgency)
    line.TaxIdFormat = TaxIdFormat.VatId;
```

```csharp
// Vertraglich vereinbart, keine technische Entscheidung (Issue #568):
// Premium-Kunden 14 Tage Testzeitraum, alle anderen 7.
var trialDays = customer.IsPremium ? 14 : 7;
```

```csharp
// Bestellung nur, wenn: 1. gültige Rechnungsadresse, 2. Summe <= Kreditlimit,
// 3. Lieferland nicht gesperrt.
if (!ValidateOrderPlacement(order)) throw new OrderRejectedException(order.Id);
```

### 1.3 Reihenfolge- oder Zustands-Invariante

```csharp
// Rollen ERST NACH dem Permission-Sync cachen: vorher gecachte Rollen
// sind veraltet und führen zu falschen Autorisierungsentscheidungen.
// (siehe Incident 2026-02-15)
await service.SyncPermissionsAsync();
_roleCache = await service.FetchRolesAsync();
```

### 1.4 Begründung einer Performance-Abwägung

```csharp
// Alle Einträge in den Speicher laden (langsam bei großen Listen), weil nach
// einem berechneten Feld sortiert wird. Die Alternative, eine Window-Funktion
// in SQL, bräuchte eine Schemaänderung.
var items = await service.GetAllAsync();
var sorted = items.OrderByDescending(x => x.Orders.Sum(o => o.Amount)).ToList();
```

### 1.5 Schutzmaßnahme, deren Grund der Code nicht zeigt

```csharp
// Untrusted Input: ohne Timeout kann ein Regex bei großen Eingaben lange laufen
// (Backtracking). Länge vorab begrenzen und Timeout setzen.
if (input.Length > MaxInputLength)
    throw new ValidationException("Eingabe zu groß");

var match = Regex.Match(input, pattern, RegexOptions.None, TimeSpan.FromSeconds(1));
```

## 2. Wann nicht kommentieren

| Fall | Schlecht | Besser |
|------|----------|--------|
| Selbsterklärender Code | `// Summe berechnen` über `var total = items.Sum(x => x.Price);` | sprechender Name: `var totalPrice = items.Sum(x => x.Price);` |
| Offensichtliches | `count++; // Zähler erhöhen` | kein Kommentar, Name sagt es: `successCount++;` |
| Auskommentierter Code | `// var oldWay = DateTime.Now.AddDays(1);` | löschen, Git hat die Historie |
| TODO ohne Bezug | `// TODO: später fixen` | `// TODO(#1234): Schleife ist O(n²), Ziel O(n log n)` |
| Eindeutige Bedingung | `// aktiv und nicht gelöscht` über `user.Status == Status.Active && !user.IsDeleted` | kein Kommentar |

## 3. Warum statt Was

```csharp
// ❌ Was (zeigt der Code):
// JSON parsen
var data = JsonSerializer.Deserialize<Data>(json);

// ✅ Warum (nicht offensichtlich):
// Die Alt-API liefert camelCase, unsere Klassen nutzen PascalCase;
// System.Text.Json vergleicht Namen standardmäßig case-sensitiv.
var options = new JsonSerializerOptions { PropertyNameCaseInsensitive = true };
var data = JsonSerializer.Deserialize<Data>(json, options);
```

```csharp
// ❌ Was:
// Neuen Benutzer anlegen
var user = new User(request);

// ✅ Warum:
// UTC, weil die Datenbank alle Zeitstempel in UTC speichert.
var user = new User(request) { CreatedAt = DateTime.UtcNow };
```

## 4. Richtwerte und Pflege

- **Dichte:** grob ein Kommentar auf 10–20 Zeilen, nicht pro Zeile
- **Platz:** über dem erklärten Block, nicht am Zeilenende
- **Länge:** 1–3 Zeilen; braucht es mehr, Methode mit sprechendem Namen extrahieren
- **Ton:** nicht offensichtliche Entscheidungen erklären, Issues verlinken
- **Sprache:** je Datei einheitlich
- **Pflege:** im Code Review veraltete Kommentare entfernen
