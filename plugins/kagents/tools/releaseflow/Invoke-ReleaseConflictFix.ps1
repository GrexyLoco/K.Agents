#Requires -Version 7.4

<#
.SYNOPSIS
    Behebt Merge-Konflikte zwischen einem Release-Branch und einem Source-Branch
    in einem zweistufigen Prozess.

.DESCRIPTION
    Phase 1 (-Prepare): Erstellt einen Fix-Branch, fuehrt einen probeweisen Merge
    durch und listet Konflikt-Dateien auf. Der Nutzer behebt die Konflikte manuell.

    Phase 2 (-Complete): Committet die geloesten Konflikte und pusht den fix/-Branch.
    Es wird KEIN PR angelegt und KEIN Auto-Merge aktiviert: Den PR legt auto-pr.yml an.
    Das gilt nach dem Freeze gegen release/vX.Y.Z. Vor dem Freeze zielt auto-pr.yml auf
    dev/vX.Y.Z, der Fix kaeme dann nicht in den Release-Branch; in dem Fall und in Repos
    ohne auto-pr.yml zusaetzlich -CreatePr verwenden.

    Mit -CreatePr (nur zusammen mit -Complete) legt das Skript nach dem Push den PR gegen
    -ReleaseBranch an (Titel 'fix(release): merge-konflikte <release> <- <source>'), nie mit
    Auto-Merge. Existiert fuer den Branch schon ein PR (auto-pr.yml ist schneller), werden
    dessen URL und Basis gemeldet; weicht die Basis vom Release-Branch ab, gibt es eine
    Warnung, der PR wird nicht veraendert.

    Sicherheit: -Complete verweigert, ohne etwas zu committen oder zu pushen, wenn
    - der aktuelle Branch kein fix/-Branch ist,
    - kein Merge laeuft und der Branch keine Commits ueber origin/<release> hat (oder fremde
      Aenderungen im Arbeitsverzeichnis liegen),
    - geaenderte Dateien (auch bereits mit 'git add' gestagte) Konfliktmarker enthalten, die
      keine der beiden Merge-Seiten schon hatte,
    - Binaer- oder modify/delete-Konflikte ohne Entscheidung offen sind (dann 'git add' oder
      'git rm'),
    - -CreatePr gesetzt ist und gh fehlt.
    Gestaged werden nur verfolgte Aenderungen und Konflikt-Dateien ('git add -u'), nie 'git add -A';
    unversionierte Dateien werden gewarnt und nicht mitcommittet. Laeuft kein Merge mehr, aber der
    Commit liegt schon vor (Wiederholung nach Push-Fehler, oder -Complete und danach -CreatePr),
    wird der Commit uebersprungen und nur gepusht.

.PARAMETER ReleaseBranch
    Name des Ziel-Release-Branches (z.B. 'release/v1.15.0'). Pflicht bei der Ausfuehrung.

.PARAMETER SourceBranch
    Name des Quell-Branches (Standard: 'master').

.PARAMETER Prepare
    Phase 1: Fix-Branch anlegen und Merge vorbereiten.

.PARAMETER Complete
    Phase 2: Konflikte committen und pushen (ohne PR).

.PARAMETER CreatePr
    Zusaetzlich zu -Complete: PR gegen den Release-Branch anlegen (ohne Auto-Merge).

.EXAMPLE
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch 'release/v1.15.0' -Prepare
    # Phase 1: Fix-Branch erstellen, Konflikte anzeigen

.EXAMPLE
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch 'release/v1.15.0' -Complete
    # Phase 2: Konflikte committen und pushen; den PR legt auto-pr.yml an

.EXAMPLE
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch 'release/v1.15.0' -Complete -CreatePr
    # Phase 2 mit PR gegen den Release-Branch (vor dem Freeze oder ohne auto-pr.yml)
#>
[CmdletBinding()]
param(
    [string]$ReleaseBranch,

    [string]$SourceBranch = 'master',

    [switch]$Prepare,
    [switch]$Complete,
    [switch]$CreatePr
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ─── Hilfsfunktionen ────────────────────────────────────────────────────────

function Invoke-Git {
    [CmdletBinding()]
    param([string[]]$Args)
    # git liefert Pfade in UTF-8; unter Windows sonst falsch dekodiert (Umlaute)
    $previous = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { Write-Verbose 'Konsolen-Encoding nicht setzbar' }
    try {
        $output = git @Args 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "git $($Args -join ' ') failed (exit $LASTEXITCODE):`n$output"
        }
        return $output
    } finally {
        try { [Console]::OutputEncoding = $previous } catch { Write-Verbose 'Konsolen-Encoding nicht rueckstellbar' }
    }
}

function Invoke-Gh {
    [CmdletBinding()]
    param([string[]]$Args)
    $output = gh @Args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "gh $($Args -join ' ') failed (exit $LASTEXITCODE):`n$output"
    }
    return $output
}

function Test-GhAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return [bool](Get-Command gh -ErrorAction SilentlyContinue)
}

function Get-GitPathList {
    # Pfadliste mit -z und ohne Quoting (Umlaute/Sonderzeichen bleiben lesbar)
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string[]]$GitArgs)

    $raw = (Invoke-Git (@('-c', 'core.quotepath=false') + $GitArgs + '-z') | ForEach-Object { "$_" }) -join "`n"
    return [string[]]@($raw -split "`0" | Where-Object { $_ -ne '' })
}

function Test-GitRevision {
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Ref)
    git rev-parse -q --verify $Ref 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# ─── Phase 1: Prepare ───────────────────────────────────────────────────────

function Invoke-Prepare {
    [CmdletBinding()]
    param(
        [string]$ReleaseBranch,
        [string]$SourceBranch
    )

    Write-Information "=== Phase 1: Konflikt-Fix vorbereiten ===" -InformationAction Continue
    Write-Information "Release-Branch : ${ReleaseBranch}" -InformationAction Continue
    Write-Information "Source-Branch  : ${SourceBranch}" -InformationAction Continue
    Write-Information '' -InformationAction Continue

    # 1. Fetch
    Write-Information "Fetching origin..." -InformationAction Continue
    Invoke-Git @('fetch', 'origin') | Out-Null

    # 2. Fix-Branch erstellen
    $previousBranch = (Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD') | Select-Object -First 1)
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmm'
    $fixBranch = "fix/conflict-${timestamp}"
    Write-Information "Erstelle Branch: ${fixBranch}" -InformationAction Continue
    Invoke-Git @('checkout', '-b', $fixBranch, "origin/${ReleaseBranch}") | Out-Null

    # 3. Merge vorbereiten (kein Commit, kein Fast-Forward)
    Write-Information "Merge vorbereiten: origin/${SourceBranch} → ${fixBranch}..." -InformationAction Continue
    $mergeOutput = git merge "origin/${SourceBranch}" --no-commit --no-ff 2>&1
    # Merge kann mit exit 1 enden wenn Konflikte vorhanden sind — das ist erwartet
    $mergeExitCode = $LASTEXITCODE

    # 4. Konflikt-Dateien auflisten
    $conflictFiles = @(Get-GitPathList @('diff', '--name-only', '--diff-filter=U'))

    if ($conflictFiles.Count -eq 0) {
        if ($mergeExitCode -ne 0) {
            throw "Merge von origin/${SourceBranch} fehlgeschlagen, ohne Konflikt-Dateien (git exit ${mergeExitCode}):`n$($mergeOutput -join "`n")`nDer Branch '${fixBranch}' wurde angelegt und ist ausgecheckt. Zurueck: git checkout '${previousBranch}'; git branch -D '${fixBranch}'"
        }
        Write-Information "Keine Konflikte gefunden — Merge war sauber." -InformationAction Continue
        Write-Information "Abbrechen des Merge-Commits..." -InformationAction Continue
        git merge --abort 2>&1 | Out-Null
        Write-Warning "Merge ohne Konflikte — Invoke-ReleaseConflictFix ist hier nicht erforderlich. Der Branch '${fixBranch}' bleibt ausgecheckt (zurueck: git checkout '${previousBranch}')."
        return
    }

    Write-Information '' -InformationAction Continue
    Write-Information "Konflikt-Dateien ($($conflictFiles.Count)):" -InformationAction Continue
    foreach ($file in $conflictFiles) {
        Write-Information "  $file" -InformationAction Continue
    }

    Write-Information '' -InformationAction Continue
    Write-Information "PHASE 1 COMPLETE — Konflikte in den obigen Dateien beheben, dann -Complete aufrufen:" -InformationAction Continue
    Write-Information "  .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch '${ReleaseBranch}' -SourceBranch '${SourceBranch}' -Complete" -InformationAction Continue
}

# ─── Phase 2: Pruefungen ────────────────────────────────────────────────────

function Get-ConflictFixCommitMessage {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$ReleaseBranch,
        [string]$SourceBranch
    )

    # Format wie vom commit-msg-Hook verlangt: Kleinschreibung, Leerzeile, Bulletpoint
    return @"
fix(release): merge-konflikte ${ReleaseBranch} <- ${SourceBranch} beheben

- konflikte beim merge von ${SourceBranch} in ${ReleaseBranch} manuell geloest
"@
}

function Get-MarkerLine {
    # Konfliktmarker-Zeilen (<<<<<<< und >>>>>>>) einer Textquelle
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string[]]$Line)
    return [string[]]@($Line | Where-Object { $_ -match '^(<{7}|>{7})(\s|$)' })
}

function Get-RevMarkerLine {
    # Marker-Zeilen einer Datei in einer Revision (leer, wenn es sie dort nicht gibt)
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string]$Rev, [string]$Path)
    $content = git show "${Rev}:${Path}" 2>$null
    if ($LASTEXITCODE -ne 0) { return [string[]]@() }
    return Get-MarkerLine -Line @($content)
}

function Get-FileConflictMarker {
    # Marker, die in der Arbeitskopie stehen, aber in keiner der beiden Seiten (HEAD, MERGE_HEAD)
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string]$Path, [string]$TopLevel)

    $full = Join-Path $TopLevel $Path
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return [string[]]@() }   # geloescht
    try {
        $lines = [IO.File]::ReadAllLines($full)
    } catch {
        throw "Datei '${Path}' ist nicht lesbar, Konfliktmarker nicht pruefbar: $($_.Exception.Message)"
    }
    $found = @(Get-MarkerLine -Line $lines)
    if ($found.Count -eq 0) { return $found }
    $known = @(Get-RevMarkerLine -Rev 'HEAD' -Path $Path) + @(Get-RevMarkerLine -Rev 'MERGE_HEAD' -Path $Path)
    return [string[]]@($found | Where-Object { $known -notcontains $_ })
}

function Get-FileWithConflictMarker {
    # Alle Dateien, die der Merge oder die Loesung gegenueber HEAD geaendert hat (gestaged oder nicht)
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $topLevel = (Invoke-Git @('rev-parse', '--show-toplevel') | Select-Object -First 1)
    $paths = @(Get-GitPathList @('diff', '--name-only', 'HEAD'))
    $hits = foreach ($path in $paths) {
        if (@(Get-FileConflictMarker -Path $path -TopLevel $topLevel).Count -gt 0) { $path }
    }
    return [string[]]@($hits)
}

function Get-UndecidedConflict {
    # Noch ungemergte Dateien ohne Marker, die nicht von Hand loesbar sind: Binaerdateien
    # und modify/delete (eine Seite fehlt). Dafuer ist ein 'git add' / 'git rm' noetig.
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $topLevel = (Invoke-Git @('rev-parse', '--show-toplevel') | Select-Object -First 1)
    $stages = @{}
    foreach ($entry in @(Get-GitPathList @('ls-files', '-u'))) {
        if ($entry -match '^\d+ \w+ (\d)\t(.+)$') {
            if (-not $stages.ContainsKey($Matches[2])) { $stages[$Matches[2]] = @() }
            $stages[$Matches[2]] += [int]$Matches[1]
        }
    }
    $undecided = foreach ($path in $stages.Keys) {
        $full = Join-Path $topLevel $path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }   # von Hand geloescht = Entscheidung
        $sides = $stages[$path]
        $isBinary = [IO.File]::ReadAllBytes($full) -contains 0
        if ($isBinary -or ($sides -notcontains 2) -or ($sides -notcontains 3)) { $path }
    }
    return [string[]]@($undecided | Sort-Object)
}

function Assert-ConflictFixState {
    # Verweigert, ohne etwas zu veraendern, wenn -Complete hier nicht sicher ist.
    # Liefert 'Merge' (Merge laeuft, committen) oder 'Committed' (nur noch pushen).
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$ReleaseBranch, [string]$Branch)

    if ($Branch -notlike 'fix/*') {
        throw "Abbruch: aktueller Branch '${Branch}' ist kein fix/-Branch. Es wurde nichts committet oder gepusht. Zuerst -Prepare ausfuehren bzw. auf den fix/conflict-*-Branch wechseln."
    }

    if (Test-GitRevision 'MERGE_HEAD') {
        $undecided = @(Get-UndecidedConflict)
        if ($undecided.Count -gt 0) {
            Write-Warning "Konflikte ohne Marker (Binaer- oder modify/delete-Konflikt), fuer die keine Entscheidung vorliegt:`n  $($undecided -join "`n  ")"
            throw "Abbruch: Entscheidung fehlt fuer: $($undecided -join ', '). Mit 'git add <datei>' (Version behalten) oder 'git rm <datei>' (loeschen) entscheiden, dann -Complete erneut. Es wurde nichts committet oder gepusht."
        }
        $withMarkers = @(Get-FileWithConflictMarker)
        if ($withMarkers.Count -gt 0) {
            throw "Abbruch: Konfliktmarker in Dateien. Es wurde nichts committet oder gepusht. Konflikte in diesen Dateien beheben (Merge laeuft weiter, nichts wurde zurueckgesetzt):`n  $($withMarkers -join "`n  ")"
        }
        return 'Merge'
    }

    if (@(Invoke-Git @('status', '--porcelain', '--untracked-files=no')).Count -gt 0) {
        throw "Abbruch: kein Merge in Arbeit, aber es gibt Aenderungen im Arbeitsverzeichnis. Sie werden nicht unter einem Merge-Titel committet. Es wurde nichts committet oder gepusht."
    }
    $ahead = [int](Invoke-Git @('rev-list', '--count', "origin/${ReleaseBranch}..HEAD") | Select-Object -First 1)
    if ($ahead -eq 0) {
        throw "Abbruch: kein Merge in Arbeit und der Branch '${Branch}' hat keine Commits ueber origin/${ReleaseBranch} hinaus. Zuerst -Prepare ausfuehren und die Konflikte loesen."
    }
    return 'Committed'
}

function Write-UntrackedWarning {
    [CmdletBinding()]
    param()
    $untracked = @(Get-GitPathList @('ls-files', '--others', '--exclude-standard'))
    if ($untracked.Count -gt 0) {
        Write-Warning "Unversionierte Dateien werden NICHT mitcommittet (bei Bedarf selbst 'git add'):`n  $($untracked -join "`n  ")"
    }
}

function Save-ConflictFixCommit {
    [CmdletBinding()]
    param([string]$ReleaseBranch, [string]$SourceBranch)

    # Nur verfolgte Aenderungen und Konflikt-Dateien stagen, nie `git add -A`
    Write-Information "Staging verfolgter Aenderungen und Konflikt-Dateien..." -InformationAction Continue
    Invoke-Git @('add', '-u') | Out-Null
    $conflicts = @(Get-GitPathList @('diff', '--name-only', '--diff-filter=U'))
    if ($conflicts.Count -gt 0) { Invoke-Git (@('add', '--') + $conflicts) | Out-Null }

    # Commit (Nachricht per Datei, damit mehrzeilig und hook-konform)
    $commitMsg = Get-ConflictFixCommitMessage -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch
    Write-Information "Commit: $(($commitMsg -split "`n")[0])" -InformationAction Continue
    $msgFile = Join-Path ([IO.Path]::GetTempPath()) "rcf-commit-$([guid]::NewGuid().ToString('N')).txt"
    try {
        Set-Content -LiteralPath $msgFile -Value $commitMsg -Encoding utf8NoBOM
        Invoke-Git @('commit', '-F', $msgFile) | Out-Null
    } finally {
        Remove-Item -LiteralPath $msgFile -Force -ErrorAction SilentlyContinue
    }
}

# ─── Phase 2: Pull Request ──────────────────────────────────────────────────

function Get-OpenPrForBranch {
    [CmdletBinding()]
    param([string]$Branch)

    $json = Invoke-Gh @('pr', 'list', '--head', $Branch, '--state', 'open', '--json', 'url,baseRefName')
    $text = ($json | ForEach-Object { "$_" }) -join "`n"
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return @($text | ConvertFrom-Json) | Select-Object -First 1
}

function Write-ExistingPrReport {
    [CmdletBinding()]
    param($Pr, [string]$ReleaseBranch)

    Write-Information "PR existiert bereits: $($Pr.url) (Basis: $($Pr.baseRefName))" -InformationAction Continue
    if ($Pr.baseRefName -ne $ReleaseBranch) {
        Write-Warning "Der vorhandene PR zielt auf '$($Pr.baseRefName)', nicht auf '${ReleaseBranch}'. Der Fix erreicht den Release-Branch so nicht. Der PR wurde NICHT veraendert: Basis manuell auf '${ReleaseBranch}' stellen oder neu anlegen."
    }
}

function Submit-ConflictFixPr {
    # Legt den PR gegen den Release-Branch an (nie mit Auto-Merge); meldet einen vorhandenen PR
    [CmdletBinding()]
    param([string]$ReleaseBranch, [string]$SourceBranch, [string]$Branch)

    $existing = Get-OpenPrForBranch -Branch $Branch
    if ($existing) {
        Write-ExistingPrReport -Pr $existing -ReleaseBranch $ReleaseBranch
        return $existing.url
    }

    $prTitle = "fix(release): merge-konflikte ${ReleaseBranch} <- ${SourceBranch}"
    $prBody  = "Behebt Merge-Konflikte zwischen ``${ReleaseBranch}`` und ``${SourceBranch}``."
    Write-Information "Erstelle PR: ${prTitle}" -InformationAction Continue
    try {
        $prUrl = Invoke-Gh @('pr', 'create', '--base', $ReleaseBranch, '--head', $Branch, '--title', $prTitle, '--body', $prBody)
    } catch {
        # Race mit auto-pr.yml: der PR kann zwischen Pruefung und Anlage entstanden sein
        $existing = Get-OpenPrForBranch -Branch $Branch
        if (-not $existing) { throw }
        Write-ExistingPrReport -Pr $existing -ReleaseBranch $ReleaseBranch
        return $existing.url
    }
    Write-Information "PR URL: ${prUrl}" -InformationAction Continue
    return $prUrl
}

# ─── Phase 2: Complete ──────────────────────────────────────────────────────

function Invoke-Complete {
    [CmdletBinding()]
    param(
        [string]$ReleaseBranch,
        [string]$SourceBranch,
        [switch]$CreatePr
    )

    Write-Information "=== Phase 2: Konflikt-Fix abschliessen ===" -InformationAction Continue
    Write-Information '' -InformationAction Continue

    # 0. Pruefungen, bevor irgendetwas committet oder gepusht wird
    if ($CreatePr -and -not (Test-GhAvailable)) {
        throw "Abbruch: -CreatePr braucht die GitHub CLI 'gh', sie ist nicht im PATH. Es wurde nichts committet oder gepusht."
    }
    $branch = (Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD') | Select-Object -First 1)
    $state = Assert-ConflictFixState -ReleaseBranch $ReleaseBranch -Branch $branch

    # 1. Commit (entfaellt, wenn er schon vorliegt, z.B. bei Wiederholung nach Push-Fehler)
    if ($state -eq 'Merge') {
        Write-UntrackedWarning
        Save-ConflictFixCommit -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch
    } else {
        Write-Information "Merge-Commit liegt schon vor — nur noch pushen." -InformationAction Continue
    }

    # 2. Push
    Write-Information "Pushing Branch..." -InformationAction Continue
    Invoke-Git @('push', '-u', 'origin', 'HEAD') | Out-Null

    Write-Information '' -InformationAction Continue
    if (-not $CreatePr) {
        Write-Information "PHASE 2 COMPLETE — Branch '${branch}' gepusht, kein PR angelegt." -InformationAction Continue
        Write-Information "Naechster Schritt: auto-pr.yml legt den PR an. Nach dem Freeze zielt er auf ${ReleaseBranch}." -InformationAction Continue
        Write-Information "Vor dem Freeze zielt auto-pr.yml auf dev/vX.Y.Z; der Fix kaeme dann nicht in den Release-Branch." -InformationAction Continue
        Write-Information "In dem Fall und in Repos ohne auto-pr.yml: -Complete -CreatePr erneut aufrufen." -InformationAction Continue
        return
    }

    # 3. PR gegen den Release-Branch
    $prUrl = Submit-ConflictFixPr -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch -Branch $branch
    Write-Information "PHASE 2 COMPLETE" -InformationAction Continue
    return $prUrl
}

# ─── Entry Point: nur ausfuehren wenn nicht dot-sourced ─────────────────────

if ($MyInvocation.InvocationName -ne '.') {
    $usage = @"

Usage:
  Phase 1 (Konflikte vorbereiten):
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch '<branch>' [-SourceBranch '<branch>'] -Prepare

  Phase 2 (Konflikte committen und pushen; PR legt auto-pr.yml an):
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch '<branch>' [-SourceBranch '<branch>'] -Complete

  Phase 2 mit PR gegen den Release-Branch (ohne Auto-Merge):
    .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch '<branch>' [-SourceBranch '<branch>'] -Complete -CreatePr
"@

    if ([string]::IsNullOrWhiteSpace($ReleaseBranch)) {
        throw "Parameter -ReleaseBranch fehlt.`n$usage"
    }
    if (-not $Prepare -and -not $Complete) {
        throw "Kein Modus angegeben. Bitte -Prepare oder -Complete verwenden.`n$usage"
    }
    if ($CreatePr -and -not $Complete) {
        throw "-CreatePr ist nur zusammen mit -Complete erlaubt.`n$usage"
    }

    if ($Prepare) {
        Invoke-Prepare -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch
    }

    if ($Complete) {
        Invoke-Complete -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch -CreatePr:$CreatePr
    }
}
