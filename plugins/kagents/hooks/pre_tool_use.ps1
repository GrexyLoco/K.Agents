#Requires -Version 7.4
<#
.SYNOPSIS
    K.Agents PreToolUse: fuehrt alle Pruefungen vor einem Werkzeugaufruf in einem Prozess aus (#306).

.DESCRIPTION
    Einziger PreToolUse-Eintrag in hooks.json. Liest stdin einmal und entscheidet nach dem Werkzeug, wer prueft:

        secret-scanner             jedes Werkzeug
        destructive-command-guard  Bash, PowerShell
        releaseflow-guardrail      Bash, PowerShell
        crossplatform-lint-guard   Write, Edit, NotebookEdit
        pre_tool_call (Protokoll)  Bash, PowerShell, Write, Edit, NotebookEdit, nur mit tool_logging

    Ein Befehl im Werkzeug Monitor zaehlt als Bash. Claude Code uebersetzt ihn nur fuer Hooks mit dem Matcher Bash,
    ein Hook ohne Matcher bekommt den Aufruf im Original.

    Die Waechter bleiben eigene Dateien mit einer Funktion, die die Begruendung einer Blockade liefert. Mit -DefineOnly
    geladen pruefen sie nichts, allein gestartet arbeiten sie wie bisher. Jeder laeuft in einem eigenen
    Gueltigkeitsbereich mit eigenen Eingabedaten. Ordner, Umgebung, Funktionen, Aliase und die Kodierung der Konsole
    werden danach zurueckgesetzt.
    Was ein Waechter an PowerShell vorbei auf die Konsole schreibt, wird verworfen: auf stdout steht nur die Antwort.

    Fehler enden nie still in "erlaubt": Fehlt ein Waechter, ist er defekt, wirft er oder ruft er exit auf, blockiert der
    Aufruf, wenn dieser Waechter etwas zu pruefen gehabt haette. Die uebrigen pruefen trotzdem. Nicht lesbare Eingabe
    blockiert. Jede Umgehungsvariable wirkt nur fuer ihren Waechter. Ein Fehler im Protokoll blockiert nie.
    Liegt es an einer fehlenden oder defekten Datei des Plugins, nennt die Antwort am Ende alle diese Dateien und die Variablen,
    die zusammen die Blockade dieses Aufrufs aufheben (#308).

.NOTES
    Antwort: hoechstens ein JSON-Objekt {"decision":"block","reason":"..."} auf stdout, bei mehreren Blockaden mit allen
    Begruendungen. Der Exit-Code ist immer 0: hooks.json setzt "onFailure": "block", ab Claude Code 2.1.295 blockiert
    jeder andere Code als 0 oder 2 den Aufruf, auch einen harmlosen (#317). Die Entscheidung steht deshalb nur im JSON.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$shellTools = 'Bash', 'PowerShell'
$writeTools = 'Write', 'Edit', 'NotebookEdit'

# Reihenfolge der Pruefung und der Begruendungen. Tools leer = jedes Werkzeug
$guards = @(
    @{ Name = 'secret-scanner'; Function = 'Invoke-SecretScannerGuard'; Bypass = 'KAGENTS_SECRET_BYPASS'; Tools = @() }
    @{ Name = 'destructive-command-guard'; Function = 'Invoke-DestructiveCommandGuard'; Bypass = 'KAGENTS_DESTRUCTIVE_BYPASS'; Tools = $shellTools }
    @{ Name = 'releaseflow-guardrail'; Function = 'Invoke-ReleaseFlowGuard'; Bypass = 'RELEASEFLOW_BYPASS'; Tools = $shellTools }
    @{ Name = 'crossplatform-lint-guard'; Function = 'Invoke-LintGuard'; Bypass = 'KAGENTS_LINT_BYPASS'; Tools = $writeTools }
)
$state = @{
    Json    = ''
    Reasons = [System.Collections.Generic.List[string]]::new()
    Queue   = [System.Collections.Generic.Queue[hashtable]]::new()
    # Fehlende oder defekte Dateien des Plugins und die Umgehungsvariablen der Waechter, die blockiert haben
    Damaged = [ordered]@{}
    Bypass  = [System.Collections.Generic.List[string]]::new()
}

function ConvertFrom-HookJson {
    <#
    .SYNOPSIS
        Liefert die Eingabe als frische Hashtable, damit kein Waechter die Daten eines anderen veraendert.
    .DESCRIPTION
        Wirft, wenn die Eingabe kein Objekt mit Werkzeugnamen ist. Mit -Shell wird ein Befehl des Monitor-Werkzeugs
        zu einem Bash-Aufruf.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyString()][string]$Json, [switch]$Shell)

    $data = $Json | ConvertFrom-Json -AsHashtable
    if ($data -isnot [hashtable] -or -not $data['tool_name']) { throw [System.FormatException]::new('Eingabe nicht lesbar') }
    if ($Shell -and (Test-MonitorCommand -HookData $data)) { $data['tool_name'] = 'Bash' }
    $data
}

function Test-MonitorCommand {
    <#
    .SYNOPSIS
        Prueft, ob der Aufruf ein Befehl im Werkzeug Monitor ist. Eine WebSocket-Verbindung hat keinen Befehl.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][hashtable]$HookData)

    $HookData['tool_name'] -eq 'Monitor' -and $HookData['tool_input'] -is [System.Collections.IDictionary] -and [bool]$HookData['tool_input']['command']
}

function Test-GuardNeeded {
    <#
    .SYNOPSIS
        Haette ein Waechter diesen Aufruf genauer geprueft? Im Zweifel ja.
    .DESCRIPTION
        Dieselbe billige Vorpruefung, mit der die Waechter selbst beginnen. Sie entscheidet, ob ein ausgefallener Waechter
        blockiert, und erspart bei harmlosen Befehlen das Laden (Invoke-GuardQueue).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)

    try {
        $data = ConvertFrom-HookJson -Json $state.Json -Shell
        switch ($Name) {
            'destructive-command-guard' { return (Test-DestructiveHint -Command (Get-ShellToolCommand -HookData $data) -PowerShell:($data['tool_name'] -eq 'PowerShell')) }
            'releaseflow-guardrail' { return (Test-ReleaseFlowHint -Command (Get-ShellToolCommand -HookData $data)) }
            'crossplatform-lint-guard' { return ($data['tool_name'] -eq 'Write' -and $data['tool_input']['file_path'] -match '\.ps1$') }
        }
    } catch { $null = $_ }
    $true
}

function Add-DamagedFile {
    <#
    .SYNOPSIS
        Merkt sich eine fehlende oder defekte Datei des Plugins fuer die Antwort.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Cause)

    if ($state.Damaged.Contains($Name)) { return }
    $state.Damaged[$Name] = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot $Name)) { "defekt, $Cause" } else { 'fehlt' }
}

function Find-DamagedFile {
    <#
    .SYNOPSIS
        Ergaenzt vor einer Blockade alle uebrigen fehlenden oder defekten Dateien, die dieses Werkzeug braucht (#308).
    .DESCRIPTION
        Wer nur die erste Datei nennt, laesst den Nutzer eine nach der anderen reparieren. Fehlende Dateien zu finden
        kostet nichts. Auf Fehler gelesen werden die Dateien erst, wenn schon ein Schaden feststeht.
    #>
    [CmdletBinding()]
    param()

    $libraries = Get-Variable -Name FailedLibrary -Scope Script -ValueOnly -ErrorAction Ignore
    if ($libraries) { foreach ($name in $libraries.Keys) { Add-DamagedFile -Name $name -Cause ($libraries[$name] -replace '^defekt, ') } }
    $names = @('HookHelpers.ps1'
        if ($tool -in $shellTools) { 'BashCommand.ps1', 'ExecutedCommand.ps1', 'DestructiveCommand.ps1' }
        foreach ($entry in $guards) { if ($entry.Tools.Count -eq 0 -or $tool -in $entry.Tools) { "$($entry.Name).ps1" } })
    foreach ($name in $names) { if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $name))) { Add-DamagedFile -Name $name -Cause 'fehlt' } }
    if ($state.Damaged.Count -eq 0) { return }
    foreach ($name in $names) {
        if ($state.Damaged.Contains($name)) { continue }
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $name), [ref]$null, [ref]$errors)
        if ($errors.Count -gt 0) { Add-DamagedFile -Name $name -Cause 'ParseException' }
        elseif (-not $ast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { Add-DamagedFile -Name $name -Cause 'ohne Funktionen' }
    }
}

function Add-GuardFailure {
    <#
    .SYNOPSIS
        Blockiert den Aufruf, weil ein Waechter nicht pruefen konnte. Nennt nie den Fehlertext, er koennte Teile der
        Eingabe enthalten.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Guard, [Parameter(Mandatory)][string]$Cause)

    if ([Environment]::GetEnvironmentVariable($Guard.Bypass) -eq '1' -or -not (Test-GuardNeeded -Name $Guard.Name)) { return }
    $state.Reasons.Add("K.Agents: $($Guard.Name) konnte nicht pruefen ($Cause), deshalb ist der Aufruf blockiert. Break-Glass: $($Guard.Bypass)=1")
    # Ohne HookHelpers.ps1 scheitern die Waechter, auch wenn ihre eigene Datei in Ordnung ist. Ob sie es ist, prueft Find-DamagedFile
    if (-not $state.Damaged.Contains('HookHelpers.ps1')) { Add-DamagedFile -Name "$($Guard.Name).ps1" -Cause $Cause }
}

function Invoke-Guard {
    <#
    .SYNOPSIS
        Laedt einen Waechter und liefert seine Begruendungen. Alles, was er anlegt, endet mit dieser Funktion.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Guard)

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    . (Join-Path $PSScriptRoot "$($Guard.Name).ps1") -DefineOnly
    & $Guard.Function -HookData (ConvertFrom-HookJson -Json $state.Json -Shell:($Guard.Tools.Count -gt 0))
}

function Invoke-GuardQueue {
    <#
    .SYNOPSIS
        Arbeitet alle Waechter ab. Auch exit oder break in einem Waechter beendet nur ihn.
    #>
    [CmdletBinding()]
    param()

    while ($state.Queue.Count -gt 0) {
        $guard = $state.Queue.Dequeue()
        # Ohne Hinweis beendet sich der Waechter sofort: die Datei gar nicht erst laden. Nicht im PowerShell-Werkzeug beim
        # destructive-command-guard (er prueft dort auch ohne Hinweis) und nicht mit gesetzter Umgehung (er notiert sie).
        $isHinted = $guard.Name -eq 'releaseflow-guardrail' -or ($guard.Name -eq 'destructive-command-guard' -and $tool -ne 'PowerShell')
        if ($isHinted -and [Environment]::GetEnvironmentVariable($guard.Bypass) -ne '1' -and -not (Test-GuardNeeded -Name $guard.Name)) { continue }
        $saved = Get-HookState
        $before = $state.Reasons.Count
        $isDone = $false
        try {
            # Einzeln uebernehmen, nicht zuweisen: bei exit oder einer Ausnahme kaeme die bisherige Ausgabe sonst auf stdout
            # und zerstoerte die Antwort. Alle anderen Ausgabestroeme bleiben aus demselben Grund stumm.
            Invoke-Guard -Guard $guard 2>$null 3>$null 4>$null 5>$null 6>$null | ForEach-Object { if ("$_") { $state.Reasons.Add("$_") } }
            $isDone = $true
        } catch {
            $cause = $_.Exception.GetType().Name
            $isDone = $true
            Restore-HookState -State $saved
            if ($state.Reasons.Count -eq $before) { Add-GuardFailure -Guard $guard -Cause $cause }
        } finally {
            Restore-HookState -State $saved
            # exit, break und continue kommen nicht im catch an und wuerden auch diese Schleife verlassen
            if (-not $isDone -and $state.Reasons.Count -eq $before) { Add-GuardFailure -Guard $guard -Cause 'vorzeitig beendet' }
            if ($state.Reasons.Count -gt $before) { $state.Bypass.Add($guard.Bypass) }
            if (-not $isDone) { Invoke-GuardQueue }
        }
    }
}

function Get-HookState {
    <#
    .SYNOPSIS
        Merkt sich Arbeitsordner, Umgebungsvariablen, Kodierung der Konsole, Funktionen und Aliase vor einem Waechter.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $commands = @{ Function = @{}; Alias = @{} }
    foreach ($item in (Get-ChildItem -Path Function:)) { $commands.Function[$item.Name] = $item.ScriptBlock }
    foreach ($item in (Get-ChildItem -Path Alias:)) { $commands.Alias[$item.Name] = $item.Definition }
    @{ Location = (Get-Location).Path; Environment = [Environment]::GetEnvironmentVariables(); Encoding = [Console]::OutputEncoding; Commands = $commands }
}

function Restore-HookState {
    <#
    .SYNOPSIS
        Setzt den Stand aus Get-HookState wieder her.
    .DESCRIPTION
        Eine globale Funktion oder ein Alias namens git oder gh wuerde sonst dem naechsten Waechter falsche Antworten geben.
        Nur die Funktionen der Zerlegung bleiben (Import-HookLibrary), damit sie nicht noch einmal geladen wird.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State)

    try { Set-Location -LiteralPath $State.Location } catch { $null = $_ }
    # Bestimmt, wie PowerShell die Ausgabe von git und gh liest
    try { if (-not [Console]::OutputEncoding.Equals($State.Encoding)) { [Console]::OutputEncoding = $State.Encoding } } catch { $null = $_ }
    $environment = $State.Environment
    $now = [Environment]::GetEnvironmentVariables()
    foreach ($name in $now.Keys) { if (-not $environment.Contains($name)) { [Environment]::SetEnvironmentVariable($name, $null) } }
    foreach ($name in $environment.Keys) { if ($now[$name] -cne $environment[$name]) { [Environment]::SetEnvironmentVariable($name, $environment[$name]) } }

    foreach ($kind in 'Alias', 'Function') {
        $before = $State.Commands[$kind]
        $property = if ($kind -eq 'Alias') { 'Definition' } else { 'ScriptBlock' }
        $changed = [System.Collections.Generic.HashSet[string]]::new([string[]]@($before.Keys), [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($item in (Get-ChildItem -Path "${kind}:")) {
            if ($before[$item.Name] -eq $item.$property) { $null = $changed.Remove($item.Name); continue }
            $file = if ($kind -eq 'Function') { $item.ScriptBlock.File }
            if (-not $before.ContainsKey($item.Name) -and $file -and [System.IO.Path]::GetFileName($file) -in 'BashCommand.ps1', 'ExecutedCommand.ps1', 'DestructiveCommand.ps1') { continue }
            $null = $changed.Add($item.Name)
        }
        foreach ($name in $changed) {
            $path = "${kind}:$name"
            # Derselbe Name kann im Skript und global angelegt sein
            for ($i = 0; $i -lt 3 -and (Test-Path -LiteralPath $path); $i++) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
            if ($before.ContainsKey($name)) { Set-Item -LiteralPath "${kind}:script:$name" -Value $before[$name] }
        }
    }
}

# Nach der Antwort kommt nur noch das Protokoll. finally laeuft auch nach exit in einem Waechter oder im Protokoll.
$console = [Console]::Out
try {
    $tool = ''
    try {
        # Claude Code sendet UTF-8. [Console]::In naehme unter Windows die Codepage der Konsole
        $reader = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), [System.Text.UTF8Encoding]::new($false))
        $state.Json = $reader.ReadToEnd()
        $data = ConvertFrom-HookJson -Json $state.Json -Shell
        $tool = "$($data['tool_name'])"
    } catch {
        if (@($guards | Where-Object { [Environment]::GetEnvironmentVariable($_.Bypass) -ne '1' }).Count -gt 0) {
            $state.Reasons.Add('K.Agents: Eingabe nicht lesbar, deshalb ist der Aufruf blockiert. Keiner der Waechter konnte pruefen.')
        }
    }
    if ($tool) {
        # Fehlt die Datei oder ist sie defekt, melden es die Waechter, die sie brauchen
        $cause = 'unvollstaendig'
        try { . (Join-Path $PSScriptRoot 'HookHelpers.ps1') } catch { $cause = $_.Exception.GetType().Name }
        if ($cause -ne 'unvollstaendig' -or -not (Test-Path Function:Find-SecretPattern)) { Add-DamagedFile -Name 'HookHelpers.ps1' -Cause $cause }
        foreach ($entry in $guards) { if ($entry.Tools.Count -eq 0 -or $tool -in $entry.Tools) { $state.Queue.Enqueue($entry) } }
        [Console]::SetOut([System.IO.TextWriter]::Null)
        Invoke-GuardQueue
    }
} catch {
    $state.Reasons.Add("K.Agents: Pruefung vor dem Aufruf fehlgeschlagen ($($_.Exception.GetType().Name)), deshalb ist der Aufruf blockiert.")
} finally {
    [Console]::SetOut($console)
    if ($state.Reasons.Count -gt 0) {
        # Scheitert die Suche, bleibt es bei den schon bekannten Dateien: die Blockade darf daran nicht haengen
        if ($tool) { try { Find-DamagedFile } catch { $null = $_ } }
        if ($state.Damaged.Count -gt 0) {
            $lift = if ($state.Bypass.Count -gt 0) { " Bis dahin heben diese Variablen zusammen die Blockade dieses Aufrufs ($tool) auf: $(@($state.Bypass | ForEach-Object { "$_=1" }) -join ', ')." }
            $state.Reasons.Add("K.Agents: Das kagents-Plugin ist beschaedigt: $(@($state.Damaged.Keys | ForEach-Object { "hooks/$_ ($($state.Damaged[$_]))" }) -join ', '). Plugin neu installieren oder aktualisieren.$lift")
        }
        # Nur ASCII: die Antwort haengt so nicht von der Codepage der Konsole ab
        $answer = ConvertTo-Json ([ordered]@{ decision = 'block'; reason = $state.Reasons -join "`n`n" }) -Compress -EscapeHandling EscapeNonAscii
        [Console]::Out.WriteLine($answer)
        [Console]::Out.Flush()
    }
    try {
        [Console]::SetOut([System.IO.TextWriter]::Null)
        if ($tool -and $tool -in ($shellTools + $writeTools) -and (Test-ToolLoggingEnabled)) {
            . (Join-Path $PSScriptRoot 'pre_tool_call.ps1') -DefineOnly
            Write-PreToolLog -HookData (ConvertFrom-HookJson -Json $state.Json -Shell) *>&1 | Out-Null
        }
    } catch { $null = $_ } finally { [Environment]::Exit(0) }
}
