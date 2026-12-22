#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Aktualisiert K.Agents in den User-Level Verzeichnissen fuer Visual Studio 2026.

.DESCRIPTION
    Entfernt veraltete K.Agents-Dateien und kopiert die aktuelle Version.
    Voraussetzung: Ein aktuelles lokales K.Agents-Repo (git pull vorher ausfuehren).

    Ablauf:
    1. Entfernt alle K.Agents Agents/Skills aus den Zielverzeichnissen,
       auch Skill-Ordner, die in #318 zusammengelegt wurden
    2. Kopiert die aktuelle Version aus dem lokalen Repo
    3. Aktualisiert die Copilot Instructions (global)

    Die Werkzeuge (plugins/kagents/tools) werden als ganzer Ordner ersetzt, entfallene Dateien
    verschwinden. In den kopierten Skills und Agents ersetzt das Skript ${CLAUDE_PLUGIN_ROOT}
    durch den Elternordner von ToolsPath (Visual Studio ersetzt den Platzhalter nicht).

    Andere Custom Agents/Skills im selben Verzeichnis bleiben erhalten.

.PARAMETER AgentsPath
    Pfad der User-Level Agents. Standard: $env:USERPROFILE\.github\agents

.PARAMETER SkillsPath
    Pfad der User-Level Skills. Standard: $env:USERPROFILE\.github\skills

.PARAMETER ToolsPath
    Pfad der Werkzeuge. Der Ordner muss 'tools' heissen. Standard: $env:USERPROFILE\.github\kagents\tools

.PARAMETER SkipInstructions
    Ueberspringt die Aktualisierung der Copilot Instructions.

.EXAMPLE
    ./scripts/Update-KAgentsVS.ps1

.EXAMPLE
    ./scripts/Update-KAgentsVS.ps1 -WhatIf

.EXAMPLE
    ./scripts/Update-KAgentsVS.ps1 -SkipInstructions
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$AgentsPath = (Join-Path $env:USERPROFILE '.github' 'agents'),
    [string]$SkillsPath = (Join-Path $env:USERPROFILE '.github' 'skills'),
    [string]$ToolsPath = (Join-Path $env:USERPROFILE '.github' 'kagents' 'tools'),
    [switch]$SkipInstructions
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptRoot = Split-Path -Parent $PSScriptRoot
$pluginRoot = Join-Path $scriptRoot 'plugins' 'kagents'

$agentsSource = Join-Path $pluginRoot 'agents'
$skillsSource = Join-Path $pluginRoot 'skills'
$toolsSource = Join-Path $pluginRoot 'tools'

# Tool-Bereinigung laden (ConvertTo-VS2026AgentContent)
. (Join-Path $PSScriptRoot 'ConvertTo-VS2026AgentContent.ps1')

# Ordner, der 'tools' enthaelt: ersetzt ${CLAUDE_PLUGIN_ROOT} in Skills und Agents (#363)
$ToolsPath = Resolve-VS2026ToolsPath -ToolsPath $ToolsPath -SourcePath $toolsSource -RepoRoot (Split-Path -Parent $PSScriptRoot)
$toolsPluginRoot = Get-VS2026PluginRoot -ToolsPath $ToolsPath

# Quellverzeichnisse pruefen
if (-not (Test-Path $agentsSource)) {
    Write-Error "Agents-Quelle nicht gefunden: $agentsSource. Bitte aus dem K.Agents-Repo ausfuehren."
}
if (-not (Test-Path $skillsSource)) {
    Write-Error "Skills-Quelle nicht gefunden: $skillsSource. Bitte aus dem K.Agents-Repo ausfuehren."
}
if (-not (Test-Path $toolsSource)) {
    Write-Error "Werkzeug-Quelle nicht gefunden: $toolsSource. Bitte aus dem K.Agents-Repo ausfuehren."
}

# Zielverzeichnisse erstellen falls noetig
foreach ($dir in @($AgentsPath, $SkillsPath)) {
    if (-not (Test-Path $dir)) {
        if ($PSCmdlet.ShouldProcess($dir, 'Verzeichnis erstellen')) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
}

# --- Phase 1: Veraltete K.Agents-Dateien entfernen ---

$knownAgents = Get-ChildItem -Path $agentsSource -Filter '*.agent.md' | Select-Object -ExpandProperty Name
$knownSkills = Get-ChildItem -Path $skillsSource -Directory | Select-Object -ExpandProperty Name

$copilotPluginAgentsPath = Join-Path $env:USERPROFILE '.copilot' 'installed-plugins' 'kagents' 'kagents' 'agents'
$copilotPluginInstalled = Test-Path $copilotPluginAgentsPath

$removedAgents = 0
foreach ($name in $knownAgents) {
    $target = Join-Path $AgentsPath $name
    if (Test-Path $target) {
        if ($PSCmdlet.ShouldProcess($target, 'Veralteten Agent entfernen')) {
            Remove-Item -Path $target -Force
            $removedAgents++
        }
    }
}

$removedSkills = 0
foreach ($name in $knownSkills) {
    $target = Join-Path $SkillsPath $name
    if (Test-Path $target) {
        if ($PSCmdlet.ShouldProcess($target, 'Veralteten Skill entfernen')) {
            Remove-Item -Path $target -Recurse -Force
            $removedSkills++
        }
    }
}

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

# --- Phase 2: Aktuelle Version kopieren (Claude-Code-Tools und Modell entfernen) ---

$copiedAgents = 0
if ($copilotPluginInstalled) {
    Write-Information "K.Agents Copilot-Plugin erkannt ($copilotPluginAgentsPath)." -Tags 'Install'
    Write-Output "Agents-Kopie uebersprungen: Copilot-Plugin bereits installiert (Duplikat-Schutz aktiv)."
} else {
    $agentFiles = Get-ChildItem -Path $agentsSource -Filter '*.agent.md'
    foreach ($file in $agentFiles) {
        $dest = Join-Path $AgentsPath $file.Name
        if ($PSCmdlet.ShouldProcess($dest, 'Agent kopieren')) {
            if (-not (Test-Path $AgentsPath)) {
                New-Item -ItemType Directory -Path $AgentsPath -Force | Out-Null
            }
            $content = Get-Content -Path $file.FullName -Raw
            $transformed = ConvertTo-VS2026AgentContent -Content $content -PluginRoot $toolsPluginRoot
            Set-Content -Path $dest -Value $transformed -NoNewline
            $copiedAgents++
        }
    }
}

$skillDirs = Get-ChildItem -Path $skillsSource -Directory
foreach ($dir in $skillDirs) {
    $dest = Join-Path $SkillsPath $dir.Name
    if ($PSCmdlet.ShouldProcess($dest, 'Skill kopieren')) {
        Copy-VS2026Skill -Source $dir.FullName -Destination $dest -PluginRoot $toolsPluginRoot
    }
}

# Werkzeuge: Ordner vollstaendig ersetzen, damit entfallene Dateien verschwinden (#363)
$toolsExisted = Test-Path -LiteralPath $ToolsPath
if ($PSCmdlet.ShouldProcess($ToolsPath, 'Werkzeuge ersetzen')) {
    Copy-VS2026ToolFolder -Source $toolsSource -Destination $ToolsPath
}

# --- Phase 3: Copilot Instructions aktualisieren (global) ---

if (-not $SkipInstructions) {
    $setupScript = Join-Path $PSScriptRoot 'Setup-Instructions.ps1'
    if (Test-Path $setupScript) {
        if ($PSCmdlet.ShouldProcess("$env:USERPROFILE\.github\copilot-instructions.md", 'Instructions aktualisieren')) {
            & $setupScript -Force
        }
    } else {
        Write-Warning "Setup-Instructions.ps1 nicht gefunden: $setupScript"
    }
}

Write-Output "Update abgeschlossen:"
if ($copilotPluginInstalled) {
    Write-Output "  Agents: Kopie uebersprungen (Plugin aktiv), $removedAgents Legacy-Dateien bereinigt"
} else {
    Write-Output "  $copiedAgents Agents ($removedAgents ersetzt, $($copiedAgents - $removedAgents) neu)"
}
Write-Output "  $($skillDirs.Count) Skills ($removedSkills ersetzt, $($skillDirs.Count - $removedSkills) neu)"
Write-Output "  Werkzeuge: $ToolsPath ($(if ($toolsExisted) { 'ersetzt' } else { 'neu' }))"
if ($removedRetired -gt 0) {
    Write-Output "  $removedRetired zusammengelegte Skill-Ordner entfernt"
}
Write-Output ''
Write-Output 'Visual Studio 2026 neu starten, damit die Aenderungen wirksam werden.'
