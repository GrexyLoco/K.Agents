#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Installiert K.Agents auf User-Level fuer Visual Studio 2026 (18.5+).

.DESCRIPTION
    Kopiert Agents und Skills in die User-Level Verzeichnisse, die Visual Studio 2026
    automatisch erkennt. Kein Plugin-Marketplace noetig.

    - Agents → %USERPROFILE%\.github\agents\
    - Skills → %USERPROFILE%\.github\skills\
    - Werkzeuge (plugins/kagents/tools, ganzer Ordner) → %USERPROFILE%\.github\kagents\tools\

    Visual Studio ersetzt den Platzhalter ${CLAUDE_PLUGIN_ROOT} nicht. In den kopierten Skills und
    Agents steht deshalb der Ordner ueber ToolsPath (Standard: %USERPROFILE%/.github/kagents), und der
    Erklaersatz zum Platzhalter entfaellt. Die Quelldateien im Repo bleiben unveraendert.

    Vorhandene Ordner mit dem Namen eines K.Agents-Skills werden ersetzt. Liegt dort ein
    Stand vor v1.23.0, entfernt das Skript auch die 18 in #318 zusammengelegten Skill-Ordner.

    Dieses Skript muss aus dem K.Agents-Repo-Verzeichnis heraus ausgefuehrt werden,
    oder das Repo wird automatisch ueber den Skript-Pfad ermittelt.

    Am Ende wird automatisch das Copilot Instructions Template (global)
    installiert, damit Copilot Chat den Orchestrator und die CLIs kennt.
    Mit -SkipInstructions kann das uebersprungen werden.

.PARAMETER AgentsPath
    Zielpfad fuer Agents. Standard: $env:USERPROFILE\.github\agents

.PARAMETER SkillsPath
    Zielpfad fuer Skills. Standard: $env:USERPROFILE\.github\skills

.PARAMETER ToolsPath
    Zielpfad fuer die Werkzeuge. Der Ordner muss 'tools' heissen. Sein Elternordner ersetzt
    ${CLAUDE_PLUGIN_ROOT} in Skills und Agents. Standard: $env:USERPROFILE\.github\kagents\tools

.PARAMETER SkipInstructions
    Ueberspringt die Installation der Copilot Instructions.

.EXAMPLE
    ./scripts/Install-KAgentsVS.ps1

.EXAMPLE
    ./scripts/Install-KAgentsVS.ps1 -WhatIf

.EXAMPLE
    ./scripts/Install-KAgentsVS.ps1 -SkipInstructions

.EXAMPLE
    ./scripts/Install-KAgentsVS.ps1 -AgentsPath "D:\custom\.github\agents"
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

$knownAgents = Get-ChildItem -Path $agentsSource -Filter '*.agent.md' | Select-Object -ExpandProperty Name

# Zielverzeichnisse erstellen
foreach ($dir in @($AgentsPath, $SkillsPath)) {
    if (-not (Test-Path $dir)) {
        if ($PSCmdlet.ShouldProcess($dir, 'Verzeichnis erstellen')) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Write-Information "Erstellt: $dir" -Tags 'Install'
        }
    }
}

# Agents kopieren (Claude-Code-Tools und Modell entfernen)
# Guard: Wenn das K.Agents Copilot-Plugin installiert ist, werden Agents NICHT nach
# ~/.github/agents/ kopiert, da das Plugin bereits als primäre Quelle dient.
# Doppelte Einträge im VS Code Agent Picker werden so verhindert. (#163)
$copilotPluginAgentsPath = Join-Path $env:USERPROFILE '.copilot' 'installed-plugins' 'kagents' 'kagents' 'agents'
$copilotPluginInstalled = Test-Path $copilotPluginAgentsPath

if ($copilotPluginInstalled) {
    Write-Information "K.Agents Copilot-Plugin erkannt ($copilotPluginAgentsPath)." -Tags 'Install'
    $removedLegacyAgents = 0
    foreach ($name in $knownAgents) {
        $target = Join-Path $AgentsPath $name
        if (Test-Path $target) {
            if ($PSCmdlet.ShouldProcess($target, 'Legacy-K.Agents-Agent entfernen (Plugin uebernimmt)')) {
                Remove-Item -Path $target -Force
                $removedLegacyAgents++
            }
        }
    }
    Write-Information "Agents werden NICHT nach $AgentsPath kopiert, um Duplikate im Agent Picker zu vermeiden." -Tags 'Install'
    Write-Output "Agents-Kopie uebersprungen: Copilot-Plugin bereits installiert (Duplikat-Schutz aktiv)."
    Write-Output "$removedLegacyAgents Legacy-K.Agents-Agents in $AgentsPath bereinigt."
    $agentFiles = @()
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
        }
    }
    Write-Output "$($agentFiles.Count) Agents kopiert nach: $AgentsPath"
}

# In #318 zusammengelegte oder geloeschte Skills: fruehere Installationen haben diese
# Ordner angelegt, die Quelle kennt sie nicht mehr. Nur genau diese Namen entfernen.
# Ein eigener Ordner gleichen Namens (z. B. readme-patterns) bleibt stehen: Aufgeraeumt wird nur ueber einem
# Stand vor v1.23.0. Den zeigen 'releaseflow-domain' (so alt wie der aelteste der 18 Skills) und ein
# 'security-audit' ohne references/ (kam mit #318). Deshalb laeuft das vor dem Kopieren.
$hasOldInstall = (Test-Path -LiteralPath (Join-Path $SkillsPath 'releaseflow-domain')) -and
    -not (Test-Path -LiteralPath (Join-Path $SkillsPath 'security-audit' 'references'))
$retiredSkills = @(
    'readme-patterns', 'api-documentation', 'inline-documentation', 'changelog-automation', 'release-management',
    'owasp-dotnet', 'code-security-review', 'dotnet-dependency-scanning',
    'github-actions-architecture', 'github-actions-security', 'automation-architecture', 'powershell-module-publishing',
    'maui-performance', 'maui-hot-reload', 'maui-accessibility', 'database-performance',
    'minimal-api-patterns', 'solution-layer-design'
)
$removedRetired = 0
foreach ($name in $(if ($hasOldInstall) { $retiredSkills })) {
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

# Skills kopieren (jeder Skill ist ein Unterordner)
$skillDirs = Get-ChildItem -Path $skillsSource -Directory
foreach ($dir in $skillDirs) {
    $dest = Join-Path $SkillsPath $dir.Name
    if ($PSCmdlet.ShouldProcess($dest, 'Skill kopieren')) {
        if (-not (Test-Path $SkillsPath)) {
            New-Item -ItemType Directory -Path $SkillsPath -Force | Out-Null
        }
        # Ersetzt einen vorhandenen Ordner und den Platzhalter in den Textdateien (#363)
        Copy-VS2026Skill -Source $dir.FullName -Destination $dest -PluginRoot $toolsPluginRoot
    }
}
Write-Output "$($skillDirs.Count) Skills kopiert nach: $SkillsPath"

# Werkzeuge kopieren: ganzer tools-Ordner, damit Skills ihre Skripte unter ToolsPath finden (#363)
if ($PSCmdlet.ShouldProcess($ToolsPath, 'Werkzeuge kopieren')) {
    Copy-VS2026ToolFolder -Source $toolsSource -Destination $ToolsPath
    Write-Output "Werkzeuge kopiert nach: $ToolsPath"
}

# --- Phase 3: Copilot Instructions installieren (global) ---

if (-not $SkipInstructions) {
    $setupScript = Join-Path $PSScriptRoot 'Setup-Instructions.ps1'
    if (Test-Path $setupScript) {
        if ($PSCmdlet.ShouldProcess("$env:USERPROFILE\.github\copilot-instructions.md", 'Instructions installieren')) {
            & $setupScript -Force
        }
    } else {
        Write-Warning "Setup-Instructions.ps1 nicht gefunden: $setupScript"
    }
}

Write-Output ''
Write-Output 'Installation abgeschlossen.'
Write-Output '  Visual Studio 2026 neu starten oder Solution erneut oeffnen.'
Write-Output '  Agents erscheinen im Agent Picker (Copilot Chat).'
Write-Output '  Skills werden automatisch entdeckt.'
Write-Output '  Die Werkzeuge der Skills liegen unter ToolsPath.'
