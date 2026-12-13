#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    Gemeinsame Hilfsfunktionen fuer K.Agents Claude Code Hooks.

.DESCRIPTION
    Wird per dot-sourcing in pre_tool_call und post_tool_call eingebunden.
    Stellt Funktionen bereit fuer stdin-Lesen, Log-Initialisierung, Korrelations-IDs
    und Input-Vorschau.
#>

function Read-HookStdin {
    <#
    .SYNOPSIS
        Liest JSON von stdin (Claude Code Hooks-Protokoll) und gibt ein Hashtable zurueck.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    # Nicht-blockierender Early-Return wenn stdin nicht angeschlossen ist.
    if (-not [Console]::IsInputRedirected) { return @{} }
    $rawInput = try { [Console]::In.ReadToEnd() } catch { '' }
    if ($rawInput.Trim()) {
        try { $rawInput | ConvertFrom-Json -AsHashtable } catch { @{} }
    } else { @{} }
}

function Get-HookLogDir {
    <#
    .SYNOPSIS
        Liefert den Protokollordner ${CLAUDE_PLUGIN_DATA}/logs oder $null.
    .DESCRIPTION
        Ist CLAUDE_PLUGIN_DATA nicht gesetzt oder leer (z. B. Copilot), gibt es keinen
        Protokollordner. Nie auf den Plugin-Ordner oder den Arbeitsordner ausweichen.
        Ein relativer Pfad (z. B. '.') wuerde vom Arbeitsordner abhaengen und wird abgelehnt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ([string]::IsNullOrWhiteSpace($env:CLAUDE_PLUGIN_DATA)) { return $null }
    if (-not [System.IO.Path]::IsPathFullyQualified($env:CLAUDE_PLUGIN_DATA)) { return $null }
    Join-Path $env:CLAUDE_PLUGIN_DATA 'logs'
}

function Test-ToolLoggingEnabled {
    <#
    .SYNOPSIS
        Prueft, ob die Protokollierung jedes Werkzeugaufrufs aktiv ist.
    .DESCRIPTION
        Aktiv nur bei explizitem true/1 in CLAUDE_PLUGIN_OPTION_TOOL_LOGGING (Optionswerte
        kommen als Strings an) und gesetztem CLAUDE_PLUGIN_DATA. Alles andere ist aus.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Get-HookLogDir)) { return $false }
    $value = "$($env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING)".Trim()
    $value -eq 'true' -or $value -eq '1'
}

function Get-LogRetentionSetting {
    <#
    .SYNOPSIS
        Liefert die Aufbewahrungsfrist in Tagen aus CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS.
        Ungueltige Werte (leer, Text, kleiner 1) fallen auf 14 zurueck, Werte ueber 365 werden
        auf 365 gekuerzt (gleiches Maximum wie im Manifest).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()

    $parsed = 0.0
    $ok = [double]::TryParse("$($env:CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS)".Trim(),
        [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)
    if ($ok -and $parsed -ge 1) { return [int][math]::Min([math]::Floor($parsed), 365) }
    14
}

function Initialize-LogFile {
    <#
    .SYNOPSIS
        Ermittelt den Log-Pfad und erstellt das Verzeichnis bei Bedarf.
    .OUTPUTS
        System.String — Pfad zur heutigen .jsonl Log-Datei, oder $null wenn kein Protokollordner
        existiert (CLAUDE_PLUGIN_DATA fehlt) oder nicht angelegt werden kann.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $logDir = Get-HookLogDir
    if (-not $logDir) { return $null }
    try {
        if (-not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        Join-Path $logDir "$(Get-Date -Format 'yyyy-MM-dd').jsonl"
    } catch { $null }
}

function Write-GuardEvent {
    <#
    .SYNOPSIS
        Notiert ein Guard-Ereignis (Block oder Bypass) — immer, unabhaengig von tool_logging.
    .DESCRIPTION
        Schreibt nur Zeit, Sitzung, Ereignis, Werkzeug und Mustername. Nie Befehlstext,
        Dateipfade oder Dateiinhalt. Ohne CLAUDE_PLUGIN_DATA wird nichts geschrieben.
        Ein Schreibfehler wird verschluckt: er darf weder einen Aufruf blockieren noch eine
        Block-Entscheidung verhindern.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EventName,
        [Parameter(Mandatory)][AllowNull()][hashtable]$HookData,
        [string]$PatternName
    )

    try {
        $logFile = Initialize-LogFile
        if (-not $logFile) { return }
        $entry = [ordered]@{
            timestamp  = (Get-Date -Format 'o')
            session_id = if ($HookData -and $HookData.ContainsKey('session_id')) { $HookData['session_id'] } else { $null }
            event      = $EventName
            tool_name  = if ($HookData -and $HookData.ContainsKey('tool_name')) { $HookData['tool_name'] } else { $null }
        }
        if ($PatternName) { $entry['pattern_name'] = $PatternName }
        Write-HookLogEntry -LogFile $logFile -Entry $entry
    } catch { $null = $_ }
}

function Remove-ExpiredHookLog {
    <#
    .SYNOPSIS
        Loescht *.jsonl direkt im Protokollordner, die aelter als die Frist sind.
    .DESCRIPTION
        Arbeitet nur im uebergebenen Ordner (nicht rekursiv), nur auf regulaere *.jsonl-Dateien
        (keine Links), nach Alter (LastWriteTime). Die Datei des heutigen Tages wird nie geloescht.
        Ein leerer Pfad loescht nichts.
    .OUTPUTS
        System.Int32 — Anzahl geloeschter Dateien.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([int])]
    param(
        [AllowNull()][AllowEmptyString()][string]$LogDir,
        [Parameter(Mandatory)][ValidateRange(1, 365)][int]$RetentionDays
    )

    if ([string]::IsNullOrWhiteSpace($LogDir)) { return 0 }
    if (-not [System.IO.Path]::IsPathFullyQualified($LogDir)) { return 0 }
    if (-not (Test-Path -LiteralPath $LogDir -PathType Container)) { return 0 }
    # Ist der Logordner selbst ein Link (Symlink/Junction), wuerde das Loeschen woanders landen.
    $dirItem = Get-Item -LiteralPath $LogDir -Force
    if ($dirItem.LinkType -or ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return 0 }
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $todayName = "$(Get-Date -Format 'yyyy-MM-dd').jsonl"
    $removed = 0
    foreach ($file in (Get-ChildItem -LiteralPath $LogDir -Filter '*.jsonl' -File -ErrorAction SilentlyContinue)) {
        if ($file.LinkType) { continue }
        if ($file.Name -eq $todayName) { continue }
        if ($file.LastWriteTime -ge $cutoff) { continue }
        if (-not $PSCmdlet.ShouldProcess($file.FullName, 'Remove')) { continue }
        try { Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop; $removed++ } catch { $null = $_ }
    }
    $removed
}

function New-CorrelationId {
    <#
    .SYNOPSIS
        Erzeugt eine deterministische Korrelations-ID aus session_id, tool_name und tool_input.
        Gleicher Input in gleicher Session ergibt gleiche ID — ermoeglicht pre/post-Zuordnung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][string]$SessionId,
        [AllowNull()][string]$ToolName,
        [AllowNull()][string]$ToolInput
    )

    $payload = "${SessionId}::${ToolName}::${ToolInput}"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    [BitConverter]::ToString($hash, 0, 8).Replace('-', '').ToLower()
}

function Test-IsShellTool {
    <#
    .SYNOPSIS
        Prueft, ob der Werkzeugname ein Shell-Werkzeug ist (Bash oder PowerShell).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$ToolName)

    $ToolName -eq 'Bash' -or $ToolName -eq 'PowerShell'
}

function Get-ShellToolCommand {
    <#
    .SYNOPSIS
        Liest den Befehl aus den Hook-Daten eines Bash- oder PowerShell-Aufrufs (Feld command).
    .DESCRIPTION
        Gibt fuer jedes andere Werkzeug und bei fehlendem Befehl eine leere Zeichenkette zurueck.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][hashtable]$HookData)

    if (-not $HookData -or -not $HookData.ContainsKey('tool_name')) { return '' }
    if (-not (Test-IsShellTool -ToolName "$($HookData['tool_name'])")) { return '' }
    $toolInput = if ($HookData.ContainsKey('tool_input')) { $HookData['tool_input'] } else { $null }
    if ($toolInput -is [System.Collections.IDictionary] -and $toolInput.Contains('command')) { return "$($toolInput['command'])" }
    if ($toolInput -is [string]) { return $toolInput }
    ''
}

function ConvertTo-PathCandidate {
    <#
    .SYNOPSIS
        Vereinheitlicht Variablenschreibweisen in einem Pfadtext: ${HOME} und $($HOME) werden zu $HOME.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $t = [regex]::Replace($Text.Trim(), '\$\{([^}]+)\}', '$$$1')
    [regex]::Replace($t, '\$\(\s*(\$[A-Za-z_][\w:]*)\s*\)', '$1')
}

function Get-PowerShellPathString {
    <#
    .SYNOPSIS
        Liefert die statisch erkennbaren Pfadtexte eines Ausdrucks (Zeichenketten, Variablen, Listen,
        @(...), (...), $(...)). Dynamische Ausdruecke liefern nichts.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowNull()][System.Management.Automation.Language.Ast]$Ast, [int]$Depth = 0)

    if ($null -eq $Ast -or $Depth -gt 8) { return @() }
    $found = [System.Collections.Generic.List[string]]::new()
    $next = $Depth + 1
    switch ($Ast) {
        { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] } { $found.Add((ConvertTo-PathCandidate $_.Value)) }
        { $_ -is [System.Management.Automation.Language.ExpandableStringExpressionAst] } { $found.Add((ConvertTo-PathCandidate $_.Value)) }
        { $_ -is [System.Management.Automation.Language.VariableExpressionAst] } {
            if (-not $_.Splatted) { $found.Add('$' + $_.VariablePath.UserPath) }
        }
        { $_ -is [System.Management.Automation.Language.ArrayLiteralAst] } {
            foreach ($e in $_.Elements) { $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $e -Depth $next)) }
        }
        { $_ -is [System.Management.Automation.Language.ArrayExpressionAst] } {
            foreach ($s in $_.SubExpression.Statements) { $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $s -Depth $next)) }
        }
        { $_ -is [System.Management.Automation.Language.SubExpressionAst] } {
            foreach ($s in $_.SubExpression.Statements) { $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $s -Depth $next)) }
        }
        { $_ -is [System.Management.Automation.Language.ParenExpressionAst] } {
            $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $_.Pipeline -Depth $next))
        }
        { $_ -is [System.Management.Automation.Language.PipelineAst] } {
            if ($_.PipelineElements.Count -eq 1) { $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $_.PipelineElements[0] -Depth $next)) }
        }
        { $_ -is [System.Management.Automation.Language.CommandExpressionAst] } {
            $found.AddRange([string[]]@(Get-PowerShellPathString -Ast $_.Expression -Depth $next))
        }
    }
    $found.ToArray()
}

function Test-RootPathText {
    <#
    .SYNOPSIS
        Prueft, ob ein Pfadtext eine Wurzel ist: /, Laufwerk (C:, C:\, C:/), ~, $HOME, $env:USERPROFILE,
        $env:HOME, $env:SystemDrive, $env:HOMEDRIVE, auch mit Trennern, '.', '*' oder '*.*' am Ende.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    # Jedes Zeichen hat genau eine Alternative: kein exponentielles Backtracking.
    $Path.Trim() -match '^(?:[\\/]|[A-Za-z]:|~|\$home|\$env:home|\$env:userprofile|\$env:systemdrive|\$env:homedrive)(?:[\\/]|\.(?=[\\/]|$))*(?:\*(?:\.\*)?)?$'
}

function Get-PowerShellCommandTarget {
    <#
    .SYNOPSIS
        Wertet die Elemente eines Befehls (AST) aus: Schalter -Recurse/-Force/-WhatIf (auch Abkuerzungen)
        und die Pfadziele (positional, -Path, -LiteralPath, -PSPath).
    .OUTPUTS
        PSCustomObject mit Recurse, Force, WhatIf, Targets, Filtered.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.CommandAst]$Command)

    $valueParams = @('path', 'literalpath', 'filter', 'include', 'exclude', 'credential', 'stream', 'depth', 'attributes')
    $recurse = $false; $force = $false; $whatIf = $false; $filtered = $false
    $targets = [System.Collections.Generic.List[string]]::new()
    $elements = $Command.CommandElements
    for ($j = 1; $j -lt $elements.Count; $j++) {
        $el = $elements[$j]
        if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) {
            $targets.AddRange([string[]]@(Get-PowerShellPathString -Ast $el))
            continue
        }
        $name = $el.ParameterName.ToLowerInvariant()
        $arg = $el.Argument
        $argText = if ($arg) { $arg.Extent.Text.Trim() } else { '' }
        if ('recurse'.StartsWith($name)) { $recurse = -not ($arg -and $argText -match '^(?i:\$false|0)$') }
        elseif ($name.Length -ge 2 -and 'force'.StartsWith($name)) { $force = -not ($arg -and $argText -match '^(?i:\$false|0)$') }
        elseif ('whatif'.StartsWith($name)) { $whatIf = (-not $arg) -or $argText -match '^(?i:\$true|1)$' }
        elseif ($name -eq 'lp' -or $name -eq 'pspath' -or 'path'.StartsWith($name) -or 'literalpath'.StartsWith($name)) {
            if ($arg) { $targets.AddRange([string[]]@(Get-PowerShellPathString -Ast $arg)) }
            elseif ($j + 1 -lt $elements.Count -and $elements[$j + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                $j++
                $targets.AddRange([string[]]@(Get-PowerShellPathString -Ast $elements[$j]))
            }
        } else {
            $isValue = $false
            foreach ($vp in $valueParams) { if ($vp.StartsWith($name)) { $isValue = $true } }
            if (($name.Length -ge 2 -and 'filter'.StartsWith($name)) -or 'include'.StartsWith($name) -or 'exclude'.StartsWith($name)) { $filtered = $true }
            if ($isValue -and -not $arg -and $j + 1 -lt $elements.Count -and $elements[$j + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) { $j++ }
        }
    }
    [pscustomobject]@{ Recurse = $recurse; Force = $force; WhatIf = $whatIf; Targets = $targets.ToArray(); Filtered = $filtered }
}

function Get-NestedPowerShellText {
    <#
    .SYNOPSIS
        Liefert den Skripttext, den pwsh/powershell -Command/-EncodedCommand oder Invoke-Expression/iex
        mit einer konstanten Zeichenkette ausfuehrt, sonst $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.CommandAst]$Command, [Parameter(Mandatory)][bool]$IsInterpreter)

    $elements = $Command.CommandElements
    $constType = [System.Management.Automation.Language.StringConstantExpressionAst]
    $expType = [System.Management.Automation.Language.ExpandableStringExpressionAst]
    $textOf = {
        param($e)
        if ($e -is $constType -or $e -is $expType) { $e.Value } else { $e.Extent.Text }
    }
    if (-not $IsInterpreter) {
        # Invoke-Expression / iex: erstes positionales Element oder -Command
        for ($j = 1; $j -lt $elements.Count; $j++) {
            $el = $elements[$j]
            if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                if ('command'.StartsWith($el.ParameterName.ToLowerInvariant()) -and $el.Argument) { return (& $textOf $el.Argument) }
                continue
            }
            if ($el -is $constType -or $el -is $expType) { return $el.Value }
            return $null
        }
        return $null
    }
    for ($j = 1; $j -lt $elements.Count; $j++) {
        $el = $elements[$j]
        if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
        $name = $el.ParameterName.ToLowerInvariant()
        if ('file'.StartsWith($name)) { return $null }
        $isCommand = $name -eq 'c' -or ($name.Length -ge 3 -and 'command'.StartsWith($name))
        if ($isCommand) {
            $parts = [System.Collections.Generic.List[string]]::new()
            if ($el.Argument) { $parts.Add((& $textOf $el.Argument)) }
            for ($k = $j + 1; $k -lt $elements.Count; $k++) { $parts.Add((& $textOf $elements[$k])) }
            if ($parts.Count -eq 0) { return $null }
            return ($parts -join ' ')
        }
        if ('encodedcommand'.StartsWith($name)) {
            $b64 = if ($el.Argument) { & $textOf $el.Argument } elseif ($j + 1 -lt $elements.Count) { & $textOf $elements[$j + 1] } else { '' }
            try { return [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($b64)) } catch { return $null }
        }
    }
    # Ohne Schalter: erstes positionales Element ist der Befehlstext
    for ($j = 1; $j -lt $elements.Count; $j++) {
        if ($elements[$j] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
            $parts = [System.Collections.Generic.List[string]]::new()
            for ($k = $j; $k -lt $elements.Count; $k++) { $parts.Add((& $textOf $elements[$k])) }
            return ($parts -join ' ')
        }
    }
    $null
}

function Test-PowerShellRootDeleteText {
    <#
    .SYNOPSIS
        Rueckfall fuer nicht parsebare Befehle: textbasierte Pruefung (frueherer Stand), linear im Aufwand.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $cmdletPattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:remove-item|rm|ri|del|rd|rmdir|erase))$'
    $valueParams = @('path', 'literalpath', 'filter', 'include', 'exclude', 'credential', 'stream')

    foreach ($call in ($Command -split '[;|&\r\n]+')) {
        $tokens = @($call -split '\s+' | Where-Object { $_ })
        $i = 0
        while ($i -lt $tokens.Count) {
            if ($tokens[$i].Trim('''"') -notmatch $cmdletPattern) { $i++; continue }

            $recurse = $false; $force = $false; $whatIf = $false
            $targets = [System.Collections.Generic.List[string]]::new()
            $j = $i + 1
            for (; $j -lt $tokens.Count; $j++) {
                $tok = $tokens[$j]
                if ($tok -match '^-(?<name>[A-Za-z]+)(?::(?<val>.*))?$') {
                    $name = $Matches['name'].ToLowerInvariant()
                    $hasVal = $null -ne $Matches['val'] -and $Matches['val'] -ne ''
                    $val = if ($hasVal) { $Matches['val'] } else { '' }
                    $on = -not ($hasVal -and $val -match '^(?i:\$false|false|0)$')
                    if ('recurse'.StartsWith($name)) { $recurse = $on }
                    elseif ($name.Length -ge 2 -and 'force'.StartsWith($name)) { $force = $on }
                    elseif ('whatif'.StartsWith($name)) { $whatIf = $on }
                    elseif ($name -eq 'lp' -or $name -eq 'pspath' -or 'path'.StartsWith($name) -or 'literalpath'.StartsWith($name)) {
                        if ($hasVal) { $targets.Add($val) }
                        elseif ($j + 1 -lt $tokens.Count) { $j++; $targets.Add($tokens[$j]) }
                    } else {
                        $isValueParam = $false
                        foreach ($vp in $valueParams) { if ($vp.StartsWith($name)) { $isValueParam = $true } }
                        if ($isValueParam -and -not $hasVal -and $j + 1 -lt $tokens.Count) { $j++ }
                    }
                } elseif ($tok -notmatch '^-') {
                    $targets.Add($tok)
                }
            }
            # Alle restlichen Tokens des Abschnitts sind verbraucht: jedes Token wird nur einmal gelesen.
            $i = $j

            if (-not $recurse -or -not $force -or $whatIf) { continue }
            foreach ($target in $targets) {
                foreach ($part in ($target -split ',')) {
                    if (Test-RootPathText -Path (ConvertTo-PathCandidate $part.Trim().Trim('''"'))) { return $true }
                }
            }
        }
    }
    $false
}

function Test-PowerShellRootDeleteAst {
    <#
    .SYNOPSIS
        Kern von Test-PowerShellRootDelete: parst den Text (ohne ihn auszufuehren) und wertet alle
        Befehle im AST aus, einschliesslich konstanter Skripttexte von pwsh -Command und Invoke-Expression.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Command, [int]$Depth = 0)

    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    $deletePattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:remove-item|rm|ri|del|rd|rmdir|erase))$'
    $listPattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:get-childitem|gci|ls|dir|get-item|gi))$'
    $interpreterPattern = '(?i)(?:^|[\\/])(?:pwsh|powershell)(?:\.exe)?$'
    $iexPattern = '^(?i:invoke-expression|iex)$'

    $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($cmd in $commands) {
        $name = $cmd.GetCommandName()
        if (-not $name) { continue }

        if ($name -match $deletePattern) {
            $info = Get-PowerShellCommandTarget -Command $cmd
            if (-not $info.Recurse -or -not $info.Force -or $info.WhatIf) { continue }
            foreach ($t in $info.Targets) { if (Test-RootPathText -Path $t) { return $true } }
            if ($info.Targets.Count -gt 0) { continue }

            # Keine eigenen Ziele: direkt vorgeschaltete Stufe liefert die Ziele (ungefilterter Wurzelinhalt).
            $pipeline = $cmd.Parent -as [System.Management.Automation.Language.PipelineAst]
            if (-not $pipeline) { continue }
            $index = -1
            for ($p = 0; $p -lt $pipeline.PipelineElements.Count; $p++) {
                if ([object]::ReferenceEquals($pipeline.PipelineElements[$p], $cmd)) { $index = $p; break }
            }
            if ($index -lt 1) { continue }
            $prev = $pipeline.PipelineElements[$index - 1]
            if ($prev -is [System.Management.Automation.Language.CommandExpressionAst]) {
                foreach ($t in @(Get-PowerShellPathString -Ast $prev.Expression)) { if (Test-RootPathText -Path $t) { return $true } }
            } elseif ($prev -is [System.Management.Automation.Language.CommandAst] -and "$($prev.GetCommandName())" -match $listPattern) {
                $up = Get-PowerShellCommandTarget -Command $prev
                if (-not $up.Filtered) {
                    foreach ($t in $up.Targets) { if (Test-RootPathText -Path $t) { return $true } }
                }
            }
            continue
        }

        if ($Depth -ge 3) { continue }
        $isInterpreter = $name -match $interpreterPattern
        if ($isInterpreter -or $name -match $iexPattern) {
            $nested = Get-NestedPowerShellText -Command $cmd -IsInterpreter $isInterpreter
            if ($nested -and (Test-PowerShellRootDeleteAst -Command $nested -Depth ($Depth + 1))) { return $true }
        }
    }

    # Nicht parsebarer Text (z. B. Bash-Syntax im PowerShell-Werkzeug): nur dann zusaetzlich die Textpruefung.
    if ($parseErrors -and $parseErrors.Count -gt 0) { return (Test-PowerShellRootDeleteText -Command $Command) }
    $false
}

function Test-PowerShellRootDelete {
    <#
    .SYNOPSIS
        Erkennt rekursives, erzwungenes Loeschen eines Wurzelpfads in PowerShell-Syntax.
    .DESCRIPTION
        Eigenstaendig und pro Befehlsabschnitt aufrufbar. Der Text wird mit dem PowerShell-Parser
        ([System.Management.Automation.Language.Parser]::ParseInput) in einen AST zerlegt. ParseInput
        fuehrt nichts aus. Kommentare, Zeilenfortsetzung mit Backtick, Klammern, Bloecke und Zuweisungen
        loest der Parser auf.

        Erkannt werden Remove-Item und die Aliase rm, ri, del, rd, rmdir, erase (auch mit Modulpraefix,
        ohne Beachtung der Schreibweise) mit -Recurse und -Force (auch als eindeutige Abkuerzung, in
        beliebiger Reihenfolge, auch -Recurse:$true) und mindestens einem Wurzelziel: /, Laufwerkswurzel
        (C:, C:\, C:/), ~, $HOME, $env:USERPROFILE, $env:SystemDrive, $env:HOMEDRIVE, jeweils auch mit
        Trenner, '.', '*' oder '*.*' am Ende. Ziele koennen positional oder per -Path/-LiteralPath,
        in Anfuehrungszeichen, als Liste oder @(...) angegeben sein. -WhatIf (echter Parameter, nicht
        -WhatIf:$false) macht den Aufruf harmlos. Unterordner bleiben erlaubt.

        Ohne eigenes Ziel zaehlt die direkt vorgeschaltete Stufe: eine Wurzel-Zeichenkette oder
        Get-ChildItem/Get-Item auf eine Wurzel ohne -Filter/-Include/-Exclude. Zwischen- oder
        Filterstufen (Where-Object usw.) lassen den Aufruf zu.

        Auch konstante Skripttexte von pwsh/powershell -Command/-EncodedCommand und Invoke-Expression/iex
        werden ausgewertet (Tiefe 3). Laesst sich der Text nicht parsen, wird der teilweise AST genutzt
        und zusaetzlich eine Textpruefung als Rueckfall.
    .OUTPUTS
        System.Boolean — $true, wenn der Befehl blockiert werden soll.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    Test-PowerShellRootDeleteAst -Command $Command
}

function Get-SecretPatternMap {
    <#
    .SYNOPSIS
        Liefert die Secret-Muster (Name -> Regex), die fuer alle Werkzeuge gelten.
    .DESCRIPTION
        Einzige Quelle fuer secret-scanner (Blockieren) und Hide-SecretText (Schwaerzen im Protokoll).
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    [ordered]@{
        'GitHub PAT'              = 'ghp_[A-Za-z0-9]{36}'
        'GitHub Fine-grained PAT' = 'github_pat_[A-Za-z0-9_]{82}'
        'AWS Access Key'          = 'AKIA[A-Z0-9]{16}'
        'AWS Secret Key'          = '(?i)aws.{0,20}[''"][0-9a-zA-Z/+]{40}[''"]'
        'OpenAI Key'              = 'sk-[A-Za-z0-9]{48}'
        'Azure Connection String' = '(?i)(AccountKey|SharedAccessKey|Password)=[A-Za-z0-9+/=]{20,}'
        'Private Key'             = '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
        'JWT'                     = 'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}'
    }
}

function Hide-SecretText {
    <#
    .SYNOPSIS
        Ersetzt Secret-Treffer (Get-SecretPatternMap plus lange Hex-Folgen) durch [REDACTED:<Name>].
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    # Schluesselbloecke komplett: von BEGIN bis zur END-Zeile, ohne END bis zum Textende.
    # Funktioniert mit echten Zeilenumbruechen und mit JSON-escaptem \n (Punkt trifft alles).
    $keyBlock = '-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----.*?(?:-----END (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|\z)'
    $Text = [regex]::Replace($Text, $keyBlock, '[REDACTED:Private Key]', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $map = Get-SecretPatternMap
    $map['Generic Hex Token'] = '[a-fA-F0-9]{40,}'
    foreach ($entry in $map.GetEnumerator()) {
        $Text = [regex]::Replace($Text, $entry.Value, "[REDACTED:$($entry.Key)]")
    }
    $Text
}

function ConvertTo-RedactedValue {
    <#
    .SYNOPSIS
        Liefert eine Kopie des Werts, in der alle Zeichenketten (auch verschachtelt in
        Hashtables und Arrays) mit Hide-SecretText geschwaerzt sind. Das Original bleibt unveraendert.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param([AllowNull()]$Value, [int]$Depth = 0)

    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return (Hide-SecretText -Text $Value) }
    if ($Depth -ge 10) { return '[DEPTH]' }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($key in $Value.Keys) { $copy[$key] = ConvertTo-RedactedValue -Value $Value[$key] -Depth ($Depth + 1) }
        return $copy
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        return , @(foreach ($item in $Value) { ConvertTo-RedactedValue -Value $item -Depth ($Depth + 1) })
    }
    $Value
}

function Format-LogText {
    <#
    .SYNOPSIS
        Schwaerzt Secrets in einem Text und kuerzt ihn danach auf MaxLength Zeichen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [int]$MaxLength = 200)

    $clean = Hide-SecretText -Text $Text
    if ($null -ne $clean -and $clean.Length -gt $MaxLength) { return $clean.Substring(0, $MaxLength) + '...' }
    "$clean"
}

function Format-InputPreview {
    <#
    .SYNOPSIS
        Schwaerzt Secrets und kuerzt tool_input auf maximal 200 Zeichen.
    .DESCRIPTION
        Das Ergebnis enthaelt weiterhin Auszuege der Eingabe (Befehle, Pfade). Bekannte
        Secret-Muster werden vor dem Kuerzen ersetzt, damit keine Teilmuster uebrig bleiben.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$HookData,

        [int]$MaxLength = 200
    )

    $raw = if ($HookData.ContainsKey('tool_input')) {
        # Werte vor der JSON-Umwandlung schwaerzen (sonst brechen Muster an maskierten Anfuehrungszeichen)
        $redacted = ConvertTo-RedactedValue -Value $HookData['tool_input']
        ($redacted | ConvertTo-Json -Compress -Depth 3)
    } else { '' }

    Format-LogText -Text $raw -MaxLength $MaxLength
}

function Write-HookLogEntry {
    <#
    .SYNOPSIS
        Schreibt einen Log-Eintrag als kompaktes JSON in die tagesaktuelle Log-Datei.
        Schreibfehler (nach kurzen Wiederholungen) und fehlende Log-Datei werden verschluckt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()][AllowEmptyString()]
        [string]$LogFile,

        [Parameter(Mandatory)]
        [System.Collections.Specialized.OrderedDictionary]$Entry
    )

    # Ohne Log-Datei (kein CLAUDE_PLUGIN_DATA) oder bei Schreibfehler: still nichts tun.
    # Ein Protokollfehler darf weder einen Aufruf blockieren noch eine Block-Entscheidung verhindern.
    if ([string]::IsNullOrWhiteSpace($LogFile)) { return }
    try { $json = $Entry | ConvertTo-Json -Compress } catch { return }
    # Bei Schreibkonflikt (parallele Hooks) zweimal kurz wiederholen, insgesamt max. ca. 90 ms.
    foreach ($delayMs in 0, 30, 60) {
        if ($delayMs -gt 0) { Start-Sleep -Milliseconds $delayMs }
        try {
            Add-Content -LiteralPath $LogFile -Value $json -Encoding utf8 -ErrorAction Stop
            return
        } catch { $null = $_ }
    }
}

function New-SessionSummary {
<#
.SYNOPSIS
    Berechnet Session-Metriken aus JSONL-Logs und schreibt einen session_summary Eintrag.
.DESCRIPTION
    Liest alle .jsonl-Dateien im LogDir und filtert Events der angegebenen Session.
    Berechnet: Dauer, Tool-Call-Anzahl, Error-Rate, Top-5-Tools.
    Erster Aufruf ohne vorhandene Events schreibt keinen Summary.
.PARAMETER SessionId
    ID der abgeschlossenen Session.
.PARAMETER LogDir
    Verzeichnis mit den .jsonl Log-Dateien.
.EXAMPLE
    New-SessionSummary -SessionId 'abc123' -LogDir '/path/to/logs'
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [Parameter(Mandatory)][string]$LogDir
    )

    if (-not (Test-Path $LogDir)) { return }

    # Alle Events der Session aus allen .jsonl-Dateien sammeln
    $allEvents = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($logFile in (Get-ChildItem -Path $LogDir -Filter '*.jsonl' | Sort-Object Name)) {
        foreach ($line in (Get-Content $logFile.FullName -Encoding utf8)) {
            if (-not $line.Trim()) { continue }
            try {
                $entry = $line | ConvertFrom-Json -AsHashtable
                if ($entry.ContainsKey('session_id') -and $entry['session_id'] -eq $SessionId) {
                    $null = $allEvents.Add($entry)
                }
            } catch { continue }
        }
    }

    if ($allEvents.Count -eq 0) { return }

    # Metriken berechnen
    $timestamps   = $allEvents | Where-Object { $_.ContainsKey('timestamp') } | ForEach-Object { [datetime]$_['timestamp'] }
    $startTime    = ($timestamps | Sort-Object)[0].ToString('o')
    $endTime      = ($timestamps | Sort-Object -Descending)[0].ToString('o')
    $duration     = [math]::Round((([datetime]$endTime) - ([datetime]$startTime)).TotalMinutes, 1)

    $toolCalls    = @($allEvents | Where-Object { $_.ContainsKey('event') -and $_['event'] -eq 'pre_tool_use' })
    $totalCalls   = $toolCalls.Count
    $errorCount   = @($allEvents | Where-Object { $_.ContainsKey('event') -and $_['event'] -eq 'post_tool_use_failure' }).Count
    $errorRate    = [math]::Round($errorCount / [math]::Max($totalCalls, 1) * 100, 1)

    $uniqueTools  = @($toolCalls | Where-Object { $_.ContainsKey('tool_name') } | ForEach-Object { $_['tool_name'] } | Sort-Object -Unique)

    $toolCounts   = @{}
    foreach ($tc in $toolCalls) {
        if ($tc.ContainsKey('tool_name')) {
            $name = $tc['tool_name']
            $toolCounts[$name] = ($toolCounts[$name] ?? 0) + 1
        }
    }
    $topTools = $toolCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | ForEach-Object {
        [ordered]@{ tool = $_.Key; count = $_.Value }
    }

    # Summary schreiben
    $currentLogFile = Initialize-LogFile
    Write-HookLogEntry -LogFile $currentLogFile -Entry ([ordered]@{
        timestamp          = (Get-Date -Format 'o')
        event              = 'session_summary'
        session_id         = $SessionId
        start_time         = $startTime
        end_time           = $endTime
        duration_minutes   = $duration
        total_tool_calls   = $totalCalls
        unique_tools       = $uniqueTools
        error_count        = $errorCount
        error_rate_percent = $errorRate
        top_tools          = @($topTools)
    })
}
