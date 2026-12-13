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

    Sicherheit: -Complete verweigert (ohne zu committen oder zu pushen), wenn der aktuelle
    Branch kein fix/-Branch ist oder noch ungemergte Dateien Konfliktmarker enthalten.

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
    $output = git @Args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Args -join ' ') failed (exit $LASTEXITCODE):`n$output"
    }
    return $output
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
    $conflictFiles = git diff --name-only --diff-filter=U 2>&1
    $conflictCount = @($conflictFiles | Where-Object { $_ -ne '' }).Count

    if ($mergeExitCode -eq 0 -and $conflictCount -eq 0) {
        Write-Information "Keine Konflikte gefunden — Merge war sauber." -InformationAction Continue
        Write-Information "Abbrechen des Merge-Commits..." -InformationAction Continue
        git merge --abort 2>&1 | Out-Null
        Write-Warning "Merge ohne Konflikte — Invoke-ReleaseConflictFix ist hier nicht erforderlich."
        return
    }

    Write-Information '' -InformationAction Continue
    Write-Information "Konflikt-Dateien (${conflictCount}):" -InformationAction Continue
    foreach ($file in ($conflictFiles | Where-Object { $_ -ne '' })) {
        Write-Information "  $file" -InformationAction Continue
    }

    Write-Information '' -InformationAction Continue
    Write-Information "PHASE 1 COMPLETE — Konflikte in den obigen Dateien beheben, dann -Complete aufrufen:" -InformationAction Continue
    Write-Information "  .\Invoke-ReleaseConflictFix.ps1 -ReleaseBranch '${ReleaseBranch}' -SourceBranch '${SourceBranch}' -Complete" -InformationAction Continue
}

# ─── Phase 2: Complete ──────────────────────────────────────────────────────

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

function Get-ConflictMarkerFile {
    # Liefert die noch ungemergten Dateien, die Konfliktmarker enthalten. Geprueft werden
    # nur Dateien im Konflikt: Markdown-Unterstreichungen (=======) anderswo stoeren nicht.
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $unmerged = @(Invoke-Git @('diff', '--name-only', '--diff-filter=U') |
        ForEach-Object { "$_" } | Where-Object { $_ -ne '' })
    $topLevel = (Invoke-Git @('rev-parse', '--show-toplevel') | Select-Object -First 1)
    $hits = foreach ($file in $unmerged) {
        $path = Join-Path $topLevel $file
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        if (Select-String -LiteralPath $path -Pattern '^(<{7}|>{7})(\s|$)' -Quiet) { $file }
    }
    return [string[]]@($hits)
}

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

function Invoke-Complete {
    [CmdletBinding()]
    param(
        [string]$ReleaseBranch,
        [string]$SourceBranch,
        [switch]$CreatePr
    )

    Write-Information "=== Phase 2: Konflikt-Fix abschliessen ===" -InformationAction Continue
    Write-Information '' -InformationAction Continue

    # 0. Sicherheitspruefungen, bevor irgendetwas committet oder gepusht wird
    $branch = (Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD') | Select-Object -First 1)
    if ($branch -notlike 'fix/*') {
        throw "Abbruch: aktueller Branch '${branch}' ist kein fix/-Branch. Es wurde nichts committet oder gepusht. Zuerst -Prepare ausfuehren bzw. auf den fix/conflict-*-Branch wechseln."
    }
    $withMarkers = @(Get-ConflictMarkerFile)
    if ($withMarkers.Count -gt 0) {
        throw "Abbruch: Konfliktmarker in noch ungemergten Dateien. Es wurde nichts committet oder gepusht. Konflikte in diesen Dateien beheben:`n  $($withMarkers -join "`n  ")"
    }

    # 1. Alle geaenderten Dateien stagen
    Write-Information "Staging aller Aenderungen..." -InformationAction Continue
    Invoke-Git @('add', '-A') | Out-Null

    # 2. Commit (Nachricht per Datei, damit mehrzeilig und hook-konform)
    $commitMsg = Get-ConflictFixCommitMessage -ReleaseBranch $ReleaseBranch -SourceBranch $SourceBranch
    Write-Information "Commit: $(($commitMsg -split "`n")[0])" -InformationAction Continue
    $msgFile = Join-Path ([IO.Path]::GetTempPath()) "rcf-commit-$([guid]::NewGuid().ToString('N')).txt"
    try {
        Set-Content -LiteralPath $msgFile -Value $commitMsg -Encoding utf8NoBOM
        Invoke-Git @('commit', '-F', $msgFile) | Out-Null
    } finally {
        Remove-Item -LiteralPath $msgFile -Force -ErrorAction SilentlyContinue
    }

    # 3. Push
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

    # 4. PR gegen den Release-Branch (nie mit Auto-Merge). auto-pr.yml kann schneller sein.
    $existing = Get-OpenPrForBranch -Branch $branch
    if ($existing) {
        Write-ExistingPrReport -Pr $existing -ReleaseBranch $ReleaseBranch
        Write-Information "PHASE 2 COMPLETE" -InformationAction Continue
        return $existing.url
    }

    $prTitle = "fix(release): merge-konflikte ${ReleaseBranch} <- ${SourceBranch}"
    $prBody  = "Behebt Merge-Konflikte zwischen ``${ReleaseBranch}`` und ``${SourceBranch}``."
    Write-Information "Erstelle PR: ${prTitle}" -InformationAction Continue
    try {
        $prUrl = Invoke-Gh @(
            'pr', 'create',
            '--base', $ReleaseBranch,
            '--head', $branch,
            '--title', $prTitle,
            '--body', $prBody
        )
    } catch {
        # Race mit auto-pr.yml: der PR kann zwischen Pruefung und Anlage entstanden sein
        $existing = Get-OpenPrForBranch -Branch $branch
        if (-not $existing) { throw }
        Write-ExistingPrReport -Pr $existing -ReleaseBranch $ReleaseBranch
        Write-Information "PHASE 2 COMPLETE" -InformationAction Continue
        return $existing.url
    }

    Write-Information "PHASE 2 COMPLETE" -InformationAction Continue
    Write-Information "PR URL: ${prUrl}" -InformationAction Continue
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
