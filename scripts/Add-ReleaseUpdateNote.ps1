#Requires -Version 7.4

<#
.SYNOPSIS
    Haengt den Update-Hinweis an den Text eines Stable-Releases (#381).
.DESCRIPTION
    Liest den Release-Text per gh, haengt den Hinweis aus NotePath an (nur wenn die Marke
    '<!-- kagents-update-hint -->' noch fehlt) und schreibt ihn per gh zurueck. Ein zweiter
    Lauf aendert nichts. Wird von consumer-hooks.yml (Job update-plugin-metadata) aufgerufen,
    nachdem ReleaseFlow den Release-Text fertig geschrieben hat.
#>
param(
    [Parameter(Mandatory)][string]$Tag,
    [Parameter(Mandatory)][string]$Repository,
    [string]$NotePath = (Join-Path $PSScriptRoot 'release-update-note.md')
)

# Erst nach param: ein Befehl vor dem param-Block macht ihn zum Aufruf (ParserError).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Add-ReleaseUpdateNote {
    param(
        [AllowEmptyString()][Parameter(Mandatory)][string]$Body,
        [Parameter(Mandatory)][string]$Note
    )
    $marker = '<!-- kagents-update-hint -->'
    if ($Body.Contains($marker)) { return $Body }

    $noteText = $Note.TrimEnd() + "`n"
    if ([string]::IsNullOrWhiteSpace($Body)) { return $noteText }

    return $Body.TrimEnd() + "`n`n---`n`n" + $noteText
}

# Hinweis auf LF normalisieren: der Text im Release darf nicht vom Checkout (autocrlf) abhaengen.
$note = ([IO.File]::ReadAllText($NotePath, [Text.UTF8Encoding]::new($false)) -replace "`r`n", "`n").TrimEnd() + "`n"

# JSON statt --jq: PowerShell zerlegt native Ausgabe an CRLF; das JSON maskiert \r\n und bleibt beim Zusammenfuegen verlustfrei.
$json = gh release view $Tag --repo $Repository --json body
if ($LASTEXITCODE -ne 0) { throw "gh release view $Tag ist fehlgeschlagen (Exitcode $LASTEXITCODE)." }
$parsed = ($json -join "`n") | ConvertFrom-Json
$body = if ($null -eq $parsed -or $null -eq $parsed.body) { '' } else { [string]$parsed.body }

$newBody = Add-ReleaseUpdateNote -Body $body -Note $note
if ($newBody -ceq $body) {
    Write-Output "Release $Tag enthaelt den Update-Hinweis bereits - nichts zu tun."
    return
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "release-notes-$([guid]::NewGuid().ToString('N')).md"
try {
    [IO.File]::WriteAllText($tmp, $newBody, [Text.UTF8Encoding]::new($false))
    gh release edit $Tag --repo $Repository --notes-file $tmp
    if ($LASTEXITCODE -ne 0) { throw "gh release edit $Tag ist fehlgeschlagen (Exitcode $LASTEXITCODE)." }
    Write-Output "Update-Hinweis an Release $Tag angehaengt."
}
finally {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}
