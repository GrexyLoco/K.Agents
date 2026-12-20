#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Gemeinsamer Code von Set-GhText.ps1 und Set-GhRelation.ps1 (per Dot-Source geladen):
# Textdatei lesen und prüfen, Ergebnisobjekt mit Exitcode, gh-Aufruf mit UTF-8-Ausgabe.
# Exitcodes: 0 Ok, 1 Mismatch (Abweichung), 2 Aborted (nichts geschrieben), 3 Failed (Fehler).

# --- Textdateien ------------------------------------------------------------------------------

# Relativer Pfad gegen den PowerShell-Ort. [IO.Path]::GetFullPath nutzt das .NET-Arbeitsverzeichnis,
# und das ändert Set-Location nicht.
function Resolve-GhFullPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string] $Path)

    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $Path))
}

# Liest strikt UTF-8 (mit oder ohne BOM). ReadAllText wäre nachsichtig: Bei einem UTF-16/32-BOM
# wechselt es die Kodierung, bei ungültigen Bytes setzt es U+FFFD, und Senden und Zurücklesen
# wären gleich falsch. Wirft InvalidDataException mit Data['Reason'], wenn die Datei nicht passt.
function Get-GhFileText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string] $Path)

    $full = Resolve-GhFullPath -Path $Path
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Datei nicht gefunden: $full" }
    $bytes = [System.IO.File]::ReadAllBytes($full)

    # Reihenfolge zählt: das UTF-32LE-BOM (FF FE 00 00) beginnt wie das von UTF-16LE.
    $head = if ($bytes.Length) { [Convert]::ToHexString($bytes, 0, [Math]::Min(4, $bytes.Length)) } else { '' }
    $reason = switch -Regex ($head) {
        '^0000FEFF' { 'als UTF-32BE mit Byte-Order-Mark gespeichert'; break }
        '^FFFE0000' { 'als UTF-32LE mit Byte-Order-Mark gespeichert'; break }
        '^FEFF' { 'als UTF-16BE mit Byte-Order-Mark gespeichert'; break }
        '^FFFE' { 'als UTF-16LE mit Byte-Order-Mark gespeichert'; break }
        default { $null }
    }
    if (-not $reason) {
        $start = if ($head.StartsWith('EFBBBF')) { 3 } else { 0 }
        try { return [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes, $start, $bytes.Length - $start) }
        catch [System.Text.DecoderFallbackException] { $reason = 'vermutlich als ANSI/Windows-1252 gespeichert' }
    }
    $err = [System.IO.InvalidDataException]::new("Die Datei ist kein gültiges UTF-8 ($reason): $full")
    $err.Data['Reason'] = $reason
    throw $err
}

# Prüft eine Textdatei vor jedem gh-Aufruf: gültiges UTF-8, nicht leer. Als leer gilt auch Inhalt
# aus Leerraum, Format- und Steuerzeichen (zweites BOM, U+200B, Nullbytes nach einem Absturz): ein
# solcher Text würde den bestehenden Text löschen. Role nennt den Parameter für die Meldung.
function Read-GhTextFile {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Role
    )

    $full = Resolve-GhFullPath -Path $Path
    try { $text = Get-GhFileText -Path $Path }
    catch [System.IO.InvalidDataException] {
        return [pscustomobject]@{
            Success = $false
            Text    = $null
            Message = "Die Datei aus $Role ist kein gültiges UTF-8 ($($_.Exception.Data['Reason'])): $full. " +
            'Die Datei als UTF-8 speichern (mit oder ohne BOM). Es wurde nichts geschrieben.'
        }
    }
    if ([string]::IsNullOrWhiteSpace([regex]::Replace($text, '[\p{Cf}\p{Cc}]', ''))) {
        return [pscustomobject]@{
            Success = $false
            Text    = $null
            Message = "Die Datei aus $Role ist leer oder enthält nur Leerraum bzw. unsichtbare Zeichen: $full. " +
            'Ein leerer Text würde den bestehenden Text löschen. Es wurde nichts geschrieben.'
        }
    }
    return [pscustomobject]@{ Success = $true; Text = $text; Message = 'OK' }
}

function ConvertTo-GhNormalizedText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string] $Text)

    return ($Text -replace "`r`n", "`n") -replace "`r", "`n"
}

# Ordinal statt -ceq: -ceq übergeht ignorierbare Zeichen (U+200B, U+200D), ein verlorenes
# Zeichen würde sonst als "identisch" gemeldet. GitHub liefert LF, lokale Dateien oft CRLF.
function Test-GhTextIdentical {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string] $Expected,
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string] $Actual
    )

    return [string]::Equals((ConvertTo-GhNormalizedText $Expected), (ConvertTo-GhNormalizedText $Actual), [System.StringComparison]::Ordinal)
}

# --- Ergebnis und Exitcode --------------------------------------------------------------------

# StrictMode-sicherer Zugriff auf eine Eigenschaft (Objekt aus ConvertFrom-Json oder Hashtable)
function Get-GhProperty {
    [CmdletBinding()]
    param([AllowNull()][object] $Object, [Parameter(Mandatory)][string] $Name)

    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $(if ($Object.Contains($Name)) { $Object[$Name] }) }
    $property = $Object.PSObject.Properties[$Name]
    return $(if ($property) { $property.Value })
}

function New-GhResult {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateSet('Ok', 'Mismatch', 'Aborted', 'Failed')][string] $Status,
        [AllowNull()][object] $Number,
        [AllowNull()][string] $Url,
        [Parameter(Mandatory)][string] $Message
    )

    return [pscustomobject]@{ Status = $Status; Number = $Number; Url = $Url; Message = $Message }
}

function Get-GhExitCode {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string] $Status)

    switch ($Status) { 'Ok' { 0 } 'Mismatch' { 1 } 'Aborted' { 2 } default { 3 } }
}

# Gibt "#Nummer Url" und die Meldung aus. Den Exitcode liefert Get-GhExitCode.
function Write-GhResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject] $Result)

    $where = if ($Result.Number) { "#$($Result.Number) $($Result.Url)" } else { "$($Result.Url)" }
    $where.Trim()
    $Result.Message
}

# Phasen-Labels setzt nur ReleaseFlow; Vergleich ohne Beachtung der Schreibweise, nach Trim.
function Test-GhProtectedLabel {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Label, [AllowEmptyCollection()][string[]] $Protected = @())

    foreach ($name in $Protected) { if ([string]::Equals($Label.Trim(), $name.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) { return $true } }
    return $false
}

# --- gh api -----------------------------------------------------------------------------------

# Zahlen bleiben Zahlen (issue_id als Zeichenkette beantwortet die API mit 422)
function ConvertTo-GhJsonPayload {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary] $Fields)

    return ConvertTo-Json -InputObject $Fields -Depth 6 -Compress
}

# Einzige Stelle, an der gh läuft. PowerShell dekodiert die Ausgabe mit [Console]::OutputEncoding
# (unter Windows aus Bash gestartet: ibm850), gh liefert UTF-8. Die Kodierung gilt nur für diesen
# Aufruf. Fehlerausgabe wird verworfen, der Exitcode steht in $LASTEXITCODE.
function Invoke-GhUtf8 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]] $Arguments)

    $before = [Console]::OutputEncoding
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    try { & gh @Arguments 2>$null }
    finally { [Console]::OutputEncoding = $before }
}

# Rohausgabe von gh (String oder Zeilen-Array) → Success/Data/HttpStatus/Message.
# -AllowEmpty: leere Antwort ist Erfolg (DELETE).
function ConvertFrom-GhApiOutput {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object] $Raw,
        [Parameter(Mandatory)][string] $Method,
        [Parameter(Mandatory)][string] $Endpoint,
        [switch] $AllowEmpty
    )

    $joined = @($Raw) -join "`n"
    if ([string]::IsNullOrWhiteSpace($joined)) {
        return [pscustomobject]@{ Success = [bool]$AllowEmpty; Data = $null; HttpStatus = $null; Message = $(if ($AllowEmpty) { 'OK (leere Antwort)' } else { "gh api $Method $Endpoint lieferte eine leere Antwort." }) }
    }
    try { return [pscustomobject]@{ Success = $true; Data = ($joined | ConvertFrom-Json); HttpStatus = $null; Message = 'OK' } }
    catch { return [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = $null; Message = "gh api $Method $Endpoint lieferte kein gültiges JSON: $($_.Exception.Message)" } }
}

# Bei Fehlern schreibt gh den JSON-Körper ({"message":..,"status":"404"}) auf stdout.
# Daraus kommt HttpStatus, damit "gibt es nicht" (404) von anderen Fehlern unterscheidbar ist.
function New-GhApiFailure {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object] $Raw,
        [Parameter(Mandatory)][string] $Method,
        [Parameter(Mandatory)][string] $Endpoint,
        [Parameter(Mandatory)][int] $ExitCode
    )

    $status = $null
    $detail = ''
    $body = ConvertFrom-GhApiOutput -Raw $Raw -Method $Method -Endpoint $Endpoint -AllowEmpty
    if ($body.Success -and $null -ne $body.Data) {
        $parsed = 0
        if ([int]::TryParse([string](Get-GhProperty $body.Data 'status'), [ref]$parsed)) { $status = $parsed }
        $text = [string](Get-GhProperty $body.Data 'message')
        if ($null -ne $status -or $text) { $detail = " ($(if ($null -ne $status) { "HTTP $status" } else { 'HTTP ?' })$(if ($text) { ": $text" }))" }
    }
    return [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = $status; Message = "gh api $Method $Endpoint endete mit Code $ExitCode$detail." }
}

# Ruft gh api auf. Eine Nutzlast geht immer als UTF-8-Datei ohne BOM per --input, nie über eine
# PowerShell-Variable. -Invoker ersetzt den echten Aufruf (nur für Tests): { param($Method, $Endpoint, $PayloadJson) }
function Invoke-GhApi {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PATCH', 'DELETE')][string] $Method,
        [Parameter(Mandatory)][string] $Endpoint,
        [string] $PayloadJson,
        [scriptblock] $Invoker
    )

    if ($Invoker) { return & $Invoker $Method $Endpoint $PayloadJson }

    $tempFile = $null
    try {
        $ghArgs = @('api', $Endpoint)
        if ($Method -ne 'GET') { $ghArgs += @('--method', $Method) }
        if ($PayloadJson) {
            $tempFile = [System.IO.Path]::GetTempFileName()
            [System.IO.File]::WriteAllText($tempFile, $PayloadJson, [System.Text.UTF8Encoding]::new($false))
            $ghArgs += @('--input', $tempFile)
        }
        $raw = Invoke-GhUtf8 -Arguments $ghArgs
        $code = $LASTEXITCODE
        if ($code -ne 0) { return New-GhApiFailure -Raw $raw -Method $Method -Endpoint $Endpoint -ExitCode $code }
        return ConvertFrom-GhApiOutput -Raw $raw -Method $Method -Endpoint $Endpoint -AllowEmpty:($Method -eq 'DELETE')
    }
    catch { return [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = $null; Message = "gh api fehlgeschlagen: $($_.Exception.Message)" } }
    finally { if ($tempFile -and (Test-Path -LiteralPath $tempFile)) { Remove-Item -LiteralPath $tempFile -Force } }
}

# Ohne -Repository entscheidet gh: Repository des Arbeitsordners bzw. GH_REPO (Platzhalter {owner}/{repo}).
function Resolve-GhRepository {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string] $Repository, [scriptblock] $Invoker)

    if ($Repository) { return [pscustomobject]@{ Repository = $Repository; Message = 'OK' } }
    $answer = Invoke-GhApi -Method GET -Endpoint 'repos/{owner}/{repo}' -Invoker $Invoker
    $name = if ($answer.Success) { [string](Get-GhProperty $answer.Data 'full_name') }
    if ($name) { return [pscustomobject]@{ Repository = $name; Message = 'OK' } }
    return [pscustomobject]@{ Repository = $null; Message = "Repository nicht ermittelt (-Repository Owner/Name angeben oder in einem Repository-Ordner arbeiten): $($answer.Message)" }
}
