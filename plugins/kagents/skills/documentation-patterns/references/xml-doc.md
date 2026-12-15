# XML-Doc Comments (C#)

Ergänzt Abschnitt 1.4 der [SKILL.md](../SKILL.md). Quelle der Tag-Regeln: [Recommended XML tags (Microsoft Learn)](https://learn.microsoft.com/dotnet/csharp/language-reference/xmldoc/recommended-tags).

## Inhalt

1. Vollständiges Beispiel
2. Tags
3. Parameter mit Constraints
4. Beispielcode in Kommentaren
5. Werkzeuge
6. Checkliste

## 1. Vollständiges Beispiel

```csharp
/// <summary>
/// Erstellt einen neuen Benutzer im System.
/// </summary>
/// <param name="request">Die Registrierungsdaten; die E-Mail-Adresse muss gültig sein.</param>
/// <returns>Den erstellten Benutzer mit generierter ID.</returns>
/// <exception cref="ArgumentNullException">Wenn <paramref name="request"/> null ist.</exception>
/// <exception cref="ValidationException">Wenn die E-Mail-Adresse ungültig oder schon vergeben ist.</exception>
/// <remarks>
/// Löst nach dem Speichern das Ereignis <see cref="UserCreated"/> aus.
/// </remarks>
/// <example>
/// <code>
/// var user = await userService.CreateAsync(
///     new CreateUserRequest("test@example.com", "Max Mustermann"));
/// Console.WriteLine($"Erstellt: {user.Id}");
/// </code>
/// </example>
public async Task<UserDto> CreateAsync(CreateUserRequest request)
```

## 2. Tags

| Tag | Zweck | Regel |
|-----|-------|-------|
| `<summary>` | Kurzbeschreibung | 1–2 ganze Sätze, beginnt mit Verb (Erstellt, Gibt, Prüft) |
| `<param>` | Parameter | jeder Parameter, mit Einheit, Bereich, Default |
| `<returns>` | Rückgabewert | außer bei `void` und `Task` ohne Ergebnis |
| `<exception cref>` | erwartete Exceptions | mit Bedingung |
| `<remarks>` | Zusatzwissen | Seiteneffekte, Grenzfälle |
| `<example>` + `<code>` | Code-Beispiel | bei nicht trivialen APIs |
| `<see cref>` | Verweis auf Typ oder Member | der Compiler prüft, dass das Ziel existiert |
| `<paramref>` | Parameter im Fließtext | statt den Namen nur zu schreiben |
| `<inheritdoc/>` | Doku erben | bei Overrides und Interface-Implementierungen statt Kopie |

Generische Typen in `cref` mit geschweiften Klammern: `<see cref="List{T}"/>`.

## 3. Parameter mit Constraints

Typ steht in der Signatur; der Kommentar nennt, was die Signatur nicht sagt.

```csharp
/// <param name="timeout">
/// Wartezeit in Millisekunden. Gültig: 100–60000. Default: 5000.
/// </param>
public async Task WaitAsync(int timeout = 5000)

/// <param name="mode">
/// Sync-Modus. Zulässige Werte: "merge", "overwrite", "manual". Default: "manual".
/// </param>
public void SetMode(string mode = "manual")
```

## 4. Beispielcode in Kommentaren

- Muss kompilieren und laufen, kein Pseudocode
- Kurz: 3–5 Zeilen, kein ganzes Feature
- Realer Anwendungsfall, nicht nur der Happy Path
- Fehlerbehandlung zeigen, wenn sie zur Verwendung gehört:

```csharp
/// <example>
/// <code>
/// try
/// {
///     var result = await api.DeleteAsync(userId);
///     Console.WriteLine($"Gelöscht: {result.Id}");
/// }
/// catch (NotFoundException ex)
/// {
///     Console.WriteLine($"Benutzer nicht gefunden: {ex.Message}");
/// }
/// </code>
/// </example>
```

## 5. Werkzeuge

- IntelliSense zeigt `<summary>` bei der Vervollständigung, `<param>` beim Hover über Argumente, `<exception>` in der Quick Info
- `<GenerateDocumentationFile>true</GenerateDocumentationFile>` erzeugt die XML-Datei für NuGet-Pakete; CS1591 meldet fehlende Kommentare an öffentlichen Membern
- Der Compiler warnt bei ungültigem XML, unbekanntem `<param>`-Namen und nicht auflösbarem `cref`

## 6. Checkliste

- [ ] Jeder öffentliche Typ, jede Methode, jede Property dokumentiert
- [ ] Summary beginnt mit Verb
- [ ] Alle Parameter und Rückgabewerte dokumentiert
- [ ] Exceptions mit Bedingung genannt
- [ ] Beispielcode lauffähig
- [ ] Build ohne XML-Doc-Warnungen (keine Tippfehler in Tags oder Namen)
