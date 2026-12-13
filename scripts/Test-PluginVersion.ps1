#Requires -Version 7.4

<#
.SYNOPSIS
    Prueft, ob alle Versionsangaben der Plugin-Manifeste der erwarteten Version entsprechen.

.DESCRIPTION
    Geprueft werden (relativ zu -RepoRoot):
      - plugins/kagents/.claude-plugin/plugin.json          -> version
      - plugins/kagents/.github/plugin/plugin.json          -> version
      - .claude-plugin/marketplace.json                     -> plugins[0].version
      - .github/plugin/marketplace.json                     -> metadata.version und plugins[0].version

    Jede abweichende Angabe wird mit Datei, Ist und Soll gemeldet (GitHub-Actions-
    Annotation '::error file=...'). Eine fehlende Datei, ein fehlendes Feld oder
    ungueltiges JSON ist ebenfalls ein Fehler. Exitcode 1 bei mindestens einem Fehler,
    Exitcode 2 bei ungueltigem Aufruf (-ExpectedVersion nicht im Format X.Y.Z).

.PARAMETER ExpectedVersion
    Erwartete Version im Format X.Y.Z, ohne 'v'.

.PARAMETER RepoRoot
    Wurzel des Repos. Standard: Elternordner dieses Skriptordners.

.EXAMPLE
    pwsh -File scripts/Test-PluginVersion.ps1 -ExpectedVersion 1.22.0
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ExpectedVersion,

    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($ExpectedVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
    Write-Output "::error::ExpectedVersion '$ExpectedVersion' hat nicht das Format X.Y.Z (ohne 'v')."
    exit 2
}

# Jede Angabe: Datei und Feldpfad (Schluessel; Zahl = Index in einem Array)
$checks = @(
    @{ File = 'plugins/kagents/.claude-plugin/plugin.json'; Path = @('version') }
    @{ File = 'plugins/kagents/.github/plugin/plugin.json'; Path = @('version') }
    @{ File = '.claude-plugin/marketplace.json'; Path = @('plugins', 0, 'version') }
    @{ File = '.github/plugin/marketplace.json'; Path = @('metadata', 'version') }
    @{ File = '.github/plugin/marketplace.json'; Path = @('plugins', 0, 'version') }
)

function Get-FieldValue {
    # Liefert @{ Found = <bool>; Value = <Wert> } fuer einen Feldpfad
    param($Node, [object[]]$Path)
    foreach ($step in $Path) {
        if ($step -is [int]) {
            if ($Node -isnot [System.Collections.IList] -or $Node.Count -le $step) { return @{ Found = $false } }
            $Node = $Node[$step]
        } else {
            if ($null -eq $Node -or -not $Node.PSObject.Properties[$step]) { return @{ Found = $false } }
            $Node = $Node.$step
        }
    }
    @{ Found = $true; Value = $Node }
}

$failures = [System.Collections.Generic.List[string]]::new()
$jsonCache = @{}

foreach ($c in $checks) {
    $label = ($c.Path | ForEach-Object { if ($_ -is [int]) { "[$_]" } else { ".$_" } }) -join ''
    $label = $label.TrimStart('.')
    $full = Join-Path $RepoRoot $c.File

    if (-not $jsonCache.ContainsKey($c.File)) {
        if (-not (Test-Path -LiteralPath $full)) {
            $jsonCache[$c.File] = $null
            $failures.Add("::error file=$($c.File)::Datei fehlt.")
        } else {
            try {
                $parsed = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json -Depth 20
                # Leere Datei, null und [] liefern $null ohne Fehler; ein Array ist kein Objekt
                if ($null -eq $parsed -or $parsed -isnot [pscustomobject]) {
                    throw 'Inhalt ist leer oder kein JSON-Objekt'
                }
                $jsonCache[$c.File] = $parsed
            } catch {
                $jsonCache[$c.File] = $null
                $failures.Add("::error file=$($c.File)::Kein gueltiges JSON ($($_.Exception.Message)).")
            }
        }
    }
    $json = $jsonCache[$c.File]
    if ($null -eq $json) { continue }

    $field = Get-FieldValue -Node $json -Path $c.Path
    if (-not $field.Found -or $field.Value -isnot [string]) {
        $failures.Add("::error file=$($c.File)::Feld '$label' fehlt oder ist kein Text.")
    } elseif ($field.Value -cne $ExpectedVersion) {
        $failures.Add("::error file=$($c.File)::Feld '$label' ist '$($field.Value)', erwartet '$ExpectedVersion'.")
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output $_ }
    Write-Output "::error::Versionspruefung fehlgeschlagen ($($failures.Count) Fehler, erwartet $ExpectedVersion)."
    exit 1
}
Write-Output "Versionspruefung: alle Manifeste stehen auf $ExpectedVersion."
exit 0
