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
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ([string]::IsNullOrWhiteSpace($env:CLAUDE_PLUGIN_DATA)) { return $null }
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

function Get-LogRetentionDays {
    <#
    .SYNOPSIS
        Liefert die Aufbewahrungsfrist in Tagen aus CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS.
        Ungueltige Werte (leer, Text, kleiner 1) fallen auf 14 zurueck.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()

    $parsed = 0.0
    $ok = [double]::TryParse("$($env:CLAUDE_PLUGIN_OPTION_LOG_RETENTION_DAYS)".Trim(),
        [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)
    if ($ok -and $parsed -ge 1 -and $parsed -le 36500) { return [int][math]::Floor($parsed) }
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
        [Parameter(Mandatory)][string]$Event,
        [Parameter(Mandatory)][AllowNull()][hashtable]$HookData,
        [string]$PatternName
    )

    try {
        $logFile = Initialize-LogFile
        if (-not $logFile) { return }
        $entry = [ordered]@{
            timestamp  = (Get-Date -Format 'o')
            session_id = if ($HookData -and $HookData.ContainsKey('session_id')) { $HookData['session_id'] } else { $null }
            event      = $Event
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
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowNull()][AllowEmptyString()][string]$LogDir,
        [Parameter(Mandatory)][ValidateRange(1, 36500)][int]$RetentionDays
    )

    if ([string]::IsNullOrWhiteSpace($LogDir)) { return 0 }
    if (-not (Test-Path -LiteralPath $LogDir -PathType Container)) { return 0 }
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $todayName = "$(Get-Date -Format 'yyyy-MM-dd').jsonl"
    $removed = 0
    foreach ($file in (Get-ChildItem -LiteralPath $LogDir -Filter '*.jsonl' -File -ErrorAction SilentlyContinue)) {
        if ($file.LinkType) { continue }
        if ($file.Name -eq $todayName) { continue }
        if ($file.LastWriteTime -ge $cutoff) { continue }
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

function Format-InputPreview {
    <#
    .SYNOPSIS
        Kuerzt tool_input auf maximal 200 Zeichen (keine Secrets/Dateiinhalte im Log).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$HookData,

        [int]$MaxLength = 200
    )

    $raw = if ($HookData.ContainsKey('tool_input')) {
        ($HookData['tool_input'] | ConvertTo-Json -Compress -Depth 3)
    } else { '' }

    if ($raw.Length -gt $MaxLength) {
        $raw.Substring(0, $MaxLength) + '...'
    } else { $raw }
}

function Write-HookLogEntry {
    <#
    .SYNOPSIS
        Schreibt einen Log-Eintrag als kompaktes JSON in die tagesaktuelle Log-Datei.
        Schreibfehler und fehlende Log-Datei werden verschluckt.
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
    try {
        $json = $Entry | ConvertTo-Json -Compress
        Add-Content -LiteralPath $LogFile -Value $json -Encoding utf8
    } catch { $null = $_ }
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
