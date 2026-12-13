#Requires -Version 7.4

<#
.SYNOPSIS
    Loescht K.Agents Log-Dateien, die aelter als die Aufbewahrungsfrist sind.

.DESCRIPTION
    Arbeitet ausschliesslich auf *.jsonl direkt in ${CLAUDE_PLUGIN_DATA}/logs (nicht rekursiv),
    nach Alter. Die Datei des heutigen Tages wird nie geloescht. Ist CLAUDE_PLUGIN_DATA nicht
    gesetzt oder leer, wird nichts geloescht.

.PARAMETER RetentionDays
    Aufbewahrungsfrist in Tagen (mindestens 1). Standard: 14.

.EXAMPLE
    .\cleanup-logs.ps1
    # Loescht Log-Dateien, die aelter als 14 Tage sind

.EXAMPLE
    .\cleanup-logs.ps1 -RetentionDays 3
    # Loescht Log-Dateien, die aelter als 3 Tage sind
#>
param(
    [ValidateRange(1, 36500)]
    [int]$RetentionDays = 14
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path (Join-Path $PSScriptRoot '..' 'hooks') 'HookHelpers.ps1')

$logDir = Get-HookLogDir
if (-not $logDir) {
    Write-Output 'CLAUDE_PLUGIN_DATA ist nicht gesetzt, es wird nichts geloescht.'
    return
}

$removed = Remove-ExpiredHookLog -LogDir $logDir -RetentionDays $RetentionDays
Write-Output "$removed Log-Datei(en) geloescht (aelter als $RetentionDays Tage)."
