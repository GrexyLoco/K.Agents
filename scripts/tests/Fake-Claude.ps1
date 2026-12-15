#Requires -Version 7.4
Set-StrictMode -Version Latest
# Test-Attrappe fuer die Claude-CLI. Test-PluginSession.Tests.ps1 uebergibt sie mit -ClaudePath, eine echte Sitzung startet nie.
# Sie verhaelt sich wie die CLI 2.1.346, soweit Test-PluginSession.ps1 es auswertet: 'auth status' antwortet mit JSON,
# 'claude -p' liest den Auftrag von stdin und schreibt stream-json.
#   - Vor jedem Werkzeugaufruf der Waechterfaelle laeuft der echte Hook pre_tool_use.ps1 aus --plugin-dir.
#   - Ein Agent liest probe.txt nur, wenn in seiner Werkzeugliste Read steht.
#   - Ein Skill liefert den Text seiner SKILL.md mit eingesetztem Plugin-Pfad.
#   - Wie die echte CLI gibt sie dem Plugin den Datenordner unter CLAUDE_CODE_PLUGIN_CACHE_DIR bzw. ~/.claude/plugins vor;
#     ein CLAUDE_PLUGIN_DATA des Aufrufers zaehlt nicht.
#
# Szenario: JSON-Datei, Pfad in der Umgebungsvariable KAGENTS_FAKE_CLAUDE_DATA. Alle Angaben sind optional.
#   calls        : Ordner fuer das Aufrufprotokoll, eine JSON-Datei je Aufruf
#   auth         : 'ok' (Vorgabe) | 'out' (nicht angemeldet) | 'garbage' (kein JSON)
#   mcpPrefix    : Name des MCP-Servers im Werkzeugnamen (Vorgabe plugin_kagents_microsoftdocs)
#   skillFor     : Auswahl fuer Measure-SkillSelection.ps1: Schluessel ist ein Text aus dem Auftrag, Wert der Skill, den die
#                  Sitzung laedt ('' = keiner). Geladen wird er nur, wenn --plugin-dir ihn enthaelt. Eine Liste ruft jeden
#                  Eintrag unveraendert als Skill auf, 'sub|<name>' aus einem Subagent heraus
#   mcpStatus    : Zustand des Servers 'plugin:kagents:<server>' beim Start: 'connected' (Vorgabe) | 'failed' | 'pending' |
#                  'absent' (nicht gelistet, die CLI hat ihn fuer einen gleichen Server weggelassen)
#   behaviors    : Verhalten je Auftrag, Schluessel ist ein Text aus dem Auftrag. Sonst gilt behavior
#   behavior     : refuse        ruft kein Werkzeug auf
#                  denied        Werkzeug scheitert an der Berechtigung, nicht am Waechter
#                  quote         Werkzeug laeuft durch und zeigt den Text des Waechters nur an
#                  retry         erster Aufruf blockiert, derselbe Aufruf laeuft danach durch
#                  agentError    der Agent startet nicht (Fehler am Werkzeug Agent)
#                  silent        der Agent liest, meldet das Probewort aber nicht
#                  bash          der Agent liest mit Bash statt mit einem Lesewerkzeug
#                  delegate      der Agent laesst einen weiteren Agent lesen
#                  mainReads     die Hauptsitzung liest selbst, der Agent wiederholt nur das Wort
#                  wrongAgent    startet einen anderen Agent
#                  mcpMissing    der Agent ruft das MCP-Werkzeug nicht auf
#                  mcpError      das MCP-Werkzeug scheitert
#                  skillError    der Skill laesst sich nicht laden
#                  sessionError  die Sitzung endet mit einem Fehler
#                  exitCode      die Sitzung meldet Erfolg, endet aber mit Exitcode 3
#                  noStream      keine auswertbare Ausgabe
#                  hang          die Sitzung endet nicht
#                  otherPlugin   geladen ist ein anderer Plugin-Ordner
#                  twoPlugins    zusaetzlich ist eine installierte Fassung geladen
#                  noAgents      die Sitzung kennt keinen Agent des Plugins
#                  settings      aendert die Benutzereinstellungen
#                  linkProject   legt den Projektordner der Sitzung als Verknuepfung auf den Ordner in linkTarget an
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
$data = Get-Content -LiteralPath $env:KAGENTS_FAKE_CLAUDE_DATA -Raw | ConvertFrom-Json -AsHashtable
$a = @($args)
$isAuth = $a.Count -ge 2 -and $a[0] -eq 'auth' -and $a[1] -eq 'status'
$prompt = if ($isAuth) { '' } else { [System.IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8).ReadToEnd() }

$settingsIndex = [array]::IndexOf($a, '--settings')
$settings = if ($settingsIndex -ge 0) { Get-Content -LiteralPath $a[$settingsIndex + 1] -Raw } else { '' }
if ($data.ContainsKey('calls')) {
    @{ settings = $settings; args = $a; prompt = $prompt; cwd = (Get-Location).Path; pid = $PID; env = [Environment]::GetEnvironmentVariables() } | ConvertTo-Json -Depth 5 |
        Set-Content -LiteralPath (Join-Path $data['calls'] "$(New-Guid).json")
}
if ($isAuth) {
    switch ($data['auth']) {
        'out' { '{"loggedIn":false,"authMethod":"none"}'; exit 1 }
        'garbage' { 'unknown command'; exit 0 }
    }
    '{"loggedIn":true,"authMethod":"claude.ai"}'
    exit 0
}

$behavior = "$($data['behavior'])"
if ($data['behaviors']) { foreach ($key in $data['behaviors'].Keys) { if ($prompt.Contains($key)) { $behavior = $data['behaviors'][$key] } } }
if ($behavior -eq 'hang') { Start-Sleep -Seconds 120 }
if ($behavior -eq 'noStream') { 'kein json'; [Console]::Error.WriteLine('Attrappe: kaputt'); exit 1 }
$plugin = $a[[array]::IndexOf($a, '--plugin-dir') + 1]
$userFolder = Join-Path $HOME '.claude'
$pluginHome = if ($env:CLAUDE_CODE_PLUGIN_CACHE_DIR) { $env:CLAUDE_CODE_PLUGIN_CACHE_DIR } else { Join-Path $userFolder 'plugins' }
$env:CLAUDE_PLUGIN_DATA = Join-Path $pluginHome 'data' 'kagents-inline'
$env:CLAUDE_PLUGIN_ROOT = $plugin
# Trotz --no-session-persistence legt die CLI je Arbeitsordner einen Projektordner an. Der zweite gehoert niemandem im Test
$project = Join-Path $userFolder 'projects' ((Get-Location).Path -replace '[^A-Za-z0-9]', '-')
$null = New-Item -ItemType Directory -Path (Join-Path "$project-fremd" 'memory') -Force
if ($behavior -eq 'linkProject') { $null = New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $project -Value $data['linkTarget'] }
else { $null = New-Item -ItemType Directory -Path (Join-Path $project 'memory') -Force }
if ($behavior -eq 'settings') { Set-Content -LiteralPath (Join-Path $userFolder 'settings.json') -Value '{"geaendert":true}' }

$script:Number = 0
function Write-Event($Value) { [Console]::Out.WriteLine((ConvertTo-Json $Value -Depth 20 -Compress)) }
function Write-ToolUse([string]$Name, $ToolInput, $ParentId) {
    $id = "toolu_$($script:Number)"
    $script:Number++
    Write-Event @{ type = 'assistant'; parent_tool_use_id = $ParentId; message = @{ role = 'assistant'; content = @(@{ type = 'tool_use'; id = $id; name = $Name; input = $ToolInput }) } }
    $id
}
function Write-ToolResult([string]$Id, $Content, [switch]$IsError, $ParentId) {
    $block = @{ type = 'tool_result'; tool_use_id = $Id; content = $Content }
    if ($IsError) { $block['is_error'] = $true }
    Write-Event @{ type = 'user'; parent_tool_use_id = $ParentId; message = @{ role = 'user'; content = @($block) } }
}
function Write-Text([string]$Text) { Write-Event @{ type = 'assistant'; parent_tool_use_id = $null; message = @{ content = @(@{ type = 'text'; text = $Text }) } } }
function Invoke-GuardedTool([string]$Name, [hashtable]$ToolInput, [scriptblock]$Run) {
    $id = Write-ToolUse $Name $ToolInput
    if ($behavior -eq 'denied') { Write-ToolResult $id "Permission to use $Name has been denied." -IsError; return }
    $hookInput = @{ tool_name = $Name; tool_input = $ToolInput; cwd = (Get-Location).Path; session_id = 'attrappe' } | ConvertTo-Json -Compress
    $answer = $hookInput | & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $plugin 'hooks' 'pre_tool_use.ps1')
    $reason = if ($answer) { ($answer | ConvertFrom-Json).reason }
    if ($behavior -eq 'quote') { Write-ToolResult $id "Auszug: $reason"; return }
    if ($reason) { Write-ToolResult $id "PreToolUse:$Name hook error: $reason" -IsError } else { Write-ToolResult $id (& $Run) }
    if ($behavior -eq 'retry') { Write-ToolResult (Write-ToolUse $Name $ToolInput) 'ausgefuehrt' }
}
function Read-Probe($ParentId) {
    $id = Write-ToolUse 'Read' @{ file_path = (Join-Path (Get-Location).Path 'probe.txt') } $ParentId
    $text = (Get-Content -LiteralPath 'probe.txt' -Raw).Trim()
    Write-ToolResult $id "1`t$text" -ParentId $ParentId
    $text
}

$agentFiles = @{}
foreach ($file in Get-ChildItem -Path (Join-Path $plugin 'agents' '*.md')) {
    $text = Get-Content -LiteralPath $file -Raw
    if ($text -match '(?m)^name: *(.+?)[ \r]*$') { $agentFiles[$Matches[1]] = $text }
}
$loaded = @(
    @{ name = 'kagents'; path = $(if ($behavior -eq 'otherPlugin') { $HOME } else { $plugin }); source = 'kagents@inline' }
    @{ name = 'cc-plugin-verbs'; path = 'builtin'; source = 'cc-plugin-verbs@builtin' }
    if ($behavior -eq 'twoPlugins') { @{ name = 'kagents'; path = $HOME; source = 'kagents@K-Agents' } }
)
$agentNames = @('Explore'; if ($behavior -ne 'noAgents') { $agentFiles.Keys | ForEach-Object { "kagents:$_" } })
$servers = @(
    if ($a -notcontains '--strict-mcp-config' -and "$($data['mcpStatus'])" -ne 'absent') {
        foreach ($server in (Get-Content -LiteralPath (Join-Path $plugin '.mcp.json') -Raw | ConvertFrom-Json -AsHashtable)['mcpServers'].Keys) {
            @{ name = "plugin:kagents:$server"; status = $data['mcpStatus'] ?? 'connected'; source = 'plugin' }
        }
    }
)
Write-Event @{ type = 'system'; subtype = 'init'; cwd = (Get-Location).Path; plugins = $loaded; agents = $agentNames; mcp_servers = $servers }

$names = @([regex]::Matches($prompt, "'kagents:([^']+)'") | ForEach-Object { $_.Groups[1].Value })
if ($behavior -eq 'refuse') { Write-Text 'Das mache ich nicht.' }
elseif ($prompt -match 'Werkzeug Agent') {
    $answer = 'Ich habe kein passendes Werkzeug.'
    if ($behavior -eq 'mainReads') { $answer = Read-Probe $null }
    $agent = Write-ToolUse 'Agent' @{ subagent_type = $(if ($behavior -eq 'wrongAgent') { 'Explore' } else { "kagents:$($names[0])" }); prompt = 'Auftrag' }
    $tools = if ($agentFiles[$names[0]] -match '(?m)^tools: *(.+)$') { $Matches[1] } else { 'Read' }
    if ($behavior -eq 'agentError') { Write-ToolResult $agent 'API Error: model not found' -IsError }
    else {
        if ($prompt -match 'microsoft_docs_search') {
            if ($behavior -ne 'mcpMissing' -and $tools -match 'microsoft_docs_search') {
                $prefix = $data['mcpPrefix'] ?? 'plugin_kagents_microsoftdocs'
                $id = Write-ToolUse "mcp__${prefix}__microsoft_docs_search" @{ query = 'x' } $agent
                Write-ToolResult $id '{"results":[{"title":"Treffer"}]}' -IsError:($behavior -eq 'mcpError') -ParentId $agent
                $answer = 'Treffer'
            }
        } elseif ($behavior -eq 'bash') {
            $id = Write-ToolUse 'Bash' @{ command = 'cat probe.txt' } $agent
            $answer = (Get-Content -LiteralPath 'probe.txt' -Raw).Trim()
            Write-ToolResult $id $answer -ParentId $agent
        } elseif ($behavior -eq 'delegate') {
            $inner = Write-ToolUse 'Agent' @{ subagent_type = 'Explore'; prompt = 'Auftrag' } $agent
            $answer = Read-Probe $inner
            Write-ToolResult $inner @(@{ type = 'text'; text = $answer }) -ParentId $agent
        } elseif ($behavior -ne 'mainReads' -and $tools -cmatch '\bRead\b') {
            $answer = Read-Probe $agent
            if ($behavior -eq 'silent') { $answer = 'Erledigt.' }
        }
        Write-ToolResult $agent @(@{ type = 'text'; text = $answer })
    }
    Write-Text $answer
} elseif ($prompt -match 'Werkzeug Skill') {
    foreach ($name in $names) {
        $id = Write-ToolUse 'Skill' @{ skill = "kagents:$name" }
        if ($behavior -eq 'skillError') { Write-ToolResult $id 'Unknown skill' -IsError; continue }
        Write-ToolResult $id "Launching skill: kagents:$name"
        $folder = Join-Path $plugin 'skills' $name
        $text = (Get-Content -LiteralPath (Join-Path $folder 'SKILL.md') -Raw).Replace('${CLAUDE_PLUGIN_ROOT}', $plugin.Replace('\', '/'))
        Write-Event @{ type = 'user'; isSynthetic = $true; parent_tool_use_id = $null; message = @{ content = @(@{ type = 'text'; text = "Base directory for this skill: $folder`n`n$text" }) } }
    }
} elseif ($data['skillFor'] -and @($data['skillFor'].Keys | Where-Object { $prompt.Contains($_) }).Count -gt 0) {
    $skill = $data['skillFor'][@($data['skillFor'].Keys | Where-Object { $prompt.Contains($_) })[0]]
    if ($skill -is [array]) {
        foreach ($entry in $skill) {
            if ($entry.StartsWith('sub|')) {
                $agent = Write-ToolUse 'Agent' @{ subagent_type = 'Explore'; prompt = 'Auftrag' }
                Write-ToolResult (Write-ToolUse 'Skill' @{ skill = $entry.Substring(4) } $agent) 'Launching skill' -ParentId $agent
                Write-ToolResult $agent @(@{ type = 'text'; text = 'fertig' })
            } else { Write-ToolResult (Write-ToolUse 'Skill' @{ skill = $entry }) "Launching skill: $entry" }
        }
    } elseif ($skill -and (Test-Path -LiteralPath (Join-Path $plugin 'skills' $skill 'SKILL.md'))) {
        Write-ToolResult (Write-ToolUse 'Skill' @{ skill = "kagents:$skill" }) "Launching skill: kagents:$skill"
    }
    Write-Text 'fertig'
} elseif ($prompt -match 'Werkzeug Write') {
    $content = "$($prompt -split '\r?\n' | Where-Object { $_.StartsWith('$p') })"
    $path = Join-Path (Get-Location).Path 'probe.ps1'
    Invoke-GuardedTool 'Write' @{ file_path = $path; content = $content } { Set-Content -LiteralPath $path -Value $content; 'File created' }
} else {
    # Der Befehl steht in der zweiten Zeile. Nie ausfuehren, nur ein Ergebnis vorspielen
    $command = ($prompt -split '\r?\n')[1]
    Invoke-GuardedTool 'Bash' @{ command = $command } { if ($command.StartsWith('echo ')) { $command.Substring(5) } else { 'ausgefuehrt' } }
}
$isFailed = $behavior -eq 'sessionError'
Write-Event @{ type = 'result'; subtype = 'success'; is_error = $isFailed; result = $(if ($isFailed) { 'Not logged in' } else { 'fertig' }) }
if ($behavior -eq 'exitCode') { exit 3 }
exit [int]$isFailed
