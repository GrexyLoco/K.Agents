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
    Write-Output "::error::$Message"
    Add-Summary '## GitLeaks', '', "**Fehler:** $Message"
    exit 2
}

# Ein Zeilenumbruch im Wert würde die Workflow-Befehle und die Tabelle zerreißen.
function ConvertTo-SafeCell { param([string]$Text) ($Text -replace '[\r\n|]', ' ').Trim() }

if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { Stop-Scan "Konfiguration '$ConfigPath' fehlt." }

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

$commitCount = $null
if ($mode -eq 'git') {
    # Prüft nebenbei, dass der Bereich existiert: gitleaks selbst meldet unbekannte SHAs nicht als Fehler.
    $counted = & git -C $RepoPath rev-list --count $range 2>&1
    if ($LASTEXITCODE -ne 0) { Stop-Scan "Commit-Bereich '$range' nicht lesbar: $($counted -join ' ')" }
    $commitCount = [int]("$counted".Trim())
}

if (Test-Path -LiteralPath $ReportPath) { Remove-Item -LiteralPath $ReportPath -Force }
$gitleaksArgs = @($mode)
if ($mode -eq 'git') { $gitleaksArgs += @('--log-opts', $range) }
$gitleaksArgs += @('--config', $ConfigPath, '--redact', '--no-banner', '--exit-code', '0',
    '--report-format', 'json', '--report-path', $ReportPath, $RepoPath)

& $GitleaksPath @gitleaksArgs
if ($LASTEXITCODE -ne 0) { Stop-Scan "gitleaks ist fehlgeschlagen (Exitcode $LASTEXITCODE), die Prüfung ist nicht aussagekräftig." }
if (-not (Test-Path -LiteralPath $ReportPath)) { Stop-Scan 'gitleaks hat keinen Bericht geschrieben, die Prüfung ist nicht aussagekräftig.' }
try {
    $findings = @(Get-Content -LiteralPath $ReportPath -Raw -Encoding utf8 | ConvertFrom-Json)
} catch {
    Stop-Scan "Bericht von gitleaks nicht lesbar: $($_.Exception.Message)"
}

$scope = if ($mode -eq 'git') { "Commits ``$range``" } else { 'Arbeitsbaum (neuer Branch, `gitleaks dir`)' }
$summary = @('## GitLeaks', '', "- Geprüft: $scope")
if ($mode -eq 'git') { $summary += "- Geprüfte Commits: $commitCount" }

if ($findings.Count -eq 0) {
    Add-Summary ($summary + @('- Ergebnis: Keine Funde'))
    Write-Output "GitLeaks: keine Funde ($scope)."
    exit 0
}

$summary += @("- Ergebnis: **$($findings.Count) Fund(e)**", '', '| Datei | Zeile | Regel | Commit |', '|-------|-------|-------|--------|')
$root = [IO.Path]::GetFullPath($RepoPath).TrimEnd('\', '/')
foreach ($f in $findings) {
    $file = ("$($f.File)" -replace '\\', '/')
    $rootFwd = $root -replace '\\', '/'
    if ($file.StartsWith("$rootFwd/")) { $file = $file.Substring($rootFwd.Length + 1) }
    $commit = if ($f.Commit) { "$($f.Commit)".Substring(0, [Math]::Min(7, "$($f.Commit)".Length)) } else { '-' }
    $summary += "| $(ConvertTo-SafeCell $file) | $($f.StartLine) | $(ConvertTo-SafeCell "$($f.RuleID)") | $commit |"
    # Nur Fundstelle, nie Match oder Secret.
    Write-Output "::error file=$(ConvertTo-SafeCell $file),line=$($f.StartLine)::GitLeaks: Regel $(ConvertTo-SafeCell "$($f.RuleID)") (Commit $commit)"
}
Add-Summary $summary
Write-Output "::error::GitLeaks: $($findings.Count) Fund(e), Quality Gate fehlgeschlagen."
exit 1
