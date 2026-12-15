#Requires -Version 7.4

<#
.SYNOPSIS
    Misst in echten Claude-Sitzungen, ob Claude zu festen Auftraegen den passenden Skill des Plugins laedt.

.DESCRIPTION
    Vergleicht Fassungen des Plugins (#319): Jeder Auftrag aus -PromptFile laeuft je Fassung -Repeat-mal in einer
    eigenen Sitzung 'claude -p --plugin-dir <Kopie>'. Gewertet wird der erste Aufruf des Werkzeugs Skill mit einem
    kagents-Skill, nie die Antwort des Modells:

      Treffer  der erste kagents-Skill steht in 'expected' des Auftrags; bei leerem 'expected' laedt kein kagents-Skill
      daneben  ein anderer oder kein Skill
      ungueltig die Sitzung brach ab, lief in die Frist oder hatte nicht genau die Kopie des Plugins geladen

    Ausgabe ist eine Markdown-Tabelle (Auftrag, erwartet, gewaehlter Skill je Fassung und Lauf) mit der Trefferquote.
    Sie enthaelt keine Pfade und keine Auszuege aus den Sitzungen und darf so in einen PR.

    Nur fuer den lokalen Aufruf: Es braucht eine angemeldete Claude-CLI und verbraucht Kontingent. Die Zahl der
    Sitzungen steht vor dem Start da, -WhatIf zeigt nur sie. Das Modell ist eine Untergrenze: haiku waehlt Skills
    seltener als groessere Modelle.

    Abschottung wie in Test-PluginSession.ps1, dessen Funktionen dieses Skript wiederverwendet: nur Projekteinstellungen,
    keine Connectors, kein MCP-Server, Plugin-Daten unter CLAUDE_CODE_PLUGIN_CACHE_DIR im eigenen Temp-Ordner, ungueltige
    GitHub-Anmeldung. Freigegeben ist nur das Werkzeug Skill (--allowedTools gibt frei, es beschraenkt nicht). Werkzeuge
    mit Rueckfrage lehnt 'claude -p' ohne Freigabe ab; Agent, Shell, Schreib- und Web-Werkzeuge sperrt zusaetzlich
    --disallowedTools, auch gegen 'allowed-tools' eines Skills. Lesende Werkzeuge ohne Rueckfrage (Read, Glob, Grep)
    bleiben verfuegbar. So fuehrt ein Auftrag wie 'Pushe meinen Branch' nichts aus. Jede Fassung laeuft aus einer Kopie im Temp-Ordner. Am Ende
    entfernt das Skript genau die Projektordner seiner Sitzungen unter ~/.claude/projects und vergleicht
    Benutzereinstellungen und Plugin-Daten im Benutzerordner mit dem Stand davor.

    Exitcode 0 = alle Sitzungen auswertbar, 1 = mindestens eine ungueltig oder der Benutzerordner hat sich geaendert,
    2 = nicht gestartet.

.PARAMETER PluginRoot
    Plugin-Ordner, die verglichen werden. Standard: plugins/kagents dieses Arbeitsstands.

.PARAMETER Label
    Namen der Fassungen in der Tabelle, in der Reihenfolge von -PluginRoot. Standard: Ordnername bzw. 'neu'.

.PARAMETER BaseRef
    Commit, dessen plugins/kagents (git archive) als erste Fassung 'alt' dazukommt.

.PARAMETER PromptFile
    JSON mit den Auftraegen: { "prompts": [ { "id", "prompt", "expected": [Skillnamen] } ] }.

.PARAMETER Repeat
    Laeufe je Auftrag und Fassung.

.PARAMETER Model
    Modell der Sitzungen.

.PARAMETER ThrottleLimit
    Hoechstzahl gleichzeitiger Sitzungen.

.PARAMETER TimeoutSeconds
    Frist je Sitzung. Danach wird sie beendet und zaehlt als ungueltig.

.PARAMETER ClaudePath
    Name oder Pfad der Claude-CLI.

.EXAMPLE
    pwsh -File scripts/Measure-SkillSelection.ps1 -BaseRef f322a15

.EXAMPLE
    pwsh -File scripts/Measure-SkillSelection.ps1 -PluginRoot ../alt/plugins/kagents,plugins/kagents -Label alt,neu -Repeat 1
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
param(
    [string[]]$PluginRoot = @(Join-Path (Split-Path -Parent $PSScriptRoot) 'plugins' 'kagents'),
    [string[]]$Label = @(),
    [string]$BaseRef = '',
    [string]$PromptFile = (Join-Path $PSScriptRoot 'Measure-SkillSelection.prompts.json'),
    [ValidateRange(1, 5)][int]$Repeat = 2,
    [string]$Model = 'haiku',
    [ValidateRange(1, 16)][int]$ThrottleLimit = 6,
    [ValidateRange(5, 3600)][int]$TimeoutSeconds = 240,
    [string]$ClaudePath = 'claude'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Sperrliste (--disallowedTools): Subagents verbrauchen Kontingent, Shell und Schreiben koennten etwas ausfuehren.
# --allowedTools Skill gibt nur frei; die Sperre ergibt sich aus 'claude -p' (keine Rueckfrage moeglich) und dieser Liste
$script:Blocked = @('Agent', 'Task', 'Bash', 'PowerShell', 'Write', 'Edit', 'NotebookEdit', 'WebFetch', 'WebSearch')

# Funktionen aus Test-PluginSession.ps1 (#316) wiederverwenden. Das Skript selbst laeuft beim Laden los und endet mit
# exit, deshalb werden nur diese Funktionsdefinitionen aus dem Syntaxbaum uebernommen.
$sessionScript = Join-Path $PSScriptRoot 'Test-PluginSession.ps1'
$shared = 'Get-SessionEnvironment', 'Invoke-Process', 'Complete-Process', 'Get-ClaudeCommand', 'Get-BatchProblem', 'Get-LoginProblem',
'Get-ShortText', 'ConvertFrom-SessionStream', 'Get-InputValue', 'Get-LoadProblem', 'Get-UserFolder', 'Clear-SessionProject', 'Get-UserState'
$parseErrors = $null
$tree = [System.Management.Automation.Language.Parser]::ParseFile($sessionScript, [ref]$null, [ref]$parseErrors)
$found = @($tree.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $shared }, $false))
if ($parseErrors.Count -gt 0 -or $found.Count -ne $shared.Count) {
    Write-Output "::error::Test-PluginSession.ps1 liefert nicht alle benoetigten Funktionen ($($found.Count) von $($shared.Count))."
    exit 2
}
foreach ($definition in $found) { . ([scriptblock]::Create($definition.Extent.Text)) }

function Get-SelectionPrompt {
    <#
    .SYNOPSIS
        Liest die Auftraege. Liefert sie oder wirft mit Begruendung.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Path)

    $data = Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
    $prompts = @($data['prompts'])
    if ($prompts.Count -eq 0) { throw "Keine Auftraege in '$Path'." }
    $ids = @{}
    foreach ($entry in $prompts) {
        if ($entry -isnot [hashtable] -or -not "$($entry['id'])" -or -not "$($entry['prompt'])" -or -not $entry.ContainsKey('expected')) {
            throw "Auftrag ohne id, prompt oder expected in '$Path'."
        }
        if ($ids.ContainsKey($entry['id'])) { throw "Auftrag '$($entry['id'])' doppelt in '$Path'." }
        $ids[$entry['id']] = $true
        @{ Id = "$($entry['id'])"; Prompt = "$($entry['prompt'])"; Expected = @($entry['expected'] | Where-Object { $_ } | ForEach-Object { "$_" }) }
    }
}

function Get-ChosenSkill {
    <#
    .SYNOPSIS
        kagents-Skills, die die Hauptsitzung mit dem Werkzeug Skill aufruft, in der Reihenfolge der Aufrufe.
    .DESCRIPTION
        Zaehlt 'kagents:<name>' und einen Namen ohne Praefix, wenn die geladene Kopie des Plugins diesen Skill hat.
        Aufrufe aus Subagents und Skills anderer Herkunft zaehlen nicht.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][string]$Root)

    foreach ($call in $Stream.Calls) {
        if ($call.Parent -or $call.Name -ne 'Skill') { continue }
        $skill = (Get-InputValue -Call $call -Key 'skill').Trim()
        $name = if ($skill -clike 'kagents:*') { $skill.Substring(8) } elseif ($skill -notmatch ':') { $skill } else { '' }
        if ($name -cmatch '^[a-z0-9-]+$' -and (Test-Path -LiteralPath (Join-Path $Root 'skills' $name 'SKILL.md') -PathType Leaf)) { $name }
    }
}

function Get-SelectionResult {
    <#
    .SYNOPSIS
        Wertet eine beendete Sitzung aus: gewaehlter Skill, Treffer oder ungueltig.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Item, [Parameter(Mandatory)][pscustomobject]$Answer)

    $stream = ConvertFrom-SessionStream -Text $Answer.Output
    $problem = if ($Answer.IsTimeout) { "Frist von $TimeoutSeconds Sekunden abgelaufen" }
    elseif (-not $stream.Init) { "keine auswertbare Ausgabe (Exitcode $($Answer.ExitCode))" }
    elseif (-not $stream.End) { "vorzeitig beendet (Exitcode $($Answer.ExitCode))" }
    elseif ($stream.End['is_error'] -eq $true -or $Answer.ExitCode -ne 0) { "mit einem Fehler beendet (Exitcode $($Answer.ExitCode))" }
    else { Get-LoadProblem -Stream $stream -Item @{} -Root $Item.Root }
    $chosen = @(Get-ChosenSkill -Stream $stream -Root $Item.Root)
    $first = if ($chosen.Count -gt 0) { $chosen[0] } else { '' }
    $isHit = if ($Item.Expected.Count -eq 0) { $chosen.Count -eq 0 } else { $first -in $Item.Expected }
    [pscustomobject]@{ Id = $Item.Id; Arm = $Item.Arm; Run = $Item.Run; Skill = $first; IsHit = (-not $problem) -and $isHit; Problem = "$problem" }
}

function Format-SelectionTable {
    <#
    .SYNOPSIS
        Markdown-Tabelle: je Auftrag eine Zeile, je Fassung und Lauf eine Spalte, darunter die Trefferquote.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable[]]$Prompts, [Parameter(Mandatory)][string[]]$Arms, [Parameter(Mandatory)][int]$Runs,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results)

    $columns = @(foreach ($arm in $Arms) { foreach ($run in 1..$Runs) { @{ Arm = $arm; Run = $run; Title = $(if ($Runs -gt 1) { "$arm #$run" } else { $arm }) } } })
    '| Auftrag | erwartet | ' + (($columns | ForEach-Object Title) -join ' | ') + ' |'
    '|---|---|' + ('---|' * $columns.Count)
    foreach ($prompt in $Prompts) {
        $cells = foreach ($column in $columns) {
            $result = @($Results | Where-Object { $_.Id -eq $prompt.Id -and $_.Arm -eq $column.Arm -and $_.Run -eq $column.Run }) | Select-Object -First 1
            if (-not $result) { 'fehlt' }
            elseif ($result.Problem) { 'ungueltig' }
            else { "$(if ($result.Skill) { $result.Skill } else { '(keiner)' }) $(if ($result.IsHit) { '(+)' } else { '(-)' })" }
        }
        $expected = if ($prompt.Expected.Count -gt 0) { $prompt.Expected -join ' / ' } else { '(keiner)' }
        "| $($prompt.Id) | $expected | $($cells -join ' | ') |"
    }
    $rates = foreach ($column in $columns) {
        $hits = @($Results | Where-Object { $_.Arm -eq $column.Arm -and $_.Run -eq $column.Run -and $_.IsHit }).Count
        "**$hits/$($Prompts.Count)**"
    }
    "| Trefferquote | | $($rates -join ' | ') |"
}

# --- Ablauf --------------------------------------------------------------------------

try { $prompts = @(Get-SelectionPrompt -Path $PromptFile) } catch {
    Write-Output "::error::$($_.Exception.Message)"
    exit 2
}
# 'pwsh -File' uebergibt 'a,b' als einen Text
$roots = @($PluginRoot | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$labels = @($Label | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($labels.Count -gt 0 -and $labels.Count -ne $roots.Count) {
    Write-Output "::error::-Label nennt $($labels.Count) Namen fuer $($roots.Count) Plugin-Ordner."
    exit 2
}
$arms = [System.Collections.Generic.List[hashtable]]::new()
if ($BaseRef) {
    if ($BaseRef -notmatch '^[A-Za-z0-9._/-]+$') {
        Write-Output "::error::Ungueltige Angabe in -BaseRef '$BaseRef'."
        exit 2
    }
    $arms.Add(@{ Name = 'alt'; Ref = $BaseRef; Source = (Resolve-Path -LiteralPath $roots[0]).ProviderPath })
}
for ($i = 0; $i -lt $roots.Count; $i++) {
    if (-not (Test-Path -LiteralPath (Join-Path $roots[$i] 'skills') -PathType Container)) {
        Write-Output "::error::Kein Plugin-Ordner mit Skills unter '$($roots[$i])'."
        exit 2
    }
    $name = if ($labels.Count -gt 0) { $labels[$i] } elseif ($BaseRef -and $roots.Count -eq 1) { 'neu' } else { Split-Path -Leaf (Split-Path -Parent (Resolve-Path -LiteralPath $roots[$i]).ProviderPath) }
    $arms.Add(@{ Name = $name; Source = (Resolve-Path -LiteralPath $roots[$i]).ProviderPath })
}
if (@($arms | ForEach-Object { $_.Name } | Select-Object -Unique).Count -ne $arms.Count) {
    Write-Output '::error::Zwei Fassungen tragen denselben Namen. Mit -Label unterscheiden.'
    exit 2
}

$sessionCount = $prompts.Count * $arms.Count * $Repeat
$announcement = "$sessionCount Claude-Sitzungen ($($prompts.Count) Auftraege x $($arms.Count) Fassungen x $Repeat Laeufe), Modell: $Model, hoechstens $ThrottleLimit zugleich"
if (-not $PSCmdlet.ShouldProcess($announcement, 'starten')) {
    Write-Output "$announcement. Keine gestartet, nichts gemessen."
    exit 0
}
$claude = Get-ClaudeCommand -Path $ClaudePath
if (-not $claude) {
    Write-Output "::error::Claude-CLI '$ClaudePath' nicht gefunden. Nichts gemessen."
    exit 2
}

$watch = [System.Diagnostics.Stopwatch]::StartNew()
$runId = "$(New-Guid)"
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-auswahl-$runId"
$batchProblem = Get-BatchProblem -Claude $claude -Values $tempRoot, $Model
if ($batchProblem) {
    Write-Output "::error::$batchProblem Nichts gemessen."
    exit 2
}
$projects = Join-Path (Get-UserFolder) 'projects'
$existing = @(if (Test-Path -LiteralPath $projects) { Get-ChildItem -LiteralPath $projects -Force | ForEach-Object Name })
$null = New-Item -ItemType Directory -Path $tempRoot
$folders = [System.Collections.Generic.List[string]]::new()
$folders.Add($tempRoot)
$exitCode = 1
try {
    $environment = Get-SessionEnvironment -Root $tempRoot
    # Jede Fassung laeuft aus einer eigenen Kopie: Aenderungen im Arbeitsstand waehrend des Laufs zaehlen nicht
    foreach ($arm in $arms) {
        $copy = Join-Path $tempRoot "plugin-$($arms.IndexOf($arm) + 1)"
        if ($arm['Ref']) {
            $top = (& git -C $arm.Source rev-parse --show-toplevel 2>$null)
            $prefix = (& git -C $arm.Source rev-parse --show-prefix 2>$null)
            if ($LASTEXITCODE -ne 0 -or -not $top) { throw "'$($arm.Source)' liegt in keinem git-Repo." }
            # zip statt tar: unter Windows kann ein GNU-tar aus Git for Windows 'C:' nicht als Laufwerk lesen
            $archive = Join-Path $tempRoot 'alt.zip'
            & git -C $top archive --format=zip -o $archive $arm.Ref -- $prefix.TrimEnd('/')
            if ($LASTEXITCODE -ne 0) { throw "git archive $($arm.Ref) scheitert." }
            $extract = Join-Path $tempRoot 'alt'
            Expand-Archive -LiteralPath $archive -DestinationPath $extract
            Move-Item -LiteralPath (Join-Path $extract $prefix.TrimEnd('/')) -Destination $copy
        } else {
            Copy-Item -LiteralPath $arm.Source -Destination $copy -Recurse
        }
        $arm.Root = [System.IO.Path]::TrimEndingDirectorySeparator((Resolve-Path -LiteralPath $copy).ProviderPath)
    }
    $before = Get-UserState
    $loginProblem = Get-LoginProblem -Claude $claude -Folder $tempRoot -Environment $environment
    if ($loginProblem) { throw "$loginProblem Nichts gemessen." }
    Write-Output "Starte $announcement. Das verbraucht Kontingent."

    # Laeufe abwechselnd ueber die Fassungen, damit eine Stoerung der CLI nicht nur eine Fassung trifft
    $queue = [System.Collections.Generic.Queue[hashtable]]::new()
    foreach ($run in 1..$Repeat) { foreach ($prompt in $prompts) { foreach ($arm in $arms) {
                $queue.Enqueue(@{ Id = $prompt.Id; Prompt = $prompt.Prompt; Expected = $prompt.Expected; Arm = $arm.Name; Root = $arm.Root; Run = $run })
            } } }
    $results = [System.Collections.Generic.List[object]]::new()
    $active = [System.Collections.Generic.List[hashtable]]::new()
    $number = 0
    try {
        while ($queue.Count -gt 0 -or $active.Count -gt 0) {
            while ($queue.Count -gt 0 -and $active.Count -lt $ThrottleLimit) {
                $item = $queue.Dequeue()
                $number++
                $folder = Join-Path $tempRoot ('s{0:000}' -f $number)
                $folders.Add($folder)
                $null = New-Item -ItemType Directory -Path $folder
                $arguments = $claude.Prefix + @('-p', '--plugin-dir', $item.Root, '--model', $Model, '--setting-sources', 'project', '--no-session-persistence',
                    '--output-format', 'stream-json', '--verbose', '--strict-mcp-config', '--allowedTools', 'Skill', '--disallowedTools') + $script:Blocked
                $running = Invoke-Process -File $claude.File -Arguments $arguments -Folder $folder -Environment $environment -InputText $item.Prompt
                $active.Add(@{ Item = $item; Running = $running })
            }
            foreach ($session in @($active)) {
                if (-not $session.Running.Process.HasExited -and $session.Running.Watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) { continue }
                $null = $active.Remove($session)
                $results.Add((Get-SelectionResult -Item $session.Item -Answer (Complete-Process -Running $session.Running -Seconds $TimeoutSeconds)))
            }
            if ($active.Count -gt 0) { Start-Sleep -Milliseconds 100 }
        }
    } finally {
        foreach ($session in $active) { try { $session.Running.Process.Kill($true) } catch { $null = $_ } }
    }
    $after = Get-UserState

    Format-SelectionTable -Prompts $prompts -Arms @($arms | ForEach-Object { $_.Name }) -Runs $Repeat -Results $results.ToArray()
    Write-Output ''
    foreach ($arm in $arms) {
        $own = @($results | Where-Object Arm -EQ $arm.Name)
        $hits = @($own | Where-Object IsHit).Count
        Write-Output ("{0}: {1} von {2} Sitzungen Treffer ({3:P0}), {4} ungueltig" -f $arm.Name, $hits, $own.Count, $(if ($own.Count) { $hits / $own.Count } else { 0 }), @($own | Where-Object Problem).Count)
    }
    foreach ($bad in @($results | Where-Object Problem)) { Write-Output "Ungueltig: $($bad.Id), $($bad.Arm) #$($bad.Run): $($bad.Problem)" }
    $isSame = $before['Settings'] -ceq $after['Settings'] -and $before['Data'] -ceq $after['Data']
    Write-Output "Benutzereinstellungen und Plugin-Daten im Benutzerordner: $(if ($isSame) { 'unveraendert' } else { 'waehrend des Laufs geaendert' })"
    Write-Output "Dauer: $([int]$watch.Elapsed.TotalSeconds) Sekunden."
    if ($isSame -and -not @($results | Where-Object Problem).Count) { $exitCode = 0 }
} catch {
    Write-Output "::error::$($_.Exception.Message)"
    $exitCode = 2
} finally {
    $countBefore = $existing.Count
    foreach ($message in (Clear-SessionProject -Projects $projects -RunId $runId -Folders $folders.ToArray() -Existing $existing)) { Write-Output $message }
    $countAfter = @(if (Test-Path -LiteralPath $projects) { Get-ChildItem -LiteralPath $projects -Force }).Count
    Write-Output "Ordner unter ~/.claude/projects: vorher $countBefore, nachher $countAfter."
    # Nur der eigene Ordner. Windows gibt Dateien beendeter Prozesse manchmal verspaetet frei
    for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $tempRoot); $i++) {
        try { Remove-Item -LiteralPath $tempRoot -Recurse -Force } catch { Start-Sleep -Milliseconds 300 }
    }
    if (Test-Path -LiteralPath $tempRoot) { Write-Warning "Temp-Ordner nicht geloescht: $tempRoot" }
}
exit $exitCode
