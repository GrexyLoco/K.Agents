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

function Exit-Tool {
    param([int] $Code, [string[]] $Message)
    $Message | ForEach-Object { Write-Output $_ }
    exit $Code
}

# --- Betriebsart ------------------------------------------------------------------------------
# ContainsKey statt Wahrheitswert: ein leerer Wert ist ein Fehler, kein stiller Rückfall auf -Staged.
$given = @(@('Staged', 'Range', 'Path') | Where-Object { $PSBoundParameters.ContainsKey($_) -and ($_ -ne 'Staged' -or $Staged.IsPresent) })
if ($given.Count -gt 1) { Exit-Tool 2 'Abgebrochen: genau eine Betriebsart angeben (-Staged, -Range oder -Path).' }
$mode = if ($given.Count -eq 0) { 'staged' } else { $given[0].ToLowerInvariant() }
if ($mode -eq 'range' -and [string]::IsNullOrWhiteSpace($Range)) { Exit-Tool 2 'Abgebrochen: -Range darf nicht leer sein.' }
if ($mode -eq 'path' -and [string]::IsNullOrWhiteSpace($Path)) { Exit-Tool 2 'Abgebrochen: -Path darf nicht leer sein.' }

# Revisionen: kein führendes '-' (sonst Option für git), nur Zeichen, die in Refs und SHAs vorkommen. '@' darf vorn stehen
# ('@' = HEAD, '@{u}' = Upstream): die Rohrevision geht nur an 'git rev-parse --verify', an rev-list und gitleaks gehen nur SHAs.
$revPattern = '^[A-Za-z0-9_@][A-Za-z0-9_./@{}~^+-]*$'
$rangeParts = $null
if ($mode -eq 'range') {
    $rangeParts = @([regex]::Split($Range, '\.\.'))
    if ($rangeParts.Count -ne 2 -or $rangeParts[0] -notmatch $revPattern -or $rangeParts[1] -notmatch $revPattern -or $rangeParts[0].EndsWith('.') -or $rangeParts[1].StartsWith('.')) {
        Exit-Tool 2 "Abgebrochen: -Range erwartet '<base>..<head>' mit gültigen Revisionen (z. B. origin/feature/x..HEAD), erhalten: '$Range'."
    }
}

# --- Quelle und Wurzelordner ------------------------------------------------------------------
$git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
# Pfade normalisiert vergleichen: voller Pfad ohne abschließenden Trenner (Wurzeln wie 'C:\' und '/' bleiben heil);
# Groß-/Kleinschreibung nur unter Windows ignorieren.
$pathComparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
function ConvertTo-NormalizedPath {
    param([string] $Value)
    [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($Value))
}
function Test-SamePath {
    param([string] $Left, [string] $Right)
    [string]::Equals((ConvertTo-NormalizedPath $Left), (ConvertTo-NormalizedPath $Right), $pathComparison)
}

function Get-GitRoot {
    param([string] $Folder)
    if (-not $git) { return $null }
    $top = & $git.Source -C $Folder rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $top) { return $null }
    [System.IO.Path]::GetFullPath(("$top").Trim())
}

$callerDir = (Get-Location).ProviderPath
$source = $null
$roots = [System.Collections.Generic.List[string]]::new()
if ($mode -eq 'path') {
    $source = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $callerDir $Path }
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { Exit-Tool 2 "Abgebrochen: Ordner nicht gefunden: $Path" }
    $source = ConvertTo-NormalizedPath $source
    $roots.Add($source)
    $repoRoot = Get-GitRoot $source
    if ($repoRoot -and -not (Test-SamePath $repoRoot $source)) { $roots.Add($repoRoot) }
} else {
    $source = Get-GitRoot $callerDir
    if (-not $source) { Exit-Tool 2 "Abgebrochen: kein Git-Repository (-$(if ($mode -eq 'range') { 'Range' } else { 'Staged' }) braucht eines; für einen Ordner ohne Git -Path verwenden)." }
    $roots.Add($source)
}

# Eine .gitleaksignore würde Funde still unterdrücken (gitleaks liest sie aus dem Arbeitsordner und dem
# Quellordner). Wie die CI: rekursiv in den geprüften Ordnern außerhalb von .git. Der Arbeitsordner des Aufrufers
# nur flach: gitleaks liest dort nach --gitleaks-ignore-path (leer) nichts mehr, eine tiefe Suche wäre langsam.
# In einem Git-Repo kommt die Dateiliste von git (schnell, ohne .git und ohne ignorierte Ordner wie node_modules);
# außerhalb von Git oder bei einem Fehler von git bleibt es bei der rekursiven Suche (im Zweifel ablehnen).
# Die git-Suche in verschachtelten Ordnern ist Absicherung zusätzlich: gitleaks liest .gitleaksignore nur aus dem
# Quellordner (und --gitleaks-ignore-path); das CI-Skript sucht strenger.
function Find-IgnoreFile {
    param([string] $Folder)
    if ($git) {
        $listed = & $git.Source -C $Folder ls-files --cached --others --exclude-standard -z 2>$null
        if ($LASTEXITCODE -eq 0) {
            $match = @(("$(@($listed) -join "`n")" -split "`0") | Where-Object {
                    $_ -and [string]::Equals([System.IO.Path]::GetFileName($_), '.gitleaksignore', $pathComparison)
                } | Select-Object -First 1)
            if ($match.Count -gt 0) { return (Join-Path $Folder $match[0]) }
            return $null
        }
    }
    $found = Get-ChildItem -LiteralPath $Folder -Recurse -Force -File -Filter '.gitleaksignore' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } | Select-Object -First 1
    if ($found) { $found.FullName }
}
# Flach (ohne -Recurse, mit -Force): gitleaks liest die Datei aus dem Quellordner auch dann, wenn .gitignore sie
# ausnimmt (die git-Dateiliste übersieht sie) oder git nichts liefert.
function Find-IgnoreFileFlat {
    param([string] $Folder)
    $found = Get-ChildItem -LiteralPath $Folder -Force -File -Filter '.gitleaksignore' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $found.FullName }
}
$hit = $null
foreach ($root in $roots) {
    $hit = Find-IgnoreFile $root
    if (-not $hit) { $hit = Find-IgnoreFileFlat $root }
    if ($hit) { break }
}
# Arbeitsordner immer flach prüfen (billig, auch bei Groß-/Kleinschreibung auf Windows sicher)
if (-not $hit) { $hit = Find-IgnoreFileFlat $callerDir }
if ($hit) {
    Exit-Tool 2 "Abgebrochen: '$hit' ist nicht erlaubt: gitleaks liest sie und würde Funde still unterdrücken. Ausnahmen gehören nur in .gitleaks.toml."
}

# --- Bereich (-Range): auflösen, sonst meldet gitleaks fälschlich "keine Funde" -----------------
$resolvedRange = $null
if ($mode -eq 'range') {
    if (-not $git) { Exit-Tool 3 'Fehler: git ist nicht installiert.' }
    $shas = foreach ($rev in $rangeParts) {
        $sha = & $git.Source -C $source rev-parse --verify --quiet "$rev^{commit}" 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $sha) {
            $hint = if ($rev -like 'origin/*') { " Branch noch nicht gepusht? Dann -Range <basis>..HEAD verwenden oder -Staged." } else { '' }
            Exit-Tool 2 "Abgebrochen: Revision '$rev' im Bereich '$Range' nicht auflösbar.$hint"
        }
        "$sha".Trim()
    }
    $resolvedRange = "$($shas[0])..$($shas[1])"
    # Ohne --end-of-options (erst ab neuerem Git): die strenge Prüfung oben lässt kein führendes '-' zu, und die
    # aufgelösten SHAs beginnen nie mit '-'. Nur stdout lesen, Exitcode prüfen, Zahl per TryParse.
    $counted = & $git.Source -C $source rev-list --count $resolvedRange 2>$null
    if ($LASTEXITCODE -ne 0) { Exit-Tool 2 "Abgebrochen: Commit-Bereich '$Range' nicht lesbar." }
    $commitCount = 0
    if (-not [int]::TryParse(("$counted").Trim(), [ref] $commitCount)) { Exit-Tool 3 'Fehler: git rev-list lieferte keine Zahl, die Prüfung ist nicht aussagekräftig.' }
    if ($commitCount -eq 0) { Exit-Tool 0 "Keine Funde: keine Commits im Bereich $Range, nichts zu prüfen." }
}

# --- gitleaks ---------------------------------------------------------------------------------
$gitleaks = Get-Command gitleaks -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $gitleaks) {
    Exit-Tool 3 @(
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
# GITLEAKS_*-Variablen (z. B. GITLEAKS_CONFIG) dürfen die Regeln nicht still ändern.
$savedEnv = @{}
foreach ($item in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'GITLEAKS_*' })) { $savedEnv[$item.Name] = $item.Value }
try {
    New-Item -ItemType Directory -Path $tempDir | Out-Null
    foreach ($name in $savedEnv.Keys) { Remove-Item -LiteralPath "Env:$name" }

    $arguments = @(switch ($mode) {
        'staged' { @('git', '--pre-commit', '--staged') }
        # --diff-merges=first-parent: auch Geheimnisse aus Merge-Commits sehen (wie die CI)
        'range' { @('git', '--log-opts', "--diff-merges=first-parent $resolvedRange") }
        'path' { @('dir') }
    })
    # --gitleaks-ignore-path: leerer Ordner, damit keine .gitleaksignore aus dem Arbeitsordner gelesen wird
    $arguments += @('--redact', '--ignore-gitleaks-allow', '--no-banner', '--exit-code', '0', '--report-format', 'json', '--report-path', $report, '--gitleaks-ignore-path', $tempDir)
    if ($config) { $arguments += @('--config', $config) }
    $arguments += $source

    # Arbeitsordner = Quellordner, nicht der des Aufrufers
    Push-Location -LiteralPath $source
    try { $log = & $gitleaks.Source @arguments 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
    if ($exitCode -ne 0) {
        $tail = @($log | ForEach-Object { "$_" } | Select-Object -Last 5)
        Exit-Tool 3 (@("Fehler: gitleaks ist mit Exitcode $exitCode fehlgeschlagen, die Prüfung ist nicht aussagekräftig.") + $tail)
    }
    if (-not (Test-Path -LiteralPath $report -PathType Leaf)) { Exit-Tool 3 'Fehler: gitleaks hat keinen Bericht geschrieben, die Prüfung ist nicht aussagekräftig.' }
    $raw = Get-Content -LiteralPath $report -Raw -Encoding utf8
    if ([string]::IsNullOrWhiteSpace($raw)) { Exit-Tool 3 'Fehler: Bericht von gitleaks ist leer, die Prüfung ist nicht aussagekräftig.' }
    try { $parsed = $raw | ConvertFrom-Json -NoEnumerate }
    catch { Exit-Tool 3 'Fehler: Bericht von gitleaks ist kein gültiges JSON, die Prüfung ist nicht aussagekräftig.' }
    # gitleaks schreibt immer ein JSON-Array; '{}', 'null' oder eine Zahl sind kein sauberer Lauf.
    if ($parsed -isnot [array]) { Exit-Tool 3 'Fehler: Bericht von gitleaks ist kein JSON-Array, die Prüfung ist nicht aussagekräftig.' }
    $findings = @($parsed)
} finally {
    foreach ($name in $savedEnv.Keys) { Set-Item -LiteralPath "Env:$name" -Value $savedEnv[$name] }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}

$scope = switch ($mode) { 'staged' { 'vorgemerkte Änderungen' } 'range' { "Commits $Range" } 'path' { "Ordner $source" } }
$ruleInfo = if ($config) { "Konfiguration $config" } else { 'gitleaks-Standardregeln (keine .gitleaks.toml gefunden, GITLEAKS_*-Umgebungsvariablen ignoriert)' }
if ($findings.Count -eq 0) { Exit-Tool 0 "Keine Funde ($scope; $ruleInfo)." }

# Nur Fundstelle ausgeben, nie Secret oder Match.
$lines = @("$($findings.Count) Fund(e) in $scope ($ruleInfo). Nicht committen: Datei bereinigen oder aus dem Staging nehmen.")
foreach ($finding in $findings) {
    $file = "$($finding.File)" -replace '\\', '/'
    $rootPrefix = ($source -replace '\\', '/').TrimEnd('/') + '/'
    if ($file.StartsWith($rootPrefix, $pathComparison)) { $file = $file.Substring($rootPrefix.Length) }
    $commit = ''
    if ($finding.PSObject.Properties['Commit'] -and $finding.Commit) { $commit = " Commit $("$($finding.Commit)".Substring(0, [Math]::Min(7, "$($finding.Commit)".Length)))" }
    $lines += "  ${file}:$($finding.StartLine) Regel $($finding.RuleID)$commit"
}
Exit-Tool 1 $lines
