#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Schreibt Texte von Issues, Pull Requests und Kommentaren sicher nach GitHub und liest sie zur Prüfung zurück.

.DESCRIPTION
    Der Text kommt immer aus einer UTF-8-Datei (Ausnahme: -Title darf wörtlicher Text sein), geht als
    JSON-Datei ohne BOM per `gh api --input` an GitHub und wird über einen zweiten `gh api`-Aufruf
    zurückgelesen und verglichen (CRLF und LF gelten als gleich). So gehen Umlaute, Emoji und
    mehrzeiliger Text nicht durch Konsole, Variable oder Kodierung verloren.

    Vor jedem gh-Aufruf wird abgebrochen (Exitcode 2, nichts geschrieben), wenn eine Textdatei leer,
    kein gültiges UTF-8 oder als UTF-16/32 gespeichert ist, wenn -After nicht genau einmal vorkommt
    oder wenn eine Referenzliste gegen die ReleaseFlow-Regel verstößt: Ein Schlüsselwort je Nummer
    (`Closes #1, Closes #2`) funktioniert in `alpha-release.yml` und `beta-release.yml`;
    `beta-release.yml` labelt bei einer Aufzählung (`Refs #1, #2`, `Closes #1, and #2`) nur die erste
    Nummer. Codespans, Codeblöcke und Zitatzeilen zählen nicht. Auch -Labels mit einem Label aus
    -ProtectedLabels bricht ab: Phasen-Labels setzt nur ReleaseFlow.

    Genau eine Betriebsart pro Aufruf (deutsche Aliase in Klammern):
      -New (-Neu)                       Issue anlegen: -Title -TextFile [-Labels] [-Milestone]
      -Comment (-Kommentar)             Kommentar anhängen: -Number -TextFile
      -Replace (-Ersetzen)              Text ersetzen: -Number -TextFile [-Title]
      -InsertAfter (-ZeileEinfuegen)    Zeilen nach einer Ankerzeile einfügen: -Number -After -Lines
      -ReplaceComment (-KommentarErsetzen)  Kommentar ersetzen: -CommentId -TextFile

.PARAMETER Title
    Titel: Pfad einer Datei oder wörtlicher Text. Ein Wert, der auf .md/.txt/.markdown endet, aber
    nicht existiert, bricht ab (sonst würde ein Tippfehler zum Titel). Alias: -Titel.

.PARAMETER TextFile
    Pfad der UTF-8-Datei mit dem Text. Alias: -Text.

.PARAMETER Number
    Nummer des Issues oder Pull Requests. Alias: -Nummer.

.PARAMETER CommentId
    Kennung des Kommentars (long). Alias: -KommentarId.

.PARAMETER After
    Ankerzeile für -InsertAfter. Sie muss (getrimmt, Zeichen für Zeichen) genau einmal im Text stehen. Alias: -Nach.

.PARAMETER Lines
    Pfad der Datei mit den einzufügenden Zeilen. Alias: -Zeilen.

.PARAMETER Labels
    Labels für -New. Sie werden zurückgelesen: Fehlt eines, meldet das Skript eine Abweichung (Exitcode 1),
    denn GitHub verwirft Labels ohne Meldung, wenn das Push-Recht fehlt.

.PARAMETER ProtectedLabels
    Labels, die -Labels nie setzt. Standard: phase:in-alpha, phase:in-beta. Keine Sperre: -ProtectedLabels @()
    (in PowerShell) bzw. -ProtectedLabels '' (bei Aufruf über pwsh -File).

.PARAMETER Milestone
    Titel des Milestones für -New (z. B. v1.2.0). Das Skript löst ihn zur Nummer auf.

.PARAMETER Repository
    Owner/Name. Ohne Angabe gilt das Repository des Arbeitsordners bzw. GH_REPO (entscheidet gh).

.EXAMPLE
    ./Set-GhText.ps1 -New -Title 'fix: Beispiel' -TextFile ./issue.md -Labels bug -Milestone v1.2.0

.EXAMPLE
    ./Set-GhText.ps1 -Replace -Number 12 -TextFile ./pr-text.md

.EXAMPLE
    ./Set-GhText.ps1 -InsertAfter -Number 12 -After '## Ziel' -Lines ./zusatz.md

.NOTES
    Exitcodes: 0 Ok (zurückgelesen identisch) | 1 Abweichung (geschrieben, aber der Rücklesetext
    weicht ab; auch: PowerShell kann Parameter nicht binden, nur bei Aufruf über `pwsh -File`, in einer
    Sitzung mit `& Skript` kommt stattdessen eine Ausnahme) | 2 Abgebrochen (Vorprüfung, nichts
    geschrieben) | 3 Fehler (gh-Aufruf gescheitert oder unerwarteter Fehler).
#>

# Kein [Parameter(Mandatory)]: Die Tests laden die Datei per Dot-Source, ein Pflichtparameter
# würde dort nachfragen. Die Vollständigkeit prüft der Einstieg unten. Die Schalter der Betriebsarten liest
# der Einstieg über $PSBoundParameters, daher die Unterdrückung von PSReviewUnusedParameter.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param(
    [Alias('Neu')][switch] $New,
    [Alias('Kommentar')][switch] $Comment,
    [Alias('Ersetzen')][switch] $Replace,
    [Alias('ZeileEinfuegen')][switch] $InsertAfter,
    [Alias('KommentarErsetzen')][switch] $ReplaceComment,

    [Alias('Titel')][string] $Title,
    [Alias('Text')][string] $TextFile,
    [string[]] $Labels,
    [string[]] $ProtectedLabels = @('phase:in-alpha', 'phase:in-beta'),
    [string] $Milestone,

    [Alias('Nummer')][int] $Number,
    [Alias('KommentarId')][long] $CommentId,
    [Alias('Nach')][string] $After,
    [Alias('Zeilen')][string] $Lines,

    [string] $Repository
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'GhCommon.ps1')

# --- Vorprüfungen -----------------------------------------------------------------------------

# Referenzliste: jede Nummer nach einem Schlüsselwort braucht ihr eigenes Schlüsselwort (beta-release.yml
# labelt bei einer Aufzählung nur die erste Nummer, alpha-release.yml läse sie).
# Erkannt wird nur eine Kette, die unmittelbar nach einem Schlüsselwort beginnt; "PR #123" im
# Fließtext oder "Refs #1 (siehe auch #2)" sind keine Kette.
function Test-GhReferenceKeyword {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)

    $keyword = 'close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?'
    $chain = "(?i)(?:$keyword)[ :]*#\d+(?:\s*,\s*(?:and\s+)?(?:(?:$keyword)[ :]*)?#\d+)*"
    # Codeblöcke, Codespans und Zitatzeilen sind keine Zusagen
    $clean = [regex]::Replace($Text, '(?s)```.*?```', ' ')
    $clean = [regex]::Replace($clean, '`[^`]*`', ' ')
    $clean = [regex]::Replace($clean, '(?m)^\s*>.*$', ' ')

    $naked = foreach ($link in [regex]::Matches($clean, $chain)) {
        foreach ($item in [regex]::Matches($link.Value, "(?i)((?:$keyword)[ :]*)?#(\d+)")) {
            if (-not $item.Groups[1].Value) { [int]$item.Groups[2].Value }
        }
    }
    $naked = [int[]]@($naked | Sort-Object -Unique)
    if ($naked.Count -eq 0) { return [pscustomobject]@{ Status = 'Ok'; NakedNumbers = $naked; Message = 'OK' } }
    return [pscustomobject]@{
        Status       = 'Finding'
        NakedNumbers = $naked
        Message      = "Ohne eigenes Schlüsselwort: $(($naked | ForEach-Object { "#$_" }) -join ', '). Jede Nummer in einer " +
        "Referenzliste braucht ihr eigenes Schlüsselwort ('Closes #1, Closes #2'): Das funktioniert in alpha-release.yml und " +
        'beta-release.yml von ReleaseFlow; beta-release.yml labelt bei einer Aufzählung nur die erste Nummer. Es wurde nichts geschrieben.'
    }
}

# Liest eine Textdatei und prüft die Referenzregel. Problem ist gesetzt, wenn abzubrechen ist.
function Get-GhCheckedText {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Role)

    $file = Read-GhTextFile -Path $Path -Role $Role
    if (-not $file.Success) { return [pscustomobject]@{ Text = $null; Problem = $file.Message } }
    $refs = Test-GhReferenceKeyword -Text $file.Text
    return [pscustomobject]@{ Text = $file.Text; Problem = $(if ($refs.Status -ne 'Ok') { $refs.Message }) }
}

# Titel = Datei oder wörtlicher Text. Ein Wert, der wie ein Dateipfad endet und fehlt, bricht ab.
function Resolve-GhTitleValue {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Value)

    if (Test-Path -LiteralPath $Value -PathType Leaf) {
        $file = Read-GhTextFile -Path $Value -Role '-Title'
        if (-not $file.Success) { return [pscustomobject]@{ Success = $false; Title = $null; Message = $file.Message } }
        return [pscustomobject]@{ Success = $true; Title = (ConvertTo-GhNormalizedText $file.Text).TrimEnd("`n"); Message = 'OK' }
    }
    if ($Value -match '\.(md|txt|markdown)$') {
        return [pscustomobject]@{
            Success = $false
            Title   = $null
            Message = "Der Titel-Wert '$Value' sieht wie ein Dateipfad aus (.md/.txt/.markdown), wurde aber nicht gefunden. " +
            'Pfad prüfen (relative Pfade zählen ab dem aktuellen Ort) oder den Wortlaut ändern. Es wurde nichts geschrieben.'
        }
    }
    return [pscustomobject]@{ Success = $true; Title = $Value; Message = 'OK' }
}

# Milestone-Titel → Nummer (die REST-API verlangt die Nummer)
function Resolve-GhMilestoneNumber {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string] $Repository, [Parameter(Mandatory)][string] $Title, [scriptblock] $Invoker)

    $answer = Invoke-GhApi -Method GET -Endpoint "repos/$Repository/milestones?state=all&per_page=100" -Invoker $Invoker
    if (-not $answer.Success) { return [pscustomobject]@{ Success = $false; Number = $null; Message = "Milestones konnten nicht gelesen werden: $($answer.Message)" } }
    $hits = @(@($answer.Data) | Where-Object { [string]::Equals([string]$_.title, $Title, [System.StringComparison]::Ordinal) })
    if ($hits.Count -ne 1) {
        return [pscustomobject]@{ Success = $false; Number = $null; Message = "Milestone '$Title' wurde nicht eindeutig gefunden (Treffer: $($hits.Count)). Es wurde nichts angelegt." }
    }
    return [pscustomobject]@{ Success = $true; Number = [int]$hits[0].number; Message = 'OK' }
}

# Fügt NewLines nach der genau einmal vorkommenden Ankerzeile ein. Ordinal verglichen: ein
# unsichtbares Zeichen macht eine andere Zeile (dann Abbruch statt Schreiben).
function Merge-GhTextLine {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Text,
        [Parameter(Mandatory)][string] $After,
        [Parameter(Mandatory)][string] $NewLines
    )

    $fail = { param($m) [pscustomobject]@{ Success = $false; NewText = $null; Message = "$m Es wurde nichts geschrieben." } }
    $normalized = ConvertTo-GhNormalizedText $Text
    if ([string]::IsNullOrWhiteSpace($normalized)) { return & $fail 'Der bestehende Text ist leer, darin steht keine Ankerzeile.' }

    $old = $normalized -split "`n"
    $target = (ConvertTo-GhNormalizedText $After).Trim()
    $hits = @(0..($old.Count - 1) | Where-Object { [string]::Equals($old[$_].Trim(), $target, [System.StringComparison]::Ordinal) })
    if ($hits.Count -ne 1) {
        $why = if ($hits.Count -eq 0) { 'kommt nicht vor (steht sie sichtbar im Text, unterscheidet sie sich durch ein unsichtbares Zeichen oder eine andere Umlaut-Schreibweise: aus dem Text kopieren)' } else { "kommt $($hits.Count)-mal vor" }
        return & $fail "Die Zeile aus -After '$After' $why."
    }

    $insert = (ConvertTo-GhNormalizedText $NewLines).TrimEnd("`n") -split "`n"
    $head = @($old[0..$hits[0]])
    $tail = @(if ($hits[0] -lt $old.Count - 1) { $old[($hits[0] + 1)..($old.Count - 1)] })
    $merged = $head + $insert + $tail
    $newText = $merged -join "`n"

    # Nachbedingung: nichts verloren, nichts doppelt. Vor- und Nachteil einzeln, weil der Alttext
    # nach dem Einfügen nicht mehr zusammenhängt.
    if ($merged.Count -ne $old.Count + $insert.Count -or -not $newText.Contains($head -join "`n") -or
        ($tail.Count -and -not $newText.Contains($tail -join "`n")) -or -not $newText.Contains($insert -join "`n")) {
        return & $fail 'Sicherheitsprüfung fehlgeschlagen: Der berechnete Text enthält Alttext oder neue Zeilen nicht vollständig.'
    }
    return [pscustomobject]@{ Success = $true; NewText = $newText; Message = 'OK' }
}

# --- Schreiben und zurücklesen ----------------------------------------------------------------

# Schreibt per POST/PATCH, liest über ReadEndpoint ({ param($written) -> Pfad }) zurück und
# vergleicht. Expect: Eigenschaftspfad der Antwort (z. B. 'body', 'milestone.number') → erwarteter Wert.
function Invoke-GhWriteAndVerify {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateSet('POST', 'PATCH')][string] $Method,
        [Parameter(Mandatory)][string] $Endpoint,
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary] $Fields,
        [Parameter(Mandatory)][scriptblock] $ReadEndpoint,
        [Parameter(Mandatory)][hashtable] $Expect,
        [Parameter(Mandatory)][string] $What,
        [AllowNull()][object] $Number,
        [string[]] $ExpectLabels,
        [switch] $NumberFromResponse,
        [scriptblock] $Invoker
    )

    $written = Invoke-GhApi -Method $Method -Endpoint $Endpoint -PayloadJson (ConvertTo-GhJsonPayload $Fields) -Invoker $Invoker
    if (-not $written.Success) { return New-GhResult -Status Failed -Number $Number -Message "$What fehlgeschlagen: $($written.Message)" }
    $num = if ($NumberFromResponse) { Get-GhProperty $written.Data 'number' } else { $Number }
    $url = [string](Get-GhProperty $written.Data 'html_url')

    $read = Invoke-GhApi -Method GET -Endpoint (& $ReadEndpoint $written.Data) -Invoker $Invoker
    if (-not $read.Success) { return New-GhResult -Status Failed -Number $num -Url $url -Message "Rückleseabfrage fehlgeschlagen (vermutlich geschrieben, nachsehen): $($read.Message)" }

    $differs = foreach ($path in $Expect.Keys) {
        $actual = $read.Data
        foreach ($part in $path -split '\.') { $actual = Get-GhProperty $actual $part }
        if (-not (Test-GhTextIdentical -Expected ([string]$Expect[$path]) -Actual ([string]$actual))) { $path }
    }
    $url = [string](Get-GhProperty $read.Data 'html_url')
    # Labels: GitHub verwirft sie ohne Meldung, z. B. ohne Push-Recht (docs.github.com, Create an issue). Alle gesendeten müssen zurückkommen.
    $have = @(@(Get-GhProperty $read.Data 'labels') | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-GhProperty $_ 'name') })
    $lost = @($ExpectLabels | Where-Object { $_ -and ($have -inotcontains $_.Trim()) })
    if ($lost) { $differs = @($differs) + "labels fehlen: $($lost -join ', ')" }
    if (-not $differs) { return New-GhResult -Status Ok -Number $num -Url $url -Message 'identisch' }
    return New-GhResult -Status Mismatch -Number $num -Url $url -Message "ABWEICHUNG zwischen gesendetem und zurückgelesenem Text ($(@($differs) -join ', '))."
}

# -New
function New-GhIssue {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][string] $Title,
        [Parameter(Mandatory)][string] $TextFile,
        [string[]] $Labels,
        [string[]] $ProtectedLabels = @('phase:in-alpha', 'phase:in-beta'),
        [string] $Milestone,
        [scriptblock] $Invoker
    )

    $blocked = @($Labels | Where-Object { $_ -and (Test-GhProtectedLabel -Label $_ -Protected $ProtectedLabels) })
    if ($blocked) { return New-GhResult -Status Aborted -Message "Das Label '$($blocked -join "', '")' ist gesperrt: Phasen-Labels setzt nur ReleaseFlow (Sperrliste -ProtectedLabels). Es wurde nichts geschrieben." }
    $titleResult = Resolve-GhTitleValue -Value $Title
    if (-not $titleResult.Success) { return New-GhResult -Status Aborted -Message $titleResult.Message }
    $text = Get-GhCheckedText -Path $TextFile -Role '-TextFile'
    if ($text.Problem) { return New-GhResult -Status Aborted -Message $text.Problem }

    $fields = [ordered]@{ title = $titleResult.Title; body = $text.Text }
    $expect = @{ title = $titleResult.Title; body = $text.Text }
    if ($Labels) { $fields['labels'] = @($Labels) }
    if ($Milestone) {
        $ms = Resolve-GhMilestoneNumber -Repository $Repository -Title $Milestone -Invoker $Invoker
        if (-not $ms.Success) { return New-GhResult -Status Aborted -Message $ms.Message }
        $fields['milestone'] = $ms.Number
        $expect['milestone.number'] = $ms.Number
    }
    Invoke-GhWriteAndVerify -Method POST -Endpoint "repos/$Repository/issues" -Fields $fields -Expect $expect -What 'Anlegen' -ExpectLabels $Labels -NumberFromResponse -Invoker $Invoker `
        -ReadEndpoint { param($w) "repos/$Repository/issues/$($w.number)" }
}

# -Comment
function Add-GhIssueComment {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][string] $TextFile,
        [scriptblock] $Invoker
    )

    $text = Get-GhCheckedText -Path $TextFile -Role '-TextFile'
    if ($text.Problem) { return New-GhResult -Status Aborted -Number $Number -Message $text.Problem }
    Invoke-GhWriteAndVerify -Method POST -Endpoint "repos/$Repository/issues/$Number/comments" -Fields ([ordered]@{ body = $text.Text }) `
        -Expect @{ body = $text.Text } -What 'Kommentar' -Number $Number -Invoker $Invoker `
        -ReadEndpoint { param($w) "repos/$Repository/issues/comments/$($w.id)" }
}

# -Replace
function Set-GhIssueBody {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][string] $TextFile,
        [string] $Title,
        [scriptblock] $Invoker
    )

    $text = Get-GhCheckedText -Path $TextFile -Role '-TextFile'
    if ($text.Problem) { return New-GhResult -Status Aborted -Number $Number -Message $text.Problem }
    $fields = [ordered]@{ body = $text.Text }
    $expect = @{ body = $text.Text }
    if ($Title) {
        $titleResult = Resolve-GhTitleValue -Value $Title
        if (-not $titleResult.Success) { return New-GhResult -Status Aborted -Number $Number -Message $titleResult.Message }
        $fields['title'] = $titleResult.Title
        $expect['title'] = $titleResult.Title
    }
    Invoke-GhWriteAndVerify -Method PATCH -Endpoint "repos/$Repository/issues/$Number" -Fields $fields -Expect $expect -What 'Ersetzen' -Number $Number -Invoker $Invoker `
        -ReadEndpoint { "repos/$Repository/issues/$Number" }
}

# -InsertAfter: liest zuerst; findet sich der Anker nicht genau einmal, gab es nur diesen Lesezugriff.
function Add-GhIssueLine {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][int] $Number,
        [Parameter(Mandatory)][string] $After,
        [Parameter(Mandatory)][string] $LinesFile,
        [scriptblock] $Invoker
    )

    $lines = Get-GhCheckedText -Path $LinesFile -Role '-Lines'
    if ($lines.Problem) { return New-GhResult -Status Aborted -Number $Number -Message $lines.Problem }

    $endpoint = "repos/$Repository/issues/$Number"
    $current = Invoke-GhApi -Method GET -Endpoint $endpoint -Invoker $Invoker
    if (-not $current.Success) { return New-GhResult -Status Failed -Number $Number -Message "Aktueller Text konnte nicht gelesen werden: $($current.Message)" }
    $merge = Merge-GhTextLine -Text ([string](Get-GhProperty $current.Data 'body')) -After $After -NewLines $lines.Text
    if (-not $merge.Success) { return New-GhResult -Status Aborted -Number $Number -Url ([string](Get-GhProperty $current.Data 'html_url')) -Message $merge.Message }

    Invoke-GhWriteAndVerify -Method PATCH -Endpoint $endpoint -Fields ([ordered]@{ body = $merge.NewText }) -Expect @{ body = $merge.NewText } `
        -What 'Einfügen' -Number $Number -Invoker $Invoker -ReadEndpoint { $endpoint }
}

# -ReplaceComment (CommentId ist long: Kennungen sind größer als Int32)
function Set-GhCommentBody {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][long] $CommentId,
        [Parameter(Mandatory)][string] $TextFile,
        [scriptblock] $Invoker
    )

    $text = Get-GhCheckedText -Path $TextFile -Role '-TextFile'
    if ($text.Problem) { return New-GhResult -Status Aborted -Message $text.Problem }
    $endpoint = "repos/$Repository/issues/comments/$CommentId"
    Invoke-GhWriteAndVerify -Method PATCH -Endpoint $endpoint -Fields ([ordered]@{ body = $text.Text }) -Expect @{ body = $text.Text } `
        -What "Kommentar $CommentId ersetzen" -Invoker $Invoker -ReadEndpoint { $endpoint }
}

# --- Einstieg: nur bei direktem Aufruf, nicht beim Dot-Sourcen --------------------------------

if ($MyInvocation.InvocationName -ne '.') {
    $usage = [ordered]@{
        New            = @{ Needs = 'Title', 'TextFile'; Call = '-New -Title <Datei|Text> -TextFile <Datei> [-Labels a,b] [-ProtectedLabels a,b] [-Milestone vX.Y.Z]' }
        Comment        = @{ Needs = 'Number', 'TextFile'; Call = '-Comment -Number <n> -TextFile <Datei>' }
        Replace        = @{ Needs = 'Number', 'TextFile'; Call = '-Replace -Number <n> -TextFile <Datei> [-Title <Datei|Text>]' }
        InsertAfter    = @{ Needs = 'Number', 'After', 'Lines'; Call = '-InsertAfter -Number <n> -After <Zeile> -Lines <Datei>' }
        ReplaceComment = @{ Needs = 'CommentId', 'TextFile'; Call = '-ReplaceComment -CommentId <id> -TextFile <Datei>' }
    }
    $modes = @($usage.Keys | Where-Object { $PSBoundParameters[$_] })
    if ($modes.Count -ne 1) {
        Write-Output "Aufruf: genau EINE Betriebsart wählen: -$($usage.Keys -join ' | -'). Siehe Get-Help <Pfad>/Set-GhText.ps1 -Full."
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
            'New' { New-GhIssue -Repository $repo.Repository -Title $Title -TextFile $TextFile -Labels $Labels -ProtectedLabels $ProtectedLabels -Milestone $Milestone }
            'Comment' { Add-GhIssueComment -Repository $repo.Repository -Number $Number -TextFile $TextFile }
            'Replace' { Set-GhIssueBody -Repository $repo.Repository -Number $Number -TextFile $TextFile -Title $Title }
            'InsertAfter' { Add-GhIssueLine -Repository $repo.Repository -Number $Number -After $After -LinesFile $Lines }
            'ReplaceComment' { Set-GhCommentBody -Repository $repo.Repository -CommentId $CommentId -TextFile $TextFile }
        }
    }
    catch {
        Write-Output "Unerwarteter Fehler: $($_.Exception.Message)"
        exit 3
    }
    Write-GhResult -Result $result
    exit (Get-GhExitCode -Status $result.Status)
}
