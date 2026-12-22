#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Deinstalliert K.Agents aus den User-Level Verzeichnissen fuer Visual Studio 2026.

.DESCRIPTION
    Entfernt nur die Agents und Skills, die aus K.Agents stammen, und den Werkzeugordner
    (ToolsPath). Der Ordner darueber (Standard: kagents) wird nur entfernt, wenn er danach leer ist.
    Andere Custom Agents/Skills im selben Verzeichnis bleiben erhalten.

    Die Zuordnung erfolgt ueber den Dateinamen (Agents) bzw. Ordnernamen (Skills),
    abgeglichen mit dem lokalen K.Agents-Repo unter plugins/kagents/.

.PARAMETER AgentsPath
    Pfad der User-Level Agents. Standard: $env:USERPROFILE\.github\agents

.PARAMETER SkillsPath
    Pfad der User-Level Skills. Standard: $env:USERPROFILE\.github\skills

.PARAMETER ToolsPath
    Pfad der Werkzeuge. Der Ordner muss 'tools' heissen. Standard: $env:USERPROFILE\.github\kagents\tools

.EXAMPLE
    ./scripts/Uninstall-KAgentsVS.ps1

.EXAMPLE
    ./scripts/Uninstall-KAgentsVS.ps1 -WhatIf
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$AgentsPath = (Join-Path $env:USERPROFILE '.github' 'agents'),
    [string]$SkillsPath = (Join-Path $env:USERPROFILE '.github' 'skills'),
    [string]$ToolsPath = (Join-Path $env:USERPROFILE '.github' 'kagents' 'tools')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Nur einen Ordner namens 'tools' entfernen (Schutz vor einem falschen Pfad)
. (Join-Path $PSScriptRoot 'ConvertTo-VS2026AgentContent.ps1')
$ToolsPath = Resolve-VS2026ToolsPath -ToolsPath $ToolsPath -SourcePath (Join-Path (Split-Path -Parent $PSScriptRoot) 'plugins' 'kagents' 'tools') -RepoRoot (Split-Path -Parent $PSScriptRoot)

$scriptRoot = Split-Path -Parent $PSScriptRoot
$pluginRoot = Join-Path $scriptRoot 'plugins' 'kagents'

$agentsSource = Join-Path $pluginRoot 'agents'
$skillsSource = Join-Path $pluginRoot 'skills'

# Quellverzeichnisse pruefen
if (-not (Test-Path $agentsSource)) {
    Write-Error "Agents-Quelle nicht gefunden: $agentsSource. Bitte aus dem K.Agents-Repo ausfuehren."
}
if (-not (Test-Path $skillsSource)) {
    Write-Error "Skills-Quelle nicht gefunden: $skillsSource. Bitte aus dem K.Agents-Repo ausfuehren."
}

# K.Agents-Dateinamen ermitteln
$knownAgents = Get-ChildItem -Path $agentsSource -Filter '*.agent.md' | Select-Object -ExpandProperty Name
$knownSkills = Get-ChildItem -Path $skillsSource -Directory | Select-Object -ExpandProperty Name

# Agents entfernen
$removedAgents = 0
foreach ($name in $knownAgents) {
    $target = Join-Path $AgentsPath $name
    if (Test-Path $target) {
        if ($PSCmdlet.ShouldProcess($target, 'Agent entfernen')) {
            Remove-Item -Path $target -Force
            $removedAgents++
        }
    }
}
Write-Output "$removedAgents/$($knownAgents.Count) Agents entfernt aus: $AgentsPath"

# Skills entfernen
$removedSkills = 0
foreach ($name in $knownSkills) {
    $target = Join-Path $SkillsPath $name
    if (Test-Path $target) {
        if ($PSCmdlet.ShouldProcess($target, 'Skill entfernen')) {
            Remove-Item -Path $target -Recurse -Force
            $removedSkills++
        }
    }
}
Write-Output "$removedSkills/$($knownSkills.Count) Skills entfernt aus: $SkillsPath"

# In #318 zusammengelegte oder geloeschte Skills: fruehere Installationen haben diese
# Ordner angelegt, die Quelle kennt sie nicht mehr. Nur genau diese Namen entfernen.
$retiredSkills = @(
    'readme-patterns', 'api-documentation', 'inline-documentation', 'changelog-automation', 'release-management',
    'owasp-dotnet', 'code-security-review', 'dotnet-dependency-scanning',
    'github-actions-architecture', 'github-actions-security', 'automation-architecture', 'powershell-module-publishing',
    'maui-performance', 'maui-hot-reload', 'maui-accessibility', 'database-performance',
    'minimal-api-patterns', 'solution-layer-design'
)
$removedRetired = 0
foreach ($name in $retiredSkills) {
    $target = Join-Path $SkillsPath $name
    if (Test-Path -LiteralPath $target) {
        if ($PSCmdlet.ShouldProcess($target, 'Zusammengelegten Skill entfernen')) {
            Remove-Item -LiteralPath $target -Recurse -Force
            $removedRetired++
        }
    }
}
if ($removedRetired -gt 0) {
    Write-Output "$removedRetired zusammengelegte Skill-Ordner entfernt aus: $SkillsPath"
}

# Werkzeuge entfernen, dann den Ordner darueber, falls er leer ist (#363)
$trimmedToolsPath = [System.IO.Path]::TrimEndingDirectorySeparator($ToolsPath)
if (Test-Path -LiteralPath $trimmedToolsPath) {
    if ($PSCmdlet.ShouldProcess($trimmedToolsPath, 'Werkzeuge entfernen')) {
        Remove-Item -LiteralPath $trimmedToolsPath -Recurse -Force
        Write-Output "Werkzeuge entfernt aus: $trimmedToolsPath"
    }
}
$toolsParent = Split-Path -Parent $trimmedToolsPath
if ((Test-Path -LiteralPath $toolsParent) -and -not (Test-Path -LiteralPath $trimmedToolsPath) -and
    -not (Get-ChildItem -LiteralPath $toolsParent -Force | Select-Object -First 1)) {
    if ($PSCmdlet.ShouldProcess($toolsParent, 'Leeren Ordner entfernen')) {
        Remove-Item -LiteralPath $toolsParent -Force
    }
}

Write-Output ''
Write-Output 'Deinstallation abgeschlossen.'
Write-Output '  Visual Studio 2026 neu starten, damit die Aenderungen wirksam werden.'
