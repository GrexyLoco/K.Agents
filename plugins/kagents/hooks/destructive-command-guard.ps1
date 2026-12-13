#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    K.Agents PreToolUse-Guard: Blockiert potenziell destruktive Bash- und PowerShell-Kommandos.

.DESCRIPTION
    Prueft bei Bash- und PowerShell-Tool-Aufrufen, ob das Kommando einem bekannten destruktiven Muster entspricht,
    und blockiert es vor der Ausfuehrung. Schreibt jeden Block und jeden Bypass-Vorgang in das
    tagesaktuelle Log.

    Blockierte Patterns:
        Pattern-Name         Muster
        -------------------- ------------------------------------------------
        rm -rf /             rm\s+-rf\s+/
        rm -rf ~             rm\s+-rf\s+~
        rm -rf $HOME         rm\s+-rf\s+\$HOME
        rm -rf *             rm\s+-rf\s+\*
        git push --force     git\s+push\s+--force(?!-with-lease)
        git reset --hard     git\s+reset\s+--hard
        DROP TABLE           (?i)\bDROP\s+TABLE\b
        DROP DATABASE        (?i)\bDROP\s+DATABASE\b
        TRUNCATE TABLE       (?i)\bTRUNCATE\s+TABLE\b
        chmod 777            \bchmod\s+777\b
        mkfs                 \bmkfs\b
        dd if=               \bdd\s+if=
        > /dev/sd            >\s*/dev/[sh]d[a-z]
        Remove-Item ...      PowerShell-Werkzeug: Remove-Item/rm/ri/del/rd/rmdir/erase mit -Recurse und -Force
                             (auch Abkuerzungen) auf Wurzelpfade (/, C:\, ~, $HOME, $env:USERPROFILE;
                             -WhatIf erlaubt), siehe Test-PowerShellRootDelete in HookHelpers.ps1

    Allowlist (werden NICHT blockiert, auch wenn ein Block-Muster greifen wuerde):
        - rm -rf node_modules
        - rm -rf bin/
        - rm -rf obj/
        - git push --force-with-lease

    Break-Glass:
        Setze KAGENTS_DESTRUCTIVE_BYPASS=1 in der Shell, um alle Pruefungen zu umgehen.
        Jeder Bypass-Vorgang wird im Log protokolliert.

.NOTES
    Hook-Typ:    PreToolUse
    Matcher:     Bash|PowerShell
    Exit-Code 0 + JSON {"decision":"block","reason":"..."}: Kommando blockiert.
    Exit-Code 0 (kein Output):                              Kommando zugelassen.
#>

# --- stdin lesen (Claude Code sendet JSON via stdin) ---
. (Join-Path $PSScriptRoot 'HookHelpers.ps1')
$hookData = Read-HookStdin

# Nur Bash- und PowerShell-Tool-Aufrufe pruefen, Befehl aus beiden Werkzeugen lesen
$command = Get-ShellToolCommand -HookData $hookData
if (-not $command) { exit 0 }

# --- Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1 ---
if ($env:KAGENTS_DESTRUCTIVE_BYPASS -eq '1') {
    Write-GuardEvent -EventName 'destructive_guard_bypass' -HookData $hookData
    exit 0
}

# --- PowerShell-Muster: Remove-Item -Recurse -Force auf Wurzelpfade (nur im PowerShell-Werkzeug) ---
# Vor der Allowlist, damit ein erlaubter Teil (z. B. node_modules) einen Wurzel-Aufruf nicht verdeckt.
# Ein Fehler in der Pruefung darf die uebrigen Muster nicht ausser Kraft setzen: dann gilt sie als nicht ausgeloest.
$psRootDelete = $false
if ($hookData['tool_name'] -eq 'PowerShell') { $psRootDelete = try { Test-PowerShellRootDelete -Command $command } catch { $false } }
if ($psRootDelete) {
    $patternName = 'Remove-Item -Recurse -Force (Wurzelpfad)'
    Write-GuardEvent -EventName 'destructive_guard_block' -HookData $hookData -PatternName $patternName
    Write-Output (ConvertTo-Json ([ordered]@{
        decision = 'block'
        reason   = "Destructive Command Guard: Potenziell destruktives Kommando erkannt ('$patternName'). Pruefe den Befehl sorgfaeltig. Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
    }) -Compress)
    exit 0
}

# --- Allowlist (zuerst pruefen — bei Match kein Block) ---
$allowlist = @(
    'rm\s+-rf\s+node_modules',
    'rm\s+-rf\s+bin[/\\]',
    'rm\s+-rf\s+obj[/\\]',
    'git\s+push\s+--force-with-lease'
)
foreach ($allow in $allowlist) {
    if ($command -match $allow) { exit 0 }
}

# --- Block-Patterns ---
$blockPatterns = [ordered]@{
    'rm -rf /'         = 'rm\s+-rf\s+/'
    'rm -rf ~'         = 'rm\s+-rf\s+~'
    'rm -rf $HOME'     = 'rm\s+-rf\s+\$HOME'
    'rm -rf *'         = 'rm\s+-rf\s+\*'
    'git push --force' = 'git\s+push\s+--force(?!-with-lease)'
    'git reset --hard' = 'git\s+reset\s+--hard'
    'DROP TABLE'       = '(?i)\bDROP\s+TABLE\b'
    'DROP DATABASE'    = '(?i)\bDROP\s+DATABASE\b'
    'TRUNCATE TABLE'   = '(?i)\bTRUNCATE\s+TABLE\b'
    'chmod 777'        = '\bchmod\s+777\b'
    'mkfs'             = '\bmkfs\b'
    'dd if='           = '\bdd\s+if='
    '> /dev/sd'        = '>\s*/dev/[sh]d[a-z]'
}

foreach ($entry in $blockPatterns.GetEnumerator()) {
    if ($command -match $entry.Value) {
        $patternName = $entry.Key

        # Block-Vorgang notieren (ohne Befehlstext)
        Write-GuardEvent -EventName 'destructive_guard_block' -HookData $hookData -PatternName $patternName

        Write-Output (ConvertTo-Json ([ordered]@{
            decision = 'block'
            reason   = "Destructive Command Guard: Potenziell destruktives Kommando erkannt ('$patternName'). Pruefe den Befehl sorgfaeltig. Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
        }) -Compress)
        exit 0
    }
}

exit 0
