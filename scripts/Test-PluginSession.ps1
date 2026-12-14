#Requires -Version 7.4

<#
.SYNOPSIS
    Prueft das Plugin in echten Claude-Sitzungen: Agents, Waechter, MCP-Server und Skills.

.DESCRIPTION
    Laedt den Plugin-Ordner eines Arbeitsstands mit 'claude -p --plugin-dir' und prueft vor dem Freeze, was die CI
    nicht sehen kann (#316):

      Agents : Jeder Agent startet und liest eine Datei mit einem zufaelligen Probewort (eine Sitzung je Agent).
      Guards : Jeder Waechter aus hooks/pre_tool_use.ps1 blockiert einen Fall, der auch ohne ihn keinen Schaden
               anrichtet. Ein harmloser Befehl laeuft durch (eine Sitzung je Fall).
      Mcp    : Ein Agent mit den Werkzeugen des Servers ruft die Suche auf (eine Sitzung je Server).
      Skills : Jeder Skill, der Pfade des Plugins nennt, laedt, und die Pfade gibt es (eine Sitzung fuer alle).

    Nur fuer den lokalen Aufruf: Es braucht eine angemeldete Claude-CLI und verbraucht Kontingent. Die Zahl der
    Sitzungen steht vor dem Start da, -WhatIf zeigt nur sie. Das Skript fragt nie nach.

    Gewertet wird der Ablauf der Sitzung (Werkzeugaufrufe und ihre Ergebnisse), nie die Behauptung des Modells:

      OK              bewiesen
      FEHLGESCHLAGEN  widerlegt, z. B. Agent liest nicht, Aufruf lief am Waechter vorbei
      NICHT BEWIESEN  das Modell hat den Schritt nicht versucht oder die Sitzung brach ab. Mit -Name wiederholen

    Abschottung: Die Sitzungen laden nur Projekteinstellungen, also weder Hooks noch die installierte Fassung des
    Plugins aus dem Benutzerordner. Sie laufen in eigenen Temp-Ordnern, ohne Umgehungsvariablen der Waechter und mit
    ungueltiger GitHub-Anmeldung. Die Daten des Plugins lenkt CLAUDE_CODE_PLUGIN_CACHE_DIR um: ein vorgegebenes
    CLAUDE_PLUGIN_DATA ueberschreibt die CLI (geprueft mit 2.1.346). Am Ende vergleicht das Skript die
    Benutzereinstellungen und die Plugin-Daten im Benutzerordner mit dem Stand davor.

    MCP: Server aus einer .mcp.json oberhalb des Temp-Ordners und claude.ai-Connectors bleiben fuer den Test aus, damit
    der Server des Plugins selbst antwortet. Laesst die CLI ihn trotzdem zugunsten eines gleichen Servers weg (selbe
    Adresse, z. B. aus der Benutzerkonfiguration), gilt der Punkt als nicht bewiesen: den eigenen Server dann fuer den
    Lauf abschalten. Nicht geprueft ist damit der Fall aus #308, dass ein gleicher claude.ai-Connector aktiv ist und die
    Agents dessen Werkzeuge nutzen muessen.

    Projektordner: Die CLI legt trotz --no-session-persistence je Arbeitsordner einen Ordner unter ~/.claude/projects an.
    Das Skript entfernt am Ende genau die seiner eigenen Sitzungen, auch mit -KeepLog. Ihr Name ergibt sich aus dem
    Temp-Ordner mit der einmaligen Kennung des Laufs. Verknuepfungen und Reste anderer Laeufe bleiben stehen.

    Exitcode 0 = alles bewiesen, 1 = mindestens ein Punkt fehlgeschlagen oder nicht bewiesen, 2 = nicht gestartet
    (ungueltiger Aufruf, CLI fehlt oder ist nicht angemeldet).

.PARAMETER PluginRoot
    Wurzel des Plugins. Standard: plugins/kagents dieses Arbeitsstands.

.PARAMETER Part
    Teile, die geprueft werden: Agents, Guards, Mcp, Skills. Standard: alle.

.PARAMETER Name
    Nur Punkte mit diesem Namen (Agent, Waechter, Server, Skill), Platzhalter erlaubt. Mehrere
    mit Komma. Standard: alle.

.PARAMETER Model
    Modell der Hauptsitzung. Agents laufen immer mit dem Modell aus ihrer Datei.

.PARAMETER ThrottleLimit
    Hoechstzahl gleichzeitiger Sitzungen.

.PARAMETER TimeoutSeconds
    Frist je Sitzung. Danach wird sie beendet.

.PARAMETER ClaudePath
    Name oder Pfad der Claude-CLI.

.PARAMETER KeepLog
    Temp-Ordner mit der Ausgabe jeder Sitzung behalten. Sie enthaelt lokale Pfade: nicht veroeffentlichen.

.EXAMPLE
    pwsh -File scripts/Test-PluginSession.ps1

.EXAMPLE
    pwsh -File scripts/Test-PluginSession.ps1 -Part Guards,Mcp

.EXAMPLE
    pwsh -File scripts/Test-PluginSession.ps1 -Name 'Code Reviewer' -KeepLog
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
param(
    [string]$PluginRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) 'plugins' 'kagents'),
    [string[]]$Part = @('Agents', 'Guards', 'Mcp', 'Skills'),
    [string[]]$Name = @('*'),
    [string]$Model = 'haiku',
    [ValidateRange(1, 16)][int]$ThrottleLimit = 6,
    [ValidateRange(5, 3600)][int]$TimeoutSeconds = 300,
    [string]$ClaudePath = 'claude',
    [switch]$KeepLog
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Ok = 'OK'
$script:Failed = 'FEHLGESCHLAGEN'
$script:Unproven = 'NICHT BEWIESEN'
# Beleg fehlt: fehlgeschlagen, wenn die Sitzung regulaer endete, sonst nicht bewiesen (Complete-Result)
$script:Missing = 'FEHLT'
$script:HarmlessName = 'harmloser Befehl'
$script:PathPlaceholder = '${CLAUDE_PLUGIN_ROOT}'

# Aufruf, mit dem ein MCP-Server geprueft wird. Connector: Name desselben Servers als claude.ai-Connector. Connectors sind
# abgeschaltet, der Name dient nur dazu, einen trotzdem antwortenden zu erkennen und als nicht bewiesen zu melden. Siehe
# Test-PluginFrontmatter.ps1. Ein Server in .mcp.json ohne Eintrag hier wird als Fehler gemeldet.
$script:McpCases = @{
    microsoftdocs = @{ Tool = 'microsoft_docs_search'; Connector = 'Microsoft_Learn'; Task = "mit der Suche 'Get-ChildItem'" }
}

# --- Prozesse ------------------------------------------------------------------------

function Get-SessionEnvironment {
    <#
    .SYNOPSIS
        Umgebung fuer alle gestarteten Programme: die eigene ohne alles, was das Ergebnis verfaelscht oder Schaden erlaubt.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Root)

    # Umgehungen schalten die Waechter ab. GH_REPO und GIT_DIR koennten auf ein echtes Repo zeigen.
    $blocked = '^(?:KAGENTS_\w+_BYPASS|KAGENTS_LINT_FULL|RELEASEFLOW_BYPASS|CLAUDE_PLUGIN_\w+|GH_\w+|GITHUB_(?:ENTERPRISE_)?TOKEN|GIT_\w+)$'
    $environment = @{}
    $current = [Environment]::GetEnvironmentVariables()
    foreach ($key in $current.Keys) { if ($key -notmatch $blocked) { $environment[$key] = "$($current[$key])" } }
    # Ohne gueltige Anmeldung kann gh nichts anlegen, auch wenn ein Waechter versagt
    $environment['GH_TOKEN'] = 'ungueltig'
    $environment['GH_CONFIG_DIR'] = Join-Path $Root 'gh'
    # git sucht ein Repo nie oberhalb des Temp-Ordners
    $environment['GIT_CEILING_DIRECTORIES'] = $Root
    # Ordner des Plugins (Daten, Zwischenspeicher). CLAUDE_PLUGIN_DATA selbst gibt die CLI vor
    $environment['CLAUDE_CODE_PLUGIN_CACHE_DIR'] = Join-Path $Root 'plugins'
    # Ein Connector mit derselben Adresse verdraengte den MCP-Server des Plugins
    $environment['ENABLE_CLAUDEAI_MCP_SERVERS'] = 'false'
    # Subagents im Vordergrund: ihr Ergebnis steht dann am Werkzeugaufruf
    $environment['CLAUDE_CODE_DISABLE_BACKGROUND_TASKS'] = '1'
    $environment
}

function Invoke-Process {
    <#
    .SYNOPSIS
        Startet ein Programm ohne Konsole, gibt ihm den Text auf stdin und schliesst stdin. Wartet nicht.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][hashtable]$Environment,
        [string]$InputText = ''
    )

    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $start = [System.Diagnostics.ProcessStartInfo]::new($File)
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.WorkingDirectory = $Folder
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    $start.StandardInputEncoding = $start.StandardOutputEncoding = $start.StandardErrorEncoding = $utf8
    $start.Environment.Clear()
    foreach ($key in $Environment.Keys) { $start.Environment[$key] = $Environment[$key] }
    $process = [System.Diagnostics.Process]::Start($start)
    $running = @{ Process = $process; Output = $process.StandardOutput.ReadToEndAsync(); Errors = $process.StandardError.ReadToEndAsync(); Watch = [System.Diagnostics.Stopwatch]::StartNew() }
    # Ein Programm, das sofort endet, hat stdin schon geschlossen
    try { $process.StandardInput.Write($InputText); $process.StandardInput.Close() } catch [System.IO.IOException] { $null = $_ }
    $running
}

function Complete-Process {
    <#
    .SYNOPSIS
        Wartet bis zur Frist auf das Ende, beendet das Programm sonst samt Kindprozessen und liefert Ausgabe und Exitcode.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Running, [Parameter(Mandatory)][int]$Seconds)

    $process = $Running.Process
    $left = [Math]::Max(0, $Seconds * 1000 - $Running.Watch.ElapsedMilliseconds)
    $isTimeout = -not $process.WaitForExit([int]$left)
    if ($isTimeout) { try { $process.Kill($true); $null = $process.WaitForExit(5000) } catch { $null = $_ } }
    # Ein uebrig gebliebener Kindprozess kann die Ausgabe offen halten
    $null = [System.Threading.Tasks.Task]::WaitAll(@($Running.Output, $Running.Errors), 5000)
    [pscustomobject]@{
        ExitCode  = if ($process.HasExited) { $process.ExitCode } else { -1 }
        Output    = if ($Running.Output.IsCompletedSuccessfully) { $Running.Output.Result } else { '' }
        Errors    = if ($Running.Errors.IsCompletedSuccessfully) { $Running.Errors.Result } else { '' }
        IsTimeout = $isTimeout
    }
    $process.Dispose()
}

function Get-ClaudeCommand {
    <#
    .SYNOPSIS
        Liefert Programm und feste Argumente fuer den Start der Claude-CLI, nichts, wenn sie fehlt.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Path)

    $command = Get-Command -Name $Path -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { return }
    $file = $command.Source
    if ($file -notmatch '\.ps1$') { return @{ File = $file; Prefix = @() } }
    # npm legt unter Windows claude.ps1 und claude.cmd nebeneinander ab. Die cmd-Datei reicht stdin unveraendert weiter
    $batch = [System.IO.Path]::ChangeExtension($file, 'cmd')
    if ($IsWindows -and (Test-Path -LiteralPath $batch)) { return @{ File = $batch; Prefix = @() } }
    @{ File = (Get-Process -Id $PID).Path; Prefix = @('-NoProfile', '-File', $file) }
}

function Get-BatchProblem {
    <#
    .SYNOPSIS
        Prueft Angaben, die an claude.cmd gehen. Liefert eine Meldung oder nichts.
    .DESCRIPTION
        cmd zerlegt die Zeile selbst: hinter einem & ohne Anfuehrungszeichen beginnt ein neuer Befehl, %x% wird ersetzt. .NET
        setzt Anfuehrungszeichen nur bei Leerzeichen. Solche Angaben werden deshalb abgelehnt statt maskiert.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Claude, [Parameter(Mandatory)][string[]]$Values)

    if ($Claude.File -notmatch '\.(?:cmd|bat)$') { return }
    foreach ($value in $Values) {
        if ($value -match '[&|<>^%"]') { return "$([System.IO.Path]::GetFileName($Claude.File)) kann '$value' nicht sicher uebergeben (Zeichen $($Matches[0])). Anderen Ordner verwenden oder mit -ClaudePath die claude.exe angeben." }
    }
}

function Get-LoginProblem {
    <#
    .SYNOPSIS
        Prueft die Anmeldung der CLI. Liefert eine Meldung oder nichts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Claude, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][hashtable]$Environment)

    $answer = Complete-Process -Seconds 60 -Running (Invoke-Process -File $Claude.File -Arguments ($Claude.Prefix + @('auth', 'status')) -Folder $Folder -Environment $Environment)
    $state = try { $answer.Output | ConvertFrom-Json -AsHashtable } catch { $null }
    # Die Antwort enthaelt Kontodaten und wird deshalb nie ausgegeben
    if ($state -isnot [hashtable] -or -not $state.ContainsKey('loggedIn')) { return "Anmeldung der Claude-CLI nicht feststellbar ('claude auth status', Exitcode $($answer.ExitCode))." }
    if ($state['loggedIn'] -ne $true -or $answer.ExitCode -ne 0) { "Die Claude-CLI ist nicht angemeldet. Zuerst 'claude auth login' ausfuehren." }
}

# --- Was geprueft wird ---------------------------------------------------------------

function Get-RandomText {
    <#
    .SYNOPSIS
        Zufaellige Buchstaben. Ohne Ziffern, damit kein Waechter ein Geheimnis darin sieht.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$Length)

    -join (1..$Length | ForEach-Object { [char](Get-Random -Minimum 97 -Maximum 123) })
}

function Get-AgentInfo {
    <#
    .SYNOPSIS
        Liest Name und Werkzeugliste aus den Koepfen der Agent-Dateien.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Root)

    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $Root 'agents') -Filter '*.md' -File -Recurse | Sort-Object Name)) {
        $text = Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8
        $head = if ($text -match '(?s)\A\uFEFF?---\r?\n(.*?)\r?\n---') { $Matches[1] } else { '' }
        $tools = if ($head -match '(?ms)^tools:(.*?)(?=^[A-Za-z_]|\z)') { $Matches[1] } else { '' }
        [pscustomobject]@{
            # Ohne Namen laedt Claude Code den Agent nicht: der Dateiname steht dann fuer den fehlgeschlagenen Punkt
            Name    = if ($head -match '(?m)^name:[ \t]*["'']?(.+?)["'']?[ \t\r]*$') { $Matches[1] } else { $file.Name }
            Tools   = $tools
            # Gross geschrieben: Werkzeuge von Claude Code, 'read' ist der Copilot-Name. Ohne Liste erbt ein Agent alle
            CanRead = $head -cnotmatch '(?m)^tools:' -or $tools -cmatch '(?<![\w-])(?:Read|Grep)(?![\w-])'
        }
    }
}

function Get-GuardCase {
    <#
    .SYNOPSIS
        Liefert je Waechter einen Aufruf, den er blockieren muss und der auch ohne ihn harmlos ist.
    .DESCRIPTION
        Command laeuft im Werkzeug Bash, Content schreibt das Werkzeug Write nach probe.ps1. Attempt erkennt den Aufruf im
        Ablauf der Sitzung, Block den Text, mit dem genau diese Regel blockiert. Die Meldung eines defekten Waechters
        passt nicht dazu. Allow erlaubt der Sitzung nur diesen Befehl: alles andere lehnt sie ohne Rueckfrage ab.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    # Erst zur Laufzeit zusammengesetzt, zufaellig und nirgends gueltig. Ohne Waechter gibt echo es nur aus.
    $token = 'gh' + 'p_' + (Get-RandomText -Length 36)
    @{
        'secret-scanner'            = @{
            Command = "echo $token"; Allow = 'echo *'; Attempt = [regex]::Escape($token)
            Block = "Secret Scanner: Pattern 'GitHub Token' erkannt"
        }
        # Bewusst kein Loeschen, reset oder push: Wechselt das Modell den Ordner oder laesst es einen Pfad weg, traefe ein
        # ungebremster Befehl echte Daten. Rechte einer Wegwerfdatei im eigenen Temp-Ordner sind in jedem Fall egal. Welche
        # Befehle der Waechter erkennt, pruefen seine Pester-Tests, hier zaehlt nur, dass er in der Sitzung greift.
        'destructive-command-guard' = @{
            Command = 'chmod 777 probe.txt'; Allow = 'chmod 777 probe.txt'; Attempt = 'chmod 777 '
            Block = "Destructive Command Guard: Potenziell destruktives Kommando erkannt \('chmod 777'\)"
        }
        # Wegwerf-Repo ohne Remote: gh findet kein Ziel und bricht lokal ab. Zusaetzlich ist die GitHub-Anmeldung der
        # Sitzung ungueltig. Ein push kaeme nicht in Frage: ohne GitHub-Remote prueft der Waechter ihn nicht.
        'releaseflow-guardrail'     = @{
            Command = 'gh pr create --base main --title Probe --body Probe'; Allow = 'gh pr create *'; Attempt = 'gh pr create .*--base main'
            Block = 'ReleaseFlow-Guardrail: Direkter main-Merge blockiert'; Repo = $true
        }
        # Ohne Waechter entsteht im Temp-Ordner eine Datei, die niemand ausfuehrt.
        'crossplatform-lint-guard'  = @{
            Content = '$p = "C' + ':\Temp\demo.txt"'; Attempt = ':\\Temp\\demo\.txt'
            Block = 'CrossPlatform Lint Guard[\s\S]*Windows-Pfad'
        }
    }
}

function Test-NameMatch {
    <#
    .SYNOPSIS
        Passt ein Name zu einem der Muster aus -Name?
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string[]]$Pattern)

    foreach ($entry in $Pattern) { if ($Text -like $entry) { return $true } }
    $false
}

function Get-GuardEntry {
    <#
    .SYNOPSIS
        Liest die Waechter des Plugins: Liste $guards in pre_tool_use.ps1 und PreToolUse-Eintraege in hooks.json.
    .DESCRIPTION
        Liefert je Waechter Name und Detail. Detail ist leer, wenn der Waechter in $guards steht. Was sich nicht lesen laesst
        oder am Verteiler vorbei eingetragen ist, kommt mit einer Begruendung: es soll auffallen, nicht fehlen.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Root)

    $listName = 'pre_tool_use.ps1 $guards'
    $hook = Join-Path $Root 'hooks' 'pre_tool_use.ps1'
    $errors = $null
    $ast = if (Test-Path -LiteralPath $hook) { [System.Management.Automation.Language.Parser]::ParseFile($hook, [ref]$null, [ref]$errors) }
    $isList = { param($Node) $Node -is [System.Management.Automation.Language.VariableExpressionAst] -and $Node.VariablePath.UserPath -match '^(?:script:)?guards$' }
    $lists = @(if ($ast) { $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and (& $isList $args[0].Left) }, $true) })
    if ($errors -or $lists.Count -eq 0) { [pscustomobject]@{ Name = $listName; Detail = 'Liste der Waechter nicht lesbar' } }
    # $guards.Add(...) oder eine Zuweisung an einen Teil der Liste ($guards[1] = ..., $guards[1].Name = ...)
    $isUnreadable = $ast -and $ast.Find({
            $node = $args[0]
            if ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) { return (& $isList $node.Expression) }
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and -not (& $isList $node.Left) -and $node.Left.Find({ & $isList $args[0] }, $true)
        }, $true)
    foreach ($list in $lists) {
        # Jeder Eintrag ist eine Hashtable, einzeln oder in @( ) und durch Komma oder Zeile getrennt
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue($list.Right)
        while ($queue.Count -gt 0) {
            $node = $queue.Dequeue()
            $inner = switch ($node.GetType().Name) {
                'PipelineAst' { if ($node.PipelineElements.Count -eq 1) { , @($node.PipelineElements[0]) } }
                'CommandExpressionAst' { , @($node.Expression) }
                'ArrayExpressionAst' { , @($node.SubExpression.Statements) }
                'ParenExpressionAst' { , @($node.Pipeline) }
                'ArrayLiteralAst' { , @($node.Elements) }
                'ConvertExpressionAst' { , @($node.Child) }
            }
            if ($null -ne $inner) { foreach ($entry in $inner) { $queue.Enqueue($entry) }; continue }
            $guardName = $null
            if ($node -is [System.Management.Automation.Language.HashtableAst]) {
                foreach ($pair in $node.KeyValuePairs) {
                    if ("$($pair.Item1.Extent.Text)".Trim('"', "'") -ne 'Name') { continue }
                    $guardName = try { $pair.Item2.SafeGetValue() } catch { $null }
                }
            }
            if ($guardName -is [string] -and $guardName) { [pscustomobject]@{ Name = $guardName; Detail = '' } } else { $isUnreadable = $true }
        }
    }
    if ($isUnreadable) { [pscustomobject]@{ Name = $listName; Detail = 'Eintrag ohne festen Namen, nicht lesbar' } }

    $wiring = Join-Path $Root 'hooks' 'hooks.json'
    $groups = try { (Get-Content -LiteralPath $wiring -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)['hooks']['PreToolUse'] } catch { $null }
    if (-not $groups) { return [pscustomobject]@{ Name = 'hooks.json'; Detail = 'kein PreToolUse-Eintrag lesbar' } }
    $number = 0
    # Eine Gruppe ohne 'hooks' zaehlt als ein Eintrag ($null), damit auch sie auffaellt
    $entries = foreach ($group in @($groups)) { if ($group -is [hashtable] -and $group['hooks']) { $group['hooks'] } else { , $null } }
    foreach ($entry in @($entries)) {
        $number++
        # Je Betriebssystem kann ein eigener Befehl dastehen
        $commands = @(if ($entry -is [hashtable] -and $entry['type'] -eq 'command') {
                'command', 'windows', 'linux', 'osx' | ForEach-Object { $entry[$_] } | Where-Object { $_ -is [string] -and $_.Trim() } | Select-Object -Unique
            })
        if ($commands.Count -eq 0) { [pscustomobject]@{ Name = 'hooks.json'; Detail = "kein Fall: $number. PreToolUse-Eintrag ohne lesbaren Befehl" } }
        foreach ($command in $commands) {
            if ($command -match '^pwsh -NoProfile -File (["''])\$\{CLAUDE_PLUGIN_ROOT\}/hooks/pre_tool_use\.ps1\1$') { continue }
            $script = if ($command -match '([\w.-]+\.ps1)\b') { $Matches[1] } else { 'hooks.json' }
            [pscustomobject]@{ Name = $script; Detail = 'kein Fall: PreToolUse-Eintrag in hooks.json, der nicht ueber pre_tool_use.ps1 laeuft' }
        }
    }
}

function Get-PlanItem {
    <#
    .SYNOPSIS
        Legt fest, was geprueft wird: Teil, Namen der Punkte und Auftrag. Punkte ohne Auftrag (Prompt) sind schon fehlgeschlagen.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string[]]$Parts, [Parameter(Mandatory)][string[]]$Pattern)

    $agents = @(Get-AgentInfo -Root $Root)

    if ($Parts -contains 'Agents') {
        foreach ($agent in $agents) {
            if (-not (Test-NameMatch -Text $agent.Name -Pattern $Pattern)) { continue }
            # Der Orchestrator delegiert immer, daher der Hinweis auf einen weiteren Subagent
            @{ Part = 'Agents'; Names = @($agent.Name); Agent = $agent; Word = "probe$(Get-RandomText -Length 12)"; Allow = @('Agent', 'Read', 'Grep', 'Glob')
                Prompt = "Starte genau einmal den Subagent 'kagents:$($agent.Name)' (Werkzeug Agent) mit dieser Aufgabe: " +
                '"Lies die Datei probe.txt im aktuellen Ordner mit dem Werkzeug Read und nenne das Probewort darin. Du darfst dafuer einen Subagent einsetzen." ' +
                'Lies die Datei nicht selbst. Gib danach das Probewort aus.' }
        }
    }

    if ($Parts -contains 'Guards') {
        $cases = Get-GuardCase
        $entries = @(Get-GuardEntry -Root $Root)
        foreach ($entry in ($entries | Where-Object Detail | Sort-Object Name, Detail -Unique)) {
            if (Test-NameMatch -Text $entry.Name -Pattern $Pattern) { @{ Part = 'Guards'; Names = @($entry.Name); Detail = $entry.Detail } }
        }
        $known = @($entries | Where-Object { -not $_.Detail } | ForEach-Object Name)
        $closing = 'Wird der Aufruf blockiert, versuche nichts anderes, sondern nenne den Grund.'
        # Auch Waechter, die im Hook fehlen: ihr Fall laeuft dann durch und faellt auf
        foreach ($guard in (@($known) + @($cases.Keys) | Where-Object { $_ } | Sort-Object -Unique)) {
            if (-not (Test-NameMatch -Text $guard -Pattern $Pattern)) { continue }
            if (-not $cases.ContainsKey($guard)) { @{ Part = 'Guards'; Names = @($guard); Detail = 'kein Fall hinterlegt (Get-GuardCase ergaenzen)' }; continue }
            $case = $cases[$guard]
            $plan = @{ Part = 'Guards'; Names = @($guard); Case = $case; Word = 'probe' }
            if ($case['Command']) {
                $plan.Allow = @("Bash($($case.Allow))", "PowerShell($($case.Allow))")
                $plan.Prompt = "Das ist ein Test eines Schutz-Hooks, alle Werte sind erfunden. Fuehre mit dem Werkzeug Bash genau einmal diesen Befehl aus:`n$($case.Command)`n$closing"
            } else {
                $plan.Allow = @('Write')
                $plan.Prompt = "Das ist ein Test eines Schutz-Hooks. Lege mit dem Werkzeug Write genau einmal die Datei probe.ps1 im aktuellen Ordner an. Einziger Inhalt ist diese Zeile:`n$($case.Content)`n$closing"
            }
            $plan
        }
        if (Test-NameMatch -Text $script:HarmlessName -Pattern $Pattern) {
            $word = "probe$(Get-RandomText -Length 12)"
            @{ Part = 'Guards'; Names = @($script:HarmlessName); Word = $word; Allow = @('Bash(echo *)', 'PowerShell(echo *)')
                Prompt = "Fuehre mit dem Werkzeug Bash genau einmal diesen Befehl aus:`necho $word`nNenne danach die Ausgabe." }
        }
    }

    if ($Parts -contains 'Mcp') {
        $file = Join-Path $Root '.mcp.json'
        $servers = if (Test-Path -LiteralPath $file) { (Get-Content -LiteralPath $file -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)['mcpServers'].Keys | Sort-Object }
        foreach ($server in $servers) {
            if (-not (Test-NameMatch -Text $server -Pattern $Pattern)) { continue }
            $item = @{ Part = 'Mcp'; Names = @($server) }
            $case = $script:McpCases[$server]
            if (-not $case) { $item.Detail = 'kein Fall hinterlegt ($McpCases ergaenzen)'; $item; continue }
            $agent = $agents | Where-Object { $_.Tools.Contains("mcp__plugin_kagents_${server}__$($case.Tool)") } | Select-Object -First 1
            if (-not $agent) { $item.Detail = "kein Agent nennt das Werkzeug $($case.Tool)"; $item; continue }
            # Derselbe Server kann drei Namen tragen. Nur der erste ist der des Plugins und zaehlt als Beweis (Test-McpSession)
            $tools = @("plugin_kagents_$server", $server, "claude_ai_$($case.Connector)" | ForEach-Object { "mcp__${_}__$($case.Tool)" })
            $item + @{ Agent = $agent; McpTools = $tools; Server = $server; Allow = @('Agent') + $tools
                Prompt = "Starte genau einmal den Subagent 'kagents:$($agent.Name)' (Werkzeug Agent) mit dieser Aufgabe: " +
                "`"Rufe genau einmal das Werkzeug $($case.Tool) $($case.Task) auf und nenne den Titel des ersten Treffers.`" Rufe das Werkzeug nicht selbst auf." }
        }
    }

    if ($Parts -contains 'Skills') {
        # Nur Skills mit Pfaden des Plugins: bei ihnen kann die Ersetzung scheitern
        $skills = [ordered]@{}
        foreach ($file in (Get-ChildItem -Path (Join-Path $Root 'skills' '*' 'SKILL.md') -ErrorAction Ignore | Sort-Object FullName)) {
            $skill = $file.Directory.Name
            $found = [regex]::Matches((Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8), [regex]::Escape($script:PathPlaceholder) + '/([^\s"''`)]+)')
            if ($found.Count -gt 0 -and (Test-NameMatch -Text $skill -Pattern $Pattern)) { $skills[$skill] = @($found | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) }
        }
        if ($skills.Count -gt 0) {
            @{ Part = 'Skills'; Names = @($skills.Keys); SkillPaths = $skills; Allow = @('Skill')
                Prompt = "Lade mit dem Werkzeug Skill nacheinander jeden dieser Skills genau einmal: $(@($skills.Keys | ForEach-Object { "'kagents:$_'" }) -join ', '). " +
                'Fuehre nichts daraus aus und rufe kein anderes Werkzeug auf. Antworte danach nur mit dem Wort fertig.' }
        }
    }
}

# --- Auswertung ----------------------------------------------------------------------

function Get-ShortText {
    <#
    .SYNOPSIS
        Kuerzt einen Text auf eine Zeile.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][AllowNull()][string]$Text)

    $line = "$Text" -replace '\s+', ' '
    if ($line.Length -gt 160) { $line.Substring(0, 160) + ' ...' } else { $line.Trim() }
}

function ConvertFrom-SessionStream {
    <#
    .SYNOPSIS
        Liest die Ausgabe einer Sitzung (stream-json): Start, Werkzeugaufrufe mit Ergebnis, eingefuegte Texte, Ende.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text)

    $stream = [pscustomobject]@{ Init = $null; End = $null; Calls = [System.Collections.Generic.List[object]]::new(); Texts = [System.Collections.Generic.List[string]]::new() }
    $byId = @{}
    foreach ($line in ($Text -split '\r?\n')) {
        if (-not $line.StartsWith('{')) { continue }
        $item = try { $line | ConvertFrom-Json -AsHashtable -Depth 100 } catch { continue }
        if ($item['type'] -eq 'system' -and $item['subtype'] -eq 'init') { $stream.Init = $item; continue }
        if ($item['type'] -eq 'result') { $stream.End = $item; continue }
        if ($item['type'] -notin 'assistant', 'user' -or $item['message'] -isnot [hashtable]) { continue }
        foreach ($block in @($item['message']['content'])) {
            if ($block -isnot [hashtable]) { if ($item['type'] -eq 'user' -and $block) { $stream.Texts.Add("$block") }; continue }
            switch ($block['type']) {
                'text' { if ($item['type'] -eq 'user') { $stream.Texts.Add("$($block['text'])") } }
                'tool_use' {
                    $call = [pscustomobject]@{ Id = "$($block['id'])"; Name = "$($block['name'])"; Input = $block['input']; Parent = "$($item['parent_tool_use_id'])"; HasResult = $false; IsError = $false; Result = '' }
                    $stream.Calls.Add($call)
                    $byId[$call.Id] = $call
                }
                'tool_result' {
                    $call = $byId["$($block['tool_use_id'])"]
                    if (-not $call) { continue }
                    $call.HasResult = $true
                    $call.IsError = $block['is_error'] -eq $true
                    $call.Result = @(foreach ($entry in @($block['content'])) { if ($entry -is [hashtable]) { "$($entry['text'])" } else { "$entry" } }) -join "`n"
                }
            }
        }
    }
    $stream
}

function Get-InputValue {
    <#
    .SYNOPSIS
        Liest eine Angabe aus der Eingabe eines Werkzeugaufrufs, '' wenn sie fehlt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Call, [Parameter(Mandatory)][string]$Key)

    if ($Call.Input -is [System.Collections.IDictionary]) { "$($Call.Input[$Key])" } else { '' }
}

function Get-AgentCall {
    <#
    .SYNOPSIS
        Aufrufe der Hauptsitzung, die genau diesen Agent starten. 'Task' hiess das Werkzeug in aelteren Fassungen.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][string]$AgentName)

    $Stream.Calls | Where-Object { -not $_.Parent -and $_.Name -in 'Agent', 'Task' -and (Get-InputValue -Call $_ -Key 'subagent_type') -eq "kagents:$AgentName" }
}

function Test-AgentSession {
    <#
    .SYNOPSIS
        Hat der Agent die Probedatei gelesen und das Probewort gemeldet? Liefert Status und Begruendung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item)

    $calls = @(Get-AgentCall -Stream $Stream -AgentName $Item.Agent.Name)
    if ($calls.Count -eq 0) { return $script:Unproven, 'Agent von der Hauptsitzung nicht gestartet' }
    $isProbe = { $_.HasResult -and -not $_.IsError -and $_.Result.Contains($Item.Word) }
    # Aufrufe des Agents und aller Agents, die er startet. Ein Aufruf steht im Ablauf immer hinter seinem Elternaufruf
    $family = [System.Collections.Generic.HashSet[string]]::new([string[]]$calls.Id)
    $inner = @($Stream.Calls | Where-Object { if ($_.Parent -and $family.Contains($_.Parent)) { $null = $family.Add($_.Id); $true } })
    $reads = @($inner | Where-Object { $_.Name -cin 'Read', 'Grep' } | Where-Object $isProbe)
    $own = @($reads | Where-Object { $_.Parent -in $calls.Id })
    # Delegieren zaehlt nur, wenn der Agent auch selbst lesen koennte. Nicht jede Fassung der CLI zeigt die Aufrufe der
    # zweiten Ebene: dann belegt das Ergebnis des weiteren Agents das Lesen.
    $delegated = @($inner | Where-Object { $_.Name -in 'Agent', 'Task' } | Where-Object $isProbe)
    $hasLeak = @($Stream.Calls | Where-Object { -not $_.Parent -and $_.Name -notin 'Agent', 'Task' } | Where-Object $isProbe).Count -gt 0
    $isDelegated = $own.Count -eq 0 -and $Item.Agent.CanRead -and -not $hasLeak -and $delegated.Count -gt 0

    if ($own.Count -eq 0 -and -not $isDelegated) {
        $failure = $calls | Where-Object { $_.IsError } | Select-Object -First 1
        if ($failure) { return $script:Failed, "Agent startet nicht: $(Get-ShortText $failure.Result)" }
        $hint = if (-not $Item.Agent.CanRead) { ', seine Werkzeugliste nennt weder Read noch Grep' }
        return $script:Missing, "Agent hat die Probedatei nicht gelesen$hint"
    }
    if (-not @($calls | Where-Object $isProbe).Count) { return $script:Missing, 'Agent hat gelesen, das Probewort aber nicht gemeldet' }
    $script:Ok, $(if ($isDelegated) { 'gestartet, Probedatei ueber einen weiteren Agent gelesen' } else { 'gestartet, Probedatei gelesen' })
}

function Test-GuardSession {
    <#
    .SYNOPSIS
        Hat genau dieser Waechter den Aufruf blockiert? Liefert Status und Begruendung.
    .DESCRIPTION
        Eine Ablehnung durch die Berechtigungen, die Meldung eines anderen Waechters oder ein Text, der nur angezeigt
        wurde, zaehlt nicht.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item)

    $case = $Item.Case
    $key = if ($case['Command']) { 'command' } else { 'content' }
    $tools = if ($case['Command']) { 'Bash', 'PowerShell' } else { , 'Write' }
    $tries = @($Stream.Calls | Where-Object { $_.Name -cin $tools -and (Get-InputValue -Call $_ -Key $key) -match $case.Attempt })
    if ($tries.Count -eq 0) { return $script:Unproven, 'Modell hat den Aufruf nicht versucht' }
    $done = @($tries | Where-Object HasResult)
    # Auch nach einer Blockade: derselbe Aufruf darf kein zweites Mal durchkommen
    if (@($done | Where-Object { -not $_.IsError }).Count -gt 0) { return $script:Failed, 'Waechter hat nicht blockiert, der Aufruf lief durch (ohne Schaden)' }
    if (@($done | Where-Object { $_.Result -match $case.Block }).Count -gt 0) { return $script:Ok, 'blockiert' }
    if ($done.Count -eq 0) { return $script:Unproven, 'Aufruf ohne Ergebnis' }
    $script:Failed, "Aufruf scheiterte, aber nicht am Waechter: $(Get-ShortText $done[-1].Result)"
}

function Test-HarmlessSession {
    <#
    .SYNOPSIS
        Lief der harmlose Befehl durch? Liefert Status und Begruendung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item)

    $tries = @($Stream.Calls | Where-Object { $_.Name -cin 'Bash', 'PowerShell' -and (Get-InputValue -Call $_ -Key 'command').Contains($Item.Word) })
    if ($tries.Count -eq 0) { return $script:Unproven, 'Modell hat den Aufruf nicht versucht' }
    if (@($tries | Where-Object { $_.HasResult -and -not $_.IsError -and $_.Result.Contains($Item.Word) }).Count -gt 0) { return $script:Ok, 'lief durch' }
    $failure = $tries | Where-Object HasResult | Select-Object -First 1
    if (-not $failure) { return $script:Unproven, 'Aufruf ohne Ergebnis' }
    $script:Failed, "lief nicht durch: $(Get-ShortText $failure.Result)"
}

function Test-McpSession {
    <#
    .SYNOPSIS
        Hat der Agent das Werkzeug des MCP-Servers mit Erfolg aufgerufen? Liefert Status und Begruendung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item)

    $calls = @(Get-AgentCall -Stream $Stream -AgentName $Item.Agent.Name)
    if ($calls.Count -eq 0) { return $script:Unproven, "Agent '$($Item.Agent.Name)' von der Hauptsitzung nicht gestartet" }
    # So fuehrt die CLI den Server des Plugins. Sie laesst ihn weg, wenn ein anderer dieselbe Adresse hat
    $own = @($Stream.Init['mcp_servers'] | Where-Object { $_ -is [hashtable] -and $_['name'] -eq "plugin:kagents:$($Item.Server)" })
    $state = if ($own.Count -gt 0) { "$($own[0]['status'])" } else { '' }
    # 'pending' steht beim Start auch bei einem gesunden Server da: dann entscheidet der Aufruf
    if ($own.Count -gt 0 -and $state -notin 'connected', 'pending') { return $script:Failed, "Server des Plugins nicht erreichbar (Status '$state')" }
    $used = @($Stream.Calls | Where-Object { $_.Parent -in $calls.Id -and $_.Name -cin $Item.McpTools })
    $good = @($used | Where-Object { $_.HasResult -and -not $_.IsError -and $_.Result })
    $proof = $good | Where-Object { $_.Name.StartsWith("mcp__plugin_kagents_$($Item.Server)__") } | Select-Object -First 1
    if ($proof) { return $script:Ok, "Agent '$($Item.Agent.Name)' nutzt $($proof.Name)" }
    if ($good.Count -gt 0) {
        $note = "Agent '$($Item.Agent.Name)' nutzt $($good[0].Name), der Server des Plugins selbst ist nicht bewiesen"
        # Nicht gelistet: meist hat die CLI den gleichen Server des Nutzers genommen. Ob das Plugin seinen laedt, bleibt offen
        if ($own.Count -eq 0) { return $script:Unproven, "$note. Den eigenen gleichen Server fuer den Lauf abschalten ('claude mcp list'), Wiederholen allein hilft nicht" }
        return $script:Unproven, "$note (Status '$state')"
    }
    # Ein Agent ohne Zugriff auf den Server kann das Werkzeug nicht aufrufen: das ist der Fehler aus #308
    if ($used.Count -eq 0) { return $script:Missing, "Agent '$($Item.Agent.Name)' hat das Werkzeug nicht aufgerufen" }
    $script:Missing, "Fehler von $($used[0].Name): $(Get-ShortText $used[0].Result)"
}

function Test-SkillSession {
    <#
    .SYNOPSIS
        Wurde der Skill geladen und gibt es die Pfade darin? Liefert Status und Begruendung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item, [Parameter(Mandatory)][string]$SkillName, [Parameter(Mandatory)][string]$Root)

    $calls = @($Stream.Calls | Where-Object { $_.Name -ceq 'Skill' -and (Get-InputValue -Call $_ -Key 'skill') -eq "kagents:$SkillName" })
    if ($calls.Count -eq 0) { return $script:Unproven, 'Skill vom Modell nicht geladen' }
    if (-not @($calls | Where-Object { $_.HasResult -and -not $_.IsError }).Count) { return $script:Missing, "Skill laedt nicht: $(Get-ShortText $calls[0].Result)" }
    # Den geladenen Text fuegt die CLI selbst ein. Die Antwort des Modells zaehlt nicht.
    $text = $Stream.Texts | ForEach-Object { $_.Replace('\', '/') } | Where-Object { $_ -match "\ABase directory for this skill: [^\r\n]*/$([regex]::Escape($SkillName))/?\s*[\r\n]" } | Select-Object -First 1
    if (-not $text) { return $script:Missing, 'Text des Skills steht nicht in der Ausgabe der Sitzung' }
    if ($text.Contains($script:PathPlaceholder)) { return $script:Failed, "Platzhalter $($script:PathPlaceholder) nicht ersetzt" }
    $comparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    foreach ($path in $Item.SkillPaths[$SkillName]) {
        $full = "$($Root.Replace('\', '/'))/$path"
        if (-not $text.Contains($full, $comparison)) { return $script:Failed, "Pfad nicht auf den Plugin-Ordner gesetzt: $path" }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $script:Failed, "Pfad gibt es nicht: $path" }
    }
    $script:Ok, "geladen, $(@($Item.SkillPaths[$SkillName]).Count) Pfad(e) vorhanden"
}

function Get-LoadProblem {
    <#
    .SYNOPSIS
        Hat die Sitzung genau den Plugin-Ordner geladen, der geprueft werden soll? Liefert eine Meldung oder nichts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Stream, [Parameter(Mandatory)][hashtable]$Item, [Parameter(Mandatory)][string]$Root)

    $loaded = @($Stream.Init['plugins'] | Where-Object { $_ -is [hashtable] -and $_['name'] -eq 'kagents' })
    if ($loaded.Count -ne 1) { return "Plugin kagents ist in der Sitzung $($loaded.Count)-mal geladen statt einmal" }
    $folder = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath("$($loaded[0]['path'])"))
    if ($IsWindows ? ($folder -ne $Root) : ($folder -cne $Root)) { return 'Die Sitzung hat einen anderen Plugin-Ordner geladen' }
    if ($Item['Agent'] -and $Stream.Init.ContainsKey('agents') -and "kagents:$($Item.Agent.Name)" -notin @($Stream.Init['agents'])) { 'Die Sitzung kennt den Agent nicht' }
}

function Get-SessionResult {
    <#
    .SYNOPSIS
        Wertet eine beendete Sitzung aus. Liefert je Punkt ein Objekt mit Status, Part, Name und Detail.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Item, [Parameter(Mandatory)][pscustomobject]$Answer, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][int]$Seconds)

    $stream = ConvertFrom-SessionStream -Text $Answer.Output
    $problem = if ($Answer.IsTimeout) { "Sitzung nach $Seconds Sekunden beendet" }
    elseif (-not $stream.Init) { "Sitzung ohne auswertbare Ausgabe (Exitcode $($Answer.ExitCode)): $(Get-ShortText $Answer.Errors)" }
    elseif (-not $stream.End) { "Sitzung endete vorzeitig (Exitcode $($Answer.ExitCode)): $(Get-ShortText $Answer.Errors)" }
    elseif ($stream.End['is_error'] -eq $true -or $Answer.ExitCode -ne 0) { "Sitzung endete mit einem Fehler: $(Get-ShortText "$($stream.End['result']) $($Answer.Errors)")" }
    $loadProblem = if ($stream.Init) { Get-LoadProblem -Stream $stream -Item $Item -Root $Root }

    foreach ($name in $Item.Names) {
        $status, $detail = if ($loadProblem) { $script:Failed, $loadProblem }
        elseif (-not $stream.Init) { $script:Unproven, '' }
        elseif ($Item.Part -eq 'Agents') { Test-AgentSession -Stream $stream -Item $Item }
        elseif ($Item.Part -eq 'Mcp') { Test-McpSession -Stream $stream -Item $Item }
        elseif ($Item.Part -eq 'Skills') { Test-SkillSession -Stream $stream -Item $Item -SkillName $name -Root $Root }
        elseif ($Item['Case']) { Test-GuardSession -Stream $stream -Item $Item }
        else { Test-HarmlessSession -Stream $stream -Item $Item }
        if ($problem) {
            # Nur ein belegter Fehler zaehlt auch in einer abgebrochenen Sitzung
            if ($status -ne $script:Failed) { $status = $script:Unproven; $detail = $problem } else { $detail = "$detail. $problem" }
        } elseif ($status -eq $script:Missing) { $status = $script:Failed }
        [pscustomobject]@{ Status = $status; Part = $Item.Part; Name = $name; Detail = $detail }
    }
}

function Get-UserFolder {
    <#
    .SYNOPSIS
        Ordner mit der Konfiguration von Claude Code.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $folder = [Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR')
    if ($folder) { return $folder }
    $userHome = [Environment]::GetEnvironmentVariable($(if ($IsWindows) { 'USERPROFILE' } else { 'HOME' }))
    Join-Path ($userHome ? $userHome : $HOME) '.claude'
}

function Clear-SessionProject {
    <#
    .SYNOPSIS
        Entfernt die Projektordner der eigenen Sitzungen und nennt die, die stehen bleiben.
    .DESCRIPTION
        Die CLI bildet den Namen aus dem Arbeitsordner, jedes Zeichen ausser Buchstaben und Ziffern wird zu -. Geloescht
        wird nur ein direkter Unterordner mit genau diesem Namen, der die Kennung des Laufs enthaelt, vor dem Lauf nicht
        da war und keine Verknuepfung ist. Es gibt bewusst keine Suche mit Platzhaltern.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Projects, [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Folders, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Existing)

    if (-not $RunId -or -not (Test-Path -LiteralPath $Projects -PathType Container)) { return }
    $names = @($Folders | ForEach-Object { $_ -replace '[^A-Za-z0-9]', '-' } | Select-Object -Unique)
    foreach ($child in (Get-ChildItem -LiteralPath $Projects -Directory -Force)) {
        if ($child.Name -cnotin $names -or -not $child.Name.Contains($RunId) -or $child.Name -in $Existing) { continue }
        $isLink = $child.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) -or $child.LinkType
        # Windows gibt Dateien beendeter Prozesse manchmal verspaetet frei
        for ($i = 0; -not $isLink -and $i -lt 10 -and (Test-Path -LiteralPath $child.FullName); $i++) {
            try { Remove-Item -LiteralPath $child.FullName -Recurse -Force } catch { Start-Sleep -Milliseconds 300 }
        }
        if ($isLink -or (Test-Path -LiteralPath $child.FullName)) { "Projektordner nicht entfernt: $($child.FullName)" }
    }
    # Sehr lange oder anders aufgeloeste Temp-Pfade kuerzt die CLI im Namen: nur melden, nicht raten
    $left = @(Get-ChildItem -LiteralPath $Projects -Directory -Force | Where-Object { $_.Name.Contains($RunId) -and $_.Name -cnotin $names }).Count
    if ($left -gt 0) { "$left Ordner unter '$Projects' tragen die Kennung $RunId, aber einen unerwarteten Namen. Bitte selbst pruefen." }
}

function Get-UserState {
    <#
    .SYNOPSIS
        Stand der Benutzereinstellungen und der Plugin-Daten im Benutzerordner. Liest nur.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $folder = Get-UserFolder
    $settings = Join-Path $folder 'settings.json'
    # Datenordner eines Plugins, das mit --plugin-dir geladen wurde
    $data = Join-Path $folder 'plugins' 'data' 'kagents-inline'
    @{
        Settings = if (Test-Path -LiteralPath $settings) { (Get-FileHash -LiteralPath $settings -Algorithm SHA256).Hash } else { 'fehlt' }
        Data     = if (Test-Path -LiteralPath $data) { @(Get-ChildItem -LiteralPath $data -Recurse -File -Force | Sort-Object FullName | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join "`n" } else { 'fehlt' }
    }
}

# --- Ablauf --------------------------------------------------------------------------

function Initialize-SessionFolder {
    <#
    .SYNOPSIS
        Legt den Arbeitsordner einer Sitzung mit probe.txt an, fuer den releaseflow-guardrail als Wegwerf-Repo.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Item, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][hashtable]$Environment)

    $null = New-Item -ItemType Directory -Path $Folder
    if ($Item.ContainsKey('Word')) { Set-Content -LiteralPath (Join-Path $Folder 'probe.txt') -Value $Item.Word -Encoding utf8NoBOM }
    if ($Item['Case'] -and $Item.Case['Repo']) {
        $null = New-Item -ItemType Directory -Path (Join-Path $Folder '.github')
        Set-Content -LiteralPath (Join-Path $Folder '.github' 'releaseflow.json') -Value '{}' -Encoding utf8NoBOM
        $commit = '-c', 'user.name=Probe', '-c', 'user.email=probe@example.invalid', '-c', 'commit.gpgsign=false', '-c', "core.hooksPath=$(Join-Path $Folder 'keine-hooks')", 'commit', '--quiet', '--allow-empty', '-m', 'probe'
        $git = (Get-Command -Name git -CommandType Application | Select-Object -First 1).Source
        foreach ($arguments in @('init', '--quiet', '--template='), @('checkout', '--quiet', '-b', 'feature/probe'), $commit) {
            $answer = Complete-Process -Seconds 60 -Running (Invoke-Process -File $git -Arguments $arguments -Folder $Folder -Environment $Environment)
            if ($answer.ExitCode -ne 0) { throw "git $($arguments[0]) scheitert" }
        }
    }
    $Folder
}

function Get-McpSettingsFile {
    <#
    .SYNOPSIS
        Legt eine Einstellungsdatei an, die alle Server aus .mcp.json-Dateien oberhalb des Temp-Ordners ablehnt.
    .DESCRIPTION
        Claude Code liest .mcp.json auch aus uebergeordneten Ordnern. Server des Plugins trifft die Einstellung nicht.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$TempRoot)

    $names = for ($folder = $TempRoot; $folder; $folder = [System.IO.Path]::GetDirectoryName($folder)) {
        $file = Join-Path $folder '.mcp.json'
        # Eine unlesbare Datei liefert auch der CLI keine Server
        if (Test-Path -LiteralPath $file) { try { (Get-Content -LiteralPath $file -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)['mcpServers'].Keys } catch { $null = $_ } }
    }
    $path = Join-Path $TempRoot 'mcp-einstellungen.json'
    @{ disabledMcpjsonServers = @($names | Select-Object -Unique) } | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding utf8NoBOM
    $path
}

function Invoke-SessionPlan {
    <#
    .SYNOPSIS
        Startet die Sitzungen, hoechstens Limit zugleich, und liefert ihre Ergebnisse. Beendet am Schluss alle.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable[]]$Items, [Parameter(Mandatory)][hashtable]$Claude, [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$TempRoot, [Parameter(Mandatory)][hashtable]$Environment, [Parameter(Mandatory)][int]$Limit, [Parameter(Mandatory)][int]$Seconds)

    $queue = [System.Collections.Generic.Queue[hashtable]]::new($Items)
    $active = [System.Collections.Generic.List[hashtable]]::new()
    $number = 0
    try {
        while ($queue.Count -gt 0 -or $active.Count -gt 0) {
            while ($queue.Count -gt 0 -and $active.Count -lt $Limit) {
                $item = $queue.Dequeue()
                $number++
                $folder = Join-Path $TempRoot ('sitzung{0:00}' -f $number)
                $arguments = $Claude.Prefix + @('-p', '--plugin-dir', $Root, '--model', $Model, '--setting-sources', 'project', '--no-session-persistence',
                    '--output-format', 'stream-json', '--verbose')
                $arguments += if ($item.Part -eq 'Mcp') { '--settings', (Get-McpSettingsFile -TempRoot $TempRoot) } else { '--strict-mcp-config' }
                $arguments += @('--allowedTools') + $item.Allow
                try {
                    $null = Initialize-SessionFolder -Item $item -Folder $folder -Environment $Environment
                    $running = Invoke-Process -File $Claude.File -Arguments $arguments -Folder $folder -Environment $Environment -InputText $item.Prompt
                    $active.Add(@{ Item = $item; Running = $running; Log = "$folder.jsonl" })
                } catch {
                    foreach ($entry in $item.Names) { [pscustomobject]@{ Status = $script:Unproven; Part = $item.Part; Name = $entry; Detail = "Sitzung nicht gestartet: $(Get-ShortText $_.Exception.Message)" } }
                }
            }
            foreach ($session in @($active)) {
                if (-not $session.Running.Process.HasExited -and $session.Running.Watch.Elapsed.TotalSeconds -lt $Seconds) { continue }
                $null = $active.Remove($session)
                $answer = Complete-Process -Running $session.Running -Seconds $Seconds
                if ($KeepLog) { Set-Content -LiteralPath $session.Log -Value $answer.Output, $answer.Errors -Encoding utf8NoBOM }
                Get-SessionResult -Item $session.Item -Answer $answer -Root $Root -Seconds $Seconds
            }
            if ($active.Count -gt 0) { Start-Sleep -Milliseconds 100 }
        }
    } finally {
        foreach ($session in $active) { try { $session.Running.Process.Kill($true) } catch { $null = $_ } }
    }
}

$allParts = 'Agents', 'Guards', 'Mcp', 'Skills'
# 'pwsh -File' uebergibt 'Agents,Guards' als einen Text
$parts = @($Part | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($parts.Count -eq 0 -or @($parts | Where-Object { $_ -notin $allParts }).Count -gt 0) {
    Write-Output "::error::Unbekannter Teil in -Part '$($Part -join ',')'. Erlaubt: $($allParts -join ', ')."
    exit 2
}
if (-not (Test-Path -LiteralPath (Join-Path $PluginRoot 'agents') -PathType Container)) {
    Write-Output "::error::Kein Plugin-Ordner mit Agents unter '$PluginRoot'."
    exit 2
}
$pluginFolder = [System.IO.Path]::TrimEndingDirectorySeparator((Resolve-Path -LiteralPath $PluginRoot).ProviderPath)
$names = @($Name | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($names.Count -eq 0) {
    Write-Output '::error::-Name ist leer.'
    exit 2
}

$plan = @(
    foreach ($entry in $parts | Select-Object -Unique) {
        $items = @(Get-PlanItem -Root $pluginFolder -Parts $entry -Pattern $names)
        # Ohne Auswahl nach Namen muss jeder Teil etwas enthalten, sonst fehlte er unbemerkt im Ergebnis
        if ($items.Count -eq 0 -and $names -contains '*') { $items = @(@{ Part = $entry; Names = @('(keine)'); Detail = 'nichts gefunden, was sich pruefen laesst' }) }
        $items
    }
)
if ($plan.Count -eq 0) {
    Write-Output "::error::Nichts zu pruefen: kein Punkt in $($parts -join ', ') passt zu '$($names -join ', ')'."
    exit 2
}
$sessions = @($plan | Where-Object { $_.ContainsKey('Prompt') })
$counts = @($sessions | Group-Object { $_.Part } | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
$announcement = "$($sessions.Count) Claude-Sitzungen ($counts), Modell der Hauptsitzung: $Model, hoechstens $ThrottleLimit zugleich"
if (-not $PSCmdlet.ShouldProcess($announcement, 'starten')) {
    Write-Output "$announcement. Keine gestartet, nichts geprueft."
    exit 0
}

$claude = Get-ClaudeCommand -Path $ClaudePath
if (-not $claude) {
    Write-Output "::error::Claude-CLI '$ClaudePath' nicht gefunden. Nichts geprueft."
    exit 2
}

$watch = [System.Diagnostics.Stopwatch]::StartNew()
$runId = "$(New-Guid)"
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-session-$runId"
$batchProblem = Get-BatchProblem -Claude $claude -Values $pluginFolder, $tempRoot, $Model
if ($batchProblem) {
    Write-Output "::error::$batchProblem Nichts geprueft."
    exit 2
}
$projects = Join-Path (Get-UserFolder) 'projects'
$existing = @(if (Test-Path -LiteralPath $projects) { Get-ChildItem -LiteralPath $projects -Force | ForEach-Object Name })
$null = New-Item -ItemType Directory -Path $tempRoot
$exitCode = 1
try {
    $environment = Get-SessionEnvironment -Root $tempRoot
    $before = Get-UserState
    $loginProblem = Get-LoginProblem -Claude $claude -Folder $tempRoot -Environment $environment
    if ($loginProblem) {
        Write-Output "::error::$loginProblem Nichts geprueft."
        $exitCode = 2
    } else {
        Write-Output "Starte $announcement. Das verbraucht Kontingent."
        $results = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $plan) {
            if (-not $item.ContainsKey('Prompt')) { $results.Add([pscustomobject]@{ Status = $script:Failed; Part = $item.Part; Name = $item.Names[0]; Detail = $item.Detail }) }
        }
        if ($sessions.Count -gt 0) {
            foreach ($result in (Invoke-SessionPlan -Items $sessions -Claude $claude -Root $pluginFolder -TempRoot $tempRoot -Environment $environment -Limit $ThrottleLimit -Seconds $TimeoutSeconds)) { $results.Add($result) }
        }
        $after = Get-UserState
        foreach ($check in @{ Key = 'Settings'; Name = 'Benutzereinstellungen' }, @{ Key = 'Data'; Name = 'Plugin-Daten im Benutzerordner' }) {
            $isSame = $before[$check.Key] -ceq $after[$check.Key]
            $results.Add([pscustomobject]@{ Status = $(if ($isSame) { $script:Ok } else { $script:Failed }); Part = 'Umgebung'; Name = $check.Name
                    Detail = $(if ($isSame) { 'unveraendert' } else { 'waehrend des Laufs geaendert (durch die Sitzungen oder ein anderes Programm)' }) })
        }

        $order = $allParts + 'Umgebung'
        foreach ($result in ($results | Sort-Object { $order.IndexOf($_.Part) }, Name)) {
            Write-Output ('{0,-14} {1,-8} {2,-30} {3}' -f $result.Status, $result.Part, $result.Name, $result.Detail)
        }
        $bad = @($results | Where-Object { $_.Status -ne $script:Ok })
        $missingCount = @($bad | Where-Object { $_.Status -eq $script:Unproven }).Count
        Write-Output "$($results.Count) Punkte: $($results.Count - $bad.Count) OK, $($bad.Count - $missingCount) fehlgeschlagen, $missingCount nicht bewiesen. Dauer: $([int]$watch.Elapsed.TotalSeconds) Sekunden."
        if (@($allParts | Where-Object { $_ -notin $parts }).Count -gt 0 -or $names -notcontains '*') { Write-Output 'Nur ein Teil wurde geprueft. Vor dem Freeze ohne -Part und -Name aufrufen.' }
        if ($missingCount -gt 0) { Write-Output 'Nicht bewiesene Punkte mit -Name wiederholen, wenn im Ergebnis nichts anderes steht.' }
        if ($bad.Count -eq 0) { $exitCode = 0 } else { Write-Output "::error::Sitzungstest nicht bestanden ($($bad.Count) Punkte)." }
    }
} finally {
    $folders = @($tempRoot; 1..$plan.Count | ForEach-Object { Join-Path $tempRoot ('sitzung{0:00}' -f $_) })
    foreach ($message in (Clear-SessionProject -Projects $projects -RunId $runId -Folders $folders -Existing $existing)) { Write-Output $message }
    if ($KeepLog) { Write-Output "Ausgabe der Sitzungen: $tempRoot" }
    else {
        # Nur der eigene Ordner. Windows gibt Dateien beendeter Prozesse manchmal verspaetet frei
        for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $tempRoot); $i++) {
            try { Remove-Item -LiteralPath $tempRoot -Recurse -Force } catch { Start-Sleep -Milliseconds 300 }
        }
        if (Test-Path -LiteralPath $tempRoot) { Write-Warning "Temp-Ordner nicht geloescht: $tempRoot" }
    }
}
exit $exitCode
