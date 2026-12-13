#Requires -Version 7.4

<#
.SYNOPSIS
    Registriert K.Agents Hooks fuer Claude Code und/oder VS Code Copilot.

.DESCRIPTION
    Installiert die K.Agents Hook-Scripts (PreToolUse, PostToolUse) in
    die jeweils passende Konfiguration:

    - Target ClaudeCode: traegt die Hooks in die Claude Code settings.json
      ein (User- oder Project-Scope).
    - Target VSCode: zeigt die Registrierungsschritte fuer VS Code Copilot
      Chat / Copilot CLI an. Die eigentliche Hook-Definition liegt in
      plugins/kagents/hooks/hooks.json (Claude-Format) und wird von VS Code
      auto-erkannt, sobald das Plugin per Plugin-Pfad registriert ist.
    - Target All: beide obigen Schritte.

    Die Hook-Scripts loggen Agent-Events als JSONL nach ${CLAUDE_PLUGIN_DATA}/logs/, nur bei Installation als Plugin (CLAUDE_PLUGIN_DATA gesetzt). Ueber dieses Skript registrierte Hooks protokollieren nicht.

.PARAMETER Target
    Installationsziel:
      - ClaudeCode (Default): Claude Code settings.json
      - VSCode: VS Code Copilot Chat / Copilot CLI
      - All: beide

.PARAMETER Scope
    Installations-Scope fuer ClaudeCode-Target: 'user' (Standard) oder 'project'.
    - user:    Aendert ~/.claude/settings.json (gilt fuer alle Repos)
    - project: Aendert .claude/settings.json im aktuellen Repo

.PARAMETER Uninstall
    Entfernt ausschliesslich die K.Agents Hooks aus der Zielkonfiguration. Fremde
    Hooks, Matcher und uebrige Einstellungen bleiben erhalten; der hooks-Block
    verschwindet nur, wenn er danach leer ist. Eintraege mit einem eigenen
    Skriptnamen oder kagents-Pfad, die sich nicht eindeutig K.Agents zuordnen
    lassen, bleiben erhalten und werden in der Ausgabe genannt (auch bei der
    Installation). Gleiche Logik wie Uninstall-Hooks.ps1 (nur dort gibt es -WhatIf).

.PARAMETER Force
    Ersetzt bestehende K.Agents-Hook-Eintraege ohne Rueckfrage (keine Duplikate);
    fremde Hooks bleiben unveraendert.

.EXAMPLE
    .\Install-Hooks.ps1
    # Installiert Hooks fuer Claude Code auf User-Level (Default)

.EXAMPLE
    .\Install-Hooks.ps1 -Target VSCode
    # Zeigt VS-Code-Registrierungsschritte fuer Copilot Chat / CLI

.EXAMPLE
    .\Install-Hooks.ps1 -Target All -Scope project
    # Registriert Claude Code (Projekt-Scope) + zeigt VS-Code-Hinweis

.EXAMPLE
    .\Install-Hooks.ps1 -Uninstall
    # Entfernt Claude Code Hooks aus der settings.json

.EXAMPLE
    .\Install-Hooks.ps1 -GitHooks
    # Installiert den git commit-msg Hook im aktuellen Repository

.EXAMPLE
    .\Install-Hooks.ps1 -Target All -GitHooks
    # Installiert Claude Code Hooks (User-Scope) + git commit-msg Hook
#>
[CmdletBinding()]
param(
    [ValidateSet('ClaudeCode', 'VSCode', 'All')]
    [string]$Target = 'ClaudeCode',

    [ValidateSet('user', 'project')]
    [string]$Scope = 'user',

    [switch]$Uninstall,
    [switch]$Force,

    [switch]$GitHooks
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Pfade bestimmen (cross-platform) ---
$hooksDir    = (Resolve-Path (Join-Path $PSScriptRoot '..' 'hooks')).Path
$pluginRoot  = Split-Path -Parent $hooksDir
$preToolScript    = Join-Path $hooksDir 'pre_tool_call.ps1'
$guardrailScript  = Join-Path $hooksDir 'releaseflow-guardrail.ps1'
$postToolScript   = Join-Path $hooksDir 'post_tool_call.ps1'

# Gemeinsame Logik (Settings-Pfad, Hook-Erkennung, Uninstall, atomares Schreiben)
. (Join-Path $PSScriptRoot 'HookSettings.ps1')

function New-ClaudeHookEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ScriptPath)
    $quoted = "`"$ScriptPath`""
    # OS-Overrides fuer Cross-Platform-Kompatibilitaet (VS Code auto-erkennt Claude-Format).
    # Bei absoluten Pfaden reicht Token-loses command; Overrides sind dennoch gesetzt fuer
    # konsistentes Quoting pro OS.
    @{
        type    = 'command'
        command = "pwsh -NoProfile -File $quoted"
        windows = "pwsh -NoProfile -File $quoted"
        linux   = "pwsh -NoProfile -File '$ScriptPath'"
        osx     = "pwsh -NoProfile -File '$ScriptPath'"
    }
}

function Remove-LegacyHookEntries {
    <#
    .SYNOPSIS
        Entfernt veraltete K.Agents Hook-Eintraege aus einem Settings-Hashtable.
    .DESCRIPTION
        Hashtable-Variante der gemeinsamen Logik (Remove-KAgentsHookNode -LegacyOnly).
        Fremde Hooks (kein eindeutiger K.Agents-Bezug) bleiben unveraendert.
        Gibt $true zurueck wenn mindestens ein Legacy-Eintrag entfernt wurde.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][hashtable]$Settings)

    if (-not $Settings.ContainsKey('hooks')) { return $false }
    $node = [System.Text.Json.Nodes.JsonNode]::Parse(($Settings | ConvertTo-Json -Depth 100))
    $result = Remove-KAgentsHookNode -Root $node -HooksDir (Get-KAgentsHookDir) -LegacyOnly
    if ($result.Removed.Count -eq 0) { return $false }
    $known = @($Settings['hooks'].Keys)
    $Settings['hooks'] = if ($node.ContainsKey('hooks')) { $node['hooks'].ToJsonString() | ConvertFrom-Json -AsHashtable } else { @{} }
    foreach ($k in $known) {
        if (-not $Settings['hooks'].ContainsKey($k)) { $Settings['hooks'][$k] = @() }
    }
    return $true
}

function Install-ClaudeHooks {
    [CmdletBinding()]
    param([string]$Scope, [switch]$Uninstall, [switch]$Force)

    # Uninstall: gemeinsame Logik mit Uninstall-Hooks.ps1 (entfernt nur K.Agents-Hooks)
    if ($Uninstall) {
        Invoke-KAgentsHookUninstall -Scope $Scope -HooksDir $hooksDir
        return
    }

    $settingsPath = Get-ClaudeSettingsPath -Scope $Scope
    # Strikt lesen (kein stilles Verwerfen von Kommentaren u. a.); Format und Reihenfolge bleiben erhalten
    if (Test-Path -LiteralPath $settingsPath) {
        $root = Read-ClaudeSettingsNode -Path $settingsPath
    } else {
        $root = [System.Text.Json.Nodes.JsonObject]::new()
    }
    Assert-HooksNodeType -Root $root -Path $settingsPath

    # Legacy-Migration: veraltete Eintraege (shell: powershell / & "...") automatisch ersetzen
    $legacy = Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir -LegacyOnly
    Write-KAgentsUncertainHint -Uncertain $legacy.Uncertain
    $legacyMigrated = $legacy.Removed.Count -gt 0
    if ($legacyMigrated) {
        Write-Warning "Veraltete K.Agents Hook-Eintraege (powershell.exe/& `"-Muster) wurden migriert."
        Write-Warning "Schreibe neue Eintraege mit pwsh -NoProfile -File..."
    }

    if (-not $legacyMigrated -and -not $Force) {
        $probe = Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir -DryRun
        if (@($probe.RemovedEvents | Where-Object { $_ -in @('PreToolUse', 'PostToolUse') }).Count -gt 0) {
            Write-Warning "K.Agents Hooks bereits vorhanden in: $settingsPath"
            Write-Warning 'Nutze -Force zum Ueberschreiben oder -Uninstall zum Entfernen.'
            return
        }
    }
    if ($Force) {
        # Vorhandene eigene Eintraege ersetzen statt verdoppeln; fremde bleiben
        [void](Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir)
    }

    $hooksConfig = [ordered]@{
        PreToolUse = @(
            @{ matcher = 'Bash|PowerShell'; hooks = @( New-ClaudeHookEntry -ScriptPath $guardrailScript ) }
            @{ matcher = '';     hooks = @( New-ClaudeHookEntry -ScriptPath $preToolScript   ) }
        )
        PostToolUse = @(
            @{ matcher = ''; hooks = @( New-ClaudeHookEntry -ScriptPath $postToolScript ) }
        )
    }

    # Hooks mergen: bestehende Eintraege beibehalten, kagents-Eintraege anfuegen
    if (-not $root.ContainsKey('hooks')) { $root['hooks'] = [System.Text.Json.Nodes.JsonObject]::new() }
    $hooksNode = $root['hooks']
    foreach ($hookType in $hooksConfig.Keys) {
        if ($hooksNode.ContainsKey($hookType)) {
            $arr = $hooksNode[$hookType]
            if ($arr -isnot [System.Text.Json.Nodes.JsonArray]) {
                throw "Settings-Datei: 'hooks.$hookType' muss ein Array sein, nichts geaendert: $settingsPath"
            }
        } else {
            $arr = [System.Text.Json.Nodes.JsonArray]::new()
            $hooksNode[$hookType] = $arr
        }
        foreach ($entry in @($hooksConfig[$hookType])) {
            $arr.Add([System.Text.Json.Nodes.JsonNode]::Parse((ConvertTo-Json -InputObject $entry -Depth 10 -Compress)))
        }
    }

    Write-ClaudeSettingsText -Path $settingsPath -Text ($root.ToJsonString((Get-JsonOption)))

    Write-Output "K.Agents Hooks installiert ($Scope): $settingsPath"
    Write-Output ''
    Write-Output 'Registrierte Hooks:'
    Write-Output "  PreToolUse (Bash|PowerShell) -> $guardrailScript"
    Write-Output "  PreToolUse         -> $preToolScript"
    Write-Output "  PostToolUse        -> $postToolScript"
    Write-Output '  (PostToolUseFailure ist konsolidiert in post_tool_call.ps1 — VS-Code-kompatibel)'
}

function Show-VSCodeHint {
    [CmdletBinding()]
    param()
    Write-Output ''
    Write-Output '--- VS Code Copilot Integration ---'
    Write-Output ''
    Write-Output 'Die Hook-Definition ist bereits bereit:'
    $claudeHooksJson  = Join-Path $pluginRoot 'hooks' 'hooks.json'
    Write-Output "  - Claude-Format (Plugin-Discovery): $claudeHooksJson"
    Write-Output ''
    Write-Output 'Die Datei nutzt ${CLAUDE_PLUGIN_ROOT} Token-Syntax und OS-spezifische'
    Write-Output 'Command-Overrides (windows/linux/osx). VS Code Copilot Chat und Copilot CLI'
    Write-Output 'erkennen die Hooks automatisch, sobald das Plugin in der entsprechenden'
    Write-Output 'Agent-Plugin-Konfiguration registriert ist.'
    Write-Output ''
    Write-Output 'Dokumentation: https://code.visualstudio.com/docs/copilot/customization/agent-plugins'
}

function Install-GitHooks {
    <#
    .SYNOPSIS
        Installiert den git commit-msg Hook als nativen git Hook im aktuellen Repository.
    .DESCRIPTION
        Schreibt einen Shell-Shim nach .git/hooks/commit-msg der commit-msg.ps1 aufruft.
        Prueft vorher ob core.hooksPath gesetzt ist — falls ja, Warnung und Abbruch.
        Auf Linux/macOS wird der Shim ausfuehrbar gemacht (chmod +x).
    #>
    [CmdletBinding()]
    param()

    # Pruefe ob wir in einem git-Repository sind
    $gitDir = git rev-parse --git-dir 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Warning 'Kein git-Repository gefunden. git commit-msg Hook konnte nicht installiert werden.'
        Write-Warning 'Fuehre Install-Hooks.ps1 aus dem Wurzelverzeichnis eines git-Repos aus.'
        return
    }

    # core.hooksPath pruefen — falls gesetzt, kann .git/hooks/ ignoriert werden
    $customHooksPath = git config --get core.hooksPath 2>&1
    if ($LASTEXITCODE -eq 0 -and $customHooksPath) {
        Write-Warning "git config core.hooksPath ist gesetzt: '$customHooksPath'"
        Write-Warning "Der Shim kann nicht automatisch nach .git/hooks/commit-msg geschrieben werden."
        Write-Warning "Kopiere commit-msg.ps1 manuell in: $customHooksPath"
        Write-Warning "Und erstelle dort einen Shim (commit-msg ohne Erweiterung) der commit-msg.ps1 aufruft."
        return
    }

    # commit-msg.ps1 absoluten Pfad ermitteln
    $commitMsgScript = (Resolve-Path (Join-Path $PSScriptRoot '..' 'hooks' 'commit-msg.ps1')).Path

    # .git/hooks/ Verzeichnis
    $gitDirPath = (Resolve-Path $gitDir).Path
    $hooksPath = Join-Path $gitDirPath 'hooks'
    if (-not (Test-Path $hooksPath)) {
        New-Item -ItemType Directory -Path $hooksPath -Force | Out-Null
    }

    $shimPath = Join-Path $hooksPath 'commit-msg'

    # Shim-Inhalt mit LF-Zeilenenden (git for Windows erfordert LF)
    $shimContent = "#!/bin/sh`nexec pwsh -NoProfile -File `"$commitMsgScript`" `"`$@`"`n"

    # BOM-freies UTF-8 mit LF (BOM bricht Shebang auf Linux/macOS)
    [System.IO.File]::WriteAllText($shimPath, $shimContent, [System.Text.UTF8Encoding]::new($false))

    # Auf Linux/macOS: ausfuehrbar machen
    if (-not $IsWindows) {
        chmod +x $shimPath
    }

    Write-Output "git commit-msg Hook installiert: $shimPath"
    Write-Output "  -> $commitMsgScript"
    Write-Output ''
    Write-Output 'Der Hook wird bei jedem git commit ausgefuehrt (unabhaengig vom verwendeten Tool).'
    Write-Output "Break-Glass: `$env:KAGENTS_COMMIT_BYPASS = '1'"
}

# --- Ausfuehrung ---
switch ($Target) {
    'ClaudeCode' { Install-ClaudeHooks -Scope $Scope -Uninstall:$Uninstall -Force:$Force }
    'VSCode'     {
        if ($Uninstall) {
            Write-Output 'VS-Code-Target: Uninstall ist ein manueller Schritt (Plugin aus Agent-Config entfernen).'
        } else {
            Show-VSCodeHint
        }
    }
    'All'        {
        Install-ClaudeHooks -Scope $Scope -Uninstall:$Uninstall -Force:$Force
        if (-not $Uninstall) { Show-VSCodeHint }
    }
}

if ($GitHooks) {
    Install-GitHooks
}

$logsDir = '(keine: ueber Install-Hooks registrierte Hooks erhalten kein CLAUDE_PLUGIN_DATA und protokollieren nicht; Protokolle gibt es nur bei Installation als Plugin unter ~/.claude/plugins/data/<id>/logs)'
Write-Output ''
Write-Output "Logs: $logsDir"
$cleanupScript = Join-Path $PSScriptRoot 'cleanup-logs.ps1'
Write-Output "Log-Rotation: $cleanupScript -RetentionDays 14"
