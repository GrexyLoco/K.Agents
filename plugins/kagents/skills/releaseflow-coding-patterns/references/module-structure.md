# ReleaseFlow: Modul-Struktur und Laden

## Inhalt
1. Modul-Struktur
2. Dot-Sourcing-Reihenfolge im .psm1

## 1. Modul-Struktur
```
ModuleName/
├── ModuleName.psd1              # Manifest
├── ModuleName.psm1              # Root Module (Dot-Sourcing)
├── Functions/
│   ├── Public/                  # Exportierte Functions (max 2-3)
│   │   ├── New-Release.ps1
│   │   └── New-ReleaseTrain.ps1
│   └── Private/                 # Interne Functions
│       ├── Get-ReleaseContext.ps1
│       ├── Test-ReleaseGuardrails.ps1
│       └── Handlers/            # Sub-Kategorie für Spezialisten
│           ├── Update-PowerShellVersion.ps1
│           └── Update-DotNetVersion.ps1
├── Tests/
│   ├── ModuleName.Feature.Tests.ps1
│   └── INTEGRATION-TEST-PLAN.md
└── action.yml                   # GitHub Action Interface
```

## 2. Dot-Sourcing-Reihenfolge im .psm1
```powershell
$script:ModuleRoot = $PSScriptRoot

# 1. Handlers zuerst (werden von Private Functions benötigt)
$handlerFunctions = @(Get-ChildItem -Path "$script:ModuleRoot/Functions/Private/Handlers" -Filter '*.ps1' -ErrorAction SilentlyContinue)
foreach ($file in $handlerFunctions) {
    try { . $file.FullName; Write-Verbose "Loaded handler: $($file.BaseName)" }
    catch { Write-Error "Failed to load handler '$($file.Name)': $_"; throw }
}

# 2. Private Functions
$privateFunctions = @(Get-ChildItem -Path "$script:ModuleRoot/Functions/Private" -Filter '*.ps1' -ErrorAction SilentlyContinue)
foreach ($file in $privateFunctions) {
    try { . $file.FullName; Write-Verbose "Loaded private: $($file.BaseName)" }
    catch { Write-Error "Failed to load private '$($file.Name)': $_"; throw }
}

# 3. Public Functions zuletzt
$publicFunctions = @(Get-ChildItem -Path "$script:ModuleRoot/Functions/Public" -Filter '*.ps1' -ErrorAction SilentlyContinue)
foreach ($file in $publicFunctions) {
    try { . $file.FullName; Write-Verbose "Loaded public: $($file.BaseName)" }
    catch { Write-Error "Failed to load public '$($file.Name)': $_"; throw }
}
```

