#Requires -Version 7.4

<#
.SYNOPSIS
    Gemeinsame Logik fuer Install-Hooks.ps1 und Uninstall-Hooks.ps1 (dot-sourced).

.DESCRIPTION
    Enthaelt den Settings-Pfad, die Erkennung eigener K.Agents-Hooks, das
    Entfernen dieser Hooks und das atomare Schreiben der settings.json.

    Ein Hook gilt als K.Agents-Hook, wenn sein Befehl nichts ausser einem
    eigenen Hook-Skript (Namen aus plugins/kagents/hooks/*.ps1 plus frueher
    ausgelieferte, inzwischen entfernte Skripte) startet und dieses Skript in
    einem bekannten Ablageort liegt: Ordner endet auf
    (kagents|k-agents|k_agents)[/Version]/hooks oder ist exakt der Hooks-Ordner
    dieser Installation. Alles andere mit eigenem Skriptnamen oder kagents-Pfad
    (weiteres Skript, verkettete Befehle, fremder Ordner) ist "uncertain": bleibt
    erhalten und wird gemeldet.
#>

Set-StrictMode -Version Latest

function Get-ClaudeSettingsPath {
    [CmdletBinding()]
    param([string]$Scope)
    if ($Scope -eq 'user') {
        # USERPROFILE ueber .NET lesen (unter Linux/macOS leer), sonst HOME; $HOME steht seit dem Start von pwsh fest
        $userHome = [System.Environment]::GetEnvironmentVariable('USERPROFILE')
        if (-not $userHome) { $userHome = [System.Environment]::GetEnvironmentVariable('HOME') }
        if (-not $userHome) { $userHome = $HOME }
        return Join-Path $userHome '.claude' 'settings.json'
    }
    return Join-Path (Get-Location) '.claude' 'settings.json'
}

function Get-KAgentsHookDir {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'hooks')).Path
}

function Get-KAgentsOwnScriptName {
    <# Namen der eigenen Hook-Skripte plus bekannte, von Installern frueher registrierte und inzwischen entfernte Skripte. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$HooksDir)
    $names = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $HooksDir) {
        foreach ($f in Get-ChildItem -LiteralPath $HooksDir -Filter '*.ps1' -File) { $names.Add($f.Name) }
    }
    # Entfernt: on_error.ps1 (PostToolUseFailure, v1.9 bis v1.11.3), conventional-commit-guard.ps1
    foreach ($retired in @('on_error.ps1', 'conventional-commit-guard.ps1')) { $names.Add($retired) }
    return $names.ToArray()
}

function Test-IsLegacyHookEntry {
    <#
    .SYNOPSIS
        Prueft ob ein Hook-Eintrag das veraltete Muster verwendet.
    .DESCRIPTION
        Erkennt Legacy-Eintraege die mit powershell.exe (5.1) ausgefuehrt werden:
        - Eintrag hat eine 'shell'-Property (neues Format hat keine)
        - command nutzt '& "' (PS-Invoke-Syntax statt direktem pwsh-Aufruf)
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][hashtable]$HookEntry)
    if ($HookEntry.ContainsKey('shell')) { return $true }
    if ($HookEntry.ContainsKey('command') -and $HookEntry['command'] -match '^\s*&\s+"') { return $true }
    return $false
}


function Test-HookAllowedLeaf {
    <# Bestandteile eines reinen Skript-Starts: Aufrufoperator, pwsh/powershell, bekannte Flags und Policy-Werte. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Leaf)
    return ($Leaf -match '^(?:&|(?:Bypass|RemoteSigned|Unrestricted|AllSigned|Default|Restricted|Undefined)|-(?:NoProfile|NoLogo|NonInteractive|NoP|NoL|NonI|File|Command|f|c|ExecutionPolicy|ep))$') -or
           ($Leaf -match '^(?:.*[\\/])?(?:pwsh|powershell)(?:\.exe)?$')
}

function ConvertTo-CommandLeaf {
    <# Zerlegt einen Befehl in Blatt-Tokens (Anfuehrungszeichen aufgeloest, -File:"..." und -Command "..." entpackt). #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string]$Text, [int]$Depth = 0)
    $leaves = [System.Collections.Generic.List[string]]::new()
    foreach ($m in [regex]::Matches($Text, '(?:[^\s"'']|"[^"]*"|''[^'']*'')+')) {
        $t = $m.Value.Trim()
        if ($t -match '^-(?:File|Command|f|c):(.*)$') { $t = $Matches[1] }
        # Aus mehreren Stuecken zusammengesetzter Pfad, z. B. '/it'"'"'s/x.ps1' (Apostroph im Ordnernamen)
        $joined = $t -replace '"([^"]*)"|''([^'']*)''', '$1$2'
        if ($t -notmatch '^(?:"[^"]*"|''[^'']*'')$' -and $joined -match '(?i)\.ps1$') {
            $t = $joined
        } elseif ($t.Length -ge 2 -and ($t[0] -eq '"' -or $t[0] -eq "'") -and $t[$t.Length - 1] -eq $t[0]) {
            $t = $t.Substring(1, $t.Length - 2)
        }
        if ($t -match '(?i)\.ps1$' -or (Test-HookAllowedLeaf -Leaf $t)) {
            $leaves.Add($t)
        } elseif ($Depth -lt 3 -and $t -match '[\s"'']') {
            foreach ($inner in (ConvertTo-CommandLeaf -Text $t -Depth ($Depth + 1))) { $leaves.Add($inner) }
        } else {
            $leaves.Add($t)
        }
    }
    return $leaves.ToArray()
}

function Get-HookCommandAnalysis {
    <#
    .SYNOPSIS
        Liefert die .ps1-Skripte eines Befehls und ob der Befehl ausser einem Skript-Start nichts weiter tut.
    .DESCRIPTION
        Argumente hinter dem Skript gehoeren zum Skript-Start. Enthaelt der Rest etwas, womit die Shell mehr ausfuehren
        koennte (Verkettung, Umleitung, Variable, Unterbefehl, weitere Zeile), gilt der Befehl nicht als reiner Start.
    #>
    [CmdletBinding()]
    param([string]$Text)
    $scripts = [System.Collections.Generic.List[string]]::new()
    $clean = $true
    $hasArgument = $false
    $hasOperator = $Text.Trim() -match '[\r\n]'
    foreach ($leaf in (ConvertTo-CommandLeaf -Text $Text)) {
        if ($leaf -match '(?i)\.ps1$') { $scripts.Add(($leaf -replace '^&\s*', '')); continue }
        if ($scripts.Count -gt 0 -and $leaf -match '[;&|<>$`()]') { $hasOperator = $true }
        if (Test-HookAllowedLeaf -Leaf $leaf) { continue }
        if ($scripts.Count -gt 0) { $hasArgument = $true } else { $clean = $false }
    }
    if ($hasArgument -and $hasOperator) { $clean = $false }
    [pscustomobject]@{ Scripts = $scripts.ToArray(); Clean = $clean }
}

function Test-SameFolder {
    <# Vergleicht zwei Ordner unabhaengig vom Trennzeichen, unter Windows auch von der Schreibweise. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Left, [string]$Right)
    $cmp = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    return [string]::Equals(($Left -replace '\\', '/').TrimEnd('/'), ($Right -replace '\\', '/').TrimEnd('/'), $cmp)
}

function Test-KAgentsHookFolder {
    <# Bekannte Ablageorte: .../(kagents|k-agents|k_agents)[/Version oder Commit-Hash]/hooks oder der Hooks-Ordner dieser Installation. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Dir, [Parameter(Mandatory)][string]$HooksDir)
    if (-not $Dir) { return $false }
    if (Test-SameFolder -Left $Dir -Right $HooksDir) { return $true }
    return ($Dir -match '(?i)(?:^|/)(?:kagents|k-agents|k_agents)(?:/(?:v?[0-9]+(?:\.[0-9]+)+[^/]*|[0-9a-f]{7,40}))?/hooks$')
}

function Get-KAgentsHookVerdict {
    <#
    .SYNOPSIS
        Ordnet einen Hook-Eintrag zu: 'own', 'uncertain' oder 'foreign'.
    .DESCRIPTION
        own       = startet nur ein eigenes Hook-Skript aus einem bekannten Ablageort, auch mit einfachen Argumenten
        uncertain = eigener Skriptname oder kagents-Pfad, aber nicht eindeutig (anderer Ordner,
                    weiteres Skript, verkettete Befehle): wird behalten und gemeldet
        foreign   = alles andere (auch Hooks ohne command)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Hook,
        [Parameter(Mandatory)][string]$HooksDir
    )
    $texts = [System.Collections.Generic.List[string]]::new()
    $execArgs = ''
    if ($Hook.Contains('args') -and $Hook['args'] -is [System.Collections.IEnumerable] -and $Hook['args'] -isnot [string]) {
        $parts = foreach ($a in $Hook['args']) {
            if ($a -is [string]) { if ($a -match '[\s'']') { '"' + $a + '"' } else { $a } }
        }
        $execArgs = ' ' + (@($parts) -join ' ')
    }
    foreach ($field in @('command', 'bash', 'powershell', 'windows', 'linux', 'osx')) {
        if ($Hook.Contains($field) -and $Hook[$field] -is [string]) {
            # Exec-Form: Programm plus args werden als ein Befehl bewertet
            if ($field -eq 'command') { $texts.Add($Hook[$field] + $execArgs) } else { $texts.Add($Hook[$field]) }
        }
    }
    if ($texts.Count -eq 0) { return 'foreign' }

    $ownNames = Get-KAgentsOwnScriptName -HooksDir $HooksDir
    $ownOk = $false
    $uncertain = $false
    foreach ($text in $texts) {
        # Schreibweise frueherer Installer: Pfad ungeschuetzt in Anfuehrungszeichen, mit Apostroph im Ordner nicht zerlegbar
        if ($text -match '^pwsh -NoProfile -File (["''])(?<dir>.+)[\\/](?<leaf>[^\\/]+)\1$' -and
            $ownNames -contains $Matches['leaf'] -and (Test-SameFolder -Left $Matches['dir'] -Right $HooksDir)) {
            $ownOk = $true
            continue
        }
        $analysis = Get-HookCommandAnalysis -Text $text
        $ownScripts = [System.Collections.Generic.List[string]]::new()
        $foreignScript = $false
        foreach ($s in $analysis.Scripts) {
            $norm = $s -replace '\\', '/'
            $idx  = $norm.LastIndexOf('/')
            $leaf = if ($idx -ge 0) { $norm.Substring($idx + 1) } else { $norm }
            if ($ownNames -contains $leaf) { $ownScripts.Add($norm) } else { $foreignScript = $true }
        }
        if ($ownScripts.Count -eq 0) {
            # Eigener Skriptname im kagents-Pfad erwaehnt, aber nicht als Skript-Start erkannt (z. B. "...ps1; exit 0")
            foreach ($n in $ownNames) {
                if ($text -match ('(?i)(?:kagents|k-agents|k_agents)[\\/](?:[^\\/\s"'']+[\\/])?hooks[\\/][^\s"'']*' + [regex]::Escape($n))) { $uncertain = $true }
            }
            continue
        }
        $allKnown = $true
        foreach ($norm in $ownScripts) {
            $dir = $norm.Substring(0, $norm.LastIndexOf('/') + 1).TrimEnd('/')
            if (-not (Test-KAgentsHookFolder -Dir $dir -HooksDir $HooksDir)) { $allKnown = $false }
        }
        if ($analysis.Clean -and -not $foreignScript -and $ownScripts.Count -eq 1 -and $allKnown) { $ownOk = $true }
        else { $uncertain = $true }
    }
    if ($uncertain) { return 'uncertain' }
    if ($ownOk) { return 'own' }
    return 'foreign'
}

function Get-HookDisplayText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Hook)
    foreach ($field in @('command', 'windows', 'linux', 'osx', 'bash', 'powershell')) {
        if ($Hook.Contains($field) -and $Hook[$field] -is [string]) {
            $suffix = ''
            if ($field -eq 'command' -and $Hook.Contains('args') -and $Hook['args'] -is [System.Collections.IEnumerable] -and $Hook['args'] -isnot [string]) {
                $suffix = ' ' + (@($Hook['args']) -join ' ')
            }
            return $Hook[$field] + $suffix
        }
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
    param([Parameter(Mandatory)][string]$Path, [string]$Label = 'Settings-Datei')
    $text = Get-Content -LiteralPath $Path -Raw
    # Leere oder nur aus Leerraum bestehende Datei zaehlt als {}
    if ([string]::IsNullOrWhiteSpace($text)) { return , [System.Text.Json.Nodes.JsonObject]::new() }
    $docOptions = [System.Text.Json.JsonDocumentOptions]::new()
    $docOptions.MaxDepth = 1000
    try {
        $node = [System.Text.Json.Nodes.JsonNode]::Parse($text, $null, $docOptions)
        # JsonNode prueft doppelte Schluessel erst beim Zugriff: jetzt erzwingen
        $stack = [System.Collections.Generic.Stack[object]]::new()
        if ($null -ne $node) { $stack.Push($node) }
        while ($stack.Count -gt 0) {
            $cur = $stack.Pop()
            if ($cur -is [System.Text.Json.Nodes.JsonObject]) {
                foreach ($kv in $cur.GetEnumerator()) { if ($null -ne $kv.Value) { $stack.Push($kv.Value) } }
            } elseif ($cur -is [System.Text.Json.Nodes.JsonArray]) {
                foreach ($item in $cur) { if ($null -ne $item) { $stack.Push($item) } }
            }
        }
    } catch {
        throw "$Label ist kein gueltiges JSON (Kommentare, nachgestellte Kommas und doppelte Schluessel werden nicht unterstuetzt), nichts geaendert: $Path ($($_.Exception.Message))"
    }
    if ($node -isnot [System.Text.Json.Nodes.JsonObject]) {
        throw "$Label enthaelt kein JSON-Objekt auf oberster Ebene, nichts geaendert: $Path"
    }
    return , $node
}

function Assert-HooksNodeType {
    <# Der hooks-Eintrag muss ein Objekt sein; sonst klare Meldung statt stillem Ueberspringen. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Text.Json.Nodes.JsonObject]$Root, [Parameter(Mandatory)][string]$Path, [string]$Label = 'Settings-Datei')
    if (-not $Root.ContainsKey('hooks')) { return }
    $hooks = $Root['hooks']
    if ($hooks -isnot [System.Text.Json.Nodes.JsonObject]) {
        $kind = if ($null -eq $hooks) { 'null' }
                elseif ($hooks -is [System.Text.Json.Nodes.JsonArray]) { 'ein Array' }
                else { 'ein einfacher Wert (String/Zahl/Boolean)' }
        throw "${Label}: 'hooks' muss ein Objekt sein, ist aber $kind, nichts geaendert: $Path"
    }
}

function Write-ClaudeSettingsText {
    <# Schreibt atomar: Temp-Datei im selben Ordner, dann Move. Folgt einem Symlink; behaelt LF/CRLF der bestehenden Datei. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)

    $target = $Path
    $eol = "`n"
    if (Test-Path -LiteralPath $Path) {
        $resolved = [System.IO.File]::ResolveLinkTarget($Path, $true)
        if ($resolved) { $target = $resolved.FullName }
        if ((Test-Path -LiteralPath $target) -and ([System.IO.File]::ReadAllText($target)).Contains("`r`n")) { $eol = "`r`n" }
    }
    $Text = ($Text.TrimEnd() -replace "`r?`n", $eol) + $eol
    $dir = Split-Path $target -Parent
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $tmp = Join-Path $dir ".settings.json.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllText($tmp, $Text, [System.Text.UTF8Encoding]::new($false))
        if (-not $IsWindows -and (Test-Path -LiteralPath $target)) {
            [System.IO.File]::SetUnixFileMode($tmp, [System.IO.File]::GetUnixFileMode($target))
        }
        [System.IO.File]::Move($tmp, $target, $true)
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}

function Remove-KAgentsHookNode {
    <#
    .SYNOPSIS
        Entfernt K.Agents-Hooks aus einem geparsten settings-JsonNode.
    .DESCRIPTION
        Geht alle Ereignistypen durch. Entfernt nur eigene Hooks; Matcher, die
        dadurch leer werden, Ereignisse ohne Matcher und ein leerer hooks-Block
        verschwinden, alles andere bleibt unveraendert.
        -LegacyOnly: nur Eintraege im veralteten Muster (shell / & "...").
        -DryRun: nichts aendern, nur melden.
        -KeepEvent: dieses Ereignis und der hooks-Block bleiben stehen, auch wenn sie leer sind (Install traegt dort neu ein).
        FirstIndex nennt je Ereignis die Stelle des ersten entfernten Hooks.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseShouldProcessForStateChangingFunctions", "", Justification = "Aendert nur das uebergebene In-Memory-Objekt")]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Text.Json.Nodes.JsonObject]$Root,
        [Parameter(Mandatory)][string]$HooksDir,
        [switch]$LegacyOnly,
        [switch]$DryRun,
        [string]$KeepEvent
    )
    $firstIndex    = @{}
    $removed       = [System.Collections.Generic.List[string]]::new()
    $uncertain     = [System.Collections.Generic.List[string]]::new()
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
                        $verdict = Get-KAgentsHookVerdict -Hook $hook -HooksDir $HooksDir
                        if ($verdict -eq 'uncertain') { $uncertain.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)") }
                        elseif ($verdict -eq 'own' -and (-not $LegacyOnly -or (Test-IsLegacyHookEntry -HookEntry $hook))) {
                            $removed.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)")
                            if (-not $DryRun) {
                                $items.RemoveAt($j)
                                $matcherChanged = $true
                            }
                        }
                    }
                    if ($matcherChanged) {
                        $eventChanged = $true
                        if ($items.Count -eq 0) { $matchers.RemoveAt($i); $firstIndex[$eventName] = $i }
                        else { $firstIndex[$eventName] = $i + 1 }
                    }
                } else {
                    # Flacher Eintrag ohne hooks-Wrapper: der Eintrag ist selbst der Hook
                    $hook = $matcher.ToJsonString() | ConvertFrom-Json -AsHashtable
                    $verdict = Get-KAgentsHookVerdict -Hook $hook -HooksDir $HooksDir
                    if ($verdict -eq 'uncertain') { $uncertain.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)") }
                    elseif ($verdict -eq 'own' -and (-not $LegacyOnly -or (Test-IsLegacyHookEntry -HookEntry $hook))) {
                        $removed.Add("$eventName -> $(Get-HookDisplayText -Hook $hook)")
                        if (-not $DryRun) {
                            $matchers.RemoveAt($i)
                            $firstIndex[$eventName] = $i
                            $eventChanged = $true
                        }
                    }
                }
            }
            if ($eventChanged -and $matchers.Count -eq 0 -and $eventName -ne $KeepEvent) { [void]$hooks.Remove($eventName) }
        }
        if (-not $DryRun -and -not $KeepEvent -and $removed.Count -gt 0 -and $hooks.Count -eq 0) { [void]$Root.Remove('hooks') }
    }
    [pscustomobject]@{ Removed = $removed.ToArray(); FirstIndex = $firstIndex; Uncertain = $uncertain.ToArray() }
}

function Write-KAgentsUncertainHint {
    <# Gleicher Hinweis fuer Install und Uninstall. #>
    [CmdletBinding()]
    param([string[]]$Uncertain)
    foreach ($line in $Uncertain) {
        Write-Output "Nicht eindeutig K.Agents zuordenbar, bleibt erhalten: $line"
    }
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
    Assert-HooksNodeType -Root $root -Path $settingsPath
    if (-not $root.ContainsKey('hooks')) {
        Write-Output "Keine Hooks in: $settingsPath"
        return
    }
    $result = Remove-KAgentsHookNode -Root $root -HooksDir $HooksDir
    Write-KAgentsUncertainHint -Uncertain $result.Uncertain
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
