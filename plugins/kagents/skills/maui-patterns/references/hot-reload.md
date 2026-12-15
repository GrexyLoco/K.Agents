# MAUI Hot Reload

Basiert auf: [davidortinau/maui-skills](https://github.com/davidortinau/maui-skills) (MIT, David Ortinau, Microsoft)

## 1. Hot-Reload-Typen

| Typ | Was | Funktioniert bei |
|-----|-----|-----------------|
| XAML Hot Reload | UI-Markup-Änderungen | Layout, Styles, Bindings |
| C# Hot Reload | Code-Änderungen | Methoden-Bodies, Lambdas, neue Member (siehe 3.) |
| Blazor Hybrid | Razor/CSS | Blazor-Komponenten in MAUI |

## 2. XAML Hot Reload geht nicht

1. **Visual Studio:** Debug → Optionen → XAML Hot Reload: "Enable XAML Hot Reload", "WinUI (including .NET MAUI)" und "Android and iOS (.NET MAUI)" aktiviert?
2. **Konfiguration:** App läuft im Debug mit angehängtem Debugger; die Build-Konfiguration muss `Debug` heißen
3. **Encoding:** `.cs`-Dateien als UTF-8 **mit** BOM speichern; ohne BOM (Standard vieler Linux-/macOS-Editoren) scheitert XAML Hot Reload still
4. **Fehlerliste:** Steht ein XHR-Fehler (XAML Hot Reload) an, werden keine Änderungen übernommen
5. **Dateien/Pakete:** Hinzufügen, Entfernen oder Umbenennen von Dateien und NuGet-Paketen braucht Rebuild und Redeploy
6. **iOS:** Linker auf "Don't Link"
7. Ausgabe prüfen: View → Output → "Hot Reload"; bei Bedarf ganze Seite neu laden (Alt+F10)

## 3. C# Hot Reload

Seit .NET 6 gehen die meisten Änderungen: Methoden-Bodies, Lambdas, lokale Variablen, neue Methoden, Felder, Konstruktoren und Typen, Generics (mit Einschränkungen, siehe Roslyn "EnC Supported Edits").

Funktioniert **nicht** bei:
- Änderungen an aktiven Anweisungen (Code, der gerade auf dem Call Stack steht)
- Release- oder eigenen Build-Konfigurationen, optimiertem Code
- Trimming (`PublishTrimmed`) oder ReadyToRun im Debug-Profil

MAUI-Besonderheit: Geänderter UI-Code im Konstruktor oder in einem Event-Handler läuft nicht erneut; dafür den `MetadataUpdateHandler` (5.) nutzen.

## 4. dotnet watch und Diagnose

```bash
# Mit Hot Reload starten (Ctrl+R erzwingt Neustart)
dotnet watch --project MyMauiApp
```

- `dotnet watch` für Android und iOS ist laut Microsoft Learn ab .NET 11 durchgehend nutzbar; iOS braucht `<MtouchLink>None</MtouchLink>`
- Bei "rude edits" fragt `dotnet watch`, ob die App neu starten soll

```bash
# XAML Hot Reload ausführlich protokollieren
export HOTRELOAD_XAML_LOG_MESSAGES=1

# C# Hot Reload: Roslyn-Edit-and-Continue-Diagnose in ein Verzeichnis schreiben
export Microsoft_CodeAnalysis_EditAndContinue_LogDir=/tmp/HotReloadLog
```

PowerShell: `$env:HOTRELOAD_XAML_LOG_MESSAGES = '1'`.

## 5. MetadataUpdateHandler

```csharp
[assembly: MetadataUpdateHandler(typeof(HotReloadHandler))]

internal static class HotReloadHandler
{
    internal static void ClearCache(Type[]? updatedTypes) { }
    internal static void UpdateApplication(Type[]? updatedTypes)
    {
        // UI nach Hot Reload aktualisieren
        MainThread.BeginInvokeOnMainThread(() =>
        {
            // Page neu laden oder State refreshen
        });
    }
}
```

`ClearCache` läuft zuerst (Caches leeren), danach `UpdateApplication` (UI neu aufbauen).
