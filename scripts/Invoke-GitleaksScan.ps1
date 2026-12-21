#Requires -Version 7.4

<#
.SYNOPSIS
    Führt den GitLeaks-Schritt der Quality Gate aus (#364): Bereichswahl, Aufruf, Exitcode, Zusammenfassung.
.DESCRIPTION
    Bereich je Ereignis:
      pull_request             -> gitleaks git, --log-opts "<BaseSha>..<HeadSha>"
      push                     -> gitleaks git, --log-opts "<Before>..<Sha>"
      push, Before nur Nullen  -> gitleaks dir (neuer Branch, kein Vorgänger)
    Immer mit --config, --redact und einem JSON-Bericht (wird nie ausgegeben oder committet).
    gitleaks läuft mit --exit-code 0: Ein Fund steht nur im Bericht. So ist jeder Exitcode ungleich 0
    ein Fehler von gitleaks selbst (gitleaks beendet sich bei Fehlern ebenfalls mit 1, das wäre sonst
    nicht von einem Fund zu unterscheiden).
    Exitcodes dieses Skripts: 0 = sauber, 1 = Fund, 2 = Fehler (Aufruf, gitleaks, Bericht).
    Die Zusammenfassung (Datei, Zeile, Regel, Commit; nie das Geheimnis) geht nach SummaryPath
    (in der CI $GITHUB_STEP_SUMMARY).
#>
param(
    [Parameter(Mandatory)][string]$EventName,
    [string]$BaseSha,
    [string]$HeadSha,
    [string]$Before,
    [string]$Sha,
    [string]$ConfigPath = '.gitleaks.toml',
    [string]$RepoPath = '.',
    [string]$ReportPath = (Join-Path ([IO.Path]::GetTempPath()) 'gitleaks-report.json'),
    [string]$SummaryPath = $env:GITHUB_STEP_SUMMARY,
    [string]$GitleaksPath = 'gitleaks'
)

# Erst nach param: ein Befehl vor dem param-Block macht ihn zum Aufruf (ParserError).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Add-Summary {
    param([string[]]$Line)
    if ($SummaryPath) { Add-Content -LiteralPath $SummaryPath -Value $Line -Encoding utf8NoBOM }
}

function Stop-Scan {
    param([string]$Message)
    Write-Output "::error::$(($Message -replace '%', '%25' -replace "`r", '%0D' -replace "`n", '%0A'))"
    Add-Summary '## GitLeaks', '', "**Fehler:** $Message"
    exit 2
}

# Pfade normalisiert vergleichen: voller Pfad ohne abschließenden Trenner (Wurzeln wie 'C:\' und '/' bleiben heil);
# Groß-/Kleinschreibung nur unter Windows ignorieren.
$pathComparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
function ConvertTo-NormalizedPath {
    param([string]$Value)
    [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Value))
}

# Ein Zeilenumbruch im Wert würde die Workflow-Befehle und die Tabelle zerreißen.
function ConvertTo-SafeCell { param([string]$Text) ($Text -replace '[\r\n|]', ' ').Trim() }

# Werte in Eigenschaften von Workflow-Befehlen ('::error file=...,line=...::'): % \r \n : ,
function ConvertTo-WorkflowProperty {
    param([string]$Text)
    ($Text -replace '%', '%25' -replace "`r", '%0D' -replace "`n", '%0A' -replace ':', '%3A' -replace ',', '%2C')
}
# Nachrichtentext eines Workflow-Befehls: % \r \n
function ConvertTo-WorkflowMessage {
    param([string]$Text)
    ($Text -replace '%', '%25' -replace "`r", '%0D' -replace "`n", '%0A')
}

if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { Stop-Scan "Konfiguration '$ConfigPath' fehlt." }
# gitleaks liest .gitleaksignore immer aus dem Quellordner, auch mit --gitleaks-ignore-path (gemessen,
# 8.30.0). Ausnahmen gehören nur in .gitleaks.toml; eine .gitleaksignore würde Funde still unterdrücken.
# Geprüft wird der Repo-Ordner (rekursiv, ohne .git) und der Arbeitsordner des Aufrufs (flach, -Force): gitleaks
# liest dort ebenfalls. In der CI ist RepoPath = Arbeitsordner, dann gibt es nur die eine Prüfung.
$ignoreFile = Get-ChildItem -LiteralPath $RepoPath -Recurse -Force -File -Filter '.gitleaksignore' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } | Select-Object -First 1
if ($ignoreFile) { Stop-Scan "Eine .gitleaksignore ist nicht erlaubt ($([IO.Path]::GetRelativePath($RepoPath, $ignoreFile.FullName))): Ausnahmen gehören nur in .gitleaks.toml." }
$callerDir = (Get-Location).ProviderPath
$repoFull = if ([IO.Path]::IsPathRooted($RepoPath)) { $RepoPath } else { Join-Path $callerDir $RepoPath }
if (-not [string]::Equals((ConvertTo-NormalizedPath $repoFull), (ConvertTo-NormalizedPath $callerDir), $pathComparison)) {
    $callerIgnore = Get-ChildItem -LiteralPath $callerDir -Force -File -Filter '.gitleaksignore' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($callerIgnore) { Stop-Scan "Eine .gitleaksignore ist nicht erlaubt (im Arbeitsordner $callerDir): Ausnahmen gehören nur in .gitleaks.toml." }
}

$mode = $null
$range = $null
switch ($EventName) {
    'pull_request' {
        if (-not $BaseSha -or -not $HeadSha) { Stop-Scan 'pull_request: BaseSha und HeadSha sind Pflicht.' }
        $mode = 'git'; $range = "$BaseSha..$HeadSha"
    }
    'push' {
        if (-not $Before -or -not $Sha) { Stop-Scan 'push: Before und Sha sind Pflicht.' }
        if ($Before -match '^0+$') { $mode = 'dir' } else { $mode = 'git'; $range = "$Before..$Sha" }
    }
    default { Stop-Scan "Ereignis '$EventName' wird nicht unterstützt (erwartet: pull_request, push)." }
}

# Fehlende Programme sind ein Fehler (Exit 2), nie ein Fund (Exit 1): ohne Prüfung endet das Skript mit einer Ausnahme.
if (-not (Get-Command -Name $GitleaksPath -ErrorAction SilentlyContinue)) {
    Stop-Scan "gitleaks wurde nicht gefunden ('$GitleaksPath'), die Prüfung ist nicht möglich."
}
if (-not (Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue)) {
    Stop-Scan 'git wurde nicht gefunden, die Prüfung ist nicht möglich.'
}
$commitCount = $null
if ($mode -eq 'git') {
    # Prüft nebenbei, dass der Bereich existiert: gitleaks selbst meldet unbekannte SHAs nicht als Fehler.
    # Nur stdout lesen: Warnungen auf stderr dürfen den Zählwert nicht verfälschen.
    $counted = & git -C $RepoPath rev-list --count $range 2>$null
    if ($LASTEXITCODE -ne 0) { Stop-Scan "Commit-Bereich '$range' nicht lesbar." }
    $commitCount = 0
    if (-not [int]::TryParse(("$counted").Trim(), [ref] $commitCount)) {
        Stop-Scan "git rev-list lieferte keine Zahl für '$range', die Prüfung ist nicht aussagekräftig."
    }
}

if (Test-Path -LiteralPath $ReportPath) { Remove-Item -LiteralPath $ReportPath -Force }
$gitleaksArgs = @($mode)
# Ohne --diff-merges zeigt 'git log -p' für Merge-Commits keinen Diff: Ein Geheimnis aus einer
# Konfliktauflösung oder einem "evil merge" bliebe ungeprüft.
if ($mode -eq 'git') { $gitleaksArgs += @('--log-opts', "--diff-merges=first-parent $range") }
# --ignore-gitleaks-allow: Ein Commit darf seinen Fund nicht per Kommentar 'gitleaks:allow' stummschalten.
$gitleaksArgs += @('--config', $ConfigPath, '--redact', '--ignore-gitleaks-allow', '--no-banner', '--exit-code', '0',
    '--report-format', 'json', '--report-path', $ReportPath, $RepoPath)

& $GitleaksPath @gitleaksArgs
if ($LASTEXITCODE -ne 0) { Stop-Scan "gitleaks ist fehlgeschlagen (Exitcode $LASTEXITCODE), die Prüfung ist nicht aussagekräftig." }
if (-not (Test-Path -LiteralPath $ReportPath)) { Stop-Scan 'gitleaks hat keinen Bericht geschrieben, die Prüfung ist nicht aussagekräftig.' }
$rawReport = Get-Content -LiteralPath $ReportPath -Raw -Encoding utf8
# Ein leerer Bericht ist kein "keine Funde" (gitleaks schreibt bei sauberem Lauf '[]').
if ([string]::IsNullOrWhiteSpace($rawReport)) { Stop-Scan 'Bericht von gitleaks ist leer, die Prüfung ist nicht aussagekräftig.' }
try {
    $parsed = $rawReport | ConvertFrom-Json -NoEnumerate
} catch {
    Stop-Scan "Bericht von gitleaks nicht lesbar: $($_.Exception.Message)"
}
# gitleaks schreibt immer ein JSON-Array; '{}', 'null' oder eine Zahl sind kein sauberer Lauf.
if ($parsed -isnot [array]) { Stop-Scan 'Bericht von gitleaks ist kein JSON-Array, die Prüfung ist nicht aussagekräftig.' }
$findings = @($parsed)

$scope = if ($mode -eq 'git') { "Commits ``$range``" } else { 'Arbeitsbaum (neuer Branch, `gitleaks dir`)' }
$summary = @('## GitLeaks', '', "- Geprüft: $scope")
if ($mode -eq 'git') { $summary += "- Geprüfte Commits: $commitCount" }

if ($findings.Count -eq 0) {
    Add-Summary ($summary + @('- Ergebnis: Keine Funde'))
    Write-Output "GitLeaks: keine Funde ($scope)."
    exit 0
}

$summary += @("- Ergebnis: **$($findings.Count) Fund(e)**", '', '| Datei | Zeile | Regel | Commit |', '|-------|-------|-------|--------|')
$root = ConvertTo-NormalizedPath $RepoPath
foreach ($f in $findings) {
    $file = ("$($f.File)" -replace '\\', '/')
    $rootPrefix = ($root -replace '\\', '/').TrimEnd('/') + '/'
    if ($file.StartsWith($rootPrefix, $pathComparison)) { $file = $file.Substring($rootPrefix.Length) }
    $commit = if ($f.Commit) { "$($f.Commit)".Substring(0, [Math]::Min(7, "$($f.Commit)".Length)) } else { '-' }
    $summary += "| $(ConvertTo-SafeCell $file) | $($f.StartLine) | $(ConvertTo-SafeCell "$($f.RuleID)") | $commit |"
    # Nur Fundstelle, nie Match oder Secret.
    Write-Output "::error file=$(ConvertTo-WorkflowProperty $file),line=$(ConvertTo-WorkflowProperty "$($f.StartLine)")::GitLeaks: Regel $(ConvertTo-WorkflowMessage "$($f.RuleID)") (Commit $commit)"
}
Add-Summary $summary
Write-Output "::error::GitLeaks: $($findings.Count) Fund(e), Quality Gate fehlgeschlagen."
exit 1
