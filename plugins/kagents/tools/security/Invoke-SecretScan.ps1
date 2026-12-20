#Requires -Version 7.4
<#
.SYNOPSIS
    Prüft vorgemerkte Änderungen, Commits oder einen Ordner mit gitleaks auf Geheimnisse (#366).
.DESCRIPTION
    Lokales Werkzeug für Agents: vor `git commit` aufrufen. Es läuft nie automatisch und installiert nichts.
    Betriebsarten (genau eine):
      -Staged (Standard)  gitleaks git --pre-commit --staged: nur die vorgemerkten Änderungen
      -Range <base>..<head>  gitleaks git --log-opts: Commits vor einem Push (zweites Netz)
      -Path <ordner>      gitleaks dir: ein Ordner ohne Git
    Konfiguration: die .gitleaks.toml im Wurzelordner des Repos (bei -Path: des Ordners), falls vorhanden,
    sonst die Standardregeln von gitleaks. Immer mit --redact und --ignore-gitleaks-allow (ein Kommentar
    'gitleaks:allow' darf einen Fund nicht stummschalten, wie in der CI). gitleaks läuft mit --exit-code 0
    und schreibt einen JSON-Bericht in einen temporären Ordner (danach gelöscht): gitleaks beendet sich bei
    eigenen Fehlern ebenfalls mit 1, das wäre sonst nicht von einem Fund zu unterscheiden.
    Ausgabe: Datei, Zeile, Regel (bei -Range auch Commit), nie das Geheimnis.
    Eine .gitleaksignore wird abgelehnt (gitleaks liest sie immer und würde Funde still unterdrücken).
    Exitcodes (wie tools/github/GhCommon.ps1): 0 sauber, 1 Fund, 2 abgebrochen (Aufruf, kein Git-Repo,
    .gitleaksignore), 3 Fehler (gitleaks fehlt oder fehlgeschlagen, Bericht unbrauchbar).
.EXAMPLE
    & "${CLAUDE_PLUGIN_ROOT}/tools/security/Invoke-SecretScan.ps1" -Staged
#>
[CmdletBinding()]
param(
    [switch] $Staged,
    [string] $Range,
    [string] $Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Stop-Tool {
    param([int] $Code, [string[]] $Message)
    $Message | ForEach-Object { Write-Output $_ }
    exit $Code
}

# --- Betriebsart ------------------------------------------------------------------------------
$modes = @(@($Staged.IsPresent, [bool]$Range, [bool]$Path) | Where-Object { $_ })
if ($modes.Count -gt 1) { Stop-Tool 2 'Abgebrochen: genau eine Betriebsart angeben (-Staged, -Range oder -Path).' }
$mode = if ($Range) { 'range' } elseif ($Path) { 'path' } else { 'staged' }
if ($mode -eq 'range' -and $Range -notmatch '^\S+\.\.\S+$') {
    Stop-Tool 2 "Abgebrochen: -Range erwartet '<base>..<head>' (z. B. origin/feature/x..HEAD), erhalten: '$Range'."
}

# --- Quelle und Wurzelordner ------------------------------------------------------------------
$git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
function Get-GitRoot {
    param([string] $Folder)
    if (-not $git) { return $null }
    $top = & $git.Source -C $Folder rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $top) { return $null }
    [System.IO.Path]::GetFullPath(("$top").Trim())
}

$source = $null
$roots = [System.Collections.Generic.List[string]]::new()
if ($mode -eq 'path') {
    $source = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path (Get-Location).ProviderPath $Path }
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { Stop-Tool 2 "Abgebrochen: Ordner nicht gefunden: $Path" }
    $source = [System.IO.Path]::GetFullPath($source).TrimEnd('\', '/')
    $roots.Add($source)
    $repoRoot = Get-GitRoot $source
    if ($repoRoot -and $repoRoot -ne $source) { $roots.Add($repoRoot) }
} else {
    $source = Get-GitRoot (Get-Location).ProviderPath
    if (-not $source) { Stop-Tool 2 "Abgebrochen: kein Git-Repository (-$(if ($mode -eq 'range') { 'Range' } else { 'Staged' }) braucht eines; für einen Ordner ohne Git -Path verwenden)." }
    $roots.Add($source)
}

foreach ($root in $roots) {
    if (Test-Path -LiteralPath (Join-Path $root '.gitleaksignore')) {
        Stop-Tool 2 "Abgebrochen: '$(Join-Path $root '.gitleaksignore')' ist nicht erlaubt: gitleaks liest sie immer und würde Funde still unterdrücken. Ausnahmen gehören nur in .gitleaks.toml."
    }
}

# --- gitleaks ---------------------------------------------------------------------------------
$gitleaks = Get-Command gitleaks -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $gitleaks) {
    Stop-Tool 3 @(
        'Fehler: gitleaks ist nicht installiert (dieses Werkzeug installiert nichts selbst). Installation:'
        '  Windows: winget install Gitleaks.Gitleaks'
        '  macOS/Linux: brew install gitleaks'
        '  Release-Archiv: https://github.com/gitleaks/gitleaks/releases'
        'Die Prüfung ist nicht erfolgt: nicht stillschweigend weitermachen, den User informieren.'
    )
}

$config = $null
foreach ($root in $roots) {
    $candidate = Join-Path $root '.gitleaks.toml'
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $config = $candidate; break }
}

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("secretscan-$([guid]::NewGuid().ToString('N'))")
$report = Join-Path $tempDir 'report.json'
try {
    New-Item -ItemType Directory -Path $tempDir | Out-Null

    $arguments = @(switch ($mode) {
        'staged' { @('git', '--pre-commit', '--staged') }
        # --diff-merges=first-parent: auch Geheimnisse aus Merge-Commits sehen (wie die CI)
        'range' { @('git', '--log-opts', "--diff-merges=first-parent $Range") }
        'path' { @('dir') }
    })
    $arguments += @('--redact', '--ignore-gitleaks-allow', '--no-banner', '--exit-code', '0', '--report-format', 'json', '--report-path', $report)
    if ($config) { $arguments += @('--config', $config) }
    $arguments += $source

    $log = & $gitleaks.Source @arguments 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $tail = @($log | ForEach-Object { "$_" } | Select-Object -Last 5)
        Stop-Tool 3 (@("Fehler: gitleaks ist mit Exitcode $exitCode fehlgeschlagen, die Prüfung ist nicht aussagekräftig.") + $tail)
    }
    if (-not (Test-Path -LiteralPath $report -PathType Leaf)) { Stop-Tool 3 'Fehler: gitleaks hat keinen Bericht geschrieben, die Prüfung ist nicht aussagekräftig.' }
    $raw = Get-Content -LiteralPath $report -Raw -Encoding utf8
    if ([string]::IsNullOrWhiteSpace($raw)) { Stop-Tool 3 'Fehler: Bericht von gitleaks ist leer, die Prüfung ist nicht aussagekräftig.' }
    try { $parsed = $raw | ConvertFrom-Json -NoEnumerate }
    catch { Stop-Tool 3 'Fehler: Bericht von gitleaks ist kein gültiges JSON, die Prüfung ist nicht aussagekräftig.' }
    # gitleaks schreibt immer ein JSON-Array; '{}', 'null' oder eine Zahl sind kein sauberer Lauf.
    if ($parsed -isnot [array]) { Stop-Tool 3 'Fehler: Bericht von gitleaks ist kein JSON-Array, die Prüfung ist nicht aussagekräftig.' }
    $findings = @($parsed)
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}

$scope = switch ($mode) { 'staged' { 'vorgemerkte Änderungen' } 'range' { "Commits $Range" } 'path' { "Ordner $source" } }
$ruleInfo = if ($config) { "Konfiguration $config" } else { 'gitleaks-Standardregeln (keine .gitleaks.toml gefunden)' }
if ($findings.Count -eq 0) { Stop-Tool 0 "Keine Funde ($scope; $ruleInfo)." }

# Nur Fundstelle ausgeben, nie Secret oder Match.
$lines = @("$($findings.Count) Fund(e) in $scope ($ruleInfo). Nicht committen: Datei bereinigen oder aus dem Staging nehmen.")
foreach ($finding in $findings) {
    $file = "$($finding.File)" -replace '\\', '/'
    $rootFwd = $source -replace '\\', '/'
    if ($file.StartsWith("$rootFwd/")) { $file = $file.Substring($rootFwd.Length + 1) }
    $commit = ''
    if ($finding.PSObject.Properties['Commit'] -and $finding.Commit) { $commit = " Commit $("$($finding.Commit)".Substring(0, [Math]::Min(7, "$($finding.Commit)".Length)))" }
    $lines += "  ${file}:$($finding.StartLine) Regel $($finding.RuleID)$commit"
}
Stop-Tool 1 $lines
