#Requires -Version 7.4
<#
.SYNOPSIS
    K.Agents PreToolUse-Guardrail: Schuetzt den ReleaseFlow-Prozess vor direkten master/main-Merges.

.DESCRIPTION
    Prueft bei 'gh pr create' und 'gh pr merge' Bash- und PowerShell-Kommandos, ob der ReleaseFlow-Branching-
    Prozess eingehalten wird. Blockiert direkte master/main-Merges, wenn der Head-Branch kein
    'release/v*' Branch ist.

    ReleaseFlow-Branching-Modell:
        feature/* → dev/vX.Y.Z → release/vX.Y.Z → master

    Nur Promotion-PRs (dev/* → release/*) und Stable-PRs (release/* → master) sind erlaubt.
    Ein PR von feature/* nach release/v* blockiert bei create und merge, fix/* (Beta-Fix) bleibt erlaubt (#341).

    'git push' auf feature/* und fix/* braucht einen laufenden Zug. Nach dem Freeze nimmt er nur noch fix/* an (#308).
    Es zaehlen die Branches, die der Befehl nennt (git push origin feature/x), ohne Angabe oder mit einer Variable der
    ausgecheckte (#315). Das Loeschen eines Branches ist kein Push. Einen Push auf master/main haelt dieser Hook nicht auf, das
    ist Sache der GitHub-Rulesets.
    'gh pr merge' fragt das Repo ab, das auch gh naehme: --repo vor GH_REPO vor dem Repo im Arbeitsordner (#315).
    Bei festem Ziel (Nummer, URL, Branch) entscheidet der Head des PR, nicht der ausgecheckte Branch (#348): erlaubt ist nach
    master/main nur release/vX.Y.Z aus demselben Repo (kein Fork). Ohne Ziel, bei einer Variable als Ziel, bei einem Ziel aus der
    Textsuche und bei nicht abfragbarem PR darf weiter nur ein ausgecheckter release/v* nach master/main mergen.
    GH_REPO zaehlt, wie der Befehl es davor mit festem Wert setzt oder entfernt, auch mit Set-Item oder Remove-Item Env:GH_REPO (#326).
    Der Arbeitsordner darf ein Unterordner des Repos sein.

    Geprueft werden nur Befehle, die ausgefuehrt wuerden (#304, Get-ExecutedCommand in ExecutedCommand.ps1), auch
    hinter &&, in $( ), in bash -c "..." und mit globalen Optionen (gh -R o/r pr create, git -C <pfad> push).
    Text in Argumenten, Commit-Nachrichten, Heredocs, Kommentaren und Suchmustern blockiert nicht.
    Ist der Befehl nicht sicher lesbar oder bekommt ein unbekanntes Programm den Text, gilt die Textsuche wie frueher.

    Break-Glass: Setze RELEASEFLOW_BYPASS=1 in der Shell, um den Guardrail zu umgehen.

.PARAMETER DefineOnly
    Nur die Funktionen laden, nichts pruefen. So bindet pre_tool_use.ps1 diese Datei ein (#306).

.NOTES
    Defense-in-Depth-Architektur — dieser Hook ist der **proaktive** Layer:

      Layer 1 (proaktiv, LOKAL im Agent-Terminal):
        Dieser Hook. Blockt 'gh pr create'/'gh pr merge' VOR der API-Call,
        verhindert dass ein falscher PR ueberhaupt in GitHub angelegt wird.

      Layer 2 (reaktiv, REMOTE in CI):
        .github/workflows/branch-prefix-guard.yml — markiert PR als failing,
        sobald er in GitHub existiert und eine falsche Prefix-Kombination hat.

      Layer 3 (detective, REMOTE in CI):
        .github/workflows/push-sentinel.yml — protokolliert unerwartete Pushes
        auf geschuetzte Branches, erzeugt Audit-Issue + dispatched Release.

    Gibt JSON via stdout aus, um den Tool-Aufruf in Claude Code zu blockieren:
        {"decision":"block","reason":"..."}
    Exit-Code 0: kein Block (normaler Verlauf oder Bypass).
    Exit-Code 0 + JSON-Block: Tool-Aufruf blockiert, Begruendung an Claude weitergeleitet.
#>
param([switch]$DefineOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Konstanten
$script:UnknownBaseBranch = 'master/main (unbekannt)'
$script:MasterPattern  = '^(master|main)$'
$script:ReleasePattern = '^release/v'
$script:DevPattern     = '^dev/v'
# Platzhalter: hier zaehlt die Textsuche ueber den ganzen Befehl. Get-GuardedCall sucht nur einmal, egal wie oft er vorkommt (#306)
$script:WholeTextCall  = [pscustomobject]@{ Kind = 'text'; Base = ''; Target = ''; Repo = ''; Path = '' }
$script:TrainBranchPattern = '^(feature|fix)/'
# Fest angegebenes Repo bei --repo: owner/repo, host/owner/repo oder URL
$script:RepoPattern    = '^\w[\w./:-]*$'
# Ziel von gh pr merge, das sich nicht bestimmen laesst (Variable). Kein gueltiger Branchname
$script:UnknownTarget  = '?'
# Zusatz zur Meldung, wenn das blockierende Ziel aus der Textsuche stammt (#350). An der Entscheidung aendert er nichts
$script:TextHint = 'Hinweis: Der Befehlstext steht hier nur als Argument oder in nicht sicher lesbarer Form. Ein Programm oder eine Skriptdatei könnte' +
    ' ihn ausführen, deshalb blockiert der Wächter vorsichtshalber. Ist das kein Aufruf: den Text umformulieren oder aus einer Datei lesen lassen (z. B. -Text <datei>).'

# --- ReleaseFlow-Repo-Detection ---
function Test-IsReleaseFlowRepo {
    [CmdletBinding()]
    param([string]$RepoPath)

    # Marker 1: .releaseflow Datei (Legacy-Marker, wird noch von alten Consumer-Repos gesetzt)
    if (Test-Path (Join-Path $RepoPath '.releaseflow')) { return $true }

    # Marker 2: releaseflow.json
    # ReleaseFlow-App (ab v1/f3f8389) seedet die Config unter .github/releaseflow.json.
    # Der Root-Pfad wird fuer Rueckwaertskompatibilitaet mit aelteren App-Versionen
    # weiter geprueft.
    if (Test-Path (Join-Path $RepoPath '.github' 'releaseflow.json')) { return $true }
    if (Test-Path (Join-Path $RepoPath 'releaseflow.json')) { return $true }

    # Marker 3: action.yml mit K.Actions.ReleaseFlow (nur relevant, wenn das Repo selbst eine Action ist)
    $actionYml = Join-Path $RepoPath 'action.yml'
    if (Test-Path $actionYml) {
        $content = Get-Content $actionYml -Raw -ErrorAction SilentlyContinue
        if ($content -match 'K\.Actions\.ReleaseFlow') { return $true }
    }

    # Marker 4: .github/workflows/*.yml mit ReleaseFlow-Referenz
    $workflowsDir = Join-Path $RepoPath '.github' 'workflows'
    if (Test-Path $workflowsDir) {
        $wfFiles = Get-ChildItem $workflowsDir -Filter '*.yml' -ErrorAction SilentlyContinue
        foreach ($wf in $wfFiles) {
            $content = Get-Content $wf.FullName -Raw -ErrorAction SilentlyContinue
            if ($content -match 'K\.Actions\.ReleaseFlow') { return $true }
        }
    }

    return $false
}

function Resolve-GuardedRepo {
    <#
    .SYNOPSIS
        Liefert den Ordner mit den ReleaseFlow-Markern: den Ordner selbst oder den Stammordner seines Repos, sonst ''.
    .DESCRIPTION
        Sucht .git nach oben wie git, aber ohne einen Prozess zu starten (in Worktrees und Submodulen ist .git eine Datei).
        Das innerste Repo zaehlt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    if (Test-IsReleaseFlowRepo -RepoPath $Path) { return $Path }
    $folder = (Resolve-Path -LiteralPath $Path).ProviderPath
    while ($folder -and -not (Test-Path -LiteralPath (Join-Path $folder '.git'))) { $folder = [System.IO.Path]::GetDirectoryName($folder) }
    if ($folder -and (Test-IsReleaseFlowRepo -RepoPath $folder)) { $folder } else { '' }
}

# --- Geschuetzte Aufrufe finden ---
# Textsuche: ein Aufruf reicht bis zum naechsten Trennzeichen, ueber fortgesetzte Zeilen hinweg
$script:CallRestPattern       = '(?:[\\`]\r?\n|[^;&|\r\n])*'
# Dasselbe, aber Trennzeichen in Anfuehrungszeichen beenden ihn nicht
$script:QuotedCallRestPattern = '(?:[\\`]\r?\n|"[^"]*"|''[^'']*''|[^;&|\r\n])*'

function Get-MergeTarget {
    <#
    .SYNOPSIS
        Ziel von gh pr merge fuer die Abfrage mit gh pr view: Nummer, feste URL oder fester Branch, sonst $UnknownTarget.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text, [switch]$Dynamic)

    # Nur Zeichen, die in einer PR-URL und in ueblichen Branchnamen vorkommen: keine Variable, keine Option
    if (-not $Dynamic -and $Text -match '^\w[\w./:#@+=~-]*$') { $Text } else { $script:UnknownTarget }
}

function Get-TextCall {
    <#
    .SYNOPSIS
        Bisherige Textsuche: findet die geschuetzten Befehle irgendwo im Text. Rueckfall, wenn die Zerlegung nicht reicht.
    .PARAMETER DefaultRepo
        Wert von GH_REPO fuer diesen Text, '$' fuer einen unbekannten.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text, [string]$Cwd, [AllowEmptyString()][string]$DefaultRepo = $env:GH_REPO)

    if ($Text -match '\bgit\s+push\b') { [pscustomobject]@{ Kind = 'push'; Base = ''; Target = ''; Repo = ''; Path = $Cwd; Branches = @('HEAD'); FromText = $true } }
    foreach ($match in [regex]::Matches($Text, '(?i)\bgh\s+pr\s+create\b')) {
        # Nur das --base dieses Aufrufs zaehlt, nicht das eines anderen Befehls daneben. Ein Trennzeichen direkt hinter dem
        # Wert gehoert nicht zum Branch (--base master;). master/main zaehlt auch hinter einem Trennzeichen in
        # Anfuehrungszeichen (-t "a; b" --base master) und gewinnt bei mehreren Zielen.
        $start = $match.Index + $match.Length
        $valuePattern = '(?:--base(?:\s+|=)|\s-B\s*=?)[''"]?([^\s''"`;&|()<>{}\\]+)'
        $bases = @(foreach ($pattern in $script:CallRestPattern, $script:QuotedCallRestPattern) {
                $rest = [regex]::new("\G$pattern").Match($Text, $start).Value
                $found = @([regex]::Matches($rest, $valuePattern) | ForEach-Object { $_.Groups[1].Value })
                if ($pattern -eq $script:CallRestPattern) { $found } else { $found -match $script:MasterPattern }
            })
        $base = @($bases -match $script:MasterPattern) + @($bases -match $script:ReleasePattern) + $bases | Select-Object -First 1
        [pscustomobject]@{ Kind = 'create'; Base = "$base"; Target = ''; Repo = ''; Path = $Cwd; FromText = $true }
    }
    foreach ($match in [regex]::Matches($Text, "(?i)\bgh\s+pr\s+merge\b(?<rest>$script:CallRestPattern)")) {
        $words = @($match.Groups['rest'].Value -split '\s+' | ForEach-Object { $_.Trim('"', "'", '(', ')', '`', '}', '\') } | Where-Object { $_ })
        # Hinter einer Option ist offen, ob ein Wort ihr Wert oder das Ziel ist. Ein anderes Repo (-R) fragt die Textsuche
        # nicht ab: dieselbe Nummer im eigenen Repo waere ein anderer PR
        $target = if (@($words -cmatch '^(?:-[a-z]*R|--repo)').Count -or $DefaultRepo -eq '$') { $script:UnknownTarget }
        elseif (-not @($words -notmatch '^-').Count) { '' }
        else { Get-MergeTarget -Text $words[0] }
        # FromText: so wird der Befehl nicht sicher ausgefuehrt, das Ziel zaehlt nicht als fest (#348). Die Meldung sagt das (#350)
        [pscustomobject]@{ Kind = 'merge'; Base = ''; Target = $target; Repo = ''; EnvironmentRepo = $DefaultRepo; Path = $Cwd; FromText = $true }
    }
}

function Resolve-GitPath {
    <#
    .SYNOPSIS
        Loest den Pfad von git -C relativ zu einem Ordner auf. Fehlt der Pfad, bleibt es beim bisherigen Ordner.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Base, [AllowEmptyString()][string]$Path)

    if (-not $Path) { return $Base }
    if ($Path -match '^~(?=/|\\|$)') { $Path = $HOME + $Path.Substring(1) }
    # Git Bash schreibt Laufwerke als /c/...
    elseif ($IsWindows -and $Path -match '^/(?:mnt/|cygdrive/)?(?<drive>[A-Za-z])(?<rest>/.*)?$') { $Path = "$($Matches['drive']):$($Matches['rest'] ?? '/')" }
    $full = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $Base $Path }
    if (Test-Path -LiteralPath $full -PathType Container) { (Resolve-Path -LiteralPath $full).ProviderPath } else { $Base }
}

function Get-PushedBranch {
    <#
    .SYNOPSIS
        Liefert die Branches, nach denen Check 0 einen Push beurteilt (#315). 'HEAD' steht fuer den ausgecheckten Branch,
        ein Name mit * fuer alle lokalen Branches, auf die er passt, ':fix/*' fuer das Muster selbst.
    .DESCRIPTION
        Es zaehlt das Ziel jeder Angabe: x, +x, quelle:ziel, refs/heads/x. --all, --mirror und ':' meinen alle lokalen Branches.
        Loeschen (--delete x, :x) schiebt nichts und liefert nichts. Bei quelle:ziel mit * zaehlt das Muster auch ohne lokalen
        Branch, der passt. Nimmt das Ziel nicht an Check 0 teil (HEAD:master), zaehlt die Quelle: sonst kaeme ein
        feature/* im Freeze auf diesem Weg in den Zug. Was eine Variable offen laesst, zaehlt wie ohne Angabe.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][object[]]$Arguments)

    $push = Read-GitPushArgument -Words $Arguments
    # Wie bei git gilt die letzte der beiden Optionen
    if ((@($push.Options) -cmatch '^(?:no-)?delete$' | Select-Object -Last 1) -ceq 'delete') { return }
    if (@($push.Options) -cmatch '^(?:all|branches|mirror)$') { 'HEAD'; '*'; return }
    # Das erste Wort ist das Ziel-Repo. Eine Variable dort kann auch Branches enthalten.
    if ($push.Arguments.Count -lt 2 -or $push.Arguments[0].Dynamic) { 'HEAD' }
    for ($i = 1; $i -lt $push.Arguments.Count; $i++) {
        $word = $push.Arguments[$i]
        # git push origin tag v1.0
        if ($word.Value -ceq 'tag') { $i++; continue }
        $value = $word.Value -replace '^\+', ''
        if ($value -eq ':') { '*'; continue }
        if ($value.StartsWith(':')) { continue }
        $cut = $value.LastIndexOf(':')
        $source = if ($cut -ge 0) { $value.Substring(0, $cut) } else { $value }
        $target = if ($cut -ge 0) { $value.Substring($cut + 1) } else { $value }
        $names = @(foreach ($name in $target, $source) { $name -replace '^(?:refs/)?heads/', '' -replace '^(?:@|head)$', 'HEAD' })
        if ($cut -ge 0 -and $value.Contains('*')) {
            $names = @($names[0], ($names[1] -replace '^refs/remotes/[^/]+/', ''))
            # Der Doppelpunkt davor trennt das Muster von einem Namen mit *, der nur die lokalen Branches meint
            $fixed = @($names -match $script:TrainBranchPattern)
            if ($fixed.Count -gt 0) { ':' + $fixed[0] } elseif ($word.Dynamic) { 'HEAD' } else { $names }
        } elseif ($names[0] -match $script:TrainBranchPattern -or $names[0] -eq 'HEAD') { $names[0] }
        elseif ($word.Dynamic) { 'HEAD' }
        elseif ($names[0].Contains('*')) { $names[0] }
        elseif ($cut -lt 0) { continue }
        # HEAD~1, @{u} und Commit-Nummern stammen meist vom ausgecheckten Branch
        elseif ($names[1] -match '^(?:HEAD|@)(?![\w/-])|^[0-9a-f]{7,64}$') { 'HEAD' }
        else { $names[1] }
    }
}

function Get-GitPushCall {
    <#
    .SYNOPSIS
        Liefert den Aufruf, wenn die Argumente von git ein push sind, sonst nichts. -C bestimmt das Repo: es zaehlt
        dessen Stammordner, dort liegen die Marker. Liegt der Ordner in keinem Repo, gilt der Arbeitsordner.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Arguments, [string]$Cwd)

    $path = $Cwd
    $hasPath = $false
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $value = $Arguments[$i].Value
        if ($value -ceq '-C') {
            $i++
            if ($i -lt $Arguments.Count -and -not $Arguments[$i].Dynamic) { $path = Resolve-GitPath -Base $path -Path $Arguments[$i].Value; $hasPath = $true }
        } elseif ($value -cin '-c', '--git-dir', '--work-tree', '--namespace', '--config-env', '--super-prefix', '--attr-source') { $i++ }
        elseif ($value.StartsWith('-')) { continue }
        # Eine Variable vor dem Unterbefehl kann leer sein, Optionen enthalten oder selbst 'push' sein
        elseif ($Arguments[$i].Dynamic) { $script:WholeTextCall }
        else {
            if ($value -ne 'push') { return }
            if ($hasPath) {
                $root = try { & git -C $path rev-parse --show-toplevel 2>$null } catch { '' }
                $path = if ($root) { "$root" } else { $Cwd }
            }
            $branches = @(Get-PushedBranch -Arguments @(for ($i++; $i -lt $Arguments.Count; $i++) { $Arguments[$i] }))
            return [pscustomobject]@{ Kind = 'push'; Base = ''; Target = ''; Repo = ''; Path = $path; Branches = $branches }
        }
    }
}

function Get-GhPrCall {
    <#
    .SYNOPSIS
        Liefert den Aufruf, wenn die Argumente von gh ein pr create oder pr merge sind, sonst nichts.
    .DESCRIPTION
        Optionen duerfen ueberall stehen, auch als --base=x, -B x, -Bx und gebuendelt (-dB x). Gross- und Kleinschreibung
        zaehlt: -B ist das Ziel, -b der Text. Nennt der Befehl mehrere Ziele, gewinnt master/main, dann release/v*.
        Head ist ein festes --head/-H (ohne owner:), bei einer Variable bleibt er leer (#341).
    .PARAMETER DefaultRepo
        Wert von GH_REPO fuer diesen Aufruf. Wie bei gh gilt er nur ohne -R/--repo.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Arguments, [string]$Cwd, [AllowEmptyString()][string]$DefaultRepo)

    $words = [System.Collections.Generic.List[string]]::new()
    $bases = [System.Collections.Generic.List[string]]::new()
    $repo = ''
    $target = ''
    $head = ''
    $isRepoUnknown = $false
    # Optionen mit Wert: --head x. -F, -t, -b, -R gibt es in create und merge, der Rest nur in einem davon
    $longValue = '--base', '--repo', '--title', '--body', '--body-file', '--head', '--assignee', '--label', '--milestone', '--project', '--reviewer',
        '--template', '--recover', '--subject', '--author-email', '--match-head-commit'
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $value = $Arguments[$i].Value
        $option = ''
        $given = $null
        if ($value -match '^(?<name>--[\w-]+)(?:=(?<value>[\s\S]*))?$') {
            $option = $Matches['name']
            if ($Matches.ContainsKey('value')) { $given = $Matches['value'] }
            elseif ($option -cnotin $longValue) { continue }
        } elseif ($value -cmatch '^-[defwhs]*?(?<name>[BRtbFHalpTA])(?:=?(?<value>[\s\S]+))?$') {
            $option = '-' + $Matches['name']
            if ($Matches.ContainsKey('value')) { $given = $Matches['value'] }
        } elseif ($value -cin '-m', '-r') {
            # create: Meilenstein und Reviewer mit Wert. merge: Art des Merges ohne Wert
            if ($words.Count -ge 2 -and $words[1] -eq 'create') { $i++ }
            continue
        } elseif ($value.StartsWith('-') -and $value.Length -gt 1) { continue }
        else {
            # Eine Variable vor dem Unterbefehl kann leer sein, Optionen enthalten oder selbst 'pr', 'create' sein
            if ($words.Count -lt 2 -and $Arguments[$i].Dynamic) { $script:WholeTextCall; continue }
            $words.Add($value)
            if ($words.Count -eq 1 -and $value -ne 'pr') { return }
            if ($words.Count -eq 2 -and $value -notin 'create', 'merge') { return }
            if ($words.Count -eq 3) { $target = Get-MergeTarget -Text $value -Dynamic:$Arguments[$i].Dynamic }
            continue
        }
        if ($null -eq $given) {
            $i++
            $given = if ($i -lt $Arguments.Count) { $Arguments[$i].Value } else { '' }
        }
        if ($option -cin '--base', '-B' -and $given) { $bases.Add($given) }
        if ($option -cin '--head', '-H') { $head = if ($i -lt $Arguments.Count -and $Arguments[$i].Dynamic) { '' } else { $given -replace '^[^:]*:', '' } }
        if ($option -cin '--repo', '-R') {
            $repo = $given
            if ($given -notmatch $script:RepoPattern -or ($i -lt $Arguments.Count -and $Arguments[$i].Dynamic)) { $isRepoUnknown = $true }
        }
    }
    if ($words.Count -lt 2) { return }
    $environmentRepo = if ($repo) { '' } else { $DefaultRepo }
    if ($environmentRepo -and $environmentRepo -notmatch $script:RepoPattern) { $isRepoUnknown = $true }
    # Ein Repo aus einer Variable: dieselbe Nummer im eigenen Repo waere ein anderer PR (#308)
    if ($isRepoUnknown) { $target = $script:UnknownTarget }
    $base = @(@($bases) -match $script:MasterPattern) + @(@($bases) -match $script:ReleasePattern) + @($bases) | Select-Object -First 1
    [pscustomobject]@{ Kind = $words[1].ToLowerInvariant(); Base = "$base"; Target = $target; Repo = $repo; EnvironmentRepo = $environmentRepo; Path = $Cwd; Head = $head }
}

function Get-GuardedCall {
    <#
    .SYNOPSIS
        Liefert die geschuetzten Aufrufe (push, create, merge) eines Befehls.
    .DESCRIPTION
        Die Textsuche kommt dazu, wenn die Zerlegung unvollstaendig ist (ganzer Text) oder ein Programm seine
        Argumente ausfuehren koennte (Text dieses Befehls). Laesst sich die Zerlegung nicht laden, gilt nur sie.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Command, [string]$Cwd, [switch]$PowerShell)

    try {
        Import-HookLibrary -LibraryName 'BashCommand.ps1', 'ExecutedCommand.ps1'
        $result = Get-ExecutedCommand -Command $Command -PowerShell:$PowerShell
        $calls = @(
            foreach ($item in $result.Commands) {
                # GH_REPO (#315, #326): im Befehl gesetzt oder entfernt, sonst aus der Umgebung. '$' steht fuer einen unbekannten Wert
                $assigned = $item.Environment['GH_REPO']
                $repo = if (-not $assigned) { $env:GH_REPO } elseif ($assigned.Dynamic) { '$' } else { $assigned.Value }
                if ($item.Name -eq 'git') { Get-GitPushCall -Arguments $item.Arguments -Cwd $Cwd }
                elseif ($item.Name -eq 'gh') { Get-GhPrCall -Arguments $item.Arguments -Cwd $Cwd -DefaultRepo $repo }
                if ($item.Opaque) { Get-TextCall -Text $item.Text -Cwd $Cwd -DefaultRepo $repo }
            }
            if (-not $result.Complete) { Get-TextCall -Text $Command -Cwd $Cwd }
        )
    } catch {
        $calls = @(Get-TextCall -Text $Command -Cwd $Cwd)
    }
    $isSearched = $false
    foreach ($call in $calls) {
        if ($call.Kind -ne 'text') { $call; continue }
        if (-not $isSearched) { Get-TextCall -Text $Command -Cwd $Cwd }
        $isSearched = $true
    }
}

function Get-TrainState {
    <#
    .SYNOPSIS
        Fragt ab, ob ein Train laeuft. Fehlt das Skript, wirft es oder ist die Antwort unklar: $null (unbekannt).
    .DESCRIPTION
        Eine Regel fuer "laeuft ein Train?": Get-ActiveReleaseTrain in Get-ReleaseTrain.ps1. Aufruf als eigenes Skript
        (kein Dot-Sourcing): kein Einfluss auf Variablen, StrictMode oder Fehlerverhalten dieses Hooks; die Ausgabe wird
        abgefangen, stdout bleibt dem Block-JSON.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Repo)

    $trainTool = Join-Path $PSScriptRoot '..' 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1'
    try {
        $answer = & $trainTool -Repo $Repo -ActiveOnly 2>$null 3>$null 4>$null 5>$null 6>$null
        @($answer) | Where-Object { $_ -is [pscustomobject] -and $_.PSObject.Properties['State'] } |
            Select-Object -Last 1
    } catch { $null }
}

function Write-GuardrailBlock {
    <#
    .SYNOPSIS
        Liefert die Begruendung einer Blockade und notiert sie im Protokoll.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$HookData, [string]$Reason, [string]$Check, [switch]$FromText)

    # Der Hinweis steht vor Break-Glass: zuerst der harmlose Ausweg
    if ($FromText) { $Reason -replace '(?=\r?\n\r?\nBreak-Glass)', "`n`n$script:TextHint" } else { $Reason }
    Write-GuardEvent -EventName 'releaseflow_guardrail_block' -HookData $HookData -PatternName $Check
}

function Write-FeatureToReleaseBlock {
    # Blockade fuer einen PR von feature/* nach release/v* (#341), mit dev/vX.Y.Z der Version aus der Base
    param([hashtable]$HookData, [string]$Check, [string]$Head, [string]$Base, [switch]$FromText)

    $devBranch = if ($Base -cmatch '^release/(v\d+\.\d+\.\d+)$') { "dev/$($Matches[1])" } else { 'dev/vX.Y.Z' }
    Write-GuardrailBlock -HookData $HookData -Check $Check -FromText:$FromText -Reason @"
⛔ ReleaseFlow-Guardrail: PR von $Head nach $Base blockiert

feature/* geht nach $devBranch, nicht direkt nach release/v* (feature/* → dev/vX.Y.Z → release/vX.Y.Z → master).

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
}

# --- Einstieg ---
function Invoke-ReleaseFlowGuard {
    <#
    .SYNOPSIS
        Prueft einen Shell-Befehl gegen den ReleaseFlow-Prozess. Liefert die Begruendung der Blockade oder nichts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$HookData)

    # Nur Bash- und PowerShell-Tool-Aufrufe pruefen, Befehl aus beiden Werkzeugen lesen
    $command = Get-ShellToolCommand -HookData $HookData
    if (-not $command) { return }

    # Nur relevante Kommandos pruefen: billige Wortsuche, bevor die Zerlegung geladen wird
    if (-not (Test-ReleaseFlowHint -Command $command)) { return }

    $cwd = $HookData['cwd']
    if (-not $cwd -or -not (Test-Path $cwd)) { return }

    # Nur git -C kann ein anderes Repo meinen als den Arbeitsordner
    if ($command -cnotmatch '-C' -and -not (Resolve-GuardedRepo -Path $cwd)) { return }

    $calls = @(Get-GuardedCall -Command $command -Cwd $cwd -PowerShell:($HookData['tool_name'] -eq 'PowerShell'))

    # --- Repo und Branch je Aufruf ---
    $branches = @{}
    $roots = @{}
    foreach ($call in $calls) {
        if (-not $roots.ContainsKey($call.Path)) { $roots[$call.Path] = Resolve-GuardedRepo -Path $call.Path }
        $call.Path = $roots[$call.Path]
    }
    foreach ($path in @($calls | ForEach-Object { $_.Path } | Where-Object { $_ } | Select-Object -Unique)) {
        $branches[$path] = try {
            $result = & git -C $path rev-parse --abbrev-ref HEAD 2>$null
            if ($LASTEXITCODE -eq 0) { $result.Trim() } else { '' }
        } catch { '' }
    }
    $calls = @($calls | Where-Object { $branches.ContainsKey($_.Path) })
    if ($calls.Count -eq 0) { return }

    # --- Break-Glass: RELEASEFLOW_BYPASS=1 ---
    if ($env:RELEASEFLOW_BYPASS -eq '1') {
        # Bypass-Nutzung ins Log schreiben (kein Block)
        Write-GuardEvent -EventName 'releaseflow_guardrail_bypass' -HookData $HookData
        return
    }

    # =========================================================
    # Check 0: git push auf feature/* oder fix/* → aktiver Train erforderlich, nach dem Freeze nur fix/*
    # =========================================================
    foreach ($path in @($calls | Where-Object { $_.Kind -eq 'push' } | ForEach-Object { $_.Path } | Select-Object -Unique)) {
        $pushCalls = @($calls | Where-Object { $_.Kind -eq 'push' -and $_.Path -eq $path })
        $named = @($pushCalls | ForEach-Object { $_.Branches } | Select-Object -Unique)
        # Hinweis auf die Textsuche nur, wenn kein echter Push dabei ist (#350)
        $isFromText = -not @($pushCalls | Where-Object { -not ($_.PSObject.Properties['FromText'] -and $_.FromText) }).Count
        $local = @(if ($named -match '^(?!:).*\*') { try { & git -C $path for-each-ref '--format=%(refname:lstrip=2)' refs/heads 2>$null } catch { $null = $_ } })
        $pushed = @(foreach ($name in $named) {
                if ($name -ceq 'HEAD') { $branches[$path] } elseif ($name.StartsWith(':')) { $name.Substring(1) } elseif ($name.Contains('*')) { $local -like ($name -replace '([\[\]?`])', '`$1') } else { $name }
            }) -match $script:TrainBranchPattern
        if ($pushed.Count -eq 0) { continue }
        # feature/* zuerst: nur das blockiert nach dem Freeze
        $currentBranch = @($pushed -match '^feature/') + $pushed | Select-Object -First 1
        $repoSlug = try {
            $result = & git -C $path remote get-url origin 2>$null
            if ($LASTEXITCODE -eq 0 -and $result -match 'github\.com[:/](.+?)(?:\.git)?$') {
                $Matches[1]
            } else { '' }
        } catch { '' }

        if ($repoSlug) {
            # Unbekannt blockiert nicht
            $trainState = Get-TrainState -Repo $repoSlug

            if ($trainState -and $trainState.State -eq 'None') {
                Write-GuardrailBlock -HookData $HookData -Check 'Check 0: git push ohne Train' -FromText:$isFromText -Reason @"
⛔ ReleaseFlow-Guardrail: Kein aktiver Train — Push blockiert

Branch '$currentBranch' kann nicht gepusht werden, da kein aktiver ReleaseFlow-Train existiert.
Ein Train läuft, wenn ein offener Milestone vX.Y.Z, ein Draft-Release vX.Y.Z sowie die Branches
dev/vX.Y.Z und release/vX.Y.Z vorhanden sind. Hier fehlt davon etwas ($($trainState.Reason))
Ohne Train schlägt auto-pr.yml mit "Kein aktiver Draft Release Intent gefunden" fehl.

Lösung:
  1. plan-release.yml dispatchen (legt Draft, Milestone und Branches gemeinsam an):
       gh workflow run plan-release.yml --repo $repoSlug -f target_version=X.Y.Z
  2. Warten, bis der plan-release-Workflow fertig durchgelaufen ist (gh run list --workflow plan-release.yml)
  3. Dann erneut pushen

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
                return
            }

            if ($currentBranch -match '^feature/' -and $trainState -and $trainState.State -eq 'Active' -and
                $trainState.PSObject.Properties['Phase'] -and $trainState.Phase -in 'Freeze', 'Beta') {
                Write-GuardrailBlock -HookData $HookData -Check 'Check 0: feature/* nach dem Freeze' -FromText:$isFromText -Reason @"
⛔ ReleaseFlow-Guardrail: Feature-Freeze — Push blockiert

Branch '$currentBranch' kann nicht gepusht werden: Der Train v$($trainState.Version) ist in der Phase $($trainState.Phase).
Nach dem Freeze nimmt er nur noch fix/* an, der PR geht nach $($trainState.ReleaseBranch).

Lösung:
  • Fehlerbehebung für diesen Train: auf einem Branch fix/<nr>-<slug> arbeiten
  • Neue Funktion: bis zum nächsten Train warten

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
                return
            }
        }
    }

    # =========================================================
    # Check 1: gh pr create
    # =========================================================
    foreach ($call in @($calls | Where-Object { $_.Kind -eq 'create' })) {
        $currentBranch = $branches[$call.Path]
        $baseBranch = $call.Base
        # Head des PR (#341): ein festes --head, sonst der ausgecheckte Branch
        $headBranch = if ($call.PSObject.Properties['Head'] -and $call.Head) { $call.Head } else { $currentBranch }
        $isFromText = $call.PSObject.Properties['FromText'] -and $call.FromText

        if ($baseBranch -match $script:MasterPattern) {
            # Erlaubt: release/v* → master (Stable-PR). Ein festes --head muss ebenfalls release/v* sein
            if ($currentBranch -match $script:ReleasePattern -and $headBranch -match $script:ReleasePattern) { continue }

            Write-GuardrailBlock -HookData $HookData -Check 'Check 1: gh pr create nach master' -FromText:$isFromText -Reason @"
⛔ ReleaseFlow-Guardrail: Direkter $baseBranch-Merge blockiert

Der Branch '$headBranch' darf nicht direkt auf '$baseBranch' mergen.

ReleaseFlow-Branching-Modell:
  feature/* oder fix/*  →  dev/vX.Y.Z  →  release/vX.Y.Z  →  master

Erlaubte PR-Targets auf master/main:
  • release/vX.Y.Z  →  master   (Stable-Release)

Aktueller Branch: $currentBranch

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
            return
        }

        # Kein --base angegeben und kein erlaubter Branch → warnen
        if (-not $baseBranch) {
            if ($currentBranch -match $script:ReleasePattern -or $currentBranch -match $script:DevPattern) { continue }
            Write-GuardrailBlock -HookData $HookData -Check 'Check 1: gh pr create ohne --base' -FromText:$isFromText -Reason @"
⚠️  ReleaseFlow-Guardrail: Kein --base angegeben

Bei 'gh pr create' ohne --base wird der Default-Branch (meist master/main) als Ziel verwendet.
Das wuerde den ReleaseFlow-Prozess umgehen.

ReleaseFlow-Branching-Modell:
  feature/* oder fix/*  →  dev/vX.Y.Z  →  release/vX.Y.Z  →  master

In ReleaseFlow-Repos legt auto-pr.yml den PR fuer feature/* und fix/* beim Push an.
Retry bei ausgebliebenem PR: gh workflow run auto-pr.yml --ref <branch>

Nur in Repos ohne auto-pr.yml und auf ausdruecklichen Befehl des Users: --base explizit angeben:
  • gh pr create --base dev/vX.Y.Z   (Feature/Bugfix → Alpha)
  • gh pr create --base release/vX.Y.Z  (Freeze-PR oder Beta-Fix)
  • gh pr create --base master          (nur von release/v*)

Aktueller Branch: $currentBranch

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
            return
        }

        # feature/* nach release/v* (#341)
        if ($baseBranch -match $script:ReleasePattern -and $headBranch -match '^feature/') {
            Write-FeatureToReleaseBlock -HookData $HookData -Check 'Check 1: gh pr create feature nach release' -FromText:$isFromText -Head $headBranch -Base $baseBranch
            return
        }
    }

    # =========================================================
    # Check 2: gh pr merge
    # =========================================================
    foreach ($call in @($calls | Where-Object { $_.Kind -eq 'merge' })) {
        $currentBranch = $branches[$call.Path]
        # Festes Ziel (Nummer, URL, Branch): der Head des PR entscheidet, nicht der ausgecheckte Branch (#348).
        # Ein Ziel aus der Textsuche ist nicht fest: so wird der Befehl nicht sicher ausgefuehrt (eval, Invoke-Expression, npx)
        $isFromText = $call.PSObject.Properties['FromText'] -and $call.FromText
        $isFixedTarget = $call.Target -and $call.Target -ne $script:UnknownTarget -and -not $isFromText
        # Ohne festes Ziel: release/v* darf immer mergen
        if (-not $isFixedTarget -and $currentBranch -match $script:ReleasePattern) { continue }

        # Base-Branch des PR via gh abfragen. gh laeuft im Repo-Verzeichnis (cwd).
        $baseBranch = ''
        $headBranch = ''
        $isSameRepo = $false
        $sessionRepo = $env:GH_REPO
        try {
            Push-Location $call.Path -ErrorAction Stop
            # Auch ohne Ziel gilt GH_REPO, --repo verlangt dort eine Nummer
            $env:GH_REPO = $call.EnvironmentRepo
            if ($call.Target -eq $script:UnknownTarget) {
                # Variable als PR oder Repo: welcher PR gemeint ist, steht nicht fest. Nicht den PR des aktuellen Branches abfragen
                $baseBranch = ''
            } elseif ($call.Target) {
                $prTarget = $call.Target
                $repoArguments = @(if ($call.Repo) { '--repo', $call.Repo })
                # 2>$null: gh-Fehler (kein Auth, PR nicht gefunden) werden bewusst ignoriert.
                # Base, Head und Fork-Kennung in einer Abfrage (#348)
                $ghResult = & gh pr view $prTarget @repoArguments --json 'baseRefName,headRefName,isCrossRepository' 2>$null
                if ($LASTEXITCODE -eq 0) {
                    # Kein auswertbares JSON oder fehlendes Feld: die Base gilt als unbekannt (catch), wie bei einem gh-Fehler
                    $pr = (@($ghResult) -join "`n") | ConvertFrom-Json
                    if ($pr -isnot [pscustomobject]) { throw 'Antwort von gh pr view ist kein einzelner PR' }
                    foreach ($field in 'baseRefName', 'headRefName', 'isCrossRepository') {
                        if (-not $pr.PSObject.Properties[$field]) { throw "Antwort von gh pr view ohne $field" }
                    }
                    $baseBranch = "$($pr.baseRefName)".Trim()
                    $headBranch = "$($pr.headRefName)".Trim()
                    # Nur ein PR aus demselben Repo: ein Fork kann auch einen Branch release/v* haben
                    $isSameRepo = $pr.isCrossRepository -is [bool] -and -not $pr.isCrossRepository
                }
            } else {
                # Kein Ziel genannt → PR des aktuellen Branches ermitteln
                # 2>$null: gh-Fehler (kein offener PR) werden bewusst ignoriert
                $ghResult = & gh pr view --json baseRefName --jq '.baseRefName' 2>$null
                if ($LASTEXITCODE -eq 0) { $baseBranch = $ghResult.Trim() }
            }
        } catch { $baseBranch = ''; $headBranch = ''; $isSameRepo = $false } finally { $env:GH_REPO = $sessionRepo; Pop-Location }

        # Erlaubt: Stable-PR release/vX.Y.Z → master/main aus demselben Repo mit festem Ziel, egal welcher Branch ausgecheckt ist (#348)
        if ($isFixedTarget -and $isSameRepo -and $baseBranch -match $script:MasterPattern -and $headBranch -cmatch '^release/v\d+\.\d+\.\d+$') { continue }

        # feature/* nach release/v* (#341): bei festem Ziel der Head des PR, sonst der ausgecheckte Branch (und der Head aus der Textsuche)
        $featureHead = @(if ($isFixedTarget) { $headBranch } else { $currentBranch; $headBranch }) -match '^feature/' | Select-Object -First 1
        if ($baseBranch -match $script:ReleasePattern -and $featureHead) {
            Write-FeatureToReleaseBlock -HookData $HookData -Check 'Check 2: gh pr merge feature nach release' -FromText:$isFromText -Head $featureHead -Base $baseBranch
            return
        }

        # Nur blockieren, wenn Base-Branch master/main ist (oder nicht ermittelbar + kein release-Branch)
        $shouldBlock = $baseBranch -match $script:MasterPattern
        if (-not $shouldBlock -and -not $baseBranch -and -not ($currentBranch -match $script:ReleasePattern)) {
            # Base unbekannt und nicht auf release/* → konservativ blockieren
            $shouldBlock = $true
            $baseBranch  = $script:UnknownBaseBranch
        }

        if ($shouldBlock) {
            # Bei festem Ziel stuetzt sich die Entscheidung auf den Head des PR (#348)
            $headLine = if ($isFixedTarget) { "`nPR-Head:          $(if (-not $headBranch) { '(unbekannt)' } elseif ($isSameRepo) { $headBranch } else { "$headBranch (Fork)" })" } else { '' }
            Write-GuardrailBlock -HookData $HookData -Check 'Check 2: gh pr merge' -FromText:$isFromText -Reason @"
⛔ ReleaseFlow-Guardrail: gh pr merge auf $baseBranch blockiert

Nur 'release/vX.Y.Z' Branches duerfen direkt auf master/main gemergt werden (Stable-Release).

ReleaseFlow-Branching-Modell:
  feature/* oder fix/*  →  dev/vX.Y.Z  →  release/vX.Y.Z  →  master

Aktueller Branch: $currentBranch$headLine
PR-Target:        $baseBranch

Break-Glass (falls beabsichtigt):
  Setze `$env:RELEASEFLOW_BYPASS = '1'` und starte den Agenten erneut.
"@
            return
        }
    }
}

if ($DefineOnly) { return }

. (Join-Path $PSScriptRoot 'HookHelpers.ps1')
# stdin: Claude Code sendet JSON
Invoke-ReleaseFlowGuard -HookData (Read-HookStdin) | Write-BlockAnswer
exit 0
