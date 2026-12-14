#Requires -Version 7.4
<#
.SYNOPSIS
    K.Agents Hook: PreToolUse — wird vor jedem Tool-Aufruf ausgefuehrt.
    Loggt tool_name, gekuerzten tool_input, session_id, cwd und permission_mode.
    Erkennt Session-Wechsel und schreibt Session Summary fuer beendete Sessions.

.PARAMETER DefineOnly
    Nur die Funktion laden, nichts protokollieren. So bindet pre_tool_use.ps1 diese Datei ein (#306).

.NOTES
    Das Werkzeug-Protokoll ist per Einstellung (userConfig tool_logging) zuschaltbar und
    standardmaessig aus. Ohne CLAUDE_PLUGIN_DATA wird nichts geschrieben. Der Sitzungs-
    zustand (.last-session) gehoert zum Werkzeug-Protokoll und liegt im Protokollordner.
#>
param([switch]$DefineOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-PreToolLog {
    <#
    .SYNOPSIS
        Schreibt den Eintrag pre_tool_use und bei einem Sitzungswechsel die Zusammenfassung der vorigen Sitzung.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$HookData)

    $logFile    = Initialize-LogFile
    if (-not $logFile) { return }

    # Session-Wechsel-Erkennung
    $stateFile  = Join-Path (Split-Path $logFile -Parent) '.last-session'
    $currentSid = $HookData['session_id']
    $lastSid    = try {
        if (Test-Path -LiteralPath $stateFile) { (Get-Content -LiteralPath $stateFile -Raw -Encoding utf8).Trim() } else { $null }
    } catch { $null }

    $haveBothSids = -not [string]::IsNullOrWhiteSpace($currentSid) -and -not [string]::IsNullOrWhiteSpace($lastSid)
    if ($haveBothSids -and $lastSid -ne $currentSid) {
        try {
            New-SessionSummary -SessionId $lastSid -LogDir (Split-Path $logFile -Parent)
        } catch {
            $null = $_ # Summary-Fehler darf den Tool-Call nicht blockieren
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($currentSid)) {
        try {
            Set-Content -LiteralPath $stateFile -Value $currentSid -Encoding utf8 -NoNewline
        } catch {
            $null = $_ # Zustandsdatei-Fehler darf den Tool-Call nicht blockieren
        }
    }

    $inputPreview  = Format-InputPreview -HookData $HookData
    $correlationId = New-CorrelationId `
        -SessionId $HookData['session_id'] `
        -ToolName  $HookData['tool_name'] `
        -ToolInput $inputPreview

    Write-HookLogEntry -LogFile $logFile -Entry ([ordered]@{
        timestamp       = (Get-Date -Format 'o')
        correlation_id  = $correlationId
        session_id      = $HookData['session_id']
        event           = 'pre_tool_use'
        tool_name       = $HookData['tool_name']
        tool_input      = $inputPreview
        cwd             = $HookData['cwd']
        permission_mode = $HookData['permission_mode']
        agent_type      = $HookData['agent_type']
    })
}

if ($DefineOnly) { return }

# Frueh und billig beenden: ohne Protokoll weder HookHelpers.ps1 laden noch stdin lesen. Test-ToolLoggingEnabled entscheidet.
if (-not $env:CLAUDE_PLUGIN_DATA -or -not $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING -or $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING -in 'false', '0') { exit 0 }
. (Join-Path $PSScriptRoot 'HookHelpers.ps1')
if (-not (Test-ToolLoggingEnabled)) { exit 0 }

Write-PreToolLog -HookData (Read-HookStdin)
