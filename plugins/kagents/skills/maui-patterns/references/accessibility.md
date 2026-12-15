# MAUI Accessibility

Basiert auf: [davidortinau/maui-skills](https://github.com/davidortinau/maui-skills) (MIT, David Ortinau, Microsoft)

## 1. SemanticProperties (Kern-API)

```xml
<Image Source="logo.png"
       SemanticProperties.Description="Firmenlogo"
       SemanticProperties.Hint="Dekoratives Bild" />

<Label Text="Einstellungen"
       SemanticProperties.HeadingLevel="Level1" />

<Button Text="Speichern"
        SemanticProperties.Description="Änderungen speichern" />
```

## 2. Heading Levels

```xml
<!-- Korrekte Hierarchie einhalten -->
<Label SemanticProperties.HeadingLevel="Level1" Text="Haupttitel" />
<Label SemanticProperties.HeadingLevel="Level2" Text="Abschnitt" />
<Label SemanticProperties.HeadingLevel="Level3" Text="Unterabschnitt" />
```

Nicht jede Plattform unterscheidet alle Stufen; die Hierarchie trotzdem korrekt setzen.

## 3. Sichtbarkeit im Accessibility Tree

```xml
<!-- Element samt Kindern für Screen Reader ausblenden (z. B. verdecktes Layout) -->
<StackLayout AutomationProperties.ExcludedWithChildren="True" />

<!-- Rein dekoratives Element -->
<BoxView AutomationProperties.IsInAccessibleTree="False" />

<!-- Eingabefeld: Placeholder plus Hint, keine Description -->
<Entry Placeholder="E-Mail"
       SemanticProperties.Hint="E-Mail-Adresse eingeben" />
```

- `AutomationProperties.Name` und `HelpText` sind seit .NET 8 veraltet (`[Obsolete]`); stattdessen `SemanticProperties.Description` und `Hint`
- Auf `Entry`/`Editor` keine `SemanticProperties.Description` (Android: TalkBack-Aktionen gehen verloren); `Placeholder` oder `Hint` nutzen. Auf iOS macht `Description` an einem Element mit Kindern die Kinder für den Screen Reader unerreichbar
- `IsInAccessibleTree` meist nicht setzen; auf iOS erreicht der Screen Reader die Kinder eines Elements mit `IsInAccessibleTree="True"` nicht

## 4. Programmatischer Fokus & Announcements

```csharp
// Screen-Reader-Fokus setzen (Erweiterungsmethode auf dem Control)
myEntry.SetSemanticFocus();

// Ankündigung (z. B. nach Lade-Vorgang)
SemanticScreenReader.Default.Announce("3 Ergebnisse geladen");
```

Announce wird nur gesprochen, wenn der Screen Reader der Plattform aktiv ist.

## 5. Platform-spezifische Hinweise

| Platform | Screen Reader | Test-Methode |
|----------|-------------|--------------|
| Android | TalkBack | Einstellungen → Bedienungshilfen → TalkBack |
| iOS | VoiceOver | Einstellungen → Bedienungshilfen → VoiceOver |
| Windows | Narrator | Win + Ctrl + Enter |
| macOS | VoiceOver | Cmd + F5 |

## 6. Checkliste

- [ ] Alle Bilder haben `SemanticProperties.Description`
- [ ] Heading-Hierarchie korrekt (Level1 → Level2 → Level3)
- [ ] Interaktive Elemente haben aussagekräftige Labels
- [ ] Dekorative Elemente sind aus dem Accessibility Tree ausgeblendet
- [ ] Farben haben ausreichend Kontrast (WCAG 2.1 AA: 4.5:1)
- [ ] Touch-Targets mindestens 44x44 Punkte
- [ ] Fokusreihenfolge ist logisch (TabIndex)
- [ ] Mit TalkBack, VoiceOver und Narrator auf jeder Zielplattform getestet
