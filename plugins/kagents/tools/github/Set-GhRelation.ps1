#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Setzt und entfernt Blocker-Relationen ("blocked by") und Labels an GitHub-Issues und liest den Zustand zur Prüfung zurück.

.DESCRIPTION
    Genau eine Betriebsart pro Aufruf (deutsche Aliase in Klammern):
      -AddBlocker (-BlockerSetzen)       -Number <n> -Blocker <m>   #n ist durch #m blockiert
      -RemoveBlocker (-BlockerEntfernen) -Number <n> -Blocker <m>   Relation wieder entfernen
      -AddLabel (-LabelSetzen)           -Number <n> -Label <name>  Label setzen
      -RemoveLabel (-LabelEntfernen)     -Number <n> -Label <name>  Label entfernen

    Jede Betriebsart liest zuerst den Ist-Zustand und schreibt nur, wenn der Zielzustand fehlt
    (idempotent: sonst Meldung und Exitcode 0 ohne Schreibaufruf). Danach liest ein zweiter,
    unabhängiger `gh api`-Aufruf die Liste zurück. Die Nutzlast geht als JSON-Datei ohne BOM per
    `gh api --input`; `issue_id` ist eine Zahl (als Zeichenkette antwortet die API mit 422).

    Regeln:
      * Phasen-Labels setzt nur ReleaseFlow: -AddLabel bricht für die Labels aus -ProtectedLabels
        (Standard phase:in-alpha, phase:in-beta) vor jedem gh-Aufruf ab; geprüft wird noch einmal
        gegen den Namen, den das Repository zurückliefert. Entfernen ist erlaubt (Heilung einer
        Fehlzuweisung). `-ProtectedLabels @()` hebt die Sperre auf.
      * Ein Issue blockiert sich nicht selbst (-Number gleich -Blocker): Abbruch.
      * -AddLabel prüft, ob es das Label im Repository gibt (404 → Abbruch), sonst würde ein
        Tippfehler ein neues Label anlegen. Gesendet wird die Schreibweise des Repositories.
      * Zustand, Milestone und Text eines Issues ändert das Skript nie.

    REST-Endpunkte (docs.github.com, REST "Issue dependencies" und "Labels"):
      GET|POST repos/<repo>/issues/<n>/dependencies/blocked_by       POST: {"issue_id": <interne Kennung von #m>}
      DELETE   repos/<repo>/issues/<n>/dependencies/blocked_by/<id>  <id> = interne Kennung (Feld `id`), nicht die Nummer
      GET|POST repos/<repo>/issues/<n>/labels                        POST: {"labels": ["<name>"]}
      DELETE   repos/<repo>/issues/<n>/labels/<name URL-kodiert>
      GET      repos/<repo>/labels/<name URL-kodiert>                Vorprüfung bei -AddLabel
      GET      repos/<repo>/issues/<m>                               interne Kennung von #m (long)
    Listen werden seitenweise gelesen (per_page=100, höchstens zehn Seiten).

.PARAMETER Number
    Nummer des Issues, an dem geschrieben wird. Alias: -Nummer.

.PARAMETER Blocker
    Nummer des blockierenden Issues (Betriebsarten für Blocker).

.PARAMETER Label
    Name des Labels (Betriebsarten für Labels). Gross-/Kleinschreibung ist beim Vergleich unerheblich.

.PARAMETER ProtectedLabels
    Labels, die -AddLabel nie setzt. Standard: phase:in-alpha, phase:in-beta. Keine Sperre: -ProtectedLabels @()
    (in PowerShell) bzw. -ProtectedLabels '' (bei Aufruf über pwsh -File).

.PARAMETER Repository
    Owner/Name. Ohne Angabe gilt das Repository des Arbeitsordners bzw. GH_REPO (entscheidet gh).

.EXAMPLE
    ./Set-GhRelation.ps1 -AddBlocker -Number 12 -Blocker 10

.EXAMPLE
    ./Set-GhRelation.ps1 -RemoveLabel -Number 12 -Label phase:in-beta

.EXAMPLE
    ./Set-GhRelation.ps1 -AddLabel -Number 12 -Label bug -Repository Owner/Name

.NOTES
    Exitcodes: 0 Ok (Zielzustand erreicht und zurückgelesen, oder schon vorhanden) | 1 Abweichung
    (geschrieben, aber die Rückleseliste zeigt den Zielzustand nicht; auch: PowerShell kann
    Parameter nicht binden) | 2 Abgebrochen (Vorprüfung, nichts geschrieben) | 3 Fehler
    (gh-Aufruf gescheitert, auch 404 für eine unbekannte Nummer, oder unerwarteter Fehler).
#>

# Kein [Parameter(Mandatory)]: Die Tests laden die Datei per Dot-Source. Die Vollständigkeit prüft der Einstieg.
# Die Schalter liest der Einstieg über $PSBoundParameters (Unterdrückung von PSReviewUnusedParameter).
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param(
    [Alias('BlockerSetzen')][switch] $AddBlocker,
    [Alias('BlockerEntfernen')][switch] $RemoveBlocker,
    [Alias('LabelSetzen')][switch] $AddLabel,
    [Alias('LabelEntfernen')][switch] $RemoveLabel,

    [Alias('Nummer')][int] $Number,
    [int] $Blocker,
    [string] $Label,
    [string[]] $ProtectedLabels = @('phase:in-alpha', 'phase:in-beta'),

    [string] $Repository
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'GhCommon.ps1')

# --- Hilfen -----------------------------------------------------------------------------------

function New-GhIssueResult {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Status,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][string] $Message
    )

    New-GhResult -Status $Status -Number $Number -Url "https://github.com/$Repository/issues/$Number" -Message $Message
}

# Phasen-Labels setzt nur ReleaseFlow; Vergleich ohne Beachtung der Schreibweise, nach Trim.
function Test-GhProtectedLabel {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Label, [AllowEmptyCollection()][string[]] $Protected = @())

    foreach ($name in $Protected) { if ([string]::Equals($Label.Trim(), $name.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) { return $true } }
    return $false
}

# GitHub-Labelnamen sind ohne Beachtung der Schreibweise eindeutig, ein unsichtbares Zeichen macht einen anderen Namen.
function Find-GhListLabel {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][object[]] $Items, [Parameter(Mandatory)][string] $Label)

    @($Items) | Where-Object { $null -ne $_ -and [string]::Equals([string](Get-GhProperty $_ 'name'), $Label, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
}

function Find-GhListBlocker {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][object[]] $Items, [Parameter(Mandatory)][int] $Number)

    @($Items) | Where-Object { $null -ne $_ -and [string](Get-GhProperty $_ 'number') -eq "$Number" } | Select-Object -First 1
}

# Liest eine Liste seitenweise (per_page=100). Eine bei 100 abgeschnittene Liste würde nach dem
# Schreiben fälschlich "fehlt" melden; mehr als zehn volle Seiten gelten als Fehler.
function Get-GhList {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Endpoint, [scriptblock] $Invoker)

    $all = [System.Collections.Generic.List[object]]::new()
    for ($page = 1; $page -le 10; $page++) {
        $answer = Invoke-GhApi -Method GET -Endpoint "${Endpoint}?per_page=100&page=$page" -Invoker $Invoker
        if (-not $answer.Success) { return [pscustomobject]@{ Success = $false; Items = $null; HttpStatus = (Get-GhProperty $answer 'HttpStatus'); Message = $answer.Message } }
        $items = @(@($answer.Data) | Where-Object { $null -ne $_ })
        $all.AddRange([object[]]$items)
        if ($items.Count -lt 100) { return [pscustomobject]@{ Success = $true; Items = $all.ToArray(); HttpStatus = $null; Message = 'OK' } }
    }
    return [pscustomobject]@{ Success = $false; Items = $null; HttpStatus = $null; Message = "gh api GET $Endpoint lieferte mehr als 1000 Einträge, die Liste ist unvollständig." }
}

# Interne Kennung (Feld id, long) eines Issues: POST an blocked_by verlangt sie, nicht die Nummer.
function Get-GhIssueId {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Repository, [Parameter(Mandatory)][int] $Number, [scriptblock] $Invoker)

    $answer = Invoke-GhApi -Method GET -Endpoint "repos/$Repository/issues/$Number" -Invoker $Invoker
    if (-not $answer.Success) {
        $why = if ((Get-GhProperty $answer 'HttpStatus') -eq 404) { "Issue #$Number wurde nicht gefunden (HTTP 404)" } else { "Issue #$Number konnte nicht gelesen werden" }
        return [pscustomobject]@{ Success = $false; Id = $null; Message = "${why}: $($answer.Message)" }
    }
    $id = Get-GhProperty $answer.Data 'id'
    if ($null -eq $id) { return [pscustomobject]@{ Success = $false; Id = $null; Message = "Die Antwort zu Issue #$Number enthält keine interne Kennung (id)." } }
    return [pscustomobject]@{ Success = $true; Id = [long]$id; Message = 'OK' }
}

# Gemeinsamer Ablauf aller vier Betriebsarten: Liste lesen → Zielzustand schon erreicht? → schreiben
# → Liste erneut lesen. Find: { param($items) → Eintrag oder $null }. Want: Eintrag soll danach da sein.
# Write: { param($entry) → Ergebnis von Invoke-GhApi }. Die Blöcke sehen die Variablen des Aufrufers.
function Update-GhRelationList {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Op,
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][string] $ListEndpoint,
        [Parameter(Mandatory)][scriptblock] $Find,
        [Parameter(Mandatory)][bool] $Want,
        [Parameter(Mandatory)][string] $Subject,
        [Parameter(Mandatory)][scriptblock] $Write,
        [scriptblock] $Invoker
    )

    $result = { param($status, $message) New-GhIssueResult -Status $status -Number $Number -Repository $Repository -Message "${Op}: $message" }
    $before = Get-GhList -Endpoint $ListEndpoint -Invoker $Invoker
    if (-not $before.Success) {
        $notFound = if ($before.HttpStatus -eq 404) { " Issue #$Number wurde nicht gefunden (HTTP 404)." }
        return & $result Failed "Die Liste von #$Number konnte nicht gelesen werden.$notFound $($before.Message)"
    }
    $entry = & $Find $before.Items
    if (($null -ne $entry) -eq $Want) {
        return & $result Ok $(if ($Want) { "bereits vorhanden: $Subject. Es wurde nichts geschrieben." } else { "nicht vorhanden: $Subject, nichts zu entfernen. Es wurde nichts geschrieben." })
    }

    $written = & $Write $entry
    if (-not $written.Success) { return & $result Failed "$Subject konnte nicht geschrieben werden: $($written.Message)" }

    $after = Get-GhList -Endpoint $ListEndpoint -Invoker $Invoker
    if (-not $after.Success) { return & $result Failed "Rückleseabfrage fehlgeschlagen, vermutlich geschrieben, an #$Number nachsehen: $($after.Message)" }
    if (($null -ne (& $Find $after.Items)) -eq $Want) {
        return & $result Ok $(if ($Want) { "$Subject ist gesetzt (zurückgelesen)." } else { "$Subject ist entfernt (zurückgelesen)." })
    }
    return & $result Mismatch $(if ($Want) { "ABWEICHUNG: $Subject fehlt nach dem Schreiben. An #$Number nachsehen." } else { "ABWEICHUNG: $Subject steht nach dem Entfernen weiterhin da. An #$Number nachsehen." })
}

# --- Betriebsarten ----------------------------------------------------------------------------

function Add-GhBlocker {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Repository, [Parameter(Mandatory)][int] $Number, [Parameter(Mandatory)][int] $Blocker, [scriptblock] $Invoker)

    if ($Number -eq $Blocker) { return New-GhIssueResult -Status Aborted -Number $Number -Repository $Repository -Message "-AddBlocker: Ein Issue kann sich nicht selbst blockieren (#$Number). Es wurde nichts geschrieben." }
    $list = "repos/$Repository/issues/$Number/dependencies/blocked_by"
    Update-GhRelationList -Op '-AddBlocker' -Repository $Repository -Number $Number -ListEndpoint $list -Want $true -Invoker $Invoker `
        -Subject "#$Number ist durch #$Blocker blockiert" `
        -Find { param($items) Find-GhListBlocker -Items $items -Number $Blocker } `
        -Write {
        $target = Get-GhIssueId -Repository $Repository -Number $Blocker -Invoker $Invoker
        if (-not $target.Success) { return $target }
        Invoke-GhApi -Method POST -Endpoint $list -PayloadJson (ConvertTo-GhJsonPayload ([ordered]@{ issue_id = [long]$target.Id })) -Invoker $Invoker
    }
}

function Remove-GhBlocker {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Repository, [Parameter(Mandatory)][int] $Number, [Parameter(Mandatory)][int] $Blocker, [scriptblock] $Invoker)

    if ($Number -eq $Blocker) { return New-GhIssueResult -Status Aborted -Number $Number -Repository $Repository -Message "-RemoveBlocker: Ein Issue kann sich nicht selbst blockieren (#$Number). Es wurde nichts geschrieben." }
    $list = "repos/$Repository/issues/$Number/dependencies/blocked_by"
    Update-GhRelationList -Op '-RemoveBlocker' -Repository $Repository -Number $Number -ListEndpoint $list -Want $false -Invoker $Invoker `
        -Subject "die Relation #$Number blockiert durch #$Blocker" `
        -Find { param($items) Find-GhListBlocker -Items $items -Number $Blocker } `
        -Write {
        param($entry)
        $id = Get-GhProperty $entry 'id'
        if ($null -eq $id) { return [pscustomobject]@{ Success = $false; Message = 'Der Listeneintrag trägt keine interne Kennung (id).' } }
        Invoke-GhApi -Method DELETE -Endpoint "$list/$id" -Invoker $Invoker
    }
}

function Add-GhLabel {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Label,
        [AllowEmptyCollection()][string[]] $Protected = @('phase:in-alpha', 'phase:in-beta'),
        [scriptblock] $Invoker
    )

    $abort = { param($m) New-GhIssueResult -Status Aborted -Number $Number -Repository $Repository -Message "-AddLabel: $m Es wurde nichts geschrieben." }
    $name = $Label.Trim()
    if (-not $name) { return & $abort 'Der Labelname ist leer.' }
    if (Test-GhProtectedLabel -Label $name -Protected $Protected) { return & $abort "Das Label '$name' ist gesperrt: Phasen-Labels setzt nur ReleaseFlow (Sperrliste -ProtectedLabels)." }

    # Existenzprüfung: ein unbekannter Name würde sonst still als neues Label angelegt
    $repoLabel = Invoke-GhApi -Method GET -Endpoint "repos/$Repository/labels/$([System.Uri]::EscapeDataString($name))" -Invoker $Invoker
    if (-not $repoLabel.Success) {
        if ((Get-GhProperty $repoLabel 'HttpStatus') -eq 404) { return & $abort "Das Label '$name' gibt es im Repository $Repository nicht (HTTP 404)." }
        return New-GhIssueResult -Status Failed -Number $Number -Repository $Repository -Message "-AddLabel: Das Label '$name' konnte im Repository nicht gelesen werden: $($repoLabel.Message)"
    }
    $canonical = [string](Get-GhProperty $repoLabel.Data 'name')
    if (-not $canonical) { $canonical = $name }
    # Gesendet wird der Name aus der Repo-Antwort, nicht die Eingabe: auch ihn gegen die Sperre prüfen
    if (Test-GhProtectedLabel -Label $canonical -Protected $Protected) { return & $abort "Das Repository löst '$name' zu '$canonical' auf, und Phasen-Labels setzt nur ReleaseFlow." }

    $list = "repos/$Repository/issues/$Number/labels"
    Update-GhRelationList -Op '-AddLabel' -Repository $Repository -Number $Number -ListEndpoint $list -Want $true -Invoker $Invoker `
        -Subject "das Label '$canonical' an #$Number" `
        -Find { param($items) Find-GhListLabel -Items $items -Label $canonical } `
        -Write { Invoke-GhApi -Method POST -Endpoint $list -PayloadJson (ConvertTo-GhJsonPayload ([ordered]@{ labels = @($canonical) })) -Invoker $Invoker }
}

function Remove-GhLabel {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Repository, [Parameter(Mandatory)][int] $Number, [Parameter(Mandatory)][AllowEmptyString()][string] $Label, [scriptblock] $Invoker)

    $name = $Label.Trim()
    if (-not $name) { return New-GhIssueResult -Status Aborted -Number $Number -Repository $Repository -Message '-RemoveLabel: Der Labelname ist leer. Es wurde nichts geschrieben.' }
    $list = "repos/$Repository/issues/$Number/labels"
    Update-GhRelationList -Op '-RemoveLabel' -Repository $Repository -Number $Number -ListEndpoint $list -Want $false -Invoker $Invoker `
        -Subject "das Label '$name' an #$Number" `
        -Find { param($items) Find-GhListLabel -Items $items -Label $name } `
        -Write {
        param($entry)
        # Im Pfad steht der Name in der Schreibweise, die der Issue trägt
        Invoke-GhApi -Method DELETE -Endpoint "$list/$([System.Uri]::EscapeDataString([string](Get-GhProperty $entry 'name')))" -Invoker $Invoker
    }
}

# --- Einstieg: nur bei direktem Aufruf, nicht beim Dot-Sourcen --------------------------------

if ($MyInvocation.InvocationName -ne '.') {
    $usage = [ordered]@{
        AddBlocker    = @{ Needs = 'Number', 'Blocker'; Call = '-AddBlocker -Number <n> -Blocker <m>' }
        RemoveBlocker = @{ Needs = 'Number', 'Blocker'; Call = '-RemoveBlocker -Number <n> -Blocker <m>' }
        AddLabel      = @{ Needs = 'Number', 'Label'; Call = '-AddLabel -Number <n> -Label <name> [-ProtectedLabels a,b]' }
        RemoveLabel   = @{ Needs = 'Number', 'Label'; Call = '-RemoveLabel -Number <n> -Label <name>' }
    }
    $modes = @($usage.Keys | Where-Object { $PSBoundParameters[$_] })
    if ($modes.Count -ne 1) {
        Write-Output "Aufruf: genau EINE Betriebsart wählen: -$($usage.Keys -join ' | -'). Siehe Get-Help <Pfad>/Set-GhRelation.ps1 -Full."
        exit 2
    }
    $mode = $modes[0]
    if (@($usage[$mode].Needs | Where-Object { -not (Get-Variable -Name $_ -ValueOnly) }).Count) {
        Write-Output "Aufruf: $($usage[$mode].Call) [-Repository Owner/Name]"
        exit 2
    }

    try {
        $repo = Resolve-GhRepository -Repository $Repository
        if (-not $repo.Repository) { Write-Output $repo.Message; exit 2 }
        $result = switch ($mode) {
            'AddBlocker' { Add-GhBlocker -Repository $repo.Repository -Number $Number -Blocker $Blocker }
            'RemoveBlocker' { Remove-GhBlocker -Repository $repo.Repository -Number $Number -Blocker $Blocker }
            'AddLabel' { Add-GhLabel -Repository $repo.Repository -Number $Number -Label $Label -Protected $ProtectedLabels }
            'RemoveLabel' { Remove-GhLabel -Repository $repo.Repository -Number $Number -Label $Label }
        }
    }
    catch {
        Write-Output "Unerwarteter Fehler: $($_.Exception.Message)"
        exit 3
    }
    Write-GhResult -Result $result
    exit (Get-GhExitCode -Status $result.Status)
}
