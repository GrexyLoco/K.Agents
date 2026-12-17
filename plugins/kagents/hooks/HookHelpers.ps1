#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    Gemeinsame Hilfsfunktionen fuer K.Agents Claude Code Hooks.

.DESCRIPTION
    Wird per dot-sourcing in pre_tool_use, den einzelnen Waechtern und den Protokoll-Hooks eingebunden.
    Stellt Funktionen bereit fuer stdin-Lesen, Antwort, Log-Initialisierung, Korrelations-IDs,
    Input-Vorschau und die gemeinsamen Pruefungen.
#>

# Zwischenspeicher fuer Get-SecretPatternMap und Get-HexPattern
$script:SecretPatternMap = $null
$script:HexPattern = $null
# Schon geladene Dateien der Zerlegung (Import-HookLibrary)
$script:LoadedLibrary = [System.Collections.Generic.HashSet[string]]::new()
# Dateien der Zerlegung, die sich nicht laden liessen: Name und Grund
$script:FailedLibrary = [ordered]@{}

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

function Write-BlockAnswer {
    <#
    .SYNOPSIS
        Schreibt die Begruendung eines Waechters als Block-Antwort im Hooks-Protokoll auf stdout.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(ValueFromPipeline)][AllowNull()][AllowEmptyString()][string]$Reason)

    process { if ($Reason) { ConvertTo-Json ([ordered]@{ decision = 'block'; reason = $Reason }) -Compress } }
}

function Import-HookLibrary {
    <#
    .SYNOPSIS
        Laedt Dateien der Zerlegung (BashCommand.ps1, ExecutedCommand.ps1, DestructiveCommand.ps1) hoechstens einmal je Prozess.
    .DESCRIPTION
        Dot-Sourcing in einer Funktion legt Funktionen nur fuer deren Dauer an. Damit der naechste Waechter sie nicht neu
        laden muss, kommen sie hier in den Gueltigkeitsbereich des Skripts. Wirft, wenn eine Datei fehlt, defekt oder leer
        ist, und merkt sie sich in $FailedLibrary fuer die Begruendung (#308).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$LibraryName)

    # Die Dateien laufen in diesem Gueltigkeitsbereich: eigene Namen, sonst erbt ein foreach ($name ...) darin den Typ string[]
    foreach ($libraryFile in $LibraryName) {
        if ($script:LoadedLibrary.Contains($libraryFile)) { continue }
        $libraryFunctionCount = 0
        try {
            . (Join-Path $PSScriptRoot $libraryFile)
            foreach ($libraryFunction in (Get-ChildItem Function:)) {
                if ($libraryFunction.ScriptBlock.File -and [System.IO.Path]::GetFileName($libraryFunction.ScriptBlock.File) -eq $libraryFile) {
                    Set-Item -LiteralPath "Function:script:$($libraryFunction.Name)" -Value $libraryFunction.ScriptBlock
                    $libraryFunctionCount++
                }
            }
            if ($libraryFunctionCount -eq 0) { throw [System.InvalidOperationException]::new('keine Funktionen') }
        } catch {
            $script:FailedLibrary[$libraryFile] = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot $libraryFile)) { "defekt, $($_.Exception.GetType().Name)" } else { 'fehlt' }
            throw
        }
        $null = $script:LoadedLibrary.Add($libraryFile)
    }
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
        'git push --force' = 'git\s+push\s+(?:--force(?!-with-lease|-if-includes)|-f(?![\w-]))'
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
        Muss breiter sein als alle Muster. Nur dann laedt der Waechter die Zerlegung (Get-DestructivePattern).
    .PARAMETER PowerShell
        Auch die Namen von Remove-Item und jeder verschachtelte Aufruf zaehlen. Get-DestructivePattern prueft sie dort
        genauer (Test-PowerShellRootDelete).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command, [switch]$PowerShell)

    if ($Command -match '(?i)rm\b|rm["''\\]|drop|truncate|777|rwx|rxw|wrx|wxr|xrw|xwr|mkfs|\bdd\b|/dev/|--force|--ha|push[\s"''\\]+-f|-delete\b|format-volume') { return $true }
    # git nimmt auch Abkuerzungen langer Optionen: push --forc, reset --h, clean --no-dry-run (#315)
    if ($Command -match '--(?:forc?|h)(?![\w-])' -and $Command -match '\bgit\b') { return $true }
    # Ein Schalter -f oder ein + vor dem Branch irgendwo hinter push
    if ($Command -match '\bpush\b' -and $Command -cmatch '\s["''\\]*(?:-[a-zA-Z]*f|\+["''\w$])') { return $true }
    if ($Command -match '\bgit\b' -and $Command -match '\bclean\b') { return $true }
    if ($PowerShell -and $Command -match 'pwsh|powershell|\biex\b|invoke-expression') { return $true }
    # Remove-Item in pwsh -c "..." (im PowerShell-Werkzeug prueft es Test-PowerShellRootDelete auch ohne Hinweis)
    ($PowerShell -or $Command -match 'pwsh|powershell') -and $Command -match '\b(?:remove-item|ri|del|rd|rmdir|erase)\b|directory\]::delete'
}

function Test-ConstantHint {
    <#
    .SYNOPSIS
        Billige Vorpruefung: koennte ein PowerShell-Befehl einen geprueften Befehl aus Variablen zusammensetzen (#315)?
        Nur dann laedt der Waechter Find-ConstantCommand.
    .DESCRIPTION
        Der riskante Teil muss irgendwo im Text stehen, auch als Wert: -r oder Recurse beim Loeschen, -f, --hard, +branch bei
        git. git push origin $b und Remove-Item $f kosten so nichts.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    if ($Command -notmatch '\$|@\w' -or $Command -notmatch '=|\||\bin\b') { return $false }
    if ($Command -match '\bchmod\b|directory\]::delete|(?<!\w)-delete\b') { return $true }
    if ($Command -match '\b(?:remove-item|rm|ri|del|rd|rmdir|erase)\b' -and $Command -match '-r|\brecurse\b') { return $true }
    $Command -match '\bgit\b' -and $Command -match '\b(?:push|reset|clean)\b' -and
        $Command -cmatch '[\s"''`,(]["''\\]*(?:-[a-zA-Z]*f|--(?:forc?|force|h(?:a|ar|ard)?)(?![\w-])|\+["''\w$])'
}

function Get-DestructivePattern {
    <#
    .SYNOPSIS
        Entscheidung des destructive-command-guard: liefert den Musternamen, wenn der Befehl blockiert werden soll, sonst ''.
    .DESCRIPTION
        Die Zerlegung wird nur bei einem Hinweis geladen. Laesst sie sich nicht laden oder scheitert sie, blockiert
        jeder Befehl mit einem Hinweis. Befehle ohne Hinweis (ls -la) laufen auch dann.
        Im PowerShell-Werkzeug kommt danach derselbe Befehl mit eingesetzten festen Werten seiner Variablen dran (#315). Das
        fuegt nur Blockaden hinzu.
    .PARAMETER Expanded
        Die Werte sind schon eingesetzt. Die Vorpruefung hat der urspruengliche Befehl bestanden.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell, [switch]$Expanded)

    $rootDelete = $false
    if ($PowerShell) { $rootDelete = try { Test-PowerShellRootDelete -Command $Command } catch { Test-PowerShellRootDeleteText -Command $Command } }
    $hasHint = $Expanded -or $rootDelete -or (Test-DestructiveHint -Command $Command)
    $hasConstant = $PowerShell -and -not $Expanded -and (Test-ConstantHint -Command $Command)
    $constants = @{ Work = 0 }
    if (-not $hasHint -and -not $hasConstant) { return '' }
    try {
        $name = ''
        if ($hasHint) {
            Import-HookLibrary -LibraryName 'BashCommand.ps1', 'ExecutedCommand.ps1', 'DestructiveCommand.ps1'
            $name = Find-DestructiveCommand -Command $Command -PowerShell:$PowerShell -RootDelete:$rootDelete -Expanded:$Expanded -Constants $constants
        }
        if (-not $name -and $hasConstant) {
            Import-HookLibrary -LibraryName 'DestructiveCommand.ps1'
            $name = Find-ConstantCommand -Command $Command -State $constants
        }
        "$name"
    } catch {
        if ($rootDelete) { return 'Remove-Item -Recurse -Force (Wurzelpfad)' }
        # Ohne Zerlegung ist nicht zu entscheiden, ob das Wort aus der Vorpruefung harmlos ist
        $cause = if ($script:FailedLibrary.Count) { @($script:FailedLibrary.Keys | ForEach-Object { "hooks/$_ $($script:FailedLibrary[$_])" }) -join '; ' } else { $_.Exception.GetType().Name }
        "$(Find-DestructiveText -Text $Command) (riskantes Wort, genaue Pruefung nicht verfuegbar: $cause)".Trim()
    }
}

function Test-ReleaseFlowHint {
    <#
    .SYNOPSIS
        Billige Vorpruefung: kommen die Woerter vor, ohne die der releaseflow-guardrail nichts zu pruefen hat?
        Muss breiter sein als seine Textsuche. Nur dann laedt er die Zerlegung (ExecutedCommand.ps1).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    ($Command -match '\bgh\b' -and $Command -match '\b(?:create|merge)\b') -or ($Command -match '\bgit\b' -and $Command -match '\bpush\b')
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
        @(...), (...), $(...), Join-Path). Dynamische Ausdruecke liefern nichts.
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
        { $_ -is [System.Management.Automation.Language.CommandAst] -and $_.GetCommandName() -ieq 'Join-Path' } {
            $parts = foreach ($el in ($_.CommandElements | Select-Object -Skip 1)) {
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
                # Ein nicht lesbarer Teil wie ([IO.Path]::GetTempPath()) zaehlt als unbekannter Wert
                $part = @(Get-PowerShellPathString -Ast $el -Depth $next)
                if ($part.Count -eq 1) { $part[0] } else { '$()' }
            }
            $found.Add((@($parts) -join '/'))
        }
    }
    $found.ToArray()
}

# Persoenliche Ordner der ersten Ebene im Heimatverzeichnis
$script:PersonalFolderPattern = '^(?:documents|desktop|downloads|pictures|music|videos|onedrive.*|appdata|library|source|repos|projects|' +
    '\.(?:ssh|gnupg|aws|azure|kube|config|claude|local))$'

function Get-RootDeleteTarget {
    <#
    .SYNOPSIS
        Ordnet ein Loeschziel einem Mustername zu, wenn es eine Wurzel oder ein geschuetzter Ordner ist, sonst ''.
        Einzige Stelle mit den geschuetzten Ordnern, fuer Bash und PowerShell (dort ueber Test-RootPathText).
    .DESCRIPTION
        Blockiert: /, Laufwerkswurzel (/c, /mnt/c, C:/), das Heimatverzeichnis, jeder Ordner der ersten Ebene
        unter / (/etc, /usr, /home, /tmp ...), Benutzerordner (/home/x, /Users/x, /c/Users/x), die persoenlichen
        Ordner darin (Documents, .ssh ..., siehe PersonalFolderPattern, und source/repos), die zweite Ebene der Systemordner
        (/etc/ssh, /usr/lib, /c/Windows/System32) sowie *, ./*, .* und das aktuelle Verzeichnis ($PWD, $(pwd)).
        Alles darunter ist erlaubt, z. B. /c/Temp/x, /tmp/x, ~/.cache/x, *.log. '.', '..' und ein Suchmuster am Ende
        werden aufgeloest. Ein unbekannter Name direkt unter der Wurzel, dem Laufwerk oder dem Heimatverzeichnis
        (/$X, /c/$X, ~/$X) zaehlt als Wurzel, weil er leer sein kann. Ein Ziel, das selbst mit einer fremden Variable
        beginnt ("$DIR"/*), bleibt bewusst erlaubt: das ist taegliches Aufraeumen, und ihr Wert ist hier unbekannt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Target)

    if ($Target -match '^(?:(?:\.|\*\*?|\.\*|\*\.\*)/+)*(?:\*\*?|\.\*|\*\.\*)/*$') { return 'rm -rf *' }

    $path = $Target -replace '^\$\{(\w+)[^}]*\}', '$$$1' -replace '^\$\(\s*pwd\s*\)', '$$PWD'
    if ($path -match '^(?:[A-Za-z]:|[~$])') { $path = $path.Replace('\', '/') }
    $name = 'rm -rf /'
    $kind = 'root'
    $prefix = ''
    $rest = $null
    if ($path -match '^~[\w.-]*(?=/|$)') { $prefix = $Matches[0]; $name = 'rm -rf ~'; $kind = 'home' }
    elseif ($path -match '^\$(?:HOME|USERPROFILE|HOMEPATH)(?=/|$)') { $prefix = $Matches[0]; $name = 'rm -rf $HOME'; $kind = 'home' }
    elseif ($path -match '^\$PWD(?=/|$)') { $prefix = $Matches[0]; $name = 'rm -rf *'; $kind = 'current' }
    elseif ($path -match '^(?:[A-Za-z]:|\$(?:SYSTEMDRIVE|HOMEDRIVE)(?=/|$)|/+(?:(?:mnt|cygdrive)/+)?[A-Za-z](?=/|$))') { $prefix = $Matches[0]; $kind = 'drive' }
    elseif ($path -match '^\$(?:SYSTEMROOT|WINDIR|PROGRAMDATA|PROGRAMFILES(?:\(x86\))?)(?=/|$)') { $kind = 'drive'; $rest = 'Windows' + $path.Substring($Matches[0].Length) }
    elseif (-not $path.StartsWith('/')) { return '' }
    if ($null -eq $rest) { $rest = $path.Substring($prefix.Length) }

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($part in $rest.Split('/')) {
        if ($part -eq '' -or $part -eq '.') { continue }
        if ($part -ne '..') { $parts.Add($part); continue }
        # $PWD/../x ist dasselbe wie ../x
        if ($parts.Count -eq 0 -and $kind -eq 'current') { continue }
        if ($parts.Count -eq 0) { return $name }
        $parts.RemoveAt($parts.Count - 1)
    }
    # Suchmuster am Ende meint den Inhalt des Ordners. {} ist der Platzhalter von find und xargs.
    while ($parts.Count -gt 0 -and $parts[$parts.Count - 1] -match '^(?:[*.?\[\]!^]+|\{[*.,]+\})$') { $parts.RemoveAt($parts.Count - 1) }
    if ($parts.Count -eq 0) { return $name }
    if ($kind -eq 'current') { return '' }

    $first = $parts[0]
    $unknown = $first -match '^(?:\$\w+|\$\{[^}]*\}|\$\(\))+$'
    if ($kind -eq 'home') {
        if ($parts.Count -eq 1 -and ($unknown -or $first -match $script:PersonalFolderPattern)) { return $name }
        if (($parts -join '/') -eq 'source/repos') { return $name }
        return ''
    }
    # Leer wird aus /$X/y der Ordner /y
    if ($unknown -and $parts.Count -le 2) { return $name }
    if ($parts.Count -eq 3 -and $first -match '^(?:home|users)$' -and $parts[2] -match $script:PersonalFolderPattern) { return $name }
    if (($parts -join '/') -match '^(?:home|users)/[^/]+/source/repos$') { return $name }
    if ($kind -eq 'drive') {
        if ($parts.Count -eq 1 -and $first -match '[*?\[{]') { return $name }
        if ($parts.Count -le 2 -and $first -match '^(?:users|windows|program(?: ?files.*)?|programdata|progra~\d)$') { return $name }
        return ''
    }
    if ($parts.Count -eq 1) { return $name }
    if ($parts.Count -eq 2 -and $first -match '^(?:home|users|etc|usr|bin|sbin|lib|lib32|lib64|boot|dev|proc|sys|var|system|library|private)$') { return $name }
    ''
}

function Test-RootPathText {
    <#
    .SYNOPSIS
        Prueft, ob ein PowerShell-Pfadtext eine Wurzel oder ein geschuetzter Ordner ist. Die Regeln stehen in
        Get-RootDeleteTarget, hier wird nur die Schreibweise angeglichen ($env:X, \, \\?\, FileSystem::).
    .PARAMETER Filtered
        Der Befehl hat -Filter, -Include oder -Exclude: '*' im aktuellen Ordner meint dann nicht alles.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Path, [switch]$Filtered)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $text = $Path.Trim() -replace '^(?:[\w.]+\\)?FileSystem::', '' -replace '^[\\/]{2}[?.][\\/](?=[A-Za-z]:)', '' -replace '\$env:', '$$'
    # ~* und $HOME. meinen den Ordner selbst
    $text = $text.Replace('\', '/') -replace '^(~|\$\w+)([.*]+/*)$', '$1/$2'
    $name = Get-RootDeleteTarget -Target $text
    [bool]$name -and -not ($Filtered -and $name -eq 'rm -rf *')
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

function Get-FixedText {
    <#
    .SYNOPSIS
        Liefert den Text einer Zeichenkette, auch in Klammern, $( ), mit [string] davor oder als Summe fester Texte (#326).
        $null bei jedem anderen Ausdruck. In "...$x..." bleiben Variablen als Text stehen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][System.Management.Automation.Language.Ast]$Ast)

    # a + b + c steht im Syntaxbaum als ((a + b) + c): von rechts sammeln, der Stapel liefert die Teile wieder von links
    $parts = [System.Collections.Generic.Stack[string]]::new()
    while ($Ast) {
        if ($Ast -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $Ast -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { return ($Ast.Value + (-join $parts)) }
        $Ast = if ($Ast -is [System.Management.Automation.Language.ParenExpressionAst]) { $Ast.Pipeline.GetPureExpression() }
        elseif ($Ast -is [System.Management.Automation.Language.SubExpressionAst]) {
            if ($Ast.SubExpression.Statements.Count -eq 1 -and $Ast.SubExpression.Statements[0] -is [System.Management.Automation.Language.PipelineBaseAst]) { $Ast.SubExpression.Statements[0].GetPureExpression() }
        } elseif ($Ast -is [System.Management.Automation.Language.ConvertExpressionAst]) { if ($Ast.Type.TypeName.FullName -match '^(?:System\.)?String$') { $Ast.Child } }
        elseif ($Ast -is [System.Management.Automation.Language.BinaryExpressionAst] -and $Ast.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
            $right = Get-FixedText -Ast $Ast.Right
            if ($null -ne $right) { $parts.Push($right); $Ast.Left }
        }
    }
    $null
}

function Get-NestedPowerShellText {
    <#
    .SYNOPSIS
        Liefert den Skripttext, den pwsh/powershell -Command/-EncodedCommand oder Invoke-Expression/iex
        mit festem Text (Get-FixedText) ausfuehrt, sonst $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.CommandAst]$Command, [Parameter(Mandatory)][bool]$IsInterpreter)

    $elements = $Command.CommandElements
    $textOf = {
        param($e)
        $fixed = Get-FixedText -Ast $e
        if ($null -ne $fixed) { $fixed } else { $e.Extent.Text }
    }
    if (-not $IsInterpreter) {
        # Invoke-Expression / iex: erstes positionales Element oder -Command
        for ($j = 1; $j -lt $elements.Count; $j++) {
            $el = $elements[$j]
            if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                if ('command'.StartsWith($el.ParameterName.ToLowerInvariant()) -and $el.Argument) { return (& $textOf $el.Argument) }
                continue
            }
            return (Get-FixedText -Ast $el)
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

function Remove-QuoteCharacter {
    <#
    .SYNOPSIS
        Entfernt alle Anfuehrungszeichen, auch typografische, und Backticks: Invoke-'Expression' und ie`x werden zum reinen Namen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Aendert nur Text im Speicher')]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    $Text -replace '["''`\u2018-\u201f]'
}

function Test-ExecutedTextHint {
    <#
    .SYNOPSIS
        Billige Vorpruefung fuer Get-ExecutedPowerShellText: kann im Text ein Name stehen, der Text ausfuehrt?
    .DESCRIPTION
        Nie enger als der aufgeloeste Name (#326): PowerShell uebernimmt dafuer jedes Zeichen aus dem Text und laesst nur
        Anfuehrungszeichen weg. Andere Zeichen entstehen nur hinter einem Backtick ("`u{69}ex" ist iex), dann gilt immer $true.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    $Text.Contains('`') -or (Remove-QuoteCharacter -Text $Text) -match 'iex|invoke-expression|pwsh|powershell|scriptblock'
}

function Get-ScriptBlockText {
    <#
    .SYNOPSIS
        Liefert den festen Text aus [scriptblock]::Create('...'), $null bei jedem anderen Methodenaufruf.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.InvokeMemberExpressionAst]$Ast)

    if ($Ast.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and $Ast.Expression.TypeName.FullName -match '^(?:(?:System\.)?Management\.Automation\.)?ScriptBlock$' -and
        $Ast.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Ast.Member.Value -eq 'Create' -and $null -ne $Ast.Arguments) { Get-FixedText -Ast $Ast.Arguments[0] }
}

function Get-ExecutedPowerShellText {
    <#
    .SYNOPSIS
        Liefert die festen Texte, die ein PowerShell-Befehl als PowerShell ausfuehrt: iex '...', pwsh -c '...', '...' | iex und
        [scriptblock]::Create('...') (#326).
    .DESCRIPTION
        Ein Scriptblock zaehlt schon beim Erzeugen: ob er ueber &, .Invoke(), eine Variable oder Invoke-Command laeuft, ist gleich.
        Es gilt der aufgeloeste Name, nicht der Text: ie`x und i'e'x sind auch iex.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    if (-not (Test-ExecutedTextHint -Text $Ast.Extent.Text)) { return }
    $isWanted = { param($n) $n -is [System.Management.Automation.Language.PipelineAst] -or $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }
    foreach ($node in $Ast.FindAll($isWanted, $true)) {
        if ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) { Get-ScriptBlockText -Ast $node; continue }
        $previous = $null
        foreach ($element in $node.PipelineElements) {
            $name = if ($element -is [System.Management.Automation.Language.CommandAst]) { "$($element.GetCommandName())" } else { '' }
            $isInterpreter = $name -match '(?i)(?:^|[\\/])(?:pwsh|powershell)(?:\.exe)?$'
            if ($isInterpreter -or $name -match '^(?i:(?:Microsoft\.PowerShell\.Utility\\)?(?:invoke-expression|iex))$') {
                $nested = Get-NestedPowerShellText -Command $element -IsInterpreter $isInterpreter
                if (-not $nested -and -not $isInterpreter) {
                    # '...' | iex und echo '...' | iex
                    $source = if ($previous -is [System.Management.Automation.Language.CommandExpressionAst]) { $previous.Expression }
                    elseif ($previous -is [System.Management.Automation.Language.CommandAst] -and $previous.CommandElements.Count -eq 2 -and
                        "$($previous.GetCommandName())" -in 'echo', 'Write-Output') { $previous.CommandElements[1] }
                    $nested = Get-FixedText -Ast $source
                }
                if ($nested) { $nested }
            }
            $previous = $element
        }
    }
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

            $recurse = $false; $force = $false; $whatIf = $false; $filtered = $false
            $targets = [System.Collections.Generic.List[string]]::new()
            $j = $i + 1
            for (; $j -lt $tokens.Count; $j++) {
                # '-Force',$HOME: ein Anfuehrungszeichen am Rand gehoert nicht zum Schalter
                $tok = $tokens[$j].Trim('''"')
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
                        if (($name.Length -ge 2 -and 'filter'.StartsWith($name)) -or 'include'.StartsWith($name) -or 'exclude'.StartsWith($name)) { $filtered = $true }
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
                    if (Test-RootPathText -Path (ConvertTo-PathCandidate $part.Trim().Trim('''"')) -Filtered:$filtered) { return $true }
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

function Get-HarmlessFolderElement {
    <#
    .SYNOPSIS
        Liefert das Element hinter -WorkingDirectory eines Start-Process, wenn es sicher kein Loeschziel ist, sonst $null.
    .DESCRIPTION
        Start-Process pwsh -ArgumentList '-Command','Remove-Item -Recurse -Force ./bin' -WorkingDirectory $HOME loescht
        nur $HOME/bin. Verlangt wird: pwsh mit festen Argumenten, genau ein Loeschbefehl mit festen, relativen Zielen,
        und kein Ziel ist zusammen mit dem Arbeitsverzeichnis ein geschuetzter Ordner. Alles andere liefert $null.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.Language.Ast])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.CommandAst]$Command)

    $parameterType = [System.Management.Automation.Language.CommandParameterAst]
    $constantType = [System.Management.Automation.Language.StringConstantExpressionAst]
    # Feste Zeichenketten eines Elements, mit $null bei allem anderen
    $constants = {
        param($Ast)
        $items = if ($Ast -is [System.Management.Automation.Language.ArrayLiteralAst]) { $Ast.Elements } else { , $Ast }
        foreach ($item in $items) { if ($item -is $constantType) { $item.Value } else { $null } }
    }
    $found = @{}
    $positional = [System.Collections.Generic.Queue[string]]::new([string[]]('filepath', 'argumentlist'))
    $elements = $Command.CommandElements
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $el = $elements[$i]
        if ($el -isnot $parameterType) {
            if ($positional.Count -eq 0) { return }
            $found[$positional.Dequeue()] = $el
            continue
        }
        $name = $el.ParameterName.ToLowerInvariant()
        if ($name -in 'wait', 'passthru', 'nonewwindow') { continue }
        $key = if ($name -eq 'args' -or 'argumentlist'.StartsWith($name)) { 'argumentlist' }
        elseif ('filepath'.StartsWith($name)) { 'filepath' }
        elseif ($name.Length -ge 2 -and 'workingdirectory'.StartsWith($name)) { 'workingdirectory' }
        else { return }
        $value = $el.Argument
        if (-not $value) {
            $i++
            if ($i -ge $elements.Count -or $elements[$i] -is $parameterType) { return }
            $value = $elements[$i]
        }
        if ($found.ContainsKey($key)) { return }
        $found[$key] = $value
    }
    if ($found.Count -ne 3) { return }
    if ("$(& $constants $found['filepath'])" -notmatch '^(?i:pwsh|powershell)(?:\.exe)?$') { return }
    $arguments = @(& $constants $found['argumentlist'])
    $folder = @(Get-PowerShellPathString -Ast $found['workingdirectory'])
    if ($arguments.Count -eq 0 -or $null -in $arguments -or $folder.Count -ne 1) { return }

    # Genau ein Befehl je Ebene: erst pwsh, dann der Text, den es ausfuehrt
    $single = {
        param([string]$Text)
        $tokens = $null; $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$parseErrors)
        $statements = @($ast.EndBlock.Statements)
        if ($parseErrors.Count -gt 0 -or $statements.Count -ne 1 -or $statements[0] -isnot [System.Management.Automation.Language.PipelineAst]) { return }
        if ($statements[0].PipelineElements.Count -eq 1) { $statements[0].PipelineElements[0] -as [System.Management.Automation.Language.CommandAst] }
    }
    $outer = & $single ('pwsh ' + ($arguments -join ' '))
    $nested = if ($outer) { Get-NestedPowerShellText -Command $outer -IsInterpreter $true }
    $delete = if ($nested) { & $single $nested }
    if (-not $delete -or "$($delete.GetCommandName())" -notmatch '^(?i:remove-item|rm|ri|del|rd|rmdir|erase)$') { return }
    foreach ($el in ($delete.CommandElements | Select-Object -Skip 1)) {
        if ($el -is $parameterType) { if ($el.Argument) { return } }
        elseif ($null -in @(& $constants $el)) { return }
    }
    $targets = @((Get-PowerShellCommandTarget -Command $delete).Targets)
    if ($targets.Count -eq 0) { return }
    foreach ($target in $targets) {
        if ($target -notmatch '^[\w.][^:$*?\[]*$' -or (Test-RootPathText -Path "$($folder[0])/$target")) { return }
    }
    $found['workingdirectory']
}

function Hide-PowerShellDataText {
    <#
    .SYNOPSIS
        Ersetzt nachweislich reine Daten im Befehlstext durch Leerzeichen, damit die Textpruefung sie nicht sieht.
    .DESCRIPTION
        Immer ausgeblendet: Kommentare, ein Ziel eines Loeschbefehls in Anfuehrungszeichen mit Leerraum,
        das keine Wurzel ist, ein Ziel (Join-Path <Basis> 'x') mit festem Unterpfad und das Arbeitsverzeichnis von
        Start-Process, wenn der gestartete Loeschbefehl darin nur ungeschuetzte Ordner trifft.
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
        if (Test-ExecutesTextName -Name $name) {
            $executes = $true
            if ($name -match '^(?i:start-process|saps|start)$') {
                $folder = Get-HarmlessFolderElement -Command $cmd
                if ($folder) { $always.Add(@($folder.Extent.StartOffset, $folder.Extent.EndOffset)) }
            }
            continue
        }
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
                foreach ($t in $info.Targets) { if (Test-RootPathText -Path $t -Filtered:$info.Filtered) { return $true } }
                if ($info.Targets.Count -gt 0) { continue }
                # Keine eigenen Ziele: die direkt vorgeschaltete Stufe liefert sie (ungefilterter Wurzelinhalt).
                if ($pipeline -and $index -ge 1 -and (Test-ProducesRootListing -Ast $pipeline.PipelineElements[$index - 1])) { return $true }
            }
        }
        if ($Depth -lt 3) {
            foreach ($nested in @(Get-ExecutedPowerShellText -Ast $ast)) { if ($nested -and (Test-PowerShellRootDeleteAst -Command $nested -Depth ($Depth + 1))) { return $true } }
        }
        # [IO.Directory]::Delete(<Ordner>, $true). Ohne zweites Argument loescht die Methode nur leere Ordner (#315). [Directory]
        # gibt es nur mit using namespace System.IO, sonst scheitert der Befehl: das using selbst braucht keine Pruefung (#326)
        if ($Command -match 'directory\]::\s*["'']?delete') {
            foreach ($call in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Static }, $true)) {
                if ($call.Expression.Extent.Text -notmatch '^\[(?:(?:System\.)?IO\.)?Directory\]$' -or $call.Member.Extent.Text.Trim('"', "'") -ne 'Delete') { continue }
                if (@($call.Arguments).Count -lt 2 -or $call.Arguments[1].Extent.Text -match '^(?:\$false|0)$') { continue }
                foreach ($t in @(Get-PowerShellPathString -Ast $call.Arguments[0])) { if (Test-RootPathText -Path $t) { return $true } }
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
        beliebiger Reihenfolge, auch -Recurse:$true) und mindestens einem geschuetzten Ziel: dieselben Wurzeln,
        System- und persoenlichen Ordner wie bei rm -rf (Get-RootDeleteTarget). Ziele koennen positional oder per
        -Path/-LiteralPath, in Anfuehrungszeichen, als Liste, @(...) oder (Join-Path ...) angegeben sein. -WhatIf
        (echter Parameter, nicht -WhatIf:$false) macht den Aufruf harmlos. Tiefere Unterordner bleiben erlaubt,
        ebenso '*' im aktuellen Ordner mit -Filter, -Include oder -Exclude.

        Ohne eigenes Ziel zaehlt die direkt vorgeschaltete Stufe: eine Wurzel-Zeichenkette oder
        Get-ChildItem/Get-Item auf eine Wurzel ohne -Filter/-Include/-Exclude. Zwischen- oder
        Filterstufen (Where-Object usw.) lassen den Aufruf zu.

        Auch konstante Skripttexte von pwsh/powershell -Command/-EncodedCommand, Invoke-Expression/iex und
        [scriptblock]::Create werden ausgewertet (Tiefe 3). Laesst sich der Text nicht parsen, wird der teilweise AST genutzt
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

function Get-HexRule {
    <#
    .SYNOPSIS
        Liefert die Teilmuster fuer Hexfolgen von genau 40 oder 64 Zeichen (#278), benannt nach Regel.
    .DESCRIPTION
        Solche Folgen sind Commit-Nummern, SHA-256-Pruefsummen oder Geheimnisse. Sie gelten als Geheimnis, ausser eine
        Regel aus Allow trifft zu oder sie stehen in einem Befehl git oder gh (Get-RevisionCommandRange).
        Deny schlaegt beides: eine ausdrueckliche Zuweisung, Option, Kopfzeile oder Anmeldung direkt davor.
        Jedes Teilmuster prueft nur die Umgebung an der Stelle, an der die Hexfolge beginnt. Alle Wiederholungen
        sind begrenzt, damit die Laufzeit linear bleibt.
    .OUTPUTS
        Hashtable mit Deny und Allow, je Name -> Muster, und Keyword (Muster der Schluesselwoerter).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    # Die einzige Liste der Schluesselwoerter. Ausgenommen sind Woerter, die nur so aussehen:
    # tokenizer, secretary, bypass, compass, passed, author, monkey, keyboard ...
    $keyword = '(?:token(?!i[sz])|secret(?!ar)|(?<!by|com)pass(?!e|i|t)|pwd|credential|bearer|auth(?!or(?!i[sz]))|' +
        '(?<!mon|tur|don|hoc|joc|whis)key(?!board|word|note|stroke|frame|pad)|(?<![a-z])(?:pat|creds?)(?![a-z]))'

    # Bausteine: Hexzeichen, Name mit Schluesselwort, Ende des Namens, Zuweisungszeichen, Anfang des Werts
    $hex = '[a-f0-9]'
    $secretName = "[\w.-]{0,60}$keyword[\w.-]{0,60}"
    $close = '[\\"''`\]} \t]{0,40}'
    $equals = '(?:[:+?!]?={1,3}>?|:[-+?]|-[ic]?(?:eq|ne)\s)'
    $open = '[\\"''`$@(\[{<+\s]{0,40}'
    $quotedOpen = '[\\$@(\[{]{0,5}["''][\\"'']{0,5}'
    $scheme = '(?:[\w-]{1,20}\s{1,8}[\\"''`]{0,3})?'
    $separator = '(?:[\\"''`]{1,3}\s{0,3},|[\\"''`]{0,3}\s)' + $open
    $marker = '(?:sha(?:-?(?:1|256))?|commit|rev|ref|head|digest|checksum|hash|(?<![a-z])base)'
    $checksumTool = '(?:sha(?:1|256)?sum|Get-FileHash)'

    $deny = [ordered]@{
        # token=x, API_KEY="x", $env:X_TOKEN = 'x', ?access_token=x, ${TOKEN:-x}. Nicht --force-with-lease=fix/auth:<sha>
        'Zuweisung'       = "(?<=(?<!--force-with-lease=\S{0,100})$keyword[\w.-]{0,60}$close$equals$open$scheme(?:0x)?)"
        # "token": x, TOKEN: "x", token:x. Fliesstext wie 'Reverts auth: <sha>' ist keine Zuweisung
        'Name und Wert'   = "(?<=(?<!--force-with-lease=\S{0,100})$keyword[\w.-]{0,60}" +
            "(?:[\\]{0,3}[""'][ \t]{0,20}:$open|[ \t]{0,20}:\s{0,40}$quotedOpen|:))"
        # api_key: x am Zeilenanfang oder hinter einem Anfuehrungszeichen, auch `x`. Nur Namen mit Unterstrich
        'Beschriftung'    = "(?<=(?:^|[\r\n""'])[ \t-]{0,40}(?=[\w.-]{0,60}_)$secretName[ \t]{0,20}:\s{0,40}[\\``]{0,3})"
        # <token>x</token>
        'Element'         = "(?<=<$secretName>\s{0,10})"
        # --token x, -Token x, '--token', 'x'
        'Option'          = "(?<=(?<![\w./\\-])--?$secretName$separator)"
        # Authorization: token x, Bearer x, -H "X-Api-Key: x", http.extraHeader="X-Api-Key: x"
        'Kopfzeile'       = "(?<=authorization[\\""'\s]{0,6}[:=,]$open$scheme|(?<![\w-])bearer\s{1,8}$open|" +
            "(?:(?:\s-H|--header|extraheader)[\\""'\s=]{0,6}|(?<![\w-])(?=x-))$secretName\s{0,5}:\s{0,8}$scheme)"
        # https://user:x@host, https://x@host, curl -u user:x
        'Anmeldung'       = "(?<=://(?:[^\s/@:]{0,80}:)?)(?=$hex{40,64}(?::[^\s/@]{0,80})?@)|" +
            "(?<=(?<![\w-])-(?:[a-z]{0,5}u|-user)[\s=""']{0,5}[^\s""':]{1,80}:)|" +
            "(?<=(?<![\w-])-(?:[a-z]{0,5}u|-user)[\s=""']{0,5})(?=$hex{40,64}:)"
        # DigitalOcean und SonarQube: Vorsilbe und 64 oder 40 Hexzeichen
        'Token-Vorsilbe'  = '(?<=(?<![a-z0-9])(?:do[opr]_v1_|sq[apu]_))'
    }

    # Hinter <sha>.. oder <sha>... gilt der Bezug der ersten Folge
    $range = "(?:$hex{40}\.{2,3})?"
    $compare = '(?:==?|!=|-[ic]?(?:eq|ne))'
    $gitBody = 'git\s(?![^()]{0,200}\b(?:config|credential)\b)[^;|&()\r\n]{1,200}\)'
    $gitCall = "\($gitBody"
    $allow = [ordered]@{
        # Regel 2: sha=x, "sha": "x", BASE_SHA=x, rev: x, ?ref=x, sha256:x, sha-256 x. Nicht passwordhash=, TOKEN_SHA=
        'Kennung'         = "(?<=(?<![\w.-])(?![\w.-]{0,60}?$keyword)[\w.-]{0,60}" +
            "$marker$close(?:$equals|:)$open$range|" +
            "(?<![\w.-])sha-?(?:1|256)\s{1,10})"
        # Regel 2 als Option mit Leerraum: --base x, --head-sha x, -CommitSha 'x', --from x. Nicht --token-sha x
        'Option'          = "(?<=(?<![\w./\\-])--?(?![\w.-]{0,60}?$keyword)(?:[\w.-]{0,60}$marker|from|to)$separator$range)"
        # "$(git rev-parse HEAD)" = x, (git rev-parse HEAD) -eq 'x' und umgekehrt. Nicht git config und git credential
        'Git-Vergleich'   = "(?<=$gitCall(?:\.Trim\(\))?[\\""'\]\s]{0,6}$compare[\\""'\s]{1,6})|" +
            "(?=$hex{40,64}[\\""'\]\s]{1,6}$compare[\s""'`$(]{1,6}(?<=\()$gitBody)"
        # Regel 3: owner/repo@<40>, /commit/<40>, /compare/main...<40>, raw.githubusercontent.com/owner/repo/<40>
        'Pfad'            = "(?<=(?<![\w.-])[\w.-]{1,60}/[\w./-]{1,100}@)(?=$hex{40}(?!$hex))|" +
            "(?<=/(?:commits?|tree|blob|archive|raw)/|/compare/(?:[\w.%/-]{1,100}\.{2,3})?|raw\.githubusercontent\.com/[\w.-]{1,60}/[\w.-]{1,100}/)"
        # Regel 4: Argument von sha256sum, shasum, Get-FileHash, oder Vergleich mit deren Ergebnis
        'Pruefwerkzeug'   = "(?<=(?<![\w-])$checksumTool\b[^;|&()\r\n]{0,200})|" +
            "(?<=(?<![\w-])$checksumTool\b[^;&\r\n]{0,200}\)[\\""'\]\s]{0,6}(?:==?|!=)[\\""'\s]{1,6})|" +
            "(?=$hex{40,64}[\\""'\]\s]{1,6}(?:==?|!=|-[ic]?(?:eq|ne))[\s""'`$(]{1,6}$checksumTool\b)|" +
            "(?=$hex{40,64}[^;|&\r\n]{0,200}\|\s{0,5}$checksumTool\b[^;|&\r\n]{0,60}\s(?:-c|--check)\b)"
        # Regel 4: Zeile einer Pruefsummendatei, '<64>  name' oder '<64> *name'
        'Pruefsummenzeile' = "(?<=^|[\r\n""'])(?=$hex{64}(?:  | \*)[\w./])"
    }
    @{ Deny = $deny; Allow = $allow; Keyword = $keyword }
}

function Get-HexPattern {
    <#
    .SYNOPSIS
        Setzt die Regeln aus Get-HexRule zu zwei Mustern zusammen. Wird je Prozess nur einmal gebaut.
    .OUTPUTS
        Hashtable: Secret trifft sichere Geheimnisse (andere Laenge als 40 und 64, oder Deny), Open trifft Folgen von
        40 oder 64 Zeichen ohne Bezug, die nur noch ein Befehl git oder gh entlastet.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    if ($script:HexPattern) { return $script:HexPattern }
    $rule = Get-HexRule
    $deny = $rule.Deny.Values -join '|'
    $allow = $rule.Allow.Values -join '|'
    $hex = '[a-f0-9]'
    $options = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'
    # Zuerst nur die billige Frage, ob hier 40 Hexzeichen stehen, dann der Bezug
    $script:HexPattern = @{
        Secret = [regex]::new("(?<!$hex)(?=$hex{40})(?:(?!(?:$hex{40}|$hex{64})(?!$hex))|$deny)$hex{40,}", $options)
        Open   = [regex]::new("(?<!$hex)(?=(?:$hex{40}|$hex{64})(?!$hex))(?!$deny|$allow)$hex{40,}", $options)
    }
    $script:HexPattern
}

function Get-HexSecretRange {
    <#
    .SYNOPSIS
        Liefert die Stellen aller Hexfolgen ab 40 Zeichen, die als Geheimnis gelten (Regeln siehe Get-HexRule).
    .DESCRIPTION
        Befehle werden nur zerlegt, wenn eine Folge von 40 oder 64 Zeichen ohne eigenen Bezug vorkommt. Laesst sich der
        Befehl nicht sicher zerlegen oder ist er laenger als 100000 Zeichen, gilt die Folge als Geheimnis.
    .PARAMETER Prefix
        Text vor Text, der nur als Bezug zaehlt, z. B. der Name des Eintrags. Zeilenenden muessen LF sein.
    .OUTPUTS
        PSCustomObject mit Start (bezogen auf Text, negativ = im Prefix) und Length.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text, [AllowEmptyString()][string]$Prefix = '', [AllowNull()][AllowEmptyString()][string]$ToolName)

    $full = $Prefix + $Text
    if ($full -notmatch '[a-f0-9]{40}') { return }
    $pattern = Get-HexPattern
    foreach ($match in $pattern.Secret.Matches($full)) {
        [pscustomobject]@{ Start = $match.Index - $Prefix.Length; Length = $match.Length }
    }
    $open = $pattern.Open.Matches($full)
    if ($open.Count -eq 0) { return }

    $ranges = @()
    if ((Test-IsShellTool -ToolName $ToolName) -and $Text.Length -le 100000) {
        try {
            Import-HookLibrary -LibraryName 'BashCommand.ps1'
            $ranges = @(Get-RevisionCommandRange -Command $Text -PowerShell:($ToolName -eq 'PowerShell') | Sort-Object -Property Start)
        } catch {
            $ranges = @()
        }
    }
    # Beide Listen sind sortiert, die Bereiche ueberschneiden sich nicht
    $i = 0
    foreach ($match in $open) {
        $start = $match.Index - $Prefix.Length
        while ($i -lt $ranges.Count -and $ranges[$i].End -le $start) { $i++ }
        if ($i -lt $ranges.Count -and $start -ge $ranges[$i].Start -and $start + $match.Length -le $ranges[$i].End) { continue }
        [pscustomobject]@{ Start = $start; Length = $match.Length }
    }
}

function Get-SecretPatternMap {
    <#
    .SYNOPSIS
        Liefert die Secret-Muster (Name -> Regex), schreibgeschuetzt. Wird je Prozess nur einmal gebaut.
    .DESCRIPTION
        Einzige Quelle fuer secret-scanner (Blockieren) und Hide-SecretText (Schwaerzen im Protokoll).
        Lange Hexfolgen brauchen ihren Bezug und stehen deshalb in Get-HexSecretRange. Der Scanner prueft sie nur in
        Shell-Werkzeugen, die Schwaerzung immer.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    if ($script:SecretPatternMap) { return $script:SecretPatternMap }
    $patterns = [ordered]@{
        # Praefixe ghp_ gho_ ghu_ ghr_: 36 Zeichen, Rest wird mitgeschwaerzt. ghs_ (App-Token): ab 36 Zeichen ohne Obergrenze,
        # im neuen Format mit _ - . im Rumpf. Keine linke Wortgrenze (a%3Dghp_..., x_ghs_... blockieren). Gegen Bezeichner
        # wie ghs_snake_case_name: in den ersten 36 Rumpfzeichen muss eine Ziffer oder ein Grossbuchstabe stehen
        # (gross/klein beachtet). Der Lookahead ist auf 36 Zeichen begrenzt, daher linear.
        'GitHub Token'            = 'ghs_(?=[A-Za-z0-9_.-]{0,35}(?-i:[A-Z0-9]))[A-Za-z0-9_.-]{36,}|gh[pour]_[A-Za-z0-9]{36}[A-Za-z0-9_.-]*'
        'GitHub Fine-grained PAT' = 'github_pat_[A-Za-z0-9_]{82}'
        'AWS Access Key'          = 'AKIA[A-Z0-9]{16}'
        # Zweiter Teil: aws_secret_access_key = x, auch ohne Anfuehrungszeichen, nur mit diesem Namen davor
        'AWS Secret Key'          = 'aws.{0,20}[''"][0-9a-zA-Z/+]{40}\\{0,3}[''"]|' +
            'secret[_-]?access[_-]?key[\\"''\s]{0,10}[=:\s][\\"''\s]{0,10}[0-9a-zA-Z/+]{40}(?![0-9a-zA-Z/+])'
        'OpenAI Key'              = 'sk-[A-Za-z0-9]{48}'
        'Azure Connection String' = '(AccountKey|SharedAccessKey|Password)=[A-Za-z0-9+/=]{20,}'
        'Private Key'             = '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
        # Nur beim ersten eyJ einer Zeichenfolge ansetzen: passt ein spaeteres, dann auch das erste. Sonst quadratisch.
        'JWT'                     = '(?<!eyJ[A-Za-z0-9_-]*?)eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}'
    }
    # Gross-/Kleinschreibung egal, wie bisher beim Operator -match des Scanners
    $options = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'
    $compiled = [ordered]@{}
    foreach ($entry in $patterns.GetEnumerator()) { $compiled[$entry.Key] = [regex]::new($entry.Value, $options) }
    $script:SecretPatternMap = $compiled.AsReadOnly()
    $script:SecretPatternMap
}

function Get-ToolInputText {
    <#
    .SYNOPSIS
        Liefert alle Zeichenketten und Zahlen eines tool_input vor der JSON-Umwandlung, auch verschachtelt.
    .DESCRIPTION
        Ohne Rekursion, daher ohne Tiefengrenze.
    .OUTPUTS
        PSCustomObject mit Prefix und Text. Prefix ist bei einem Wert in einem Objekt sein Name als "name":", damit ein
        Name wie token oder sha als Bezug zaehlt. Schluesselnamen kommen so immer mit.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()]$Value)

    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push([pscustomobject]@{ Prefix = ''; Value = $Value })
    while ($pending.Count -gt 0) {
        $item = $pending.Pop()
        $current = $item.Value
        if ($current -is [System.Collections.IDictionary]) {
            if ($item.Prefix) { [pscustomobject]@{ Prefix = $item.Prefix; Text = '' } }
            foreach ($entry in $current.GetEnumerator()) { $pending.Push([pscustomobject]@{ Prefix = "`"$($entry.Key)`":`""; Value = $entry.Value }) }
        } elseif ($current -is [System.Collections.IEnumerable] -and $current -isnot [string]) {
            if ($item.Prefix) { [pscustomobject]@{ Prefix = $item.Prefix; Text = '' } }
            foreach ($element in $current) { $pending.Push([pscustomobject]@{ Prefix = ''; Value = $element }) }
        } else { [pscustomobject]@{ Prefix = $item.Prefix; Text = "$current".Replace("`r`n", "`n") } }
    }
}

function Find-SecretPattern {
    <#
    .SYNOPSIS
        Sucht Secret-Muster in einem tool_input und liefert den ersten Musternamen oder ''. Nie den Treffer selbst.
    .DESCRIPTION
        Geprueft werden die Zeichenketten vor der JSON-Umwandlung (dort brechen Muster an maskierten
        Anfuehrungszeichen) und zusaetzlich der JSON-Text, denn er verbindet benachbarte Eintraege. Lange Hexfolgen
        stehen vollstaendig in den Zeichenketten und zaehlen nur in Shell-Werkzeugen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$ToolName, [AllowNull()]$ToolInput)

    $json = ConvertTo-Json -InputObject $ToolInput -Compress -Depth 100 -WarningAction SilentlyContinue
    $items = @(Get-ToolInputText -Value $ToolInput)
    $texts = @(foreach ($item in $items) { "$($item.Prefix)$($item.Text)`"" }) + $json
    foreach ($entry in (Get-SecretPatternMap).GetEnumerator()) {
        $regex = $entry.Value
        # Operator statt Methode: Methodenargumente gehen unter Windows an AMSI, das ist bei grossen Texten teuer
        foreach ($text in $texts) { if ($text -match $regex) { return $entry.Key } }
    }
    if (Test-IsShellTool -ToolName $ToolName) {
        foreach ($item in $items) {
            if (Get-HexSecretRange -Text $item.Text -Prefix $item.Prefix -ToolName $ToolName | Select-Object -First 1) { return 'Generic Hex Token' }
        }
    }
    ''
}

function Hide-SecretText {
    <#
    .SYNOPSIS
        Ersetzt Secret-Treffer (Get-SecretPatternMap und lange Hexfolgen) durch [REDACTED:<Name>].
    .PARAMETER ToolName
        Bei Bash und PowerShell bleiben Commit-Nummern in Befehlen git und gh lesbar, wie im Scanner.
    .PARAMETER Prefix
        Text davor, der nur als Bezug fuer Hexfolgen zaehlt (siehe Get-HexSecretRange).
    .PARAMETER SkipHex
        Fuer Text, dessen Hexfolgen schon geprueft sind.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [AllowNull()][AllowEmptyString()][string]$ToolName,
        [AllowEmptyString()][string]$Prefix = '',
        [switch]$SkipHex
    )

    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    # Schluesselbloecke komplett: von BEGIN bis zur END-Zeile, ohne END bis zum Textende.
    # Funktioniert mit echten Zeilenumbruechen und mit JSON-escaptem \n (Punkt trifft alles).
    $keyBlock = '-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----.*?(?:-----END (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|\z)'
    $Text = [regex]::Replace($Text, $keyBlock, '[REDACTED:Private Key]', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    foreach ($entry in (Get-SecretPatternMap).GetEnumerator()) {
        $Text = $entry.Value.Replace($Text, "[REDACTED:$($entry.Key)]")
    }
    if ($SkipHex) { return $Text }

    $Text = $Text.Replace("`r`n", "`n")
    $result = [System.Text.StringBuilder]::new()
    $position = 0
    foreach ($range in (Get-HexSecretRange -Text $Text -Prefix $Prefix -ToolName $ToolName | Sort-Object -Property Start)) {
        if ($range.Start -lt 0) { continue }
        $null = $result.Append($Text.Substring($position, $range.Start - $position)).Append('[REDACTED:Generic Hex Token]')
        $position = $range.Start + $range.Length
    }
    $result.Append($Text.Substring($position)).ToString()
}

function ConvertTo-RedactedValue {
    <#
    .SYNOPSIS
        Liefert eine Kopie des Werts, in der alle Zeichenketten (auch verschachtelt in
        Hashtables und Arrays, samt Schluesselnamen) mit Hide-SecretText geschwaerzt sind. Das Original bleibt unveraendert.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param([AllowNull()]$Value, [int]$Depth = 0, [AllowNull()][AllowEmptyString()][string]$ToolName, [string]$Prefix = '')

    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return (Hide-SecretText -Text $Value -ToolName $ToolName -Prefix $Prefix) }
    if ($Depth -ge 10) { return '[DEPTH]' }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        # GetEnumerator statt Keys: ein Eintrag namens Keys verdeckt die Eigenschaft
        foreach ($entry in $Value.GetEnumerator()) {
            $name = Hide-SecretText -Text "$($entry.Key)"
            # Zwei geschwaerzte Namen koennen gleich sein
            $unique = $name
            for ($n = 2; $copy.Contains($unique); $n++) { $unique = "$name#$n" }
            $copy[$unique] = ConvertTo-RedactedValue -Value $entry.Value -Depth ($Depth + 1) -ToolName $ToolName -Prefix "`"$($entry.Key)`":`""
        }
        return $copy
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        return , @(foreach ($item in $Value) { ConvertTo-RedactedValue -Value $item -Depth ($Depth + 1) -ToolName $ToolName })
    }
    # Sehr lange Zahlen koennen eine Hexfolge aus Ziffern sein
    if ("$Value".Length -ge 40) { return (Hide-SecretText -Text "$Value" -ToolName $ToolName -Prefix $Prefix) }
    $Value
}

function Format-LogText {
    <#
    .SYNOPSIS
        Schwaerzt Secrets in einem Text und kuerzt ihn danach auf MaxLength Zeichen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [int]$MaxLength = 200, [switch]$SkipHex)

    $clean = Hide-SecretText -Text $Text -SkipHex:$SkipHex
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
        $redacted = ConvertTo-RedactedValue -Value $HookData['tool_input'] -ToolName "$($HookData['tool_name'])"
        ($redacted | ConvertTo-Json -Compress -Depth 3)
    } else { '' }

    # Hexfolgen sind oben mit ihrem Bezug geprueft. Im JSON-Text ist kein Befehl mehr erkennbar.
    Format-LogText -Text $raw -MaxLength $MaxLength -SkipHex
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
