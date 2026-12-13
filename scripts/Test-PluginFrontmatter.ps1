#Requires -Version 7.4

<#
.SYNOPSIS
    Prueft die YAML-Koepfe (Frontmatter) der Plugin-Skills.

.DESCRIPTION
    Liest jede skills/*/SKILL.md unter -PluginRoot und prueft:
      - der Kopf ist vorhanden (erste Zeile '---', schliessendes '---')
      - der Kopf ist gueltiges YAML (Parser: powershell-yaml)
      - 'name' und 'description' sind vorhanden und nicht leer

    Jeder Fehler wird mit Dateipfad gemeldet (GitHub-Actions-Annotation
    '::error file=...'). Bei mindestens einem Fehler Exitcode 1.

    Die Pruefungen liegen in einzelnen Funktionen (Get-Frontmatter,
    Test-SkillFrontmatter), damit weitere Pruefungen (z. B. fuer Agents)
    nach demselben Muster ergaenzt werden koennen.

.PARAMETER PluginRoot
    Wurzel des Plugins (enthaelt den Ordner 'skills').

.EXAMPLE
    pwsh -File scripts/Test-PluginFrontmatter.ps1 -PluginRoot plugins/kagents
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$PluginRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Module -ListAvailable -Name powershell-yaml)) {
    Write-Output '::error::Modul powershell-yaml fehlt (Install-Module powershell-yaml -Scope CurrentUser).'
    exit 2
}
Import-Module powershell-yaml

function Get-Frontmatter {
    <#
    .SYNOPSIS
        Liest den YAML-Kopf einer Markdown-Datei.
    .DESCRIPTION
        Liefert ein Objekt mit Data (Hashtable oder $null) und Error (Text oder $null).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $raw = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject]@{ Data = $null; Error = 'Datei ist leer.' }
    }
    # BOM entfernen, Zeilenenden vereinheitlichen
    $lines = $raw.TrimStart([char]0xFEFF) -split '\r?\n'
    if ($lines[0].TrimEnd() -ne '---') {
        return [pscustomobject]@{ Data = $null; Error = "Kein YAML-Kopf: erste Zeile ist nicht '---'." }
    }
    $end = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].TrimEnd() -eq '---') { $end = $i; break }
    }
    if ($end -lt 0) {
        return [pscustomobject]@{ Data = $null; Error = "YAML-Kopf nicht geschlossen (schliessendes '---' fehlt)." }
    }
    $yaml = ($lines[1..($end - 1)] -join "`n")
    try {
        $data = ConvertFrom-Yaml -Yaml $yaml
    } catch {
        return [pscustomobject]@{ Data = $null; Error = "Ungueltiges YAML: $($_.Exception.Message)" }
    }
    if ($data -isnot [System.Collections.IDictionary]) {
        return [pscustomobject]@{ Data = $null; Error = 'YAML-Kopf ist kein Schluessel-Wert-Block.' }
    }
    [pscustomobject]@{ Data = $data; Error = $null }
}

function Test-RequiredText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Data,
        [Parameter(Mandatory)][string]$Key
    )
    if (-not $Data.Contains($Key)) { return "Pflichtfeld '$Key' fehlt." }
    $value = $Data[$Key]
    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
        return "Pflichtfeld '$Key' ist leer oder kein Text."
    }
    return $null
}

function Test-SkillFrontmatter {
    <#
    .SYNOPSIS
        Prueft eine SKILL.md; liefert eine Liste von Fehlertexten (leer = in Ordnung).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $fm = Get-Frontmatter -Path $Path
    if ($fm.Error) { return @($fm.Error) }
    $errors = foreach ($key in 'name', 'description') {
        Test-RequiredText -Data $fm.Data -Key $key
    }
    @($errors | Where-Object { $_ })
}

# --- Ausfuehrung ---
$failures = [System.Collections.Generic.List[string]]::new()

$skillsDir = Join-Path $PluginRoot 'skills'
$skillFiles = @()
if (Test-Path -LiteralPath $skillsDir) {
    # Ordner ohne SKILL.md fallen sonst unbemerkt durch
    foreach ($dir in Get-ChildItem -LiteralPath $skillsDir -Directory) {
        $file = Join-Path $dir.FullName 'SKILL.md'
        if (Test-Path -LiteralPath $file) {
            $skillFiles += $file
        } else {
            $failures.Add("::error file=$($dir.FullName)::SKILL.md fehlt im Skill-Ordner.")
        }
    }
}
if ($skillFiles.Count -eq 0) {
    $failures.Add("::error::Keine Skills gefunden unter '$skillsDir'.")
}

foreach ($file in $skillFiles) {
    foreach ($err in Test-SkillFrontmatter -Path $file) {
        $failures.Add("::error file=$file::$err")
    }
}

Write-Output "$($skillFiles.Count) Skill-Koepfe geprueft."
if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output $_ }
    Write-Output "::error::Frontmatter-Pruefung fehlgeschlagen ($($failures.Count) Fehler)."
    exit 1
}
Write-Output 'Frontmatter-Pruefung: alles in Ordnung.'
exit 0
