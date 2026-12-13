#Requires -Version 7.4

<#
.SYNOPSIS
    Gemeinsame Logik fuer Install-Hooks.ps1 und Uninstall-Hooks.ps1 (dot-sourced).

.DESCRIPTION
    Enthaelt den Settings-Pfad, die Erkennung eigener K.Agents-Hooks, das
    Entfernen dieser Hooks und das atomare Schreiben der settings.json.

    Ein Hook gilt als K.Agents-Hook, wenn er eines der eigenen Hook-Skripte
    (Namen aus plugins/kagents/hooks/*.ps1) ausfuehrt und der Skriptpfad
    entweder ein Pfadsegment kagents / K.Agents / k-agents enthaelt oder
    genau im Hooks-Ordner dieser Installation liegt. Gleicher Dateiname in
    einem fremden Ordner oder "kagents" irgendwo im Text reicht nicht.
#>

Set-StrictMode -Version Latest

function Get-ClaudeSettingsPath {
    [CmdletBinding()]
    param([string]$Scope)
    if ($Scope -eq 'user') {
        # USERPROFILE ueber .NET lesen (unter Linux/macOS leer), sonst HOME
        $userHome = [System.Environment]::GetEnvironmentVariable('USERPROFILE')
        if (-not $userHome) { $userHome = $HOME }
        return Join-Path $userHome '.claude' 'settings.json'
    }
    return Join-Path (Get-Location) '.claude' 'settings.json'
}

function Get-KAgentsHookDir {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Resolve-Path (Join-Path $PSScriptRoot '..' 'hooks')).Path
}

function Get-KAgentsOwnScriptName {
    <# Namen der eigenen Hook-Skripte plus bekannte entfernte Skripte. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$HooksDir)
    $names = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $HooksDir) {
        foreach ($f in Get-ChildItem -LiteralPath $HooksDir -Filter '*.ps1' -File) { $names.Add($f.Name) }
    }
    # Frueher ausgelieferte, inzwischen entfernte Hook-Skripte
    $names.Add('conventional-commit-guard.ps1')
    return $names.ToArray()
}

function Get-HookScriptCandidate {
    <# Liefert alle Tokens eines Befehls, die auf .ps1 enden (auch in verschachtelten Anfuehrungszeichen). #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string]$Text, [int]$Depth = 0)
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($m in [regex]::Matches($Text, '"([^"]*)"|''([^'']*)''|(\S+)')) {
        $token = if ($m.Groups[1].Success) { $m.Groups[1].Value }
                 elseif ($m.Groups[2].Success) { $m.Groups[2].Value }
                 else { $m.Groups[3].Value }
        $token = $token.Trim()
        if ($token -match '\.ps1$') {
            $found.Add(($token -replace '^&\s*', ''))
        } elseif ($Depth -lt 2 -and $token -match '[\s"'']') {
            foreach ($inner in (Get-HookScriptCandidate -Text $token -Depth ($Depth + 1))) { $found.Add($inner) }
        }
    }
    return $found.ToArray()
}

function Get-KAgentsHookVerdict {
    <#
    .SYNOPSIS
        Ordnet einen Hook-Eintrag zu: 'own', 'uncertain' oder 'foreign'.
    .DESCRIPTION
        own       = fuehrt ein eigenes Hook-Skript aus eindeutig zuordenbarem Pfad aus
        uncertain = eigener Skriptname, Pfad aber nicht zuordenbar (wird behalten und gemeldet)
        foreign   = kein eigener Skriptname (auch Hooks ohne command)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Hook,
        [Parameter(Mandatory)][string]$HooksDir
    )
    $texts = [System.Collections.Generic.List[string]]::new()
    foreach ($field in @('command', 'bash', 'powershell', 'windows', 'linux', 'osx')) {
        if ($Hook.Contains($field) -and $Hook[$field] -is [string]) { $texts.Add($Hook[$field]) }
    }
    if ($Hook.Contains('args') -and $Hook['args'] -is [System.Collections.IEnumerable] -and $Hook['args'] -isnot [string]) {
        foreach ($a in $Hook['args']) { if ($a -is [string]) { $texts.Add($a) } }
    }
    if ($texts.Count -eq 0) { return 'foreign' }

    $ownNames   = Get-KAgentsOwnScriptName -HooksDir $HooksDir
    $segments   = @('kagents', 'K.Agents', 'k-agents')
    $installDir = ($HooksDir -replace '\\', '/').TrimEnd('/')
    $dirCompare = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }

    $ownNameSeen = $false
    $allAttributed = $true
    foreach ($text in $texts) {
        foreach ($candidate in (Get-HookScriptCandidate -Text $text)) {
            $norm = $candidate -replace '\\', '/'
            $idx  = $norm.LastIndexOf('/')
            $leaf = if ($idx -ge 0) { $norm.Substring($idx + 1) } else { $norm }
            $dir  = if ($idx -ge 0) { $norm.Substring(0, $idx).TrimEnd('/') } else { '' }
            if ($ownNames -notcontains $leaf) { continue }
            $ownNameSeen = $true
            $attributed = ($dir -ne '') -and [string]::Equals($dir, $installDir, $dirCompare)
            if (-not $attributed) {
                foreach ($seg in ($dir -split '/')) {
                    if ($segments -contains $seg) { $attributed = $true; break }
                }
            }
            if (-not $attributed) { $allAttributed = $false }
        }
    }
    if (-not $ownNameSeen) { return 'foreign' }
    if ($allAttributed) { return 'own' }
    return 'uncertain'
}

function Test-IsKAgentsHook {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Hook,
        [Parameter(Mandatory)][string]$HooksDir
    )
    return (Get-KAgentsHookVerdict -Hook $Hook -HooksDir $HooksDir) -eq 'own'
}

function Get-HookDisplayText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Hook)
    foreach ($field in @('command', 'windows', 'linux', 'osx', 'bash', 'powershell')) {
        if ($Hook.Contains($field) -and $Hook[$field] -is [string]) { return $Hook[$field] }
    }
    return '(ohne command)'
}

function Get-JsonOption {
    [CmdletBinding()]
    param()
    $o = [System.Text.Json.JsonSerializerOptions]::new()
    $o.WriteIndented = $true
    $o.MaxDepth      = 1000
    $o.Encoder       = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    return $o
}

function Read-ClaudeSettingsNode {
    <# Liest die settings.json als JsonNode (Reihenfolge, Zahlen, Texte bleiben erhalten). Wirft bei defektem JSON. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $text = Get-Content -LiteralPath $Path -Raw
    $docOptions = [System.Text.Json.JsonDocumentOptions]::new()
    $docOptions.MaxDepth = 1000
    try {
        $node = [System.Text.Json.Nodes.JsonNode]::Parse($text, $null, $docOptions)
    } catch {
        throw "Settings-Datei ist kein gueltiges JSON, nichts geaendert: $Path ($($_.Exception.Message))"
    }
    if ($node -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "Settings-Datei enthaelt kein JSON-Objekt, nichts geaendert: $Path"
    }
    # Komma-Operator: sonst zaehlt PowerShell das JsonObject beim Rueckgeben in Eintraege auf
    return , $node
}

function Write-ClaudeSettingsText {
    <# Schreibt atomar: Temp-Datei im selben Ordner, dann Move. Folgt einem Symlink auf settings.json. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)

    $target = $Path
    if (Test-Path -LiteralPath $Path) {
        $resolved = [System.IO.File]::ResolveLinkTarget($Path, $true)
        if ($resolved) { $target = $resolved.FullName }
    }
    $dir = Split-Path $target -Parent
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $tmp = Join-Path $dir ".settings.json.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllText($tmp, $Text.TrimEnd() + "`n", [System.Text.UTF8Encoding]::new($false))
        if (-not $IsWindows -and (Test-Path -LiteralPath $target)) {
            [System.IO.File]::SetUnixFileMode($tmp, [System.IO.File]::GetUnixFileMode($target))
        }
        [System.IO.File]::Move($tmp, $target, $true)
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}

function Remove-KAgentsHookNode {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseShouldProcessForStateChangingFunctions", "", Justification = "Aendert nur das uebergebene In-Memory-Objekt")]
    <#
    .SYNOPSIS
        Entfernt K.Agents-Hooks aus einem geparsten settings-JsonNode.
    .DESCRIPTION
        Geht alle Ereignistypen durch. Entfernt nur eigene Hooks; Matcher, die
        dadurch leer werden, Ereignisse ohne Matcher und ein leerer hooks-Block
        verschwinden, alles andere bleibt unveraendert.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Text.Json.Nodes.JsonObject]$Root,
        [Parameter(Mandatory)][string]$HooksDir
    )
    $removed   = [System.Collections.Generic.List[string]]::new()
    $uncertain = [System.Collections.Generic.List[string]]::new()
    $hooks = $null
    if ($Root.ContainsKey('hooks')) { $hooks = $Root['hooks'] }

    if ($hooks -is [System.Text.Json.Nodes.JsonObject]) {
        $events = @($hooks.GetEnumerator() | ForEach-Object { $_.Key })
        foreach ($eventName in $events) {
            $matchers = $hooks[$eventName]
            if ($matchers -isnot [System.Text.Json.Nodes.JsonArray]) { continue }
            $eventChanged = $false
            for ($i = $matchers.Count - 1; $i -ge 0; $i--) {
                $matcher = $matchers[$i]
                if ($matcher -isnot [System.Text.Json.Nodes.JsonObject]) { continue }
                $isWrapper = $matcher.ContainsKey('hooks') -and ($matcher['hooks'] -is [System.Text.Json.Nodes.JsonArray])
                if ($isWrapper) {
                    $items = $matcher['hooks']
                    $matcherChanged = $false
                    for ($j = $items.Count - 1; $j -ge 0; $j--) {
                        $hookNode = $items[$j]
                        if ($hookNode -isnot [System.Text.Json.Nodes.JsonObject]) { continue }
                        $hook = $hookNode.ToJsonString() | ConvertFrom-Json -AsHashtable
                        switch (Get-KAgentsHookVerdict -Hook $hook -HooksDir $HooksDir) {
                            'own' {
                                $removed.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)")
                                $items.RemoveAt($j)
                                $matcherChanged = $true
                            }
                            'uncertain' { $uncertain.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)") }
                        }
                    }
                    if ($matcherChanged) {
                        $eventChanged = $true
                        if ($items.Count -eq 0) { $matchers.RemoveAt($i) }
                    }
                } else {
                    # Flacher Eintrag ohne hooks-Wrapper: der Eintrag ist selbst der Hook
                    $hook = $matcher.ToJsonString() | ConvertFrom-Json -AsHashtable
                    switch (Get-KAgentsHookVerdict -Hook $hook -HooksDir $HooksDir) {
                        'own' {
                            $removed.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)")
                            $matchers.RemoveAt($i)
                            $eventChanged = $true
                        }
                        'uncertain' { $uncertain.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)") }
                    }
                }
            }
            if ($eventChanged -and $matchers.Count -eq 0) { [void]$hooks.Remove($eventName) }
        }
        if ($removed.Count -gt 0 -and $hooks.Count -eq 0) { [void]$Root.Remove('hooks') }
    }
    [pscustomobject]@{ Removed = $removed.ToArray(); Uncertain = $uncertain.ToArray() }
}

function Invoke-KAgentsHookUninstall {
    <#
    .SYNOPSIS
        Entfernt ausschliesslich K.Agents-Hooks aus der Claude-Code-settings.json.
    .DESCRIPTION
        Gemeinsame Implementierung fuer Install-Hooks.ps1 -Uninstall und
        Uninstall-Hooks.ps1. Schreibt nur, wenn etwas zu entfernen ist.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('user', 'project')][string]$Scope = 'user',
        [string]$HooksDir = (Get-KAgentsHookDir)
    )
    $settingsPath = Get-ClaudeSettingsPath -Scope $Scope
    if (-not (Test-Path -LiteralPath $settingsPath)) {
        Write-Output "Settings-Datei nicht gefunden: $settingsPath"
        return
    }
    $root = Read-ClaudeSettingsNode -Path $settingsPath
    if (-not $root.ContainsKey('hooks')) {
        Write-Output "Keine Hooks in: $settingsPath"
        return
    }
    $result = Remove-KAgentsHookNode -Root $root -HooksDir $HooksDir
    foreach ($line in $result.Uncertain) {
        Write-Output "Nicht eindeutig K.Agents zuordenbar, bleibt erhalten: $line"
    }
    if ($result.Removed.Count -eq 0) {
        Write-Output "Keine K.Agents Hooks gefunden in: $settingsPath"
        return
    }
    if ($WhatIfPreference) {
        foreach ($line in $result.Removed) { Write-Output "[WhatIf] Wuerde entfernen: $line" }
        Write-Output "[WhatIf] $($result.Removed.Count) Hook(s) wuerden entfernt."
        return
    }
    if ($PSCmdlet.ShouldProcess($settingsPath, "$($result.Removed.Count) K.Agents Hook(s) entfernen")) {
        Write-ClaudeSettingsText -Path $settingsPath -Text ($root.ToJsonString((Get-JsonOption)))
        Write-Output "$($result.Removed.Count) K.Agents Hook(s) entfernt aus: $settingsPath"
    }
}
