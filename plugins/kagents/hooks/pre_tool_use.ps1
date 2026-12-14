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
    Gueltigkeitsbereich mit eigenen Eingabedaten. Ordner und Umgebung werden danach zurueckgesetzt.

    Fehler enden nie still in "erlaubt": Fehlt ein Waechter, ist er defekt, wirft er oder ruft er exit auf, blockiert der
    Aufruf, wenn dieser Waechter etwas zu pruefen gehabt haette. Die uebrigen pruefen trotzdem. Nicht lesbare Eingabe
    blockiert. Jede Umgehungsvariable wirkt nur fuer ihren Waechter. Ein Fehler im Protokoll blockiert nie.

.NOTES
    Antwort: hoechstens ein JSON-Objekt {"decision":"block","reason":"..."} auf stdout, bei mehreren Blockaden mit allen
    Begruendungen. Der Exit-Code ist immer 0: 1 blockiert in Claude Code nicht.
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

function Add-GuardFailure {
    <#
    .SYNOPSIS
        Blockiert den Aufruf, weil ein Waechter nicht pruefen konnte. Nennt nie den Fehlertext, er koennte Teile der
        Eingabe enthalten.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Guard, [Parameter(Mandatory)][string]$Cause)

    if ([Environment]::GetEnvironmentVariable($Guard.Bypass) -eq '1' -or -not (Test-GuardNeeded -Name $Guard.Name)) { return }
    $state.Reasons.Add("K.Agents: $($Guard.Name) konnte nicht pruefen ($Cause), deshalb ist der Aufruf blockiert. Plugin neu installieren oder aktualisieren. Break-Glass: $($Guard.Bypass)=1")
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
        $location = Get-Location
        $environment = [Environment]::GetEnvironmentVariables()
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
            Restore-HookState -Location $location -Environment $environment
            if ($state.Reasons.Count -eq $before) { Add-GuardFailure -Guard $guard -Cause $cause }
        } finally {
            Restore-HookState -Location $location -Environment $environment
            if (-not $isDone) {
                # exit, break und continue kommen nicht im catch an und wuerden auch diese Schleife verlassen
                if ($state.Reasons.Count -eq $before) { Add-GuardFailure -Guard $guard -Cause 'vorzeitig beendet' }
                Invoke-GuardQueue
            }
        }
    }
}

function Restore-HookState {
    <#
    .SYNOPSIS
        Setzt Arbeitsordner und Umgebungsvariablen auf den Stand vor einem Waechter zurueck.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Location, [Parameter(Mandatory)][System.Collections.IDictionary]$Environment)

    try { Set-Location -LiteralPath $Location.Path } catch { $null = $_ }
    $now = [Environment]::GetEnvironmentVariables()
    foreach ($name in $now.Keys) { if (-not $Environment.Contains($name)) { [Environment]::SetEnvironmentVariable($name, $null) } }
    foreach ($name in $Environment.Keys) { if ($now[$name] -cne $Environment[$name]) { [Environment]::SetEnvironmentVariable($name, $Environment[$name]) } }
}

# Nach der Antwort kommt nur noch das Protokoll. finally laeuft auch nach exit in einem Waechter oder im Protokoll.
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
        try { . (Join-Path $PSScriptRoot 'HookHelpers.ps1') } catch { $null = $_ }
        foreach ($entry in $guards) { if ($entry.Tools.Count -eq 0 -or $tool -in $entry.Tools) { $state.Queue.Enqueue($entry) } }
        Invoke-GuardQueue
    }
} catch {
    $state.Reasons.Add("K.Agents: Pruefung vor dem Aufruf fehlgeschlagen ($($_.Exception.GetType().Name)), deshalb ist der Aufruf blockiert.")
} finally {
    if ($state.Reasons.Count -gt 0) {
        # Nur ASCII: die Antwort haengt so nicht von der Codepage der Konsole ab
        $answer = ConvertTo-Json ([ordered]@{ decision = 'block'; reason = $state.Reasons -join "`n`n" }) -Compress -EscapeHandling EscapeNonAscii
        [Console]::Out.WriteLine($answer)
        [Console]::Out.Flush()
    }
    try {
        if ($tool -and $tool -in ($shellTools + $writeTools) -and (Test-ToolLoggingEnabled)) {
            . (Join-Path $PSScriptRoot 'pre_tool_call.ps1') -DefineOnly
            Write-PreToolLog -HookData (ConvertFrom-HookJson -Json $state.Json -Shell) *>&1 | Out-Null
        }
    } catch { $null = $_ } finally { [Environment]::Exit(0) }
}
