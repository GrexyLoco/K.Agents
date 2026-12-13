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

# Zwischenspeicher fuer Get-SecretPatternMap
$script:SecretPatternMap = $null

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

function Find-DestructiveText {
    <#
    .SYNOPSIS
        Textpruefung des destructive-command-guard ueber den ganzen Text: liefert den ersten Musternamen oder ''.
    .DESCRIPTION
        Bisheriger Stand, gilt als Rueckfall fuer nicht zerlegbare Befehle. Mit -WithoutRemove entfallen die vier
        rm-Muster, weil Find-RootDelete (BashCommand.ps1) die Loeschziele genauer prueft.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [switch]$WithoutRemove)

    $patterns = [ordered]@{
        'rm -rf /'         = 'rm\s+-rf\s+/'
        'rm -rf ~'         = 'rm\s+-rf\s+~'
        'rm -rf $HOME'     = 'rm\s+-rf\s+\$HOME'
        'rm -rf *'         = 'rm\s+-rf\s+\*'
        'git push --force' = 'git\s+push\s+(?:--force(?!-with-lease)|-f(?![\w-]))'
        'git reset --hard' = 'git\s+reset\s+--hard'
        'DROP TABLE'       = '(?i)\bDROP\s+TABLE\b'
        'DROP DATABASE'    = '(?i)\bDROP\s+DATABASE\b'
        'TRUNCATE TABLE'   = '(?i)\bTRUNCATE\s+TABLE\b'
        'chmod 777'        = '\bchmod\s+777\b'
        'mkfs'             = '\bmkfs\b'
        'dd if='           = '\bdd\s+if='
        '> /dev/sd'        = '>\s*/dev/[sh]d[a-z]'
    }
    foreach ($entry in $patterns.GetEnumerator()) {
        if ($WithoutRemove -and $entry.Key.StartsWith('rm ')) { continue }
        if ($Text -match $entry.Value) { return $entry.Key }
    }
    ''
}

function Test-DestructiveHint {
    <#
    .SYNOPSIS
        Billige Vorpruefung: kommt ein Wort vor, ohne das kein Muster des destructive-command-guard greifen kann?
        Muss breiter sein als alle Muster. Nur dann laedt der Waechter die Zerlegung (BashCommand.ps1).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    $Command -match '(?i)rm\b|rm["''\\]|drop|truncate|777|mkfs|\bdd\b|/dev/|--force|--hard|push[\s"''\\]+-f'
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

function Test-ValueCommonParameter {
    <#
    .SYNOPSIS
        Prueft, ob ein Parametername (klein geschrieben) ein gemeinsamer Parameter mit Wert ist
        (-ErrorAction/-ea, -WarningAction/-wa, -InformationAction/-infa, -ErrorVariable/-ev ...).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)

    if ($Name -in 'ea', 'wa', 'infa', 'ev', 'wv', 'iv', 'ov', 'ob', 'pv') { return $true }
    if ($Name.Length -lt 2) { return $false }
    foreach ($full in 'erroraction', 'warningaction', 'informationaction', 'progressaction', 'errorvariable',
        'warningvariable', 'informationvariable', 'outvariable', 'outbuffer', 'pipelinevariable') {
        if ($full.StartsWith($Name)) { return $true }
    }
    $false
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
        } elseif (Test-ValueCommonParameter -Name $name) {
            if (-not $arg -and $j + 1 -lt $elements.Count -and $elements[$j + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) { $j++ }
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
    # Ohne -Command: erstes positionales Element (nach Parametern mit Wert) ist der Befehlstext
    $valueSwitches = 'executionpolicy', 'ep', 'workingdirectory', 'wd', 'inputformat', 'outputformat', 'windowstyle', 'settingsfile', 'configurationname', 'custompipename'
    for ($j = 1; $j -lt $elements.Count; $j++) {
        if ($elements[$j] -is [System.Management.Automation.Language.CommandParameterAst]) {
            $pn = $elements[$j].ParameterName.ToLowerInvariant()
            $takesValue = $false
            foreach ($vs in $valueSwitches) { if ($vs -eq $pn -or ($pn.Length -ge 2 -and $vs.StartsWith($pn))) { $takesValue = $true } }
            if ($takesValue -and -not $elements[$j].Argument) { $j++ }
            continue
        }
        if ($true) {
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
        $tokens = @($call -split '[\s,]+' | Where-Object { $_ })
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

function Test-ProducesRootListing {
    <#
    .SYNOPSIS
        Prueft, ob eine Pipeline-Stufe ungefilterten Wurzelinhalt liefert: eine Wurzel-Zeichenkette oder
        Get-ChildItem/Get-Item auf eine Wurzel ohne -Filter/-Include/-Exclude, auch in (...), $(...), @(...).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][System.Management.Automation.Language.Ast]$Ast, [int]$Depth = 0)

    if ($null -eq $Ast -or $Depth -gt 6) { return $false }
    $listPattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:get-childitem|gci|ls|dir|get-item|gi))$'
    if ($Ast -is [System.Management.Automation.Language.CommandAst]) {
        if ("$($Ast.GetCommandName())" -notmatch $listPattern) { return $false }
        $up = Get-PowerShellCommandTarget -Command $Ast
        if ($up.Filtered) { return $false }
        foreach ($t in $up.Targets) { if (Test-RootPathText -Path $t) { return $true } }
        return $false
    }
    if ($Ast -is [System.Management.Automation.Language.PipelineAst]) {
        if ($Ast.PipelineElements.Count -eq 1) { return (Test-ProducesRootListing -Ast $Ast.PipelineElements[0] -Depth ($Depth + 1)) }
        return $false
    }
    if ($Ast -is [System.Management.Automation.Language.CommandExpressionAst]) {
        $e = $Ast.Expression
        if ($e -is [System.Management.Automation.Language.ParenExpressionAst]) {
            return (Test-ProducesRootListing -Ast $e.Pipeline -Depth ($Depth + 1))
        }
        if ($e -is [System.Management.Automation.Language.SubExpressionAst] -or $e -is [System.Management.Automation.Language.ArrayExpressionAst]) {
            foreach ($s in $e.SubExpression.Statements) {
                if (Test-ProducesRootListing -Ast $s -Depth ($Depth + 1)) { return $true }
            }
            return $false
        }
        foreach ($t in @(Get-PowerShellPathString -Ast $e)) { if (Test-RootPathText -Path $t) { return $true } }
    }
    $false
}

function Test-QuotedConstantString {
    <#
    .SYNOPSIS
        Prueft, ob ein Ausdruck eine konstante Zeichenkette in Anfuehrungszeichen ist (ohne eingebettete Ausdruecke).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()]$Ast)

    if ($Ast -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        return ($Ast.StringConstantType -ne [System.Management.Automation.Language.StringConstantType]::BareWord)
    }
    if ($Ast -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        return ($Ast.NestedExpressions.Count -eq 0)
    }
    $false
}

function Test-ExecutesTextName {
    <#
    .SYNOPSIS
        Prueft, ob ein Befehlsname Text ausfuehren kann: iex/Invoke-Expression, Invoke-Command, pwsh/powershell,
        cmd, bash/sh/zsh/wsl, ssh, Start-Process/saps/start, eval, xargs oder eine Skriptdatei (.ps1/.sh/.cmd/.bat).
        Ein leerer Name (dynamischer Aufruf, z. B. & $x oder . $x) zaehlt ebenfalls.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return $true }
    if ($Name -match '(?i)\.(?:ps1|sh|cmd|bat)$') { return $true }
    if ($Name -match '(?i)(?:^|[\\/])(?:pwsh|powershell|cmd|bash|sh|zsh|wsl|ssh)(?:\.exe)?$') { return $true }
    $Name -match '^(?i:(?:Microsoft\.PowerShell\.Utility\\)?(?:invoke-expression|iex)|(?:Microsoft\.PowerShell\.Core\\)?(?:invoke-command|icm)|start-process|saps|start|eval|xargs)$'
}

function Get-OptionName {
    <#
    .SYNOPSIS
        Liefert den kleingeschriebenen Optionsnamen eines Befehlselements (-b, --body) oder $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param($Element)

    if ($Element -is [System.Management.Automation.Language.CommandParameterAst]) { return $Element.ParameterName.ToLowerInvariant() }
    if ($Element -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
        $Element.StringConstantType -eq [System.Management.Automation.Language.StringConstantType]::BareWord -and
        $Element.Value -match '^--?([A-Za-z][\w-]*)$') { return $Matches[1].ToLowerInvariant() }
    $null
}

function Test-JoinPathBelowRoot {
    <#
    .SYNOPSIS
        Prueft, ob ein Ausdruck (Join-Path <Basis> <Unterpfad>) mit konstantem Unterpfad ist, der sicher unter
        der Basis liegt. Leer, '.', '*', '..' oder ein dynamischer Unterpfad liefern $false.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][System.Management.Automation.Language.Ast]$Ast)

    if ($Ast -isnot [System.Management.Automation.Language.ParenExpressionAst]) { return $false }
    $pipeline = $Ast.Pipeline -as [System.Management.Automation.Language.PipelineAst]
    if (-not $pipeline -or $pipeline.PipelineElements.Count -ne 1) { return $false }
    $call = $pipeline.PipelineElements[0] -as [System.Management.Automation.Language.CommandAst]
    if (-not $call -or $call.GetCommandName() -ine 'Join-Path') { return $false }

    $values = [System.Collections.Generic.List[object]]::new()
    foreach ($el in ($call.CommandElements | Select-Object -Skip 1)) {
        if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
            # Nur die uebliche Reihenfolge -Path, -ChildPath auswerten
            $expected = if ($values.Count -eq 0) { 'Path' } else { 'ChildPath' }
            if ($el.Argument -or $el.ParameterName -ine $expected) { return $false }
            continue
        }
        $values.Add($el)
    }
    if ($values.Count -lt 2) { return $false }
    if ($values[0] -isnot [System.Management.Automation.Language.VariableExpressionAst] -and
        $values[0] -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { return $false }
    for ($i = 1; $i -lt $values.Count; $i++) {
        if ($values[$i] -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { return $false }
        $parts = @($values[$i].Value -split '[\\/]' | Where-Object { $_ -and $_ -ne '.' })
        if ($parts -contains '..') { return $false }
        if ($i -eq 1 -and ($parts.Count -eq 0 -or $parts[0] -notmatch '\w')) { return $false }
    }
    $true
}

function Hide-PowerShellDataText {
    <#
    .SYNOPSIS
        Ersetzt nachweislich reine Daten im Befehlstext durch Leerzeichen, damit die Textpruefung sie nicht sieht.
    .DESCRIPTION
        Immer ausgeblendet: Kommentare, ein Ziel eines Loeschbefehls in Anfuehrungszeichen mit Leerraum,
        das keine Wurzel ist, und ein Ziel (Join-Path <Basis> 'x') mit festem Unterpfad.
        Nur ausgeblendet, wenn der ganze Befehl nichts enthaelt, das Text ausfuehren kann (iex, pwsh, cmd,
        bash/sh, ssh, Start-Process, Invoke-Command, [scriptblock]::Create, eval, xargs, & $x, Skriptdateien):
        konstante Zeichenketten als Argumente von Write-Output/echo/Write-Host/Write-Information/Select-String/rg/grep,
        git commit (auch git -C pfad commit), die Werte von --body/-b, --title/-t, --notes/-n, --message/-m bei gh
        und konstante Zeichenketten, die nur einer Variable zugewiesen werden.
        Ob etwas Text ausfuehrt, wird an den Befehlsnamen im AST und per Textsuche ausserhalb der Datenzeichenketten erkannt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast,
        [AllowNull()]$Tokens
    )

    $always = [System.Collections.Generic.List[int[]]]::new()
    $data = [System.Collections.Generic.List[int[]]]::new()
    foreach ($tok in @($Tokens)) {
        if ($tok -and $tok.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment) {
            $always.Add(@($tok.Extent.StartOffset, $tok.Extent.EndOffset))
        }
    }
    $dataPattern = '^(?i:write-output|echo|write-host|write-information|select-string|rg|grep)$'
    $deletePattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:remove-item|rm|ri|del|rd|rmdir|erase))$'
    $executes = $false
    foreach ($cmd in $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $cmd.GetCommandName()
        if (Test-ExecutesTextName -Name $name) { $executes = $true; continue }
        $elements = $cmd.CommandElements
        $isDelete = $name -match $deletePattern
        $isData = $name -match $dataPattern
        $isGh = $name -ieq 'gh'
        $isGit = $false
        if ($name -ieq 'git') {
            # Unterbefehl ermitteln: Optionen ueberspringen, -C/-c nehmen einen Wert
            for ($j = 1; $j -lt $elements.Count; $j++) {
                $opt = Get-OptionName -Element $elements[$j]
                if ($null -ne $opt) { if ($opt -eq 'c') { $j++ }; continue }
                $isGit = ($elements[$j] -is [System.Management.Automation.Language.StringConstantExpressionAst]) -and $elements[$j].Value -ieq 'commit'
                break
            }
        }
        if (-not $isDelete -and -not $isData -and -not $isGh -and -not $isGit) { continue }
        for ($j = 1; $j -lt $elements.Count; $j++) {
            $el = $elements[$j]
            if ($isGh) {
                # nur die Werte von --body/-b, --title/-t, --notes/-n, --message/-m
                $opt = Get-OptionName -Element $el
                if ($opt -in 'body', 'b', 'title', 't', 'notes', 'n', 'message', 'm' -and $j + 1 -lt $elements.Count -and
                    (Test-QuotedConstantString -Ast $elements[$j + 1])) {
                    $data.Add(@($elements[$j + 1].Extent.StartOffset, $elements[$j + 1].Extent.EndOffset))
                }
                continue
            }
            if ($isDelete -and (Test-JoinPathBelowRoot -Ast $el)) {
                $always.Add(@($el.Extent.StartOffset, $el.Extent.EndOffset))
                continue
            }
            if (-not (Test-QuotedConstantString -Ast $el)) { continue }
            if ($isDelete) {
                if ($el.Value -match '\s' -and -not (Test-RootPathText -Path (ConvertTo-PathCandidate $el.Value))) {
                    $always.Add(@($el.Extent.StartOffset, $el.Extent.EndOffset))
                }
            } else {
                $data.Add(@($el.Extent.StartOffset, $el.Extent.EndOffset))
            }
        }
    }
    foreach ($assign in $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        $right = $assign.Right
        if ($right -is [System.Management.Automation.Language.CommandExpressionAst] -and (Test-QuotedConstantString -Ast $right.Expression)) {
            $data.Add(@($right.Expression.Extent.StartOffset, $right.Expression.Extent.EndOffset))
        }
    }

    $blank = {
        param([string]$Text, $RangeLists)
        $chars = $Text.ToCharArray()
        foreach ($list in $RangeLists) {
            foreach ($r in $list) {
                $end = [math]::Min($r[1], $chars.Length)
                for ($k = [math]::Max($r[0], 0); $k -lt $end; $k++) {
                    if ($chars[$k] -ne "`r" -and $chars[$k] -ne "`n") { $chars[$k] = ' ' }
                }
            }
        }
        [string]::new($chars)
    }

    if (-not $executes) {
        # Textsuche ausserhalb der Datenzeichenketten und Kommentare
        $probe = & $blank $Command @($always, $data)
        $executes = $probe -match '(?i)\b(?:iex|invoke-expression|invoke-command|icm|pwsh|powershell|cmd|bash|sh|zsh|wsl|ssh|start-process|saps|eval|xargs)\b|\[(?:System\.Management\.Automation\.)?scriptblock\]::create|\.(?:ps1|sh|cmd|bat)\b'
    }
    if ($executes) { $data.Clear() }
    if ($always.Count -eq 0 -and $data.Count -eq 0) { return $Command }
    & $blank $Command @($always, $data)
}

function Test-PowerShellRootDeleteAst {
    <#
    .SYNOPSIS
        Kern von Test-PowerShellRootDelete. Der AST-Teil (Parser.ParseInput, fuehrt nichts aus) FUEGT nur
        Blocks hinzu. Findet er nichts, laeuft die Textpruefung ueber den ganzen Befehl, nachdem nur
        nachweislich reine Daten ausgeblendet wurden. Ein Fehler oder ein fehlender AST faellt auf die
        Textpruefung des unveraenderten Textes zurueck.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Command, [int]$Depth = 0)

    # Sehr tief verschachtelter Text wird nicht geparst (Schutz vor Stapelueberlauf im Parser).
    $maxNesting = 0; $nesting = 0
    foreach ($ch in $Command.ToCharArray()) {
        if ($ch -eq '(' -or $ch -eq '{' -or $ch -eq '[') { $nesting++; if ($nesting -gt $maxNesting) { $maxNesting = $nesting } }
        elseif ($ch -eq ')' -or $ch -eq '}' -or $ch -eq ']') { if ($nesting -gt 0) { $nesting-- } }
    }

    $ast = $null; $tokens = $null; $parseErrors = $null
    if ($maxNesting -le 150) {
        try { $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors) } catch { $ast = $null }
    }
    if ($null -eq $ast) { return (Test-PowerShellRootDeleteText -Command $Command) }

    $text = $Command
    try {
        $deletePattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:remove-item|rm|ri|del|rd|rmdir|erase))$'
        $interpreterPattern = '(?i)(?:^|[\\/])(?:pwsh|powershell)(?:\.exe)?$'
        $iexPattern = '^(?i:(?:Microsoft\.PowerShell\.Utility\\)?(?:invoke-expression|iex))$'

        # Position jedes Befehls in seiner Pipeline einmal berechnen (linear).
        $pipeIndex = [System.Collections.Generic.Dictionary[System.Management.Automation.Language.Ast, int]]::new()
        foreach ($pipe in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.PipelineAst] }, $true)) {
            for ($p = 0; $p -lt $pipe.PipelineElements.Count; $p++) { $pipeIndex[$pipe.PipelineElements[$p]] = $p }
        }

        foreach ($cmd in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $name = $cmd.GetCommandName()
            if (-not $name) { continue }
            $pipeline = $cmd.Parent -as [System.Management.Automation.Language.PipelineAst]
            $index = 0
            if ($pipeline -and $pipeIndex.ContainsKey($cmd)) { $index = $pipeIndex[$cmd] }

            if ($name -match $deletePattern) {
                $info = Get-PowerShellCommandTarget -Command $cmd
                if (-not $info.Recurse -or -not $info.Force -or $info.WhatIf) { continue }
                foreach ($t in $info.Targets) { if (Test-RootPathText -Path $t) { return $true } }
                if ($info.Targets.Count -gt 0) { continue }
                # Keine eigenen Ziele: die direkt vorgeschaltete Stufe liefert sie (ungefilterter Wurzelinhalt).
                if ($pipeline -and $index -ge 1 -and (Test-ProducesRootListing -Ast $pipeline.PipelineElements[$index - 1])) { return $true }
                continue
            }

            if ($Depth -ge 3) { continue }
            $isInterpreter = $name -match $interpreterPattern
            if ($isInterpreter -or $name -match $iexPattern) {
                $nested = Get-NestedPowerShellText -Command $cmd -IsInterpreter $isInterpreter
                if (-not $nested -and -not $isInterpreter -and $pipeline -and $index -ge 1) {
                    $prev = $pipeline.PipelineElements[$index - 1]
                    if ($prev -is [System.Management.Automation.Language.CommandExpressionAst] -and
                        $prev.Expression -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                        $nested = $prev.Expression.Value
                    }
                }
                if ($nested -and (Test-PowerShellRootDeleteAst -Command $nested -Depth ($Depth + 1))) { return $true }
            }
        }
        $text = Hide-PowerShellDataText -Command $Command -Ast $ast -Tokens $tokens
        if ($parseErrors.Count -eq 0) {
            # Die Klammern eines Anweisungsblocks (try, finally, if, else ...) beenden einen Befehl wie ein
            # Semikolon: ein Pfad im finally-Block gehoert nicht zum Loeschbefehl im try-Block.
            $chars = $text.ToCharArray()
            foreach ($block in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StatementBlockAst] }, $true)) {
                foreach ($edge in $block.Extent.StartOffset, ($block.Extent.EndOffset - 1)) {
                    if ($edge -ge 0 -and $chars[$edge] -in '{', '}') { $chars[$edge] = ';' }
                }
            }
            $text = [string]::new($chars)
        }
    } catch {
        $text = $Command
    }

    # Rueckfall und Absicherung: die Textpruefung des bisherigen Stands, jetzt ohne nachweisliche Daten.
    Test-PowerShellRootDeleteText -Command $text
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

function Get-HexTokenPattern {
    <#
    .SYNOPSIS
        Liefert das Muster fuer lange Hexfolgen (#278).
    .DESCRIPTION
        Hexfolgen ab 40 Zeichen gelten als Geheimnis. Genau 40 oder 64 Zeichen hat auch eine Commit-Nummer oder
        eine SHA-256-Pruefsumme. Diese beiden Laengen zaehlen nur, wenn direkt davor einer dieser Bezuege steht:
        - Zuweisung: token=, API_KEY=", $env:X_TOKEN = ', "token":", ?access_token=, X-Api-Key: , Authorization: Bearer
        - Option: --token x, -Token x, '--token', 'x'
        - Wort als Option: password x, setx GITHUB_TOKEN x (nicht in git log, grep, diff ...: dort ist es ein Suchwort)
        - Anmeldung: https://user:x@host, curl -u user:x, bekannte Token-Vorsilben (DigitalOcean, SonarQube)
        Woerter wie monkey, keyboard, author oder tokenizer sind keine Schluesselwoerter. key zaehlt immer, auch in
        cache-key: der Name verraet nicht sicher, dass der Wert harmlos ist.
        Alle Wiederholungen vor der Hexfolge sind begrenzt, damit die Laufzeit linear bleibt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $hex = '[a-f0-9]'
    $keyword = '(?:token(?!i[sz])|secret(?!ar)|passw(?:or)?d|passphrase|pwd|credential|bearer|auth(?!or(?!i[sz]))|' +
        '(?<!mon|tur|don|hoc|joc|whis)key(?!board|word|note|stroke|frame|pad)|(?<![a-z])(?:pass|pat|creds?)(?![a-z]))'
    # Anfuehrungszeichen (auch maskiert), Klammern und Leerraum zwischen Bezug und Wert
    $open = '[\\"''`$@(\[{<+\s]{0,40}'
    $separator = '(?:[\\"''`]{1,3}\s{0,3},|[\\"''`]{0,3}\s)' + $open

    $assignment = "$keyword[\w.-]{0,60}[\\""'``\]}\s]{0,40}(?:[:+?!]?={1,3}>?|:[-+?]?|>|-[ic]?(?:eq|ne)\s)$open" +
        "(?:(?:basic|digest|api-?key|key|token|bearer)\s{1,8}[\\""'``]{0,3})?"
    # git push --force-with-lease=fix/auth:<sha> nennt einen Branch, kein Geheimnis
    $assignment = "(?<!--force-with-lease=\S{0,100})$assignment"
    $option = "(?<![\w./\\-])--?[\w.-]{0,60}$keyword[\w.-]{0,60}$separator"
    $word = '(?<!\bgit\s(?:[^|;&\r\n]{0,60}\s)?(?:grep|log|diff|show|blame|branch|checkout|switch|merge-base|rev-list)\s[^|;&\r\n]{0,80})' +
        "(?<![\w./\\`$-])[\w.]{0,60}(?:token|secret|passw(?:or)?d|pwd|bearer|credential|_key)s?\d{0,3}$separator"
    $curlUser = '(?<![\w-])-(?:[a-z]{0,5}u|-user)[\s="'']{0,5}'
    $prefix = '(?<![a-z0-9])(?:do[opr]_v1_|sq[apu]_)'

    # Zuerst nur die billige Frage, ob hier 40 Hexzeichen stehen, dann der Bezug
    "(?<!$hex)(?=$hex{40})(?:" +
        "(?!(?:$hex{40}|$hex{64})(?!$hex))" +
        "|(?<=(?:$assignment|$option|$word)(?:0x)?)" +
        "|(?<=$prefix|$curlUser[^\s""':]{1,80}:)" +
        "|(?<=$curlUser)(?=$hex{40,64}:)" +
        "|(?<=://(?:[^\s/@:]{0,80}:)?)(?=$hex{40,64}(?::[^\s/@]{0,80})?@)" +
    ")$hex{40,}"
}

function Get-SecretPatternMap {
    <#
    .SYNOPSIS
        Liefert die Secret-Muster (Name -> Regex). Wird je Prozess nur einmal gebaut.
    .DESCRIPTION
        Einzige Quelle fuer secret-scanner (Blockieren) und Hide-SecretText (Schwaerzen im Protokoll).
        'Generic Hex Token' wendet der Scanner nur auf Shell-Werkzeuge an, die Schwaerzung immer.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    if ($script:SecretPatternMap) { return $script:SecretPatternMap }
    $patterns = [ordered]@{
        'GitHub PAT'              = 'ghp_[A-Za-z0-9]{36}'
        'GitHub Fine-grained PAT' = 'github_pat_[A-Za-z0-9_]{82}'
        'AWS Access Key'          = 'AKIA[A-Z0-9]{16}'
        'AWS Secret Key'          = 'aws.{0,20}[''"][0-9a-zA-Z/+]{40}\\{0,3}[''"]'
        'OpenAI Key'              = 'sk-[A-Za-z0-9]{48}'
        'Azure Connection String' = '(AccountKey|SharedAccessKey|Password)=[A-Za-z0-9+/=]{20,}'
        'Private Key'             = '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
        # Nur beim ersten eyJ einer Zeichenfolge ansetzen: passt ein spaeteres, dann auch das erste. Sonst quadratisch.
        'JWT'                     = '(?<!eyJ[A-Za-z0-9_-]*?)eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}'
        'Generic Hex Token'       = Get-HexTokenPattern
    }
    # Gross-/Kleinschreibung egal, wie bisher beim Operator -match des Scanners
    $options = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'
    $script:SecretPatternMap = [ordered]@{}
    foreach ($entry in $patterns.GetEnumerator()) { $script:SecretPatternMap[$entry.Key] = [regex]::new($entry.Value, $options) }
    $script:SecretPatternMap
}

function Get-ToolInputText {
    <#
    .SYNOPSIS
        Liefert alle Zeichenketten eines tool_input vor der JSON-Umwandlung, auch verschachtelt.
    .DESCRIPTION
        Ein Wert in einem Objekt kommt zusammen mit seinem Namen als "name":"wert", unmaskiert. So wird beides nur
        einmal geprueft, und ein Name wie token zaehlt als Bezug. Ohne Rekursion, daher ohne Tiefengrenze.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()]$Value)

    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push($Value)
    while ($pending.Count -gt 0) {
        $current = $pending.Pop()
        if ($current -is [string]) { $current; continue }
        if ($current -is [System.Collections.IDictionary]) {
            foreach ($entry in $current.GetEnumerator()) {
                if ($entry.Value -is [string]) { "`"$($entry.Key)`":`"$($entry.Value)`"" }
                else { "`"$($entry.Key)`""; $pending.Push($entry.Value) }
            }
        } elseif ($current -is [System.Collections.IEnumerable]) {
            foreach ($item in $current) { $pending.Push($item) }
        }
    }
}

function Find-SecretPattern {
    <#
    .SYNOPSIS
        Sucht Secret-Muster in einem tool_input und liefert den ersten Musternamen oder ''. Nie den Treffer selbst.
    .DESCRIPTION
        Geprueft werden die Zeichenketten vor der JSON-Umwandlung (dort brechen Muster an maskierten
        Anfuehrungszeichen) und zusaetzlich der JSON-Text: er verbindet benachbarte Eintraege und enthaelt Zahlen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$ToolName, [AllowNull()]$ToolInput)

    $json = ConvertTo-Json -InputObject $ToolInput -Compress -Depth 100 -WarningAction SilentlyContinue
    $texts = @(Get-ToolInputText -Value $ToolInput)
    $isShell = Test-IsShellTool -ToolName $ToolName
    foreach ($entry in (Get-SecretPatternMap).GetEnumerator()) {
        $regex = $entry.Value
        if ($entry.Key -eq 'Generic Hex Token') {
            if (-not $isShell) { continue }
            # \f, \b und \u001b enden auf Hexzeichen und wuerden eine Commit-Nummer verlaengern
            $json = $json -replace '\\(?:u[0-9a-fA-F]{4}|.)', ' '
        }
        # Operator statt Methode: Methodenargumente gehen unter Windows an AMSI, das ist bei grossen Texten teuer
        foreach ($text in $texts) { if ($text -match $regex) { return $entry.Key } }
        if ($json -match $regex) { return $entry.Key }
    }
    ''
}

function Hide-SecretText {
    <#
    .SYNOPSIS
        Ersetzt Secret-Treffer (Get-SecretPatternMap) durch [REDACTED:<Name>].
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    # Schluesselbloecke komplett: von BEGIN bis zur END-Zeile, ohne END bis zum Textende.
    # Funktioniert mit echten Zeilenumbruechen und mit JSON-escaptem \n (Punkt trifft alles).
    $keyBlock = '-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----.*?(?:-----END (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|\z)'
    $Text = [regex]::Replace($Text, $keyBlock, '[REDACTED:Private Key]', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    foreach ($entry in (Get-SecretPatternMap).GetEnumerator()) {
        $Text = $entry.Value.Replace($Text, "[REDACTED:$($entry.Key)]")
    }
    $Text
}

function ConvertTo-RedactedValue {
    <#
    .SYNOPSIS
        Liefert eine Kopie des Werts, in der alle Zeichenketten (auch verschachtelt in
        Hashtables und Arrays, samt Schluesselnamen) mit Hide-SecretText geschwaerzt sind. Das Original bleibt unveraendert.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param([AllowNull()]$Value, [int]$Depth = 0)

    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return (Hide-SecretText -Text $Value) }
    if ($Depth -ge 10) { return '[DEPTH]' }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        # GetEnumerator statt Keys: ein Eintrag namens Keys verdeckt die Eigenschaft
        foreach ($entry in $Value.GetEnumerator()) {
            $name = Hide-SecretText -Text "$($entry.Key)"
            # Zwei geschwaerzte Namen koennen gleich sein
            $unique = $name
            for ($n = 2; $copy.Contains($unique); $n++) { $unique = "$name#$n" }
            $copy[$unique] = ConvertTo-RedactedValue -Value $entry.Value -Depth ($Depth + 1)
        }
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
