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

    Blockierte Kommandos:
        rm -rf               rekursiv und erzwungen in jeder Schreibweise (-rf, -fr, -r -f, --recursive --force) auf:
                             / , Laufwerkswurzel (/c, /mnt/c, C:/), ~, $HOME, *, ./*, $PWD
                             persoenliche Ordner im Heimatverzeichnis (~/Documents, ~/source, ~/.ssh ...)
                             Ordner der ersten Ebene unter / (/etc, /usr, /home, /tmp ...)
                             Benutzerordner (/home/x, /c/Users/x), zweite Ebene der Systemordner (/etc/ssh,
                             /usr/lib, /c/Windows/System32). Alles darunter ist erlaubt, z. B. /c/Temp/x, /tmp/x.
        git push --force     git\s+push\s+--force(?!-with-lease), auch -f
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

    Text als Daten (siehe BashCommand.ps1):
        Kommentare sowie Text in Anfuehrungszeichen und Heredocs von Datenbefehlen (git commit, gh, grep, rg, echo,
        cat > datei, python mit Heredoc, Select-String, Write-Output ...) blockieren nicht, auch neben einem
        unbekannten Programm (dotnet build && git commit -m "..."). Sie zaehlen wieder, wenn im Befehl etwas Text ausfuehrt
        (bash, eval, ssh, xargs, python -c, Skriptdatei ...) oder die Ausgabe an ein anderes Programm geht.

    Eine Allowlist gibt es nicht mehr: rm -rf node_modules, bin/, obj/ und git push --force-with-lease treffen kein
    Muster, und ein erlaubter Teil hebt die Pruefung der uebrigen Teile nicht auf.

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

# --- Uebrige Muster: je Segment, mit der Textpruefung als Netz (BashCommand.ps1) ---
# Laesst sich die Zerlegung nicht laden oder scheitert sie, gilt die bisherige Textpruefung. Nie durchlassen.
$patternName = try {
    if (Test-DestructiveHint -Command $command) {
        . (Join-Path $PSScriptRoot 'BashCommand.ps1')
        Find-DestructiveShellCommand -Command $command -PowerShell:($hookData['tool_name'] -eq 'PowerShell')
    }
} catch {
    Find-DestructiveText -Text $command
}

if ($patternName) {
    # Block-Vorgang notieren (ohne Befehlstext)
    Write-GuardEvent -EventName 'destructive_guard_block' -HookData $hookData -PatternName $patternName

    Write-Output (ConvertTo-Json ([ordered]@{
        decision = 'block'
        reason   = "Destructive Command Guard: Potenziell destruktives Kommando erkannt ('$patternName'). Pruefe den Befehl sorgfaeltig. Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
    }) -Compress)
}

exit 0
