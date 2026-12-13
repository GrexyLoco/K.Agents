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

    $ToolName -ceq 'Bash' -or $ToolName -ceq 'PowerShell'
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

function Test-PowerShellRootDelete {
    <#
    .SYNOPSIS
        Erkennt rekursives, erzwungenes Loeschen eines Wurzelpfads in PowerShell-Syntax.
    .DESCRIPTION
        Eigenstaendig und pro Befehlsabschnitt aufrufbar. Erkennt Remove-Item und die Aliase
        rm, ri, del, rd, rmdir, erase (auch mit Modulpraefix) ohne Beachtung der Gross-/Kleinschreibung.
        Verlangt -Recurse und -Force (auch als eindeutige Abkuerzung, in beliebiger Reihenfolge,
        auch -Recurse:$true) und mindestens ein Wurzelziel: /, Laufwerkswurzel (C:\, C:/, C:), ~,
        $HOME, $env:USERPROFILE, jeweils auch mit abschliessendem Trenner oder \* bzw. /*.
        Ziele koennen positional oder per -Path/-LiteralPath, in Anfuehrungszeichen und
        kommagetrennt angegeben sein. -WhatIf macht den Aufruf harmlos. Unterordner bleiben erlaubt.
        Innerhalb der Zeichenkette begrenzen ; | & und Zeilenumbruch einen Aufruf.
        Anfuehrungszeichen und Here-Strings werden nicht ausgewertet (siehe #277).
    .OUTPUTS
        System.Boolean — $true, wenn der Befehl blockiert werden soll.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Command)

    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }

    $cmdletPattern = '^(?i:(?:Microsoft\.PowerShell\.Management\\)?(?:remove-item|rm|ri|del|rd|rmdir|erase))$'
    $rootPattern = '^(?i:(?:[\\/]|[A-Za-z]:|~|\$home|\$\{home\}|\$env:home|\$\{env:home\}|\$env:userprofile|\$\{env:userprofile\}))[\\/]*\*?$'
    # Parameter mit Wert (verbrauchen das naechste Token): Path, LiteralPath, Filter, Include, Exclude, Credential, Stream
    $valueParams = @('path', 'literalpath', 'filter', 'include', 'exclude', 'credential', 'stream')

    foreach ($call in ($Command -split '[;|&\r\n]+')) {
        $tokens = @($call -split '\s+' | Where-Object { $_ })
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            if ($tokens[$i].Trim('''"') -notmatch $cmdletPattern) { continue }

            $recurse = $false; $force = $false; $whatIf = $false
            $targets = [System.Collections.Generic.List[string]]::new()
            for ($j = $i + 1; $j -lt $tokens.Count; $j++) {
                $tok = $tokens[$j]
                if ($tok -match '^-(?<name>[A-Za-z]+)(?::(?<val>.*))?$') {
                    $name = $Matches['name'].ToLowerInvariant()
                    $hasVal = $null -ne $Matches['val'] -and $Matches['val'] -ne ''
                    $val = if ($hasVal) { $Matches['val'] } else { '' }
                    # Schalter ist an, ausser der Wert ist ausdruecklich $false/0/false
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

            if (-not $recurse -or -not $force -or $whatIf) { continue }
            foreach ($target in $targets) {
                foreach ($part in ($target -split ',')) {
                    $clean = $part.Trim().Trim('''"').Trim()
                    if ($clean -and $clean -match $rootPattern) { return $true }
                }
            }
        }
    }
    $false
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
