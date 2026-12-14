#Requires -Version 7.4

<#
.SYNOPSIS
    Entfernt ausschliesslich K.Agents Hooks aus der Claude Code settings.json.

.DESCRIPTION
    Durchsucht die Claude Code settings.json nach Hook-Eintraegen, die nur eines
    der eigenen Hook-Skripte (plugins/kagents/hooks/*.ps1, auch fruehere wie
    on_error.ps1) starten, aus einem Ordner der auf (kagents|k-agents|k_agents)
    [/Version]/hooks endet oder dem Hooks-Ordner dieser Installation, und
    entfernt nur diese. Andere Hooks (auch solche, die nur "kagents" im Text
    haben) bleiben unangetastet. Eintraege mit eigenem Skriptnamen oder
    kagents-Pfad, die sich nicht eindeutig zuordnen lassen (anderer Ordner,
    weiteres Skript, verkettete Befehle), bleiben erhalten und werden in der
    Ausgabe genannt. Leere Matcher, leere Ereignisse und der hooks-Key werden
    nur aufgeraeumt, wenn sie danach leer sind. Ohne Treffer wird die Datei
    nicht neu geschrieben. Defektes JSON, Kommentare, doppelte Schluessel oder
    ein hooks-Eintrag, der kein Objekt ist, brechen mit Meldung ab, die Datei
    bleibt unveraendert. Gleiche Logik wie Install-Hooks.ps1 -Uninstall
    (HookSettings.ps1).

.PARAMETER Scope
    Deinstallations-Scope: 'user' (Standard) oder 'project'.
    - user:    Aendert ~/.claude/settings.json
    - project: Aendert .claude/settings.json im aktuellen Repo

.PARAMETER WhatIf
    Zeigt was entfernt wuerde, ohne Aenderungen vorzunehmen.

.EXAMPLE
    .\Uninstall-Hooks.ps1
    # Entfernt K.Agents Hooks aus User-Settings

.EXAMPLE
    .\Uninstall-Hooks.ps1 -Scope project
    # Entfernt K.Agents Hooks aus Projekt-Settings

.EXAMPLE
    .\Uninstall-Hooks.ps1 -WhatIf
    # Zeigt was entfernt wuerde
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('user', 'project')]
    [string]$Scope = 'user'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Gemeinsame Logik mit Install-Hooks.ps1 -Uninstall
. (Join-Path $PSScriptRoot 'HookSettings.ps1')

Invoke-KAgentsHookUninstall -Scope $Scope -WhatIf:$WhatIfPreference
