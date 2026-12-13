#Requires -Version 7.4

<#
.SYNOPSIS
    Zeigt den aktuellen ReleaseFlow Train-Status eines GitHub-Repos an.

.DESCRIPTION
    Ermittelt Phase, Version, Branches, Tags, Milestone, blockierende Issues
    und offene PRs des aktuellen ReleaseFlow Release Trains.

.PARAMETER Repo
    GitHub-Repo im Format 'Owner/Repo'. Optional — wird per `gh repo view` ermittelt
    wenn nicht angegeben.

.PARAMETER ActiveOnly
    Liefert nur das Ergebnis von Get-ActiveReleaseTrain (State Active | None | Unknown) ohne
    weitere Abfragen und Ausgaben. Der Guardrail ruft das Skript so auf.

    Das Result-Objekt enthaelt zusaetzlich TrainState, DraftVisible und TrainReason. Draft-Releases
    sieht nur, wer Schreibrecht hat; ohne Schreibrecht ist DraftVisible = $false und der Train wird
    aus Milestone und Branches erkannt.

.EXAMPLE
    .\Get-ReleaseTrain.ps1
    # Gibt Train-Status des aktuellen Repos aus

.EXAMPLE
    $train = .\Get-ReleaseTrain.ps1 -Repo 'GrexyLoco/K.Agents'
    $train.Phase
#>
[CmdletBinding()]
param(
    [string]$Repo = '',
    [switch]$ActiveOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ─── Hilfsfunktionen ────────────────────────────────────────────────────────

function Get-PhaseFromTag {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Tag)

    if ([string]::IsNullOrEmpty($Tag)) { return 'None' }

    if ($Tag -match '-alpha\d+$')       { return 'Alpha'  }
    if ($Tag -match '-freeze$')         { return 'Freeze' }
    if ($Tag -match '-beta\d+$')        { return 'Beta'   }
    if ($Tag -match '^v\d+\.\d+\.\d+$') { return 'Stable' }

    return 'None'
}

function Get-VersionFromTag {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Tag)

    if ([string]::IsNullOrEmpty($Tag)) { return '' }
    if ($Tag -match '^v(\d+\.\d+\.\d+)') {
        return $Matches[1]
    }
    return ''
}

# ─── Zug-Erkennung (einzige Stelle mit der Regel) ───────────────────────────

function Invoke-GhApiRaw {
    <#
    .SYNOPSIS
        Ruft gh auf und liefert Exit-Code und Ausgabe (stdout + stderr) getrennt vom Fehlerverhalten.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$GhArgs)

    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out  = & gh @GhArgs 2>&1
        $code = $LASTEXITCODE
        return [PSCustomObject]@{
            ExitCode = [int]$code
            Output   = (@($out) | ForEach-Object { "$_" }) -join "`n"
        }
    } catch {
        return [PSCustomObject]@{ ExitCode = -1; Output = "$($_.Exception.Message)" }
    } finally {
        $ErrorActionPreference = $prevPref
    }
}

function Get-TrainStateObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Active', 'None', 'Unknown')][string]$State,
        [string]$Reason = '',
        [object]$DraftVisible = $null,
        [string]$Version = '',
        [string]$MilestoneUrl = ''
    )

    [PSCustomObject]@{
        State          = $State
        Version        = $Version
        DevBranch      = if ($Version) { "dev/v${Version}" } else { $null }
        ReleaseBranch  = if ($Version) { "release/v${Version}" } else { $null }
        MilestoneTitle = if ($Version) { "v${Version}" } else { $null }
        MilestoneUrl   = $MilestoneUrl
        DraftVisible   = $DraftVisible
        Reason         = $Reason
    }
}

function ConvertFrom-JsonArray {
    # Liefert die Elemente eines JSON-Arrays; wirft, wenn die Ausgabe kein JSON-Array ist
    [CmdletBinding()]
    param([string]$Text)

    if ($null -eq $Text -or $Text.TrimStart() -notmatch '^\[') { throw 'Antwort ist kein JSON-Array.' }
    $parsed = ConvertFrom-Json -InputObject $Text -NoEnumerate
    , @($parsed)
}

function Get-ActiveReleaseTrain {
    <#
    .SYNOPSIS
        Beantwortet die Frage "Laeuft ein Train?" - die einzige Stelle mit dieser Regel.

    .DESCRIPTION
        Aktiv heisst: offener Milestone vX.Y.Z UND Draft-Release vX.Y.Z UND dev/vX.Y.Z-Branch UND
        release/vX.Y.Z-Branch. plan-release legt alles gemeinsam an; der Draft bleibt Pflicht, weil
        auto-pr.yml ohne ihn scheitert. Bei mehreren Kandidaten gewinnt die hoechste Version.

        Draft-Releases sehen nur Nutzer mit Schreibrecht. Ohne Schreibrecht (permissions.push) wird
        aus Milestone und Branches entschieden und DraftVisible = $false gesetzt.

        Rueckgabe (State): Active (mit Version und Branches), None, Unknown. Unknown heisst:
        API-, Anmelde- oder Netzwerkfehler oder nicht auswertbare Ausgabe. Ein Branch gilt nur bei
        HTTP 404 als nicht vorhanden; jeder andere Fehler ergibt Unknown.

        API-Aufrufe: Milestones, Releases, bei Bedarf Schreibrecht, dann dev- und release-Branch
        des Gewinners (normal hoechstens 4).

    .PARAMETER Repo
        GitHub-Repo 'Owner/Repo'.
    #>
    [CmdletBinding()]
    param([string]$Repo = '')

    if ([string]::IsNullOrWhiteSpace($Repo)) {
        return Get-TrainStateObject -State Unknown -Reason 'Kein Repo angegeben.'
    }

    try {
        # 1. Offene Milestones der Form vX.Y.Z (hoechste Version zuerst)
        $ms = Invoke-GhApiRaw -GhArgs @('api', '-X', 'GET', "repos/$Repo/milestones", '-f', 'state=open', '-f', 'per_page=100')
        if ($ms.ExitCode -ne 0) { return Get-TrainStateObject -State Unknown -Reason 'Milestones nicht abfragbar.' }
        $milestones = ConvertFrom-JsonArray $ms.Output
        $candidates = @($milestones | Where-Object { $_.title -match '^v\d+\.\d+\.\d+$' } |
            Sort-Object { [System.Version]($_.title -replace '^v', '') } -Descending)
        if ($candidates.Count -eq 0) {
            return Get-TrainStateObject -State None -Reason 'Kein offener Milestone vX.Y.Z.'
        }

        # 2. Draft-Releases vX.Y.Z (nur mit Schreibrecht sichtbar)
        $rel = Invoke-GhApiRaw -GhArgs @('api', '-X', 'GET', "repos/$Repo/releases", '-f', 'per_page=100')
        if ($rel.ExitCode -ne 0) { return Get-TrainStateObject -State Unknown -Reason 'Releases nicht abfragbar.' }
        $releaseItems = ConvertFrom-JsonArray $rel.Output
        $draftTags = @($releaseItems |
            Where-Object { $_.draft -eq $true -and $_.tag_name -match '^v\d+\.\d+\.\d+$' } |
            ForEach-Object { $_.tag_name })

        $withDraft = @($candidates | Where-Object { $draftTags -contains $_.title })
        if ($withDraft.Count -gt 0) {
            $draftVisible = $true
            $pool = $withDraft
        } else {
            # Kein passender Draft: sichtbar nur mit Schreibrecht entscheiden
            $perm = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo", '--jq', '.permissions.push')
            if ($perm.ExitCode -ne 0) { return Get-TrainStateObject -State Unknown -Reason 'Schreibrecht nicht abfragbar.' }
            switch ($perm.Output.Trim()) {
                'true'  { return Get-TrainStateObject -State None -DraftVisible $true -Reason 'Kein Draft-Release vX.Y.Z zu einem offenen Milestone.' }
                'false' { $draftVisible = $false; $pool = $candidates }
                default { return Get-TrainStateObject -State Unknown -Reason 'Schreibrecht nicht auswertbar.' }
            }
        }

        # 3. dev/- und release/-Branch; nur HTTP 404 heisst "nicht vorhanden"
        foreach ($m in $pool) {
            $v = $m.title -replace '^v', ''
            $missing = $false
            foreach ($branch in "dev/v${v}", "release/v${v}") {
                $b = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo/branches/$branch")
                if ($b.ExitCode -eq 0) { continue }
                if ($b.Output -match 'HTTP 404|"status"\s*:\s*"404"') { $missing = $true; break }
                return Get-TrainStateObject -State Unknown -Reason "Branch $branch nicht abfragbar."
            }
            if (-not $missing) {
                $reason = if ($draftVisible) { 'Milestone, Draft-Release und Branches vorhanden.' }
                          else { 'Draft-Release ohne Schreibrecht nicht sichtbar; Milestone und Branches vorhanden.' }
                return Get-TrainStateObject -State Active -DraftVisible $draftVisible -Version $v `
                    -MilestoneUrl "$($m.html_url)" -Reason $reason
            }
        }
        return Get-TrainStateObject -State None -DraftVisible $draftVisible -Reason 'Branches dev/ und release/ fehlen.'
    } catch {
        return Get-TrainStateObject -State Unknown -Reason "Antwort nicht auswertbar: $($_.Exception.Message)"
    }
}

# ─── Hauptlogik ─────────────────────────────────────────────────────────────

function Invoke-GetReleaseTrain {
    [CmdletBinding()]
    param([string]$Repo = '')

    # Repo ermitteln
    if ([string]::IsNullOrEmpty($Repo)) {
        $Repo = (gh repo view --json nameWithOwner -q .nameWithOwner 2>$null).Trim()
    }
    if ([string]::IsNullOrEmpty($Repo)) {
        Write-Error 'Kein Repo ermittelt. Bitte -Repo angeben oder gh auth login ausfuehren.'
        return
    }

    # ── 1. Release-Liste holen ───────────────────────────────────────────────
    $releaseJson = gh release list --repo $Repo --json tagName,isDraft,isPrerelease --limit 20 2>$null
    $releases    = if ($releaseJson) { $releaseJson | ConvertFrom-Json } else { @() }

    # Neuesten Non-Draft Release-Tag finden (Fallback-Quelle)
    $latestTag = ''
    foreach ($rel in $releases) {
        if (-not $rel.isDraft) {
            $latestTag = $rel.tagName
            break
        }
    }

    # ── 1b. Aktiven Train ermitteln (gemeinsame Regel: Get-ActiveReleaseTrain) ──
    $activeTrain = $null
    $trainInfo   = Get-ActiveReleaseTrain -Repo $Repo
    if ($trainInfo.State -eq 'Active') {
        $activeTrain = [PSCustomObject]@{
            Version         = $trainInfo.Version
            DevBranch       = $trainInfo.DevBranch
            ReleaseBranch   = $trainInfo.ReleaseBranch
            MilestoneTitle  = $trainInfo.MilestoneTitle
            MilestoneUrl    = $trainInfo.MilestoneUrl
        }
    }

    # ── 2. Phase + Version ───────────────────────────────────────────────────
    if ($activeTrain) {
        # Aktiver Train gefunden: Phase aus Pre-Release-Tags des Trains bestimmen
        $version = $activeTrain.Version
        $trainPreReleaseTags = @($releases | Where-Object {
            $_.isPrerelease -and (-not $_.isDraft) -and ($_.tagName -match "^v${version}-")
        } | ForEach-Object { $_.tagName })

        if ($trainPreReleaseTags.Count -eq 0) {
            # Kein Pre-Release-Tag vorhanden: Phase ist Alpha (frisch geplanter Train)
            $phase = 'Alpha'
        } else {
            # Mehrere Pre-Release-Tags eines Trains koennen gleichzeitig existieren
            # (Tags werden nicht geloescht, z.B. -freeze UND -beta1). Die Reihenfolge
            # aus `gh release list` ist NICHT garantiert — daher die fortgeschrittenste
            # Phase ueber ein explizites Ranking bestimmen statt [0] zu nehmen.
            $phaseRank = @{ Alpha = 1; Freeze = 2; Beta = 3; Stable = 4 }
            $mostAdvancedPhase = $trainPreReleaseTags |
                ForEach-Object { Get-PhaseFromTag $_ } |
                Where-Object  { $phaseRank.ContainsKey($_) } |
                Sort-Object   { $phaseRank[$_] } -Descending |
                Select-Object -First 1
            $phase = if ($mostAdvancedPhase) { $mostAdvancedPhase } else { 'Alpha' }
        }
    } else {
        # Kein aktiver Train: Fallback auf letzten Non-Draft-Tag
        $phase   = Get-PhaseFromTag $latestTag
        $version = Get-VersionFromTag $latestTag
    }

    # ── 3. Branch-Namen ableiten ─────────────────────────────────────────────
    $devBranch     = if ($version) { "dev/v${version}" }     else { $null }
    $releaseBranch = if ($version) { "release/v${version}" } else { $null }

    # ReleaseBranch nur setzen wenn er remote existiert
    # (bei aktivem Train bereits verifiziert; Fallback-Pfad prueft neu)
    if ($activeTrain) {
        # Branches bereits geprueft — direkt aus Train uebernehmen
        $devBranch     = $activeTrain.DevBranch
        $releaseBranch = $activeTrain.ReleaseBranch
    } elseif ($releaseBranch) {
        gh api "repos/$Repo/branches/$releaseBranch" 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { $releaseBranch = $null }
    }

    # ── 4. AllowedBranches + PushAllowed aus Phase ───────────────────────────
    switch ($phase) {
        'Alpha'  {
            $allowedBranches = 'feature/*, fix/*'
            $allowedTarget   = $devBranch
            $pushAllowed     = 'YES'
        }
        'Freeze' {
            $allowedBranches = 'fix/* only'
            $allowedTarget   = $releaseBranch
            $pushAllowed     = 'NO'
        }
        'Beta'   {
            $allowedBranches = 'fix/* only'
            $allowedTarget   = $releaseBranch
            $pushAllowed     = 'YES'
        }
        default  {
            $allowedBranches = 'none'
            $allowedTarget   = $null
            $pushAllowed     = 'NO'
        }
    }

    # ── 5. Milestone ─────────────────────────────────────────────────────────
    $milestone = $null
    if ($activeTrain) {
        # Milestone-Daten aus dem aktiven Train uebernehmen (bereits ermittelt)
        $milestone = [PSCustomObject]@{
            Title = $activeTrain.MilestoneTitle
            Url   = $activeTrain.MilestoneUrl
        }
    } elseif ($version) {
        $milestonesJson = gh api "repos/$Repo/milestones" 2>$null
        $milestones     = if ($milestonesJson) { $milestonesJson | ConvertFrom-Json } else { @() }

        foreach ($ms in $milestones) {
            if ($ms.title -eq "v${version}") {
                $milestone = [PSCustomObject]@{
                    Title = $ms.title
                    Url   = $ms.html_url
                }
                break
            }
        }
    }

    # ── 6. BlockingIssues (im Milestone, OHNE Label 'phase:in-alpha') ────────
    $blockingIssues = @()
    if ($milestone -and $version) {
        $issuesJson = gh issue list --repo $Repo --milestone "v${version}" --state open `
            --json number,title,url,labels 2>$null
        $issues = if ($issuesJson) { $issuesJson | ConvertFrom-Json } else { @() }

        foreach ($issue in $issues) {
            $labelNames = $issue.labels | ForEach-Object { $_.name }
            if ($labelNames -notcontains 'phase:in-alpha') {
                $blockingIssues += [PSCustomObject]@{
                    Number = $issue.number
                    Title  = $issue.title
                    Url    = $issue.url
                }
            }
        }
    }

    # ── 7. Offene PRs ────────────────────────────────────────────────────────
    $openPRsJson = gh pr list --repo $Repo --state open --json number,title,url 2>$null
    $openPRsRaw  = if ($openPRsJson) { $openPRsJson | ConvertFrom-Json } else { @() }
    $openPRs = @($openPRsRaw | ForEach-Object {
        [PSCustomObject]@{
            Number = $_.number
            Title  = $_.title
            Url    = $_.url
        }
    })

    # ── 8. Result-Objekt ─────────────────────────────────────────────────────
    $result = [PSCustomObject]@{
        Phase           = $phase
        Version         = $version
        DevBranch       = $devBranch
        ReleaseBranch   = $releaseBranch
        LatestTag       = $latestTag
        AllowedBranches = $allowedBranches
        AllowedTarget   = $allowedTarget
        PushAllowed     = $pushAllowed
        Milestone       = $milestone
        BlockingIssues  = $blockingIssues
        OpenPRs         = $openPRs
        TrainState      = $trainInfo.State
        DraftVisible    = $trainInfo.DraftVisible
        TrainReason     = $trainInfo.Reason
    }

    # Tabellenausgabe (via Out-Host — kein Pipeline-Pollution)
    $result | Format-List | Out-Host

    if ($result.BlockingIssues.Count -gt 0) {
        Write-Warning "Blocking Issues ($($result.BlockingIssues.Count)):"
        foreach ($bi in $result.BlockingIssues) {
            Write-Warning "  #$($bi.Number) $($bi.Title)  $($bi.Url)"
        }
    }

    if ($result.OpenPRs.Count -gt 0) {
        Write-Information "Open PRs ($($result.OpenPRs.Count)):" -InformationAction Continue
        foreach ($pr in $result.OpenPRs) {
            Write-Information "  #$($pr.Number) $($pr.Title)  $($pr.Url)" -InformationAction Continue
        }
    }

    return $result
}

# ─── Entry Point: nur ausfuehren wenn nicht dot-sourced ─────────────────────
if ($MyInvocation.InvocationName -ne '.') {
    if ($ActiveOnly) {
        # Schlanke Abfrage fuer den Guardrail: nur die Zug-Regel, keine weitere Ausgabe
        Get-ActiveReleaseTrain -Repo $Repo
    } else {
        Invoke-GetReleaseTrain -Repo $Repo
    }
}
