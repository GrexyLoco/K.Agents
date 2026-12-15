# Comment-Based Help (PowerShell)

Ergänzt Abschnitt 1.5 der [SKILL.md](../SKILL.md). Quelle: [about_Comment_Based_Help (Microsoft Learn)](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_comment_based_help).

## 1. Vorlage

```powershell
function Invoke-DataSync {
    <#
    .SYNOPSIS
        Synchronisiert lokale Daten mit dem Remote-Server.

    .DESCRIPTION
        Lädt lokale Änderungen hoch und zieht Remote-Updates.
        Konflikte werden nach Zeitstempel aufgelöst.

    .PARAMETER Source
        Lokaler Pfad zur Datenquelle. Muss existieren. Unterstützt keine Wildcards.

    .PARAMETER Destination
        URL des Remote-Servers, z. B. https://api.example.com.

    .PARAMETER Force
        Überschreibt Konflikte mit der lokalen Version.

    .EXAMPLE
        Invoke-DataSync -Source ./data -Destination 'https://api.example.com'

        Standard-Sync; bei Konflikten wird nachgefragt.

    .EXAMPLE
        Invoke-DataSync -Source ./data -Destination 'https://api.example.com' -Force

        Überschreibt alle Remote-Versionen mit den lokalen Daten.

    .OUTPUTS
        PSCustomObject mit Success (bool), Synced (int), Conflicts (int).

    .NOTES
        Erfordert PowerShell 7.4+.

    .LINK
        https://github.com/OWNER/REPO
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Source,

        [Parameter(Mandatory)]
        [uri]$Destination,

        [switch]$Force
    )
    # ...
}
```

## 2. Schlüsselwörter

| Schlüsselwort | Zweck | Regel |
|---------------|-------|-------|
| `.SYNOPSIS` | Kurzbeschreibung | eine Zeile, nur einmal |
| `.DESCRIPTION` | ausführliche Erklärung | nur einmal |
| `.PARAMETER <Name>` | Parameter | je Parameter; Gültigkeit, Wildcards, Default nennen |
| `.EXAMPLE` | Beispielaufruf | mindestens eines, besser zwei; Befehl, dann Erklärung oder Ausgabe |
| `.INPUTS` | Typen aus der Pipeline | je Typ, wenn die Funktion Pipeline-Eingabe nimmt |
| `.OUTPUTS` | Rückgabetyp | Typ und wichtige Properties |
| `.NOTES` | Zusatzinfos | Voraussetzungen, Performance, Hinweise |
| `.LINK` | Verweise | URL oder Name eines verwandten Befehls |

Die Reihenfolge der Parameter in der Hilfe folgt dem `param()`-Block, nicht der Reihenfolge der `.PARAMETER`-Einträge.

## 3. Platzierung

- In Funktionen: am Anfang oder Ende des Rumpfs, oder direkt vor `function`; dann höchstens eine Leerzeile zwischen Hilfeblock und `function`, sonst ordnet `Get-Help` die Hilfe dem Skript zu
- In Skripten: am Dateianfang (davor nur Kommentare und Leerzeilen, z. B. `#Requires`). Folgt direkt eine Funktion, braucht es mindestens zwei Leerzeilen dazwischen, sonst gilt die Hilfe für die Funktion

## 4. Prüfen

```powershell
Get-Help Invoke-DataSync
Get-Help Invoke-DataSync -Full
Get-Help Invoke-DataSync -Examples
Get-Help Invoke-DataSync -Parameter Source
```
