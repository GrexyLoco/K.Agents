#Requires -Version 7.4

<#
.SYNOPSIS
    Entfernt ausschliesslich K.Agents Hooks aus der Claude Code settings.json.

.DESCRIPTION
    Durchsucht die Claude Code settings.json nach Hook-Eintraegen, die
    'kagents' im command-String enthalten, und entfernt
    nur diese. Andere Hooks bleiben unangetastet.
    Leere Hook-Arrays und der hooks-Key selbst werden aufgeraeumt.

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
