# README-Muster

Ergänzt Abschnitt 1.3 der [SKILL.md](../SKILL.md).

## Inhalt

1. Gliederung
2. Gerüst zum Kopieren
3. Quick Start
4. Badges
5. Beispiele
6. Regeln

## 1. Gliederung

| Nr. | Abschnitt | Inhalt |
|-----|-----------|--------|
| 1 | Titel | Projektname und Kurzbeschreibung in einem Satz |
| 2 | Badges | Build-Status, Version, Lizenz, Coverage |
| 3 | Inhaltsverzeichnis | nur bei langen READMEs |
| 4 | Beschreibung | Was macht das Projekt, für wen? Problem und Lösung |
| 5 | Voraussetzungen | .NET-Version, Werkzeuge, Konten |
| 6 | Quick Start | minimale, kopierbare Schritte bis zum ersten Lauf |
| 7 | Installation | Abhängigkeiten, Systemanforderungen, falls mehr als Quick Start |
| 8 | Konfiguration | Umgebungsvariablen, `appsettings.json` |
| 9 | Verwendung | übliche Abläufe mit 2–3 lauffähigen Beispielen |
| 10 | Architektur | kurze Übersicht über Ordner und Module |
| 11 | Contributing | PR-Ablauf oder Link auf `CONTRIBUTING.md` |
| 12 | Lizenz | Lizenztyp (MIT, Apache 2.0 …) |

## 2. Gerüst zum Kopieren

````markdown
# Projektname

Kurze Beschreibung in 1–2 Sätzen.

## Voraussetzungen

- .NET 10 SDK
- Visual Studio 2026 oder VS Code
- PowerShell 7.4+

## Quick Start

```bash
git clone <repo-url>
cd <projekt>
dotnet build
dotnet run
```

## Konfiguration

| Variable | Beschreibung | Default |
|----------|--------------|---------|
| `API_KEY` | Schlüssel der externen API | Pflicht |

```json
{
  "Logging": { "LogLevel": { "Default": "Information" } },
  "ConnectionStrings": { "Default": "..." }
}
```

## Architektur

Kurze Übersicht über Ordner und Module.

## Contributing

PR-Ablauf, Link auf CONTRIBUTING.md.
````

## 3. Quick Start

Ziel: in 5 Minuten lauffähig. Jeder Schritt ist ein kopierbarer Befehl.

````markdown
## Quick Start

1. Installieren:
   ```bash
   dotnet add package MyProject
   ```
2. Verwenden:
   ```csharp
   var client = new MyClient("api-key");
   var result = await client.FetchAsync();
   Console.WriteLine(result);
   ```
3. Tests ausführen:
   ```bash
   dotnet test
   ```
````

## 4. Badges

Badges verlinken auf die Seite, die den Status zeigt. Workflow-Badges haben die Form `https://github.com/OWNER/REPO/actions/workflows/<datei>.yml/badge.svg`.

```markdown
[![CI](https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/ci.yml)
[![NuGet](https://img.shields.io/nuget/v/MyProject.svg)](https://www.nuget.org/packages/MyProject)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Coverage](https://img.shields.io/codecov/c/github/OWNER/REPO.svg)](https://codecov.io/gh/OWNER/REPO)
```

## 5. Beispiele

Gut sind lauffähige Beispiele mit erwarteter Ausgabe, zuerst der einfache Fall, dann ein fortgeschrittener.

````markdown
## Beispiele

### Grundlagen
```csharp
using MyProject;

var api = new Client(new BasicAuth("user", "pass"));
var users = await api.Users.ListAsync();
foreach (var u in users)
    Console.WriteLine($"{u.Id}: {u.Name}");
// Ausgabe: 1: Alice, 2: Bob
```

### Fortgeschritten: eigener Handler
```csharp
var handler = new RetryHandler(maxRetries: 3);
var client = new Client(auth, handler);
```
````

## 6. Regeln

- Kurz, praktisch, verlinkt; Details in weiterführende Doku, nicht ins README
- Code-Beispiele müssen kompilieren bzw. laufen; Quick Start kopierbar
- Code-Beispiele vor Beschreibungen
- Mit jeder relevanten Code-Änderung aktualisieren
