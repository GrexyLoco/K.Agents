#Requires -Version 7.4

<#
.SYNOPSIS
    Registriert K.Agents Hooks fuer Claude Code und/oder VS Code Copilot.

.DESCRIPTION
    Fuer die Nutzung OHNE installiertes Plugin. Traegt die PreToolUse-Eintraege aus
    plugins/kagents/hooks/hooks.json mit denselben Matchern und Feldern ein (auch timeout
    und onFailure: ohne pwsh sperrt Claude Code ab 2.1.295 dann jeden Aufruf); die Datei ist die
    einzige Liste, neue Waechter dort kommen ohne Aenderung an diesem Skript mit.
    Alle anderen Ereignisse (Protokoll, Aufraeumen) bleiben weg: Sie brauchen
    CLAUDE_PLUGIN_DATA und tun ausserhalb des Plugins nichts.

    Ist das Plugin installiert und aktiv, liefe jeder Waechter doppelt. Das Skript
    aendert dann nichts, sagt warum und endet mit Exit-Code 3; -Force uebergeht das.
    Massgeblich sind plugins/installed_plugins.json und enabledPlugins (Vorrang:
    settings.local.json, dann settings.json des Projekts, dann ~/.claude/settings.json).
    Ist eine dieser Dateien nicht lesbar, aendert es ebenfalls nichts (Exit-Code 4).
    Nicht geprueft werden verwaltete Richtlinien und --plugin-dir.

    Eintraege frueherer Versionen werden ersetzt, ein zweiter Lauf aendert nichts.
    Ziele:

    - Target ClaudeCode: traegt die Hooks in die Claude Code settings.json
      ein (User- oder Project-Scope).
    - Target VSCode: zeigt die Registrierungsschritte fuer VS Code Copilot
      Chat / Copilot CLI an. Die eigentliche Hook-Definition liegt in
      plugins/kagents/hooks/hooks.json (Claude-Format) und wird von VS Code
      auto-erkannt, sobald das Plugin per Plugin-Pfad registriert ist.
    - Target All: beide obigen Schritte.

    Ueber dieses Skript registrierte Hooks protokollieren nicht, auch keine Blockaden.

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
    Traegt die Hooks auch ein, wenn das Plugin aktiv ist oder sich das nicht
    feststellen laesst. Zum Ersetzen aelterer Eintraege ist -Force nicht noetig.

.PARAMETER GitHooks
    Installiert den git commit-msg Hook im aktuellen Repository. Ohne -Target nur
    diesen: Claude-Code-Hooks, -Scope und -Force bleiben dann ausser Betracht. Mit
    -Target ClaudeCode oder All laeuft beides; ist das Plugin aktiv, entfaellt nur der
    Claude-Teil (Exit-Code 3). Mit -Uninstall werden die Claude-Code-Hooks entfernt.

.EXAMPLE
    .\Install-Hooks.ps1
    # Installiert Hooks fuer Claude Code auf User-Level (Default)

.EXAMPLE
    .\Install-Hooks.ps1 -Force
    # Installiert sie auch neben einem aktiven Plugin (Pruefungen laufen dann doppelt)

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
    # Installiert nur den git commit-msg Hook im aktuellen Repository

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
$hooksDir    = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'hooks')).Path
$pluginRoot  = Split-Path -Parent $hooksDir

# Nur dieses Ereignis wirkt ohne Plugin; alle uebrigen in hooks.json brauchen CLAUDE_PLUGIN_DATA
$installEvent = 'PreToolUse'
$installExitCode = 0

# Gemeinsame Logik (Settings-Pfad, Hook-Erkennung, Uninstall, atomares Schreiben)
. (Join-Path $PSScriptRoot 'HookSettings.ps1')

function ConvertTo-HookPathWord {
    <#
    .SYNOPSIS
        Schreibt einen Pfad so, dass ihn die Shell des Felds als genau ein Argument liest.
    .DESCRIPTION
        command laeuft in sh, unter Windows in Git Bash oder ohne Git Bash in PowerShell. Einfache Anfuehrungszeichen
        gelten in allen dreien. Ein Apostroph kommt als eigenes Stueck in doppelte: 'it'"'"'s'. PowerShell setzt solche
        Stuecke nur zusammen, wenn das Wort ohne Anfuehrungszeichen beginnt, deshalb steht das Laufwerk dann davor.
        Typografische Apostrophe beenden in PowerShell ebenfalls einen Text.
        windows behaelt doppelte Anfuehrungszeichen (auch fuer cmd), solange nichts darin ersetzt wuerde.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Field)

    if ($Field -eq 'windows' -and $Path -notmatch '[$`"\u201C-\u201E]') { return "`"$Path`"" }
    $apostrophe = '[''\u2018-\u201B]'
    if ($Path -notmatch $apostrophe) { return "'$Path'" }
    $drive = if ($Path -match '^[A-Za-z]:') { $Matches[0] } else { '' }
    return $drive + "'" + ($Path.Substring($drive.Length) -replace $apostrophe, '''"$0"''') + "'"
}

function Resolve-HookText {
    <#
    .SYNOPSIS
        Ersetzt ${CLAUDE_PLUGIN_ROOT} durch den Plugin-Ordner.
    .DESCRIPTION
        Ersetzt wird das ganze Wort samt Anfuehrungszeichen. Steht der Platzhalter anders da (z. B. in einem
        verschachtelten -Command "..."), bleibt er stehen und die Installation bricht ab. Mit -Raw (Exec-Form, keine
        Shell) wird er ohne Anfuehrungszeichen eingesetzt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [string]$Field, [switch]$Raw)

    $token = '${CLAUDE_PLUGIN_ROOT}'
    $shellField = $Field
    if ($Raw) { return $Text.Replace($token, $pluginRoot) }
    $word = '(?<!\S)(?<q>["'']?)' + [regex]::Escape($token) + '(?<a>[\w./-]*)\k<q>(?<b>[\w./-]*)(?!\S)'
    return [regex]::Replace($Text, $word, {
            param($m)
            # Innerhalb eines offenen Anfuehrungszeichens nicht ersetzen
            if ($Text.Substring(0, $m.Index) -notmatch '^(?:[^"'']|"[^"]*"|''[^'']*'')*$') { return $m.Value }
            $tail = $m.Groups['a'].Value + $m.Groups['b'].Value
            if ($IsWindows) { $tail = $tail.Replace('/', '\') }
            ConvertTo-HookPathWord -Path ($pluginRoot + $tail) -Field $shellField
        })
}

function Get-KAgentsHookSource {
    <# Liefert die einzutragenden Matcher-Eintraege aus hooks.json mit absoluten Pfaden. Wirft, wenn etwas unklar ist. #>
    [CmdletBinding()]
    param()
    $path = Join-Path $hooksDir 'hooks.json'
    if (-not (Test-Path -LiteralPath $path)) { throw "hooks.json fehlt, nichts geaendert: $path" }
    $source = Read-ClaudeSettingsNode -Path $path -Label 'hooks.json'
    Assert-HooksNodeType -Root $source -Path $path -Label 'hooks.json'
    $groups = if ($source.ContainsKey('hooks')) { , $source['hooks'][$installEvent] }
    if ($groups -isnot [System.Text.Json.Nodes.JsonArray] -or $groups.Count -eq 0) {
        throw "hooks.json enthaelt keine Eintraege fuer $installEvent, nichts geaendert: $path"
    }
    foreach ($group in $groups) {
        $items = if ($group -is [System.Text.Json.Nodes.JsonObject]) { , $group['hooks'] }
        if ($items -isnot [System.Text.Json.Nodes.JsonArray] -or $items.Count -eq 0 -or
            @($items | Where-Object { $_ -isnot [System.Text.Json.Nodes.JsonObject] }).Count -gt 0) {
            throw "hooks.json: Eintrag unter $installEvent ohne gueltige hooks-Liste, nichts geaendert: $path"
        }
        foreach ($hook in $items) {
            $execArgs = $hook['args']
            $isExec = $execArgs -is [System.Text.Json.Nodes.JsonArray]
            foreach ($field in 'command', 'windows', 'linux', 'osx') {
                if ($null -eq $hook[$field] -or $hook[$field].GetValueKind() -ne 'String') { continue }
                $text = Resolve-HookText -Text $hook[$field].ToString() -Field $field -Raw:($isExec -and $field -eq 'command')
                $hook[$field] = [System.Text.Json.Nodes.JsonValue]::Create($text)
            }
            if (-not $isExec) { continue }
            for ($i = 0; $i -lt $execArgs.Count; $i++) {
                if ($null -eq $execArgs[$i] -or $execArgs[$i].GetValueKind() -ne 'String') { continue }
                $execArgs[$i] = [System.Text.Json.Nodes.JsonValue]::Create((Resolve-HookText -Text $execArgs[$i].ToString() -Raw))
            }
        }
    }
    # Auch $CLAUDE_... und $env:CLAUDE_...: ausserhalb des Plugins leer, der Waechter liefe nie
    $leftover = '\$\{(?:(?:env:)?CLAUDE_|user_config\b)[^}"]*\}?|\$(?:env:)?CLAUDE_\w*'
    if ($groups.ToJsonString((Get-JsonOption)) -match $leftover) {
        throw "hooks.json: Platzhalter $($Matches[0]) laesst sich nicht ersetzen, nichts geaendert: $path"
    }
    # Was die Erkennung nicht als eigen zuordnet, kaeme bei jedem Lauf neu dazu und bliebe beim Uninstall stehen
    foreach ($group in $groups) {
        foreach ($hook in $group['hooks']) {
            $entry = $hook.ToJsonString() | ConvertFrom-Json -AsHashtable
            if ((Get-KAgentsHookVerdict -Hook $entry -HooksDir $hooksDir) -ne 'own') {
                throw ('hooks.json: Eintrag liesse sich spaeter nicht als K.Agents-Hook erkennen und entfernen, ' +
                    "nichts geaendert: $(Get-HookDisplayText -Hook $entry) ($path)")
            }
        }
    }
    return , $groups
}

function Get-ClaudeProjectRoot {
    <# Ordner, in dem Claude Code settings.local.json fuehrt: Wurzel des Repos, im Worktree die des Haupt-Checkouts. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) { return '' }
    $common = [string](git rev-parse --path-format=absolute --git-common-dir 2>$null | Select-Object -Last 1)
    $root = if ($common -and (Split-Path $common -Leaf) -eq '.git') { Split-Path $common -Parent }
            else { [string](git rev-parse --show-toplevel 2>$null | Select-Object -Last 1) }
    # Ausserhalb eines Repos endet git mit 128, das ist hier kein Fehler
    $global:LASTEXITCODE = 0
    return $root
}

function Get-InstalledKAgentsId {
    <# Ids kagents@<Marktplatz> aus installed_plugins.json, die hier gelten. Wirft bei unerwartetem Inhalt. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$Path, [string[]]$ProjectDir)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $node = Read-ClaudeSettingsNode -Path $Path
    $plugins = $node['plugins']
    if ($plugins -isnot [System.Text.Json.Nodes.JsonObject]) { throw "Unerwarteter Inhalt: $Path" }
    foreach ($entry in $plugins.GetEnumerator()) {
        if ($entry.Key -notlike 'kagents@?*') { continue }
        if ($entry.Value -isnot [System.Text.Json.Nodes.JsonArray]) { throw "Unerwarteter Inhalt: $Path" }
        foreach ($record in $entry.Value) {
            if ($record -isnot [System.Text.Json.Nodes.JsonObject]) { throw "Unerwarteter Inhalt: $Path" }
            # Projekt- und lokale Installationen nennen ihr Projekt und gelten nur dort
            $project = [string]$record['projectPath']
            if (-not $project -or @($ProjectDir | Where-Object { Test-SameFolder -Left $_ -Right $project }).Count -gt 0) {
                $entry.Key
                break
            }
        }
    }
}

function Get-EnabledKAgentsValue {
    <# enabledPlugins-Werte fuer kagents@<Marktplatz> aus einer Settings-Datei. Wirft bei unerwartetem Inhalt. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Path)
    $values = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $values }
    $node = Read-ClaudeSettingsNode -Path $Path
    if (-not $node.ContainsKey('enabledPlugins')) { return $values }
    $enabled = $node['enabledPlugins']
    if ($enabled -isnot [System.Text.Json.Nodes.JsonObject]) { throw "Unerwarteter Inhalt: $Path" }
    foreach ($entry in $enabled.GetEnumerator()) {
        if ($entry.Key -notlike 'kagents@?*') { continue }
        $kind = if ($null -eq $entry.Value) { 'Null' } else { [string]$entry.Value.GetValueKind() }
        if ($kind -notin 'True', 'False') { throw "Unerwarteter Inhalt: $Path" }
        $values[$entry.Key] = $kind -eq 'True'
    }
    return $values
}

function Get-KAgentsPluginState {
    <#
    .SYNOPSIS
        Stellt fest, ob das K.Agents-Plugin dort aktiv ist, wo die Hooks wirken wuerden.
    .DESCRIPTION
        Aktiv heisst: in installed_plugins.json eingetragen und per enabledPlugins eingeschaltet. Je Plugin-Id gilt der
        Wert der engsten Datei, die sie nennt. Hooks im User-Scope wirken in allen Projekten; dort zaehlt das Plugin
        deshalb auch als aktiv, wenn es nur im aktuellen Projekt abgeschaltet ist.
        Liefert ActiveId (leer = nicht aktiv) und UnreadablePath (leer = alles gelesen).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Scope)
    $userSettings = Get-ClaudeSettingsPath -Scope 'user'
    $here = (Get-Location).ProviderPath
    $projectRoot = Get-ClaudeProjectRoot
    $local = @(Join-Path $here '.claude' 'settings.local.json')
    if ($projectRoot -and -not (Test-SameFolder -Left $projectRoot -Right $here)) {
        $local += Join-Path $projectRoot '.claude' 'settings.local.json'
    }

    $path = Join-Path (Split-Path $userSettings -Parent) 'plugins' 'installed_plugins.json'
    try {
        $installed = @(Get-InstalledKAgentsId -Path $path -ProjectDir @($here, $projectRoot | Where-Object { $_ }))
        $effective = @{}
        $user = @{}
        foreach ($path in @($userSettings, (Get-ClaudeSettingsPath -Scope 'project')) + $local) {
            $values = Get-EnabledKAgentsValue -Path $path
            if ($path -eq $userSettings) { $user = $values }
            foreach ($id in $values.Keys) { $effective[$id] = $values[$id] }
        }
    } catch {
        return [pscustomobject]@{ ActiveId = ''; UnreadablePath = $path }
    }
    $active = $installed | Where-Object { $effective[$_] -or ($Scope -eq 'user' -and $user[$_]) } | Select-Object -First 1
    return [pscustomobject]@{ ActiveId = [string]$active; UnreadablePath = '' }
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
    $groups = Get-KAgentsHookSource

    if (-not $Force) {
        $state = Get-KAgentsPluginState -Scope $Scope
        if ($state.UnreadablePath) {
            Write-Warning ("Ob das K.Agents-Plugin aktiv ist, laesst sich nicht feststellen. Claude-Code-Hooks: nichts geaendert. $($state.UnreadablePath) " +
                'ist nicht lesbar oder hat unerwarteten Inhalt. Datei reparieren oder mit -Force trotzdem eintragen.')
            $script:installExitCode = 4
            return
        }
        if ($state.ActiveId) {
            Write-Warning ("Das Plugin $($state.ActiveId) ist installiert und aktiv und bringt diese Hooks schon mit, jede Pruefung " +
                'liefe doppelt. Claude-Code-Hooks: nichts geaendert. Mit -Force trotzdem eintragen.')
            $old = Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir -DryRun
            if ($old.Removed.Count -gt 0) {
                $undo = if ($Scope -eq 'user') { '-Uninstall' } else { "-Uninstall -Scope $Scope" }
                Write-Warning ("Diese $($old.Removed.Count) K.Agents-Eintraege stehen noch in $settingsPath und laufen neben dem Plugin doppelt. " +
                    "Entfernen mit: Install-Hooks.ps1 $undo")
                foreach ($line in $old.Removed) { Write-Warning "  $line" }
            }
            $script:installExitCode = 3
            return
        }
    }

    $before = $root.ToJsonString()
    $legacy = Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir -LegacyOnly -DryRun
    if ($legacy.Removed.Count -gt 0) {
        Write-Warning "Veraltete K.Agents Hook-Eintraege (powershell.exe/& `"-Muster) werden migriert."
    }
    # Eigene Eintraege jeder Version ersetzen, in allen Ereignissen; Fremdes bleibt an seinem Platz
    $result = Remove-KAgentsHookNode -Root $root -HooksDir $hooksDir -KeepEvent $installEvent
    Write-KAgentsUncertainHint -Uncertain $result.Uncertain

    if (-not $root.ContainsKey('hooks')) { $root['hooks'] = [System.Text.Json.Nodes.JsonObject]::new() }
    $hooksNode = $root['hooks']
    if (-not $hooksNode.ContainsKey($installEvent)) { $hooksNode[$installEvent] = [System.Text.Json.Nodes.JsonArray]::new() }
    $target = $hooksNode[$installEvent]
    if ($target -isnot [System.Text.Json.Nodes.JsonArray]) {
        throw "Settings-Datei: 'hooks.$installEvent' muss ein Array sein, nichts geaendert: $settingsPath"
    }
    $index = if ($result.FirstIndex.ContainsKey($installEvent)) { $result.FirstIndex[$installEvent] } else { $target.Count }
    foreach ($group in $groups) { $target.Insert($index++, $group.DeepClone()) }

    if ($root.ToJsonString() -ceq $before) {
        Write-Warning "K.Agents Hooks bereits vorhanden und aktuell in: $settingsPath"
        return
    }
    Write-ClaudeSettingsText -Path $settingsPath -Text ($root.ToJsonString((Get-JsonOption)))

    Write-Output "K.Agents Hooks installiert ($Scope): $settingsPath"
    Write-Output ''
    Write-Output 'Registrierte Hooks (aus hooks.json):'
    foreach ($group in $groups) {
        $matcher = [string]$group['matcher']
        if (-not $matcher) { $matcher = 'alle Werkzeuge' }
        foreach ($hook in $group['hooks']) {
            $text = Get-HookDisplayText -Hook ($hook.ToJsonString() | ConvertFrom-Json -AsHashtable)
            Write-Output "  $installEvent ($matcher) -> $text"
        }
    }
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

    # git config endet mit 1, wenn core.hooksPath fehlt; ein Aufrufer mit & saehe das sonst als Fehler
    $global:LASTEXITCODE = 0

    # commit-msg.ps1 absoluten Pfad ermitteln
    $commitMsgScript = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'hooks' 'commit-msg.ps1')).Path

    # .git/hooks/ Verzeichnis
    $gitDirPath = (Resolve-Path -LiteralPath $gitDir).Path
    $hooksPath = Join-Path $gitDirPath 'hooks'
    if (-not (Test-Path -LiteralPath $hooksPath)) {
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
# -GitHooks allein meint nur den Git-Hook, unabhaengig vom Plugin
$gitHooksOnly = $GitHooks -and -not $Uninstall -and -not $PSBoundParameters.ContainsKey('Target')
$selected = if ($gitHooksOnly) { '' } else { $Target }
switch ($selected) {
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

if (-not $Uninstall -and $selected -in 'ClaudeCode', 'All') {
    Write-Output ''
    Write-Output 'Protokoll: keines. Ueber Install-Hooks registrierte Hooks bekommen kein CLAUDE_PLUGIN_DATA; Protokolle und'
    Write-Output '           deren Aufraeumen (log_retention_days) gibt es nur bei Installation als Plugin.'
}

# Erst hier, damit VS-Code-Hinweis und -GitHooks trotz Ablehnung laufen
if ($installExitCode -ne 0) { exit $installExitCode }
