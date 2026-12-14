#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    K.Agents Hook: SessionStart — raeumt alte Protokolle auf.

.DESCRIPTION
    Loescht *.jsonl direkt in ${CLAUDE_PLUGIN_DATA}/logs, die aelter als die Aufbewahrungsfrist
    (userConfig log_retention_days, Standard 14 Tage) sind. Nutzt tools/cleanup-logs.ps1.
    Ohne CLAUDE_PLUGIN_DATA passiert nichts. Fehler beim Aufraeumen duerfen die Sitzung
    nie stoeren: der Hook endet immer mit Exit-Code 0 und ohne Ausgabe.
#>

try {
    . (Join-Path $PSScriptRoot 'HookHelpers.ps1')
    if (-not (Get-HookLogDir)) { exit 0 }
    $null = & (Join-Path $PSScriptRoot '..' 'tools' 'cleanup-logs.ps1') -RetentionDays (Get-LogRetentionSetting)
} catch {
    $null = $_
}
exit 0
