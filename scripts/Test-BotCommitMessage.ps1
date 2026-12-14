#Requires -Version 7.4

<#
.SYNOPSIS
    Entscheidet, ob eine Commit-Nachricht eine bekannte Bot-Form ist, die der
    Commit-Lint ueberspringt.

.DESCRIPTION
    Genau zwei Formen werden uebersprungen. Die Nachricht muss (abgesehen von
    abschliessenden Leerzeichen und Zeilenumbruechen) nur aus dieser einen Kopfzeile
    bestehen:
      - chore(version): update to X.Y.Z[-alphaN|-betaN]   (ReleaseFlow)
      - chore(plugin): Version auf X.Y.Z gesetzt           (consumer-hooks.yml, liegt schon auf dev)

    Alles andere wird weiter voll gegen plugins/kagents/hooks/commit-msg.ps1
    geprueft. Der Hook selbst wird bewusst nicht gelockert: er wird an Nutzer ausgeliefert.

    Exitcode 0 = Bot-Form (Pruefung ueberspringen), 1 = normal pruefen.

.PARAMETER MessageFile
    Pfad zur Datei mit der Commit-Nachricht.

.EXAMPLE
    pwsh -File scripts/Test-BotCommitMessage.ps1 msg.txt
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [string]$MessageFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$msg = Get-Content -LiteralPath $MessageFile -Raw -Encoding utf8
if ($null -eq $msg) { $msg = '' }
$msg = $msg.TrimStart([char]0xFEFF).TrimEnd()

# \d ist in .NET auch fuer fremde Ziffern wahr, daher [0-9]; -cmatch: Gross-/Kleinschreibung zaehlt.
$version = '[0-9]+\.[0-9]+\.[0-9]+'
$patterns = @(
    "^chore\(version\): update to $version(-(alpha|beta)[0-9]+)?$"
    "^chore\(plugin\): Version auf $version gesetzt$"
)

foreach ($p in $patterns) {
    if ($msg -cmatch $p) { exit 0 }
}
exit 1
