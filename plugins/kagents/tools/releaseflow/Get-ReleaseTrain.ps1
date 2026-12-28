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

.PARAMETER Version
    Fragt genau den Train dieser Version ab ('X.Y.Z' oder 'vX.Y.Z'). Ist er nicht aktiv, ist TrainState
    'None' mit Grund; es wird nie auf einen anderen Train oder den letzten Stable ausgewichen.
    Ohne -Version und -All gilt die höchste Version; weitere aktive Trains nennt eine Warnung.
    Nicht zusammen mit -All.

.PARAMETER All
    Liefert je aktivem Train ein Objekt, aufsteigend nach Version. Ist keiner aktiv, ein Objekt wie ohne
    Parameter. Nicht zusammen mit -Version.

.PARAMETER ActiveOnly
    Liefert nur das Ergebnis von Get-ActiveReleaseTrain (State Active | None | Unknown) ohne
    weitere Abfragen und Ausgaben. Der Guardrail ruft das Skript so auf.

    Das Result-Objekt enthaelt zusaetzlich TrainState, DraftVisible und TrainReason. Draft-Releases
    sieht nur, wer Schreibrecht hat; ohne Schreibrecht ist DraftVisible = $false und der Train wird
    aus Milestone und Branches erkannt.

    Felder folgen dem Feld TrainState:
      Active  - Phase, PushAllowed, AllowedBranches und AllowedTarget aus dem Stand des Trains.
                PushAllowed 'YES' gilt nur fuer die Branches in AllowedBranches: in Freeze und Beta
                'fix/* only', ein feature/* bleibt dann liegen (der Guardrail blockiert den Push).
      None    - kein Train: PushAllowed 'NO', AllowedBranches 'none', AllowedTarget $null. Phase ist
                'Stable', wenn der neueste Release-Tag stabil ist, sonst 'None' (auch bei einem
                verwaisten Pre-Release-Tag wie vX.Y.Z-alpha3).
      Unknown - GitHub konnte nicht befragt werden: PushAllowed 'UNKNOWN', AllowedBranches 'unknown',
                AllowedTarget $null, Phase 'Unknown', dazu eine Warnung. Nicht blind pushen:
                spaeter erneut abfragen.

.EXAMPLE
    .\Get-ReleaseTrain.ps1
    # Gibt Train-Status des aktuellen Repos aus

.EXAMPLE
    $train = .\Get-ReleaseTrain.ps1 -Repo 'GrexyLoco/K.Agents'
    $train.Phase

.EXAMPLE
    .\Get-ReleaseTrain.ps1 -Repo 'Owner/Repo' -Version 1.9.0
    # Genau diesen Train, auch wenn ein neuerer läuft

.EXAMPLE
    .\Get-ReleaseTrain.ps1 -Repo 'Owner/Repo' -All
    # Alle aktiven Trains, aufsteigend nach Version
#>
[CmdletBinding(DefaultParameterSetName = 'Default')]
param(
    [string]$Repo = '',

    [Parameter(Mandatory, ParameterSetName = 'Version')]
    [ValidatePattern('^v?\d+\.\d+\.\d+$', ErrorMessage = "Die Version '{0}' hat nicht das Format X.Y.Z oder vX.Y.Z.")]
    [string]$Version,

    [Parameter(Mandatory, ParameterSetName = 'All')]
    [switch]$All,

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

    # Die Nummer steht ohne oder mit Punkt: -beta1 und -beta.1
    if ($Tag -match '-alpha\.?\d+$')    { return 'Alpha'  }
    if ($Tag -match '-freeze$')         { return 'Freeze' }
    if ($Tag -match '-beta\.?\d+$')     { return 'Beta'   }
    if ($Tag -match '^v\d+\.\d+\.\d+$') { return 'Stable' }

    return 'None'
}

function Get-TrainPhase {
    <#
    .SYNOPSIS
        Phase eines laufenden Trains aus seinen Git-Tags vX.Y.Z-... (andere Tags werden ignoriert).
    .DESCRIPTION
        Wie auto-pr.yml: massgeblich sind die Tags, nicht die Releases. Der Freeze ist nur ein Tag, ein Release
        gibt es dazu nicht. Tags werden nicht geloescht (z.B. -freeze UND -beta1), und ihre Reihenfolge ist nicht garantiert:
        die fortgeschrittenste Phase zaehlt. Ohne Pre-Release-Tag ist der Train frisch geplant: Alpha.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Version, [AllowEmptyCollection()][AllowNull()][string[]]$Tag)

    $phaseRank = @{ Alpha = 1; Freeze = 2; Beta = 3 }
    $phase = @($Tag) -match "^v$([regex]::Escape($Version))-" |
        ForEach-Object { Get-PhaseFromTag $_ } |
        Where-Object  { $phaseRank.ContainsKey($_) } |
        Sort-Object   { $phaseRank[$_] } -Descending |
        Select-Object -First 1
    if ($phase) { $phase } else { 'Alpha' }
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
        Ruft gh auf und liefert Exit-Code und Ausgabe. Output ist stdout; stderr kommt nur bei Exit-Code ungleich 0 dazu.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$GhArgs)

    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $all  = @(& gh @GhArgs 2>&1)
        $code = $LASTEXITCODE
        # stdout (JSON) und stderr getrennt halten; stderr nur bei Exit-Code ungleich 0 anhaengen
        $stdout = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
        $stderr = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
        $text   = if ($code -eq 0) { $stdout -join "`n" } else { (@($stdout) + @($stderr)) -join "`n" }
        return [PSCustomObject]@{
            ExitCode = [int]$code
            Output   = $text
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
        [string]$MilestoneUrl = '',
        [string]$Phase = ''
    )

    [PSCustomObject]@{
        State          = $State
        Version        = $Version
        Phase          = $Phase
        DevBranch      = if ($Version) { "dev/v${Version}" } else { $null }
        ReleaseBranch  = if ($Version) { "release/v${Version}" } else { $null }
        MilestoneTitle = if ($Version) { "v${Version}" } else { $null }
        MilestoneUrl   = $MilestoneUrl
        DraftVisible   = $DraftVisible
        Reason         = $Reason
    }
}

function Get-TrainTag {
    <#
    .SYNOPSIS
        Liefert die Git-Tags vX.Y.Z-... eines Trains. Wirft, wenn die Abfrage scheitert oder nicht auswertbar ist.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Version)

    # matching-refs liefert alle Treffer in einer Antwort, ohne Treffer eine leere Liste
    $refs = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo/git/matching-refs/tags/v${Version}-")
    if ($refs.ExitCode -ne 0) { throw 'Tags nicht abfragbar.' }
    foreach ($item in (ConvertFrom-JsonArray $refs.Output)) { $item.ref -replace '^refs/tags/', '' }
}

function ConvertFrom-JsonArray {
    # Liefert die Elemente eines JSON-Arrays; wirft, wenn die Ausgabe kein JSON-Array ist
    [CmdletBinding()]
    param([string]$Text)

    if ($null -eq $Text -or $Text.TrimStart() -notmatch '^\[') { throw 'Antwort ist kein JSON-Array.' }
    $parsed = ConvertFrom-Json -InputObject $Text -NoEnumerate
    , @($parsed)
}

function Get-TrainCandidateState {
    <#
    .SYNOPSIS
        Prüft einen Kandidaten (offener Milestone): dev/- und release/-Branch, dann die Tags.

    .DESCRIPTION
        State: Active, None (ein Branch fehlt, nur bei HTTP 404) oder Unknown. Fehler bleiben beim
        Kandidaten: ein nicht abfragbarer Train ändert nichts am Ergebnis der anderen.

    .PARAMETER NameVersion
        Nennt die Version auch bei nicht auswertbaren Antworten im Grund (-Version und -All).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][object]$Milestone,
        [Parameter(Mandatory)][bool]$DraftVisible,
        [switch]$NameVersion
    )

    $v = $Milestone.title -replace '^v', ''
    try {
        foreach ($branch in "dev/v${v}", "release/v${v}") {
            $b = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo/branches/$branch")
            if ($b.ExitCode -eq 0) { continue }
            if ($b.Output -match 'HTTP 404|"status"\s*:\s*"404"') {
                return Get-TrainStateObject -State None -DraftVisible $DraftVisible -Reason "Branch $branch fehlt."
            }
            return Get-TrainStateObject -State Unknown -Reason "Branch $branch nicht abfragbar."
        }
        # Ohne Tags ist die Phase offen: Unknown (catch), nie Alpha
        $phase = Get-TrainPhase -Version $v -Tag @(Get-TrainTag -Repo $Repo -Version $v)
        $reason = if ($DraftVisible) { 'Milestone, Draft-Release und Branches vorhanden.' }
                  else { 'Draft-Release ohne Schreibrecht nicht sichtbar; Milestone und Branches vorhanden.' }
        return Get-TrainStateObject -State Active -DraftVisible $DraftVisible -Version $v `
            -MilestoneUrl "$($Milestone.html_url)" -Reason $reason -Phase $phase
    } catch {
        $where = if ($NameVersion) { " (v${v})" } else { '' }
        return Get-TrainStateObject -State Unknown -Reason "Antwort nicht auswertbar${where}: $($_.Exception.Message)"
    }
}

function ConvertTo-TrainCandidatePair {
    <#
    .SYNOPSIS
        Paar aus Zustandsobjekt und Version des Kandidaten (leer, wenn es um keinen einzelnen geht).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$State, [string]$Version = '')

    [PSCustomObject]@{ Version = $Version; State = $State }
}

function Get-TrainCandidate {
    <#
    .SYNOPSIS
        Ermittelt die Kandidaten und ihren Stand - die einzige Stelle mit der Regel "Was ist aktiv?".

    .DESCRIPTION
        Liefert Paare aus Version und Zustandsobjekt, höchste Version zuerst. Das Paar trägt die Version,
        weil sie in einem Unknown-Objekt leer ist. Scheitert eine gemeinsame Abfrage (Milestones,
        Releases, Schreibrecht) oder gibt es keinen Kandidaten, kommt genau ein Paar ohne Version.

    .PARAMETER Version
        Nur der Kandidat dieser Version ('X.Y.Z' oder 'vX.Y.Z').

    .PARAMETER Exhaustive
        Prüft alle Kandidaten. Ohne den Schalter endet die Prüfung beim ersten, der nicht None ist.

    .PARAMETER NameVersion
        Wird an Get-TrainCandidateState weitergereicht.
    #>
    [CmdletBinding()]
    param(
        [string]$Repo = '',
        [string]$Version = '',
        [switch]$Exhaustive,
        [switch]$NameVersion
    )

    if ([string]::IsNullOrWhiteSpace($Repo)) {
        return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason 'Kein Repo angegeben.')
    }

    $wanted = if ($Version) { "v$($Version -replace '^v', '')" } else { '' }
    $label  = if ($wanted) { $wanted } else { 'vX.Y.Z' }

    try {
        # 1. Offene Milestones der Form vX.Y.Z (hoechste Version zuerst)
        $ms = Invoke-GhApiRaw -GhArgs @('api', '-X', 'GET', "repos/$Repo/milestones", '-f', 'state=open', '-f', 'per_page=100')
        if ($ms.ExitCode -ne 0) { return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason 'Milestones nicht abfragbar.') }
        $milestones = ConvertFrom-JsonArray $ms.Output
        $candidates = @($milestones | Where-Object { $_.title -match '^v\d+\.\d+\.\d+$' } |
            Sort-Object { [System.Version]($_.title -replace '^v', '') } -Descending)
        if ($wanted) { $candidates = @($candidates | Where-Object { $_.title -eq $wanted }) }
        if ($candidates.Count -eq 0) {
            return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State None -Reason "Kein offener Milestone $label.")
        }

        # 2. Draft-Releases vX.Y.Z (nur mit Schreibrecht sichtbar)
        $rel = Invoke-GhApiRaw -GhArgs @('api', '-X', 'GET', "repos/$Repo/releases", '-f', 'per_page=100')
        if ($rel.ExitCode -ne 0) { return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason 'Releases nicht abfragbar.') }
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
            if ($perm.ExitCode -ne 0) { return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason 'Schreibrecht nicht abfragbar.') }
            switch ($perm.Output.Trim()) {
                'true'  { return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State None -DraftVisible $true -Reason "Kein Draft-Release $label zu einem offenen Milestone.") }
                'false' { $draftVisible = $false; $pool = $candidates }
                default { return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason 'Schreibrecht nicht auswertbar.') }
            }
        }

        # 3. Branches und Tags je Kandidat
        foreach ($m in $pool) {
            $state = Get-TrainCandidateState -Repo $Repo -Milestone $m -DraftVisible $draftVisible -NameVersion:$NameVersion
            ConvertTo-TrainCandidatePair $state ($m.title -replace '^v', '')
            if (-not $Exhaustive -and $state.State -ne 'None') { return }
        }
    } catch {
        return ConvertTo-TrainCandidatePair (Get-TrainStateObject -State Unknown -Reason "Antwort nicht auswertbar: $($_.Exception.Message)")
    }
}

function Select-TrainCandidate {
    <#
    .SYNOPSIS
        Alle Paare, die nicht None sind (höchste Version zuerst); gibt es keines, das der höchsten Version.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Candidate)

    $found = @($Candidate | Where-Object { $_.State.State -ne 'None' })
    if ($found.Count -gt 0) { $found } else { $Candidate[0] }
}

function Get-ActiveReleaseTrain {
    <#
    .SYNOPSIS
        Beantwortet die Frage "Läuft ein Train?" (Regel: Get-TrainCandidate).

    .DESCRIPTION
        Aktiv heisst: offener Milestone vX.Y.Z UND Draft-Release vX.Y.Z UND dev/vX.Y.Z-Branch UND
        release/vX.Y.Z-Branch. plan-release legt alles gemeinsam an; der Draft bleibt Pflicht, weil
        auto-pr.yml ohne ihn scheitert. Bei mehreren Kandidaten gewinnt ohne Schalter die höchste Version.

        Draft-Releases sehen nur Nutzer mit Schreibrecht. Ohne Schreibrecht (permissions.push) wird
        aus Milestone und Branches entschieden und DraftVisible = $false gesetzt.

        Rueckgabe (State): Active (mit Version, Phase und Branches), None, Unknown. Unknown heisst:
        API-, Anmelde- oder Netzwerkfehler oder nicht auswertbare Ausgabe. Ein Branch gilt nur bei
        HTTP 404 als nicht vorhanden; jeder andere Fehler ergibt Unknown.

        API-Aufrufe: Milestones, Releases, Schreibrecht (nur wenn kein passender Draft sichtbar ist),
        dann dev- und release-Branch und die Tags des Gewinners (fuer die Phase). Aktiv mit sichtbarem Draft:
        5 Aufrufe; kein Draft bei Schreibrecht: 3; ohne Schreibrecht: 6; ohne Milestone: 1. Weitere Kandidaten kosten je
        höchstens 2 Branch-Aufrufe. Mit -All wird jeder Kandidat geprüft: je höchstens 2 Branch-Aufrufe und
        1 Tag-Aufruf.

    .PARAMETER Repo
        GitHub-Repo 'Owner/Repo'.

    .PARAMETER Version
        Ein Zustandsobjekt für genau diesen Train ('X.Y.Z' oder 'vX.Y.Z'), ohne Ausweichen.

    .PARAMETER All
        Ein Zustandsobjekt je Train, der nicht None ist, aufsteigend nach Version; gibt es keinen,
        das Objekt wie ohne Schalter.
    #>
    [CmdletBinding()]
    param([string]$Repo = '', [string]$Version = '', [switch]$All)

    $pairs = @(Get-TrainCandidate -Repo $Repo -Version $Version -Exhaustive:$All -NameVersion:($All -or $Version))
    $selected = @(Select-TrainCandidate -Candidate $pairs)
    if ($All) { ($selected | Sort-Object { $_.Version -as [System.Version] }).State }
    else { $selected[0].State }
}

# ─── Hauptlogik ─────────────────────────────────────────────────────────────

function ConvertTo-ReleaseTrainResult {
    <#
    .SYNOPSIS
        Baut das Ergebnisobjekt eines Trains aus seinem Zustandsobjekt.

    .PARAMETER TrainInfo
        Zustandsobjekt aus Get-TrainCandidate.

    .PARAMETER NoStableFallback
        Bei None bleiben Phase 'None' und Version leer, statt den letzten Stable zu nennen (-Version).
    #>
    [CmdletBinding()]
    param(
        [string]$Repo = '',
        [Parameter(Mandatory)][object]$TrainInfo,
        [string]$LatestTag = '',
        [AllowEmptyCollection()][object[]]$OpenPR = @(),
        [switch]$NoStableFallback
    )

    $trainState = $TrainInfo.State
    $activeTrain = if ($trainState -eq 'Active') { $TrainInfo } else { $null }

    # ── 2. Phase + Version ───────────────────────────────────────────────────
    if ($activeTrain) {
        # Aktiver Train gefunden: Phase steht schon fest (Get-TrainCandidateState, aus den Tags des Trains)
        $trainVersion = $activeTrain.Version
        $phase   = $TrainInfo.Phase
    } elseif ($trainState -eq 'Unknown') {
        $phase   = 'Unknown'
        $trainVersion = ''
    } elseif ($NoStableFallback) {
        $phase   = 'None'
        $trainVersion = ''
    } else {
        # Kein Train (None): nur ein stabiler neuester Tag zaehlt als Phase Stable;
        # ein verwaister Pre-Release-Tag (z.B. vX.Y.Z-alpha3) ergibt Phase None.
        $tagPhase = Get-PhaseFromTag $latestTag
        if ($tagPhase -eq 'Stable') {
            $phase   = 'Stable'
            $trainVersion = Get-VersionFromTag $latestTag
        } else {
            $phase   = 'None'
            $trainVersion = ''
        }
    }

    # ── 3. Branch-Namen ableiten ─────────────────────────────────────────────
    $devBranch     = if ($trainVersion) { "dev/v${trainVersion}" }     else { $null }
    $releaseBranch = if ($trainVersion) { "release/v${trainVersion}" } else { $null }

    # ReleaseBranch nur setzen wenn er remote existiert
    # (bei aktivem Train bereits verifiziert; Fallback-Pfad prueft neu)
    if ($activeTrain) {
        # Branches bereits geprueft — direkt aus Train uebernehmen
        $devBranch     = $activeTrain.DevBranch
        $releaseBranch = $activeTrain.ReleaseBranch
    } elseif ($releaseBranch) {
        $branchCheck = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo/branches/$releaseBranch")
        if ($branchCheck.ExitCode -ne 0) { $releaseBranch = $null }
    }

    # ── 4. AllowedBranches + PushAllowed: folgen TrainState ──────────────────
    if ($trainState -eq 'Unknown') {
        $allowedBranches = 'unknown'
        $allowedTarget   = $null
        $pushAllowed     = 'UNKNOWN'
    } elseif ($trainState -eq 'None') {
        $allowedBranches = 'none'
        $allowedTarget   = $null
        $pushAllowed     = 'NO'
    } else {
        switch ($phase) {
            'Alpha'  {
                $allowedBranches = 'feature/*, fix/*'
                $allowedTarget   = $devBranch
                $pushAllowed     = 'YES'
            }
            'Freeze' {
                $allowedBranches = 'fix/* only'
                $allowedTarget   = $releaseBranch
                $pushAllowed     = 'YES'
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
    }

    # ── 5. Milestone ─────────────────────────────────────────────────────────
    $milestone = $null
    if ($activeTrain) {
        # Milestone-Daten aus dem aktiven Train uebernehmen (bereits ermittelt)
        $milestone = [PSCustomObject]@{
            Title = $activeTrain.MilestoneTitle
            Url   = $activeTrain.MilestoneUrl
        }
    } elseif ($trainState -ne 'Unknown' -and $trainVersion) {
        $msList = Invoke-GhApiRaw -GhArgs @('api', "repos/$Repo/milestones")
        if ($msList.ExitCode -ne 0) {
            Write-Warning 'Milestones konnten nicht gelesen werden.'
        } else {
            try {
                $milestones = if ($msList.Output) { @($msList.Output | ConvertFrom-Json) } else { @() }
                foreach ($ms in $milestones) {
                    if ($ms.title -eq "v${trainVersion}") {
                        $milestone = [PSCustomObject]@{
                            Title = $ms.title
                            Url   = $ms.html_url
                        }
                        break
                    }
                }
            } catch {
                Write-Warning 'Milestone-Antwort nicht auswertbar.'
            }
        }
    }

    # ── 6. BlockingIssues (im Milestone, OHNE Label 'phase:in-alpha') ────────
    $blockingIssues = @()
    if ($milestone -and $trainVersion) {
        $issuesRaw = Invoke-GhApiRaw -GhArgs @('issue', 'list', '--repo', $Repo, '--milestone', "v${trainVersion}", '--state', 'open', '--json', 'number,title,url,labels')
        $issues = @()
        if ($issuesRaw.ExitCode -ne 0) {
            Write-Warning 'Issues konnten nicht gelesen werden; BlockingIssues ist leer.'
        } else {
            try { $issues = if ($issuesRaw.Output) { @($issuesRaw.Output | ConvertFrom-Json) } else { @() } }
            catch { Write-Warning 'Issue-Antwort nicht auswertbar; BlockingIssues ist leer.' }
        }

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

    # ── 7. Result-Objekt ─────────────────────────────────────────────────────
    [PSCustomObject]@{
        Phase           = $phase
        Version         = $trainVersion
        DevBranch       = $devBranch
        ReleaseBranch   = $releaseBranch
        LatestTag       = $latestTag
        AllowedBranches = $allowedBranches
        AllowedTarget   = $allowedTarget
        PushAllowed     = $pushAllowed
        Milestone       = $milestone
        BlockingIssues  = $blockingIssues
        OpenPRs         = @($OpenPR)
        TrainState      = $trainState
        DraftVisible    = $TrainInfo.DraftVisible
        TrainReason     = $TrainInfo.Reason
    }
}

function Invoke-GetReleaseTrain {
    [CmdletBinding()]
    param([string]$Repo = '', [string]$Version = '', [switch]$All)

    # Repo ermitteln
    # Ohne -Repo (so rufen die Skills auf): scheitert gh aus Netzwerk- oder Anmeldegruenden, bleibt
    # das normale Objekt mit TrainState Unknown; nur ein Ordner ohne GitHub-Repository ist ein Fehler.
    $repoUnknownReason = ''
    if ([string]::IsNullOrEmpty($Repo)) {
        $repoView = Invoke-GhApiRaw -GhArgs @('repo', 'view', '--json', 'nameWithOwner', '-q', '.nameWithOwner')
        if ($repoView.ExitCode -eq 0) { $Repo = $repoView.Output.Trim() }
        elseif ($repoView.Output -match 'not a git repository|no git remotes found|none of the git remotes|could not determine base repo|no GitHub remotes') {
            Write-Error 'Der aktuelle Ordner ist kein GitHub-Repository. Bitte -Repo angeben.'
            return
        }
        else { $repoUnknownReason = 'Repo nicht ermittelbar (gh repo view fehlgeschlagen).' }
    }
    if ([string]::IsNullOrEmpty($Repo) -and -not $repoUnknownReason) {
        Write-Error 'Kein Repo ermittelt. Bitte -Repo angeben oder gh auth login ausfuehren.'
        return
    }

    # ── 1. Trains ermitteln (gemeinsame Regel: Get-TrainCandidate) ───────────
    # Unknown: keine weiteren Abfragen, GitHub war nicht erreichbar.
    $otherTrains = @()
    if ($Version -or $All) {
        $trainInfos = @(Get-ActiveReleaseTrain -Repo $Repo -Version $Version -All:$All)
    } else {
        # Wie Get-ActiveReleaseTrain, aber alle Kandidaten: die übrigen Trains nennt eine Warnung
        $selected = @(Select-TrainCandidate -Candidate @(Get-TrainCandidate -Repo $Repo -Exhaustive))
        $trainInfos = @($selected[0].State)
        $otherTrains = @($selected | Select-Object -Skip 1)
    }
    if ($repoUnknownReason) { $trainInfos[0].Reason = $repoUnknownReason }

    $releases  = @()
    $latestTag = ''
    if (@($trainInfos | Where-Object { $_.State -ne 'Unknown' }).Count -gt 0) {
        $relList = Invoke-GhApiRaw -GhArgs @('release', 'list', '--repo', $Repo, '--json', 'tagName,isDraft,isPrerelease', '--limit', '20')
        $relOk = $relList.ExitCode -eq 0
        if ($relOk) {
            try { $releases = if ($relList.Output) { @($relList.Output | ConvertFrom-Json) } else { @() } }
            catch { $relOk = $false }
        }
        if (-not $relOk) {
            Write-Warning 'Release-Liste konnte nicht gelesen werden.'
            $releases = @()
            # Ohne Release-Liste ist die Antwort unvollstaendig (LatestTag): im Zweifel unbekannt,
            # auch bei -All als ein einziges Objekt
            $activeInfos = @($trainInfos | Where-Object { $_.State -eq 'Active' })
            if ($activeInfos.Count -gt 0) {
                $activeInfos[0].State  = 'Unknown'
                $activeInfos[0].Reason = 'Release-Liste nicht abfragbar.'
                $trainInfos = @($activeInfos[0])
            }
        }
        # Neuesten Non-Draft Release-Tag finden (Fallback-Quelle)
        foreach ($rel in $releases) {
            if (-not $rel.isDraft) {
                $latestTag = $rel.tagName
                break
            }
        }
    }

    foreach ($info in $trainInfos) {
        if ($info.State -eq 'Unknown') {
            Write-Warning "GitHub konnte nicht befragt werden ($($info.Reason)). PushAllowed ist UNKNOWN: spaeter erneut abfragen, nicht blind pushen."
        }
    }
    if ($otherTrains.Count -gt 0) {
        $names = $otherTrains | ForEach-Object {
            $detail = if ($_.State.State -eq 'Active') { $_.State.Phase } else { 'nicht abfragbar' }
            "v$($_.Version) ($detail)"
        }
        Write-Warning ("Weitere aktive Trains: $($names -join ', '). Einen davon mit -Version $($otherTrains[0].Version) abfragen, " +
            'alle mit -All. Maßgeblich ist der Milestone des Vorgangs, nicht die höchste Version.')
    }

    # ── Offene PRs (einmal je Aufruf) ────────────────────────────────────────
    $openPRsRaw = @()
    if (@($trainInfos | Where-Object { $_.State -ne 'Unknown' }).Count -gt 0) {
        $prRaw = Invoke-GhApiRaw -GhArgs @('pr', 'list', '--repo', $Repo, '--state', 'open', '--json', 'number,title,url')
        if ($prRaw.ExitCode -ne 0) {
            Write-Warning 'Offene PRs konnten nicht gelesen werden; OpenPRs ist leer.'
        } else {
            try { $openPRsRaw = if ($prRaw.Output) { @($prRaw.Output | ConvertFrom-Json) } else { @() } }
            catch { Write-Warning 'PR-Antwort nicht auswertbar; OpenPRs ist leer.' }
        }
    }
    $openPRs = @($openPRsRaw | ForEach-Object {
        [PSCustomObject]@{
            Number = $_.number
            Title  = $_.title
            Url    = $_.url
        }
    })

    # ── Ergebnis je Train ────────────────────────────────────────────────────
    $results = @(foreach ($info in $trainInfos) {
        $known = $info.State -ne 'Unknown'
        ConvertTo-ReleaseTrainResult -Repo $Repo -TrainInfo $info -NoStableFallback:([bool]$Version) `
            -LatestTag $(if ($known) { $latestTag } else { '' }) -OpenPR @(if ($known) { $openPRs })
    })

    foreach ($result in $results) {
        # Tabellenausgabe (via Out-Host — kein Pipeline-Pollution)
        $result | Format-List | Out-Host

        if ($result.BlockingIssues.Count -gt 0) {
            # Bei -All sagt die Überschrift, zu welchem Train die Liste gehört
            $ofTrain = if ($All) { " v$($result.Version)" } else { '' }
            Write-Warning "Blocking Issues$ofTrain ($($result.BlockingIssues.Count)):"
            foreach ($bi in $result.BlockingIssues) {
                Write-Warning "  #$($bi.Number) $($bi.Title)  $($bi.Url)"
            }
        }
    }

    if ($openPRs.Count -gt 0) {
        Write-Information "Open PRs ($($openPRs.Count)):" -InformationAction Continue
        foreach ($pr in $openPRs) {
            Write-Information "  #$($pr.Number) $($pr.Title)  $($pr.Url)" -InformationAction Continue
        }
    }

    return $results
}

# ─── Entry Point: nur ausfuehren wenn nicht dot-sourced ─────────────────────
if ($MyInvocation.InvocationName -ne '.') {
    # Nur gesetzte Parameter weiterreichen
    $query = @{ Repo = $Repo }
    if ($Version) { $query.Version = $Version }
    if ($All) { $query.All = $true }
    if ($ActiveOnly) {
        # Schlanke Abfrage fuer den Guardrail: nur die Zug-Regel, keine weitere Ausgabe
        Get-ActiveReleaseTrain @query
    } else {
        Invoke-GetReleaseTrain @query
    }
}
