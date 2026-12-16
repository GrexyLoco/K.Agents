#Requires -Version 7.4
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
        git push --force     --force oder -f an jeder Stelle (auch -uf, --forc), +branch; nicht --force-with-lease
        git reset --hard     auch git -C <pfad> reset --hard und git reset HEAD~1 --hard
        git clean -f         nur auf die Ordner aus der Liste oben (git clean -fdx /, git -C ~ clean -fd)
        DROP TABLE           (?i)\bDROP\s+TABLE\b
        DROP DATABASE        (?i)\bDROP\s+DATABASE\b
        TRUNCATE TABLE       (?i)\bTRUNCATE\s+TABLE\b
        chmod 777            auch mit -R, 0777, a+rwx, u=rwx,g=rwx,o=rwx
        find ... -delete     auf die Ordner aus der Liste oben, auch -exec rm und | xargs rm; mit Namensfilter erlaubt
        Format-Volume        ausser mit -WhatIf
        mkfs                 \bmkfs\b
        dd if=               \bdd\s+if=
        > /dev/sd            >\s*/dev/[sh]d[a-z]
        Remove-Item ...      PowerShell-Werkzeug: Remove-Item/rm/ri/del/rd/rmdir/erase mit -Recurse und -Force
                             (auch Abkuerzungen) auf dieselben Ordner wie bei rm -rf (-WhatIf erlaubt), siehe
                             Test-PowerShellRootDelete. Im Bash-Werkzeug in pwsh -c "...". Ebenso
                             [IO.Directory]::Delete(<Ordner>, $true)

    Feste Werte (#315): Setzt ein PowerShell-Befehl sein Ziel aus Variablen, foreach, ForEach-Object oder Splatting mit festen
    Werten zusammen, gilt dasselbe wie fuer den ausgeschriebenen Befehl ($p = '...'; Remove-Item $p -Recurse -Force). Bei
    mehreren moeglichen Werten reicht ein gefaehrlicher. Ein unbekannter Wert blockiert nicht. Ist ein Ziel nur offen, weil die
    Aufloesung ihre Grenze erreicht (sehr viele Kombinationen), blockiert der Befehl. Dasselbe gilt fuer festen Text, den iex,
    pwsh -c oder [scriptblock]::Create('...') ausfuehrt (#326). Zwei Grenzen: Im Bash-Werkzeug loest der Waechter in pwsh -c '...'
    ueber 20.000 Zeichen keine Werte auf. Und eine Variable, die ausserhalb des Textes gesetzt ist, bleibt in einfachen
    Anfuehrungszeichen unbekannt ($d = '...'; iex 'Remove-Item $d ...'). Feste Werte sind auch $env:X = '...' und der Standardwert in
    & { param($p = '...') ... } ohne Argumente. Der Standardwert einer Funktion oder von & $s bleibt unbekannt, jeder Aufruf kann ihn
    ersetzen.

    Die Liste der geschuetzten Ordner steht nur in Get-RootDeleteTarget (HookHelpers.ps1). Die Formen prueft
    DestructiveCommand.ps1 je ausgefuehrtem Befehl, die Textmuster in BashCommand.ps1 und HookHelpers.ps1 bleiben das Netz.

    Text als Daten (siehe BashCommand.ps1):
        Kommentare sowie Text in Anfuehrungszeichen und Heredocs von Datenbefehlen (git commit, gh, grep, rg, echo,
        cat > datei, python mit Heredoc, Select-String, Write-Output ...) blockieren nicht, auch neben einem
        unbekannten Programm (dotnet build && git commit -m "..."). Sie zaehlen wieder, wenn im Befehl etwas Text ausfuehrt
        (bash, eval, ssh, xargs, python -c, Skriptdatei ...) oder die Ausgabe an ein anderes Programm geht.
        Harmlos sind auch git push origin +branch --dry-run, python -c "print('...')" mit festem Text und der Suchausdruck in
        dotnet test --filter "..." (#315). Ein riskanter Befehl im Prompt von claude -p blockiert immer: Frage und Auftrag lassen sich
        am Text nicht sicher unterscheiden.
        Im PowerShell-Werkzeug blockiert auch Text nicht, der nur in eine Datei geschrieben wird ('...' | Set-Content x.md),
        solange daneben nur Befehle von einer kurzen Liste laufen (Dateien schreiben, git, gh issue/pr, Ausgabe).

    Eine Allowlist gibt es nicht mehr: rm -rf node_modules, bin/, obj/ und git push --force-with-lease treffen kein
    Muster, und ein erlaubter Teil hebt die Pruefung der uebrigen Teile nicht auf.

    Break-Glass:
        Setze KAGENTS_DESTRUCTIVE_BYPASS=1 in der Shell, um alle Pruefungen zu umgehen.
        Jeder Bypass-Vorgang wird im Log protokolliert.

.PARAMETER DefineOnly
    Nur die Funktionen laden, nichts pruefen. So bindet pre_tool_use.ps1 diese Datei ein (#306).

.NOTES
    Hook-Typ:    PreToolUse
    Matcher:     Bash|PowerShell
    Exit-Code 0 + JSON {"decision":"block","reason":"..."}: Kommando blockiert.
    Exit-Code 0 (kein Output):                              Kommando zugelassen.
#>
param([switch]$DefineOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-DestructiveCommandGuard {
    <#
    .SYNOPSIS
        Prueft einen Shell-Befehl auf destruktive Kommandos. Liefert die Begruendung der Blockade oder nichts.
    .DESCRIPTION
        Ohne HookHelpers.ps1 (fehlt oder defekt) blockiert jedes riskante Wort.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$HookData)

    if (-not (Test-Path Function:Get-DestructivePattern)) {
        if ($env:KAGENTS_DESTRUCTIVE_BYPASS -eq '1' -or "$($HookData['tool_name'])" -notin 'Bash', 'PowerShell') { return }
        $toolInput = $HookData['tool_input']
        $text = if ($toolInput -is [System.Collections.IDictionary]) { "$($toolInput['command'])" } else { "$toolInput" }
        # Grob und breiter als Test-DestructiveHint
        $words = '(?i)\brm\b|remove-item|\b(?:ri|rd|del|rmdir|erase)\b|drop|truncate|777|rwx|mkfs|\bdd\b|/dev/|--force|--ha|\bpush\b|-delete\b|format-volume|\bclean\b|encodedcommand'
        if ($text -match $words) {
            "Destructive Command Guard: genaue Pruefung nicht verfuegbar (HookHelpers.ps1 fehlt oder ist defekt), und der Befehl enthaelt ein riskantes Wort ('$($Matches[0])'). Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
        }
        return
    }

    # Nur Bash- und PowerShell-Tool-Aufrufe pruefen, Befehl aus beiden Werkzeugen lesen
    $command = Get-ShellToolCommand -HookData $HookData
    if (-not $command) { return }

    # --- Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1 ---
    if ($env:KAGENTS_DESTRUCTIVE_BYPASS -eq '1') {
        Write-GuardEvent -EventName 'destructive_guard_bypass' -HookData $HookData
        return
    }

    # --- Pruefung (Get-DestructivePattern in HookHelpers.ps1) ---
    # Laedt die Zerlegung nur bei einem Hinweis. Scheitert sie, blockiert jeder Befehl mit Hinweis.
    # Ein Hook, der mit einem Fehler endet, blockiert nicht: deshalb zaehlt jeder Fehler als Fund.
    $patternName = try { Get-DestructivePattern -Command $command -PowerShell:($HookData['tool_name'] -eq 'PowerShell') } catch { 'Pruefung fehlgeschlagen' }
    if (-not $patternName) { return }
    "Destructive Command Guard: Potenziell destruktives Kommando erkannt ('$patternName'). Pruefe den Befehl sorgfaeltig. Break-Glass: KAGENTS_DESTRUCTIVE_BYPASS=1"
    # Block-Vorgang notieren (ohne Befehlstext)
    Write-GuardEvent -EventName 'destructive_guard_block' -HookData $HookData -PatternName $patternName
}

if ($DefineOnly) { return }

# --- HookHelpers.ps1 laden. Fehlt die Datei oder ist sie defekt, prueft Invoke-DestructiveCommandGuard nur grob ---
try {
    . (Join-Path $PSScriptRoot 'HookHelpers.ps1')
    if (-not (Test-Path Function:Get-DestructivePattern) -or -not (Test-Path Function:Write-BlockAnswer)) { throw 'HookHelpers.ps1 ist unvollstaendig' }
} catch {
    $raw = [Console]::In.ReadToEnd()
    $hookData = try { $raw | ConvertFrom-Json -AsHashtable } catch { $null }
    # Nicht lesbar: der ganze Text zaehlt als Befehl
    if ($hookData -isnot [hashtable]) { $hookData = @{ tool_name = 'Bash'; tool_input = $raw } }
    if (Test-Path Function:Get-DestructivePattern) { Remove-Item Function:Get-DestructivePattern }
    foreach ($reason in (Invoke-DestructiveCommandGuard -HookData $hookData)) {
        Write-Output (ConvertTo-Json ([ordered]@{ decision = 'block'; reason = $reason }) -Compress)
    }
    exit 0
}
Invoke-DestructiveCommandGuard -HookData (Read-HookStdin) | Write-BlockAnswer
exit 0
