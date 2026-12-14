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
        git push --force     --force oder -f an jeder Stelle (auch -uf), +branch; nicht --force-with-lease
        git reset --hard     auch git -C <pfad> reset --hard und git reset HEAD~1 --hard
        git clean -f         nur auf die Ordner aus der Liste oben (git clean -fdx /, git -C ~ clean -fd)
        DROP TABLE           (?i)\bDROP\s+TABLE\b
        DROP DATABASE        (?i)\bDROP\s+DATABASE\b
        TRUNCATE TABLE       (?i)\bTRUNCATE\s+TABLE\b
        chmod 777            auch mit -R, 0777, a+rwx
        find ... -delete     auf die Ordner aus der Liste oben, auch -exec rm; mit Namensfilter erlaubt
        Format-Volume        ausser mit -WhatIf
        mkfs                 \bmkfs\b
        dd if=               \bdd\s+if=
        > /dev/sd            >\s*/dev/[sh]d[a-z]
        Remove-Item ...      PowerShell-Werkzeug: Remove-Item/rm/ri/del/rd/rmdir/erase mit -Recurse und -Force
                             (auch Abkuerzungen) auf dieselben Ordner wie bei rm -rf (-WhatIf erlaubt), siehe
                             Test-PowerShellRootDelete. Im Bash-Werkzeug in pwsh -c "..."

    Die Liste der geschuetzten Ordner steht nur in Get-RootDeleteTarget (HookHelpers.ps1). Die Formen prueft
    DestructiveCommand.ps1 je ausgefuehrtem Befehl, die Textmuster in BashCommand.ps1 und HookHelpers.ps1 bleiben das Netz.

    Text als Daten (siehe BashCommand.ps1):
        Kommentare sowie Text in Anfuehrungszeichen und Heredocs von Datenbefehlen (git commit, gh, grep, rg, echo,
        cat > datei, python mit Heredoc, Select-String, Write-Output ...) blockieren nicht, auch neben einem
        unbekannten Programm (dotnet build && git commit -m "..."). Sie zaehlen wieder, wenn im Befehl etwas Text ausfuehrt
        (bash, eval, ssh, xargs, python -c, Skriptdatei ...) oder die Ausgabe an ein anderes Programm geht.
        Im PowerShell-Werkzeug blockiert auch Text nicht, der nur in eine Datei geschrieben wird ('...' | Set-Content x.md),
        solange daneben nur Befehle von einer kurzen Liste laufen (Dateien schreiben, git, gh issue/pr, Ausgabe).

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

# --- HookHelpers.ps1 laden. Fehlt die Datei oder ist sie defekt, blockiert jedes riskante Wort ---
try {
    . (Join-Path $PSScriptRoot 'HookHelpers.ps1')
    if (-not (Test-Path Function:Get-DestructivePattern)) { throw 'HookHelpers.ps1 ist unvollstaendig' }
} catch {
    $raw = [Console]::In.ReadToEnd()
    $tool = 'Bash'
    try { $data = $raw | ConvertFrom-Json -AsHashtable; $tool = "$($data['tool_name'])"; $raw = "$($data['tool_input']['command'])" } catch { $null = $_ }
    # Grob und breiter als Test-DestructiveHint
    $words = '(?i)\brm\b|remove-item|\b(?:ri|rd|del|rmdir|erase)\b|drop|truncate|777|rwx|mkfs|\bdd\b|/dev/|--force|--ha|\bpush\b|-delete\b|format-volume|\bclean\b|encodedcommand'
    if ($env:KAGENTS_DESTRUCTIVE_BYPASS -ne '1' -and $tool -in 'Bash', 'PowerShell' -and $raw -match $words) {
        Write-Output (ConvertTo-Json ([ordered]@{
            decision = 'block'
            reason   = "Destructive Command Guard: genaue Pruefung nicht verfuegbar (HookHelpers.ps1 fehlt oder ist defekt), und der Befehl enthaelt ein riskantes Wort ('$($Matches[0])'). Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
        }) -Compress)
    }
    exit 0
}

# --- stdin lesen (Claude Code sendet JSON via stdin) ---
$hookData = Read-HookStdin

# Nur Bash- und PowerShell-Tool-Aufrufe pruefen, Befehl aus beiden Werkzeugen lesen
$command = Get-ShellToolCommand -HookData $hookData
if (-not $command) { exit 0 }

# --- Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1 ---
if ($env:KAGENTS_DESTRUCTIVE_BYPASS -eq '1') {
    Write-GuardEvent -EventName 'destructive_guard_bypass' -HookData $hookData
    exit 0
}

# --- Pruefung (Get-DestructivePattern in HookHelpers.ps1) ---
# Laedt die Zerlegung nur bei einem Hinweis. Scheitert sie, blockiert jeder Befehl mit Hinweis.
# Ein Hook, der mit einem Fehler endet, blockiert nicht: deshalb zaehlt jeder Fehler als Fund.
$patternName = try { Get-DestructivePattern -Command $command -PowerShell:($hookData['tool_name'] -eq 'PowerShell') } catch { 'Pruefung fehlgeschlagen' }

if ($patternName) {
    # Block-Vorgang notieren (ohne Befehlstext)
    Write-GuardEvent -EventName 'destructive_guard_block' -HookData $hookData -PatternName $patternName

    Write-Output (ConvertTo-Json ([ordered]@{
        decision = 'block'
        reason   = "Destructive Command Guard: Potenziell destruktives Kommando erkannt ('$patternName'). Pruefe den Befehl sorgfaeltig. Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
    }) -Compress)
}

exit 0
