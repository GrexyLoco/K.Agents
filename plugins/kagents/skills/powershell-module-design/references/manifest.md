# Modul-Manifest (.psd1)

## 1. Vollständiges Manifest

```powershell
@{
    RootModule        = 'MyModule.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '12345678-1234-1234-1234-123456789012'

    Author            = 'Your Name'
    Description       = 'Module description'

    FunctionsToExport = @('Get-MyItem', 'Set-MyItem')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    RequiredModules   = @(
        @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }
    )

    PrivateData = @{
        PSData = @{
            Tags         = @('automation', 'deployment')
            LicenseUri   = 'https://github.com/OWNER/REPO/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/OWNER/REPO'
            ReleaseNotes = 'Release notes here'
        }
    }
}
```

## 2. Schlüsselfelder

| Feld | Regel |
|------|-------|
| `RootModule` | Einstiegspunkt (.psm1) |
| `ModuleVersion` | SemVer MAJOR.MINOR.PATCH; in ReleaseFlow-Repos aus dem Train (siehe [publishing.md](publishing.md)) |
| `GUID` | Eindeutige Kennung; nur bei Umbenennung des Moduls neu erzeugen |
| `FunctionsToExport` | Öffentliche API, explizit aufgezählt; alles andere bleibt privat |
| `CmdletsToExport`, `VariablesToExport`, `AliasesToExport` | `@()`, wenn nichts exportiert wird |
| `RequiredModules` | Abhängigkeiten mit Versionsangabe |
| `PrivateData.PSData` | Metadaten für die Galerie (Tags, Lizenz, Projekt, Release Notes) |

`PrivateFunctionsToExport` ist kein Manifest-Schlüssel. `Test-ModuleManifest` und `Import-Module` brechen mit "ungültige Elemente" ab. Private Funktionen stehen einfach nicht in `FunctionsToExport`; ob das Manifest zur Ordnerstruktur passt, prüft ein Test: jede Datei in `Functions/Public/` steht in `FunctionsToExport` und umgekehrt.

## 3. Public/Private-Trennung

```powershell
# Functions/Public/Get-MyItem.ps1
function Get-MyItem {
    [CmdletBinding()]
    param([string]$Name)
    # öffentliche Logik
}

# Functions/Private/Invoke-MyHelper.ps1
function Invoke-MyHelper {
    [CmdletBinding()]
    param([string]$Value)
    # interner Helfer
}

# MyModule.psm1
$public  = @(Get-ChildItem -Path (Join-Path $PSScriptRoot 'Functions' 'Public') -Filter '*.ps1')
$private = @(Get-ChildItem -Path (Join-Path $PSScriptRoot 'Functions' 'Private') -Filter '*.ps1' -Recurse)
foreach ($file in @($private) + @($public)) { . $file.FullName }
Export-ModuleMember -Function $public.BaseName
```

- Klare API-Grenze, einfacher zu testen, weniger Namenskonflikte
- Keine eingebauten Cmdlet-Namen (`Get-Item`) und keine automatischen Variablen (`$Input`) als Parameternamen
- Reihenfolge und Handlers-Ordner: SKILL.md 1.4

## 4. Abhängigkeiten

```powershell
RequiredModules = @(
    @{ ModuleName = 'Az.Accounts'; ModuleVersion = '2.15.0' }   # Mindestversion
    @{ ModuleName = 'Pester'; RequiredVersion = '5.6.1' }       # exakt, nur wenn nötig
)
```

- Versionen im Manifest angeben, damit Installationen reproduzierbar sind
- `ModuleVersion` (Mindestversion) bevorzugen; exakt (`RequiredVersion`) oder mit Obergrenze (`MaximumVersion`) nur bei bekanntem Bruch
- Abhängigkeiten, die nicht aus derselben Galerie kommen, unter `PrivateData.PSData.ExternalModuleDependencies` nennen
- Skripte prüfen Abhängigkeiten mit `#Requires -Modules @{ ModuleName = 'Az.Accounts'; ModuleVersion = '2.15.0' }`; ein Modul installiert nichts still nach
