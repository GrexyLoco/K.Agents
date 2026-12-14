#Requires -Version 7.4
Set-StrictMode -Version Latest

function Measure-Growth {
    <#
    .SYNOPSIS
        Verhaeltnis der Laufzeit bei vierfacher Menge: linear etwa 4, quadratisch etwa 16. Tests pruefen auf unter 8:
        das faellt schon auf, wenn ein Drittel des kleinen Laufs quadratisch ist.
    .DESCRIPTION
        Ein einzelner kurzer Lauf schwankt durch JIT, Speicherbereinigung und fremde Last um ein Vielfaches (#308). Deshalb
        waechst die Menge, bis der kleine Lauf mindestens MinimumMs dauert, und es zaehlt je Groesse der schnellste Lauf.
        Stoerungen machen einen Lauf nur langsamer, das Minimum liegt also nahe am wahren Aufwand.
        Der grosse Lauf kommt zuerst und beide wechseln sich ab: sonst misst der kleine noch nicht optimierten Code, und
        quadratischer Aufwand saehe linear aus.
    .PARAMETER Run
        Bekommt die Menge und liefert die Dauer in Millisekunden.
    #>
    [CmdletBinding()]
    [OutputType([double])]
    param([Parameter(Mandatory)][scriptblock]$Run, [Parameter(Mandatory)][int]$Count, [int]$Repeat = 5, [int]$MinimumMs = 40)

    $fastest = { param([int]$Size, [int]$Times) (1..$Times | ForEach-Object { [double](& $Run $Size) } | Measure-Object -Minimum).Minimum }
    $null = & $Run $Count
    $time = & $fastest $Count 2
    # Hoechstens achtfache Menge, sonst kosten sehr schnelle Pruefungen zu viel Speicher
    for ($i = 0; $i -lt 3 -and $time -lt $MinimumMs; $i++) { $Count *= 2; $time = & $fastest $Count 2 }
    # Lange Laeufe schwanken anteilig kaum
    if ($time -gt 200) { $Repeat = [math]::Min($Repeat, 2) }
    $small = $large = [double]::MaxValue
    for ($i = 0; $i -lt $Repeat; $i++) {
        $large = [math]::Min($large, [double](& $Run (4 * $Count)))
        $small = [math]::Min($small, [double](& $Run $Count))
    }
    Write-Information "Menge ${Count}: $([math]::Round($small, 1)) ms, vierfach $([math]::Round($large, 1)) ms" -InformationAction Continue
    $large / $small
}
