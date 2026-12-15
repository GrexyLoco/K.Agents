#Requires -Version 7.4

<#
.SYNOPSIS
    Prueft die YAML-Koepfe (Frontmatter) der Plugin-Skills und -Agents.

.DESCRIPTION
    Liest jede skills/*/SKILL.md unter -PluginRoot und prueft:
      - der Kopf ist vorhanden (erste Zeile '---', schliessendes '---')
      - der Kopf ist gueltiges YAML (Parser: powershell-yaml)
      - 'name' und 'description' sind vorhanden und nicht leer
      - 'description' hat hoechstens 400 Zeichen (#319; die Spezifikation erlaubt 1024)
      - alle 'description' zusammen haben hoechstens 8000 Zeichen (#319). Die Liste
        aller Skills teilt sich ein Budget mit allen anderen Plugins; der Fehler nennt
        die Summe und die laengsten Skills

    Jede *.md unter agents/ (auch in Unterordnern, dort sucht auch Claude Code)
    muss zusaetzlich erfuellen:
      - 'tools' nennt mindestens ein Claude-Code-Werkzeug in exakter Schreibweise
        und nur bekannte Namen (Claude Code, Copilot-Alias, MCP). Namen mit 'mcp__'
        muessen zu einem Server in .mcp.json und einem seiner Werkzeuge passen
      - Schreibwerkzeuge nur zusammen mit dem Copilot-Alias 'edit'
      - 'model' ist genau ein Wert, den Claude Code kennt
      - jeder Eintrag in 'skills' hat einen Ordner unter skills/

    Jeder Fehler wird mit Dateipfad gemeldet (GitHub-Actions-Annotation
    '::error file=...'). Bei mindestens einem Fehler Exitcode 1.

    Die Pruefungen liegen in einzelnen Funktionen (Get-Frontmatter,
    Test-SkillFrontmatter, Test-AgentFrontmatter). Alles ist rein statisch,
    kein Agent wird gestartet.

.PARAMETER PluginRoot
    Wurzel des Plugins (enthaelt die Ordner 'skills' und 'agents').

.EXAMPLE
    pwsh -File scripts/Test-PluginFrontmatter.ps1 -PluginRoot plugins/kagents
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$PluginRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Module -ListAvailable -Name powershell-yaml)) {
    Write-Output '::error::Modul powershell-yaml fehlt (Install-Module powershell-yaml -Scope CurrentUser).'
    exit 2
}
Import-Module powershell-yaml

# Werkzeuge, die Claude Code einem Subagent geben kann. Schreibweise exakt.
# Nicht enthalten sind Namen, die ein Subagent nie bekommt (z. B. AskUserQuestion).
# Meldet die Pruefung einen gueltigen Namen als unbekannt, diese Liste erweitern.
# Referenz: https://code.claude.com/docs/en/sub-agents#available-tools
$script:ClaudeCodeTools = @(
    'Agent', 'Artifact', 'Bash', 'Edit', 'EnterWorktree', 'ExitWorktree', 'Glob', 'Grep',
    'ListMcpResourcesTool', 'ListPlugins', 'ListSkills', 'LSP', 'Monitor', 'NotebookEdit',
    'PowerShell', 'Read', 'REPL', 'SearchPlugins', 'SearchSkills', 'SendMessage', 'Skill',
    'SubagentHandback', 'TaskCreate', 'TaskStop', 'TodoWrite', 'ToolSearch', 'WebFetch',
    'WebSearch', 'Write'
)
$script:ClaudeCodeWriteTools = @('Edit', 'Write', 'NotebookEdit')

# Referenz: https://docs.github.com/en/copilot/reference/custom-agents-configuration#tool-aliases
$script:CopilotToolAliases = @('agent', 'edit', 'execute', 'read', 'search', 'todo', 'web')

# Werkzeuge der mitgelieferten MCP-Server. Ein Server ohne Eintrag erlaubt jeden Werkzeugnamen.
# Referenz: https://learn.microsoft.com/en-us/training/support/mcp
$script:McpServerTools = @{
    microsoftdocs = @('microsoft_docs_search', 'microsoft_code_sample_search', 'microsoft_docs_fetch')
}

# Dieselben Server als claude.ai-Connector: Anzeigename dort. Hat der Nutzer den Connector, laesst Claude Code den Server
# des Plugins weg, weil beide dieselbe Adresse haben (in echten Sitzungen geprueft, #308).
$script:McpConnectorNames = @{ microsoftdocs = 'Microsoft Learn' }

# Grenzen fuer 'description' der Skills (#319). Gezaehlt wird der Text nach dem YAML-Parser (String.Length).
# Je Skill: ein Satz, was er kann, einer, wann er laedt, und hoechstens eine Abgrenzung passen in 400 Zeichen.
# Summe: Claude Code zeigt alle Skills aller Plugins in einer Liste mit begrenztem Budget und kuerzt dann jede
# Beschreibung. 8000 Zeichen lassen bei 31 Skills im Schnitt rund 250 je Skill.
$script:SkillDescriptionMax = 400
$script:SkillDescriptionTotalMax = 8000

# Alias oder volle Kennung mit Versionsziffer (claude-opus-5-5). Anzeigenamen wie
# 'Claude Opus 4.6' verhindern in Claude Code den Start.
$script:ClaudeModelPattern = '^(sonnet|opus|haiku|fable|inherit|claude-[a-z0-9-]*[0-9][a-z0-9-]*(\[1m\])?)$'

function Get-Frontmatter {
    <#
    .SYNOPSIS
        Liest den YAML-Kopf einer Markdown-Datei.
    .DESCRIPTION
        Liefert ein Objekt mit Data (Hashtable oder $null) und Error (Text oder $null).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $raw = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject]@{ Data = $null; Error = 'Datei ist leer.' }
    }
    # BOM entfernen, Zeilenenden vereinheitlichen
    $lines = $raw.TrimStart([char]0xFEFF) -split '\r?\n'
    if ($lines[0].TrimEnd() -ne '---') {
        return [pscustomobject]@{ Data = $null; Error = "Kein YAML-Kopf: erste Zeile ist nicht '---'." }
    }
    $end = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].TrimEnd() -eq '---') { $end = $i; break }
    }
    if ($end -lt 0) {
        return [pscustomobject]@{ Data = $null; Error = "YAML-Kopf nicht geschlossen (schliessendes '---' fehlt)." }
    }
    $yaml = ($lines[1..($end - 1)] -join "`n")
    try {
        $data = ConvertFrom-Yaml -Yaml $yaml
    } catch {
        return [pscustomobject]@{ Data = $null; Error = "Ungueltiges YAML: $($_.Exception.Message)" }
    }
    if ($data -isnot [System.Collections.IDictionary]) {
        return [pscustomobject]@{ Data = $null; Error = 'YAML-Kopf ist kein Schluessel-Wert-Block.' }
    }
    [pscustomobject]@{ Data = $data; Error = $null }
}

function Test-RequiredText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Data,
        [Parameter(Mandatory)][string]$Key
    )
    if (-not $Data.Contains($Key)) { return "Pflichtfeld '$Key' fehlt." }
    $value = $Data[$Key]
    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
        return "Pflichtfeld '$Key' ist leer oder kein Text."
    }
    return $null
}

function Test-SkillFrontmatter {
    <#
    .SYNOPSIS
        Prueft eine SKILL.md; liefert eine Liste von Fehlertexten (leer = in Ordnung).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $fm = Get-Frontmatter -Path $Path
    if ($fm.Error) { return @($fm.Error) }
    $errors = foreach ($key in 'name', 'description') {
        Test-RequiredText -Data $fm.Data -Key $key
    }
    # Agent-Skills-Spezifikation (agentskills.io) erlaubt 1024 Zeichen, das Plugin weniger (#319)
    $desc = "$($fm.Data['description'])"
    if ($desc.Length -gt $script:SkillDescriptionMax) {
        $errors = @($errors) + "'description' hat $($desc.Length) Zeichen, erlaubt sind $($script:SkillDescriptionMax) (#319; Spezifikation: 1024)."
    }
    @($errors | Where-Object { $_ })
}

function Get-McpToolPattern {
    <#
    .SYNOPSIS
        Liefert die Muster der gueltigen MCP-Werkzeugnamen des Plugins (Server aus .mcp.json).
    .DESCRIPTION
        Werkzeuge eines Plugin-Servers heissen mcp__plugin_<plugin>_<server>__<werkzeug>, dabei wird jedes Zeichen
        ausser A-Z, a-z, 0-9, _ und - zu _. Richtet der Nutzer denselben Server selbst ein, heissen sie
        mcp__<server>__<werkzeug>, als claude.ai-Connector mcp__claude_ai_<Anzeigename>__<werkzeug>. Unbekannte Namen
        ignorieren Claude Code und Copilot, alle Formen duerfen also nebeneinander stehen. Referenz: https://code.claude.com/docs/en/mcp#plugin-mcp-tool-names
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$PluginRoot)

    $mcpFile = Join-Path $PluginRoot '.mcp.json'
    $manifest = Join-Path $PluginRoot '.claude-plugin' 'plugin.json'
    if (-not (Test-Path -LiteralPath $mcpFile) -or -not (Test-Path -LiteralPath $manifest)) { return }
    $plugin = (Get-Content -LiteralPath $manifest -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)['name']
    foreach ($server in (Get-Content -LiteralPath $mcpFile -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)['mcpServers'].Keys) {
        $tools = if ($script:McpServerTools.ContainsKey($server)) { $script:McpServerTools[$server] -join '|' } else { '[A-Za-z0-9_-]+' }
        $prefixes = @("plugin_${plugin}_$server", $server)
        if ($script:McpConnectorNames.ContainsKey($server)) { $prefixes += "claude_ai_$($script:McpConnectorNames[$server])" }
        foreach ($prefix in $prefixes) { "^mcp__$($prefix -creplace '[^A-Za-z0-9_-]', '_')__(?:$tools|\*)$" }
    }
}

function Test-AgentTool {
    <#
    .SYNOPSIS
        Prueft das Feld 'tools' eines Agents; liefert Fehlertexte.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Data,
        [AllowNull()][AllowEmptyCollection()][string[]]$McpToolPattern = @()
    )

    # Ohne 'tools' erbt ein Subagent alle Werkzeuge, auch die schreibenden
    if (-not $Data.Contains('tools')) { return "Pflichtfeld 'tools' fehlt." }

    # Erlaubt sind YAML-Liste oder Text mit Komma; 'Agent(a, b)' zaehlt als 'Agent'
    $names = @($Data['tools'] | ForEach-Object { "$_" -replace '\([^)]*\)' -split ',' } |
        ForEach-Object { $_.Trim() } | Where-Object { $_ })

    if (-not ($names | Where-Object { $script:ClaudeCodeTools -ccontains $_ })) {
        "In 'tools' steht kein gueltiger Claude-Code-Werkzeugname (z. B. Read, Grep, Glob)."
    }
    foreach ($name in $names) {
        if ($name -clike 'mcp__*') {
            if (-not @($McpToolPattern | Where-Object { $name -cmatch $_ }).Count) {
                "Unbekanntes MCP-Werkzeug '$name' (Server aus .mcp.json und Werkzeug muessen stimmen; bei einem gueltigen Namen `$McpServerTools erweitern)."
            }
            continue
        }
        $isMcp = $name.Contains('/')
        if (-not $isMcp -and ($script:ClaudeCodeTools + $script:CopilotToolAliases) -cnotcontains $name) {
            "Unbekannter Werkzeugname '$name' (Gross-/Kleinschreibung zaehlt; nicht in der erlaubten Liste, bei einem gueltigen Namen `$ClaudeCodeTools erweitern)."
        }
        if ($script:ClaudeCodeWriteTools -ccontains $name -and $names -cnotcontains 'edit') {
            "Schreibwerkzeug '$name' ohne 'edit': Agents ohne 'edit' duerfen keine Dateien schreiben."
        }
    }
}

function Test-AgentFrontmatter {
    <#
    .SYNOPSIS
        Prueft eine Agent-Datei; liefert eine Liste von Fehlertexten (leer = in Ordnung).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$SkillNames,
        [AllowNull()][AllowEmptyCollection()][string[]]$McpToolPattern = @()
    )

    $fm = Get-Frontmatter -Path $Path
    if ($fm.Error) { return @($fm.Error) }
    $errors = @(
        foreach ($key in 'name', 'description', 'model') {
            Test-RequiredText -Data $fm.Data -Key $key
        }
        Test-AgentTool -Data $fm.Data -McpToolPattern $McpToolPattern
        $model = $fm.Data['model']
        if ($model -is [string] -and $model.Trim() -and $model -cnotmatch $script:ClaudeModelPattern) {
            "Ungueltiges Modell '$model' (erlaubt: sonnet, opus, haiku, fable, inherit oder eine Kennung wie claude-opus-5-5)."
        }
        foreach ($skill in @($fm.Data['skills'] | Where-Object { $_ })) {
            if ($SkillNames -cnotcontains $skill) { "Skill '$skill' nicht gefunden unter skills/." }
        }
    )
    @($errors | Where-Object { $_ })
}

# --- Ausfuehrung ---
$failures = [System.Collections.Generic.List[string]]::new()

$skillsDir = Join-Path $PluginRoot 'skills'
$skillFiles = @()
if (Test-Path -LiteralPath $skillsDir) {
    # Ordner ohne SKILL.md fallen sonst unbemerkt durch
    foreach ($dir in Get-ChildItem -LiteralPath $skillsDir -Directory) {
        $file = Join-Path $dir.FullName 'SKILL.md'
        if (Test-Path -LiteralPath $file) {
            $skillFiles += $file
        } else {
            $failures.Add("::error file=$($dir.FullName)::SKILL.md fehlt im Skill-Ordner.")
        }
    }
}
if ($skillFiles.Count -eq 0) {
    $failures.Add("::error::Keine Skills gefunden unter '$skillsDir'.")
}

foreach ($file in $skillFiles) {
    foreach ($err in Test-SkillFrontmatter -Path $file) {
        $failures.Add("::error file=$file::$err")
    }
}

# Summe aller Skill-Beschreibungen, gezaehlt wie die Grenze je Skill (#319)
$lengths = @(foreach ($file in $skillFiles) {
        $fm = Get-Frontmatter -Path $file
        if ($fm.Data) { [pscustomobject]@{ Name = (Split-Path -Leaf (Split-Path -Parent $file)); Length = "$($fm.Data['description'])".Length } }
    })
$total = 0
foreach ($entry in $lengths) { $total += $entry.Length }
if ($total -gt $script:SkillDescriptionTotalMax) {
    $longest = @($lengths | Sort-Object -Property @{ Expression = 'Length'; Descending = $true }, Name | Select-Object -First 5 |
            ForEach-Object { "$($_.Name) ($($_.Length))" }) -join ', '
    $failures.Add("::error::Alle Skill-descriptions zusammen haben $total Zeichen, erlaubt sind $($script:SkillDescriptionTotalMax) (#319). Laengste: $longest.")
}

$agentsDir = Join-Path $PluginRoot 'agents'
$agentFiles = @()
if (Test-Path -LiteralPath $agentsDir) {
    $agentFiles = @(Get-ChildItem -LiteralPath $agentsDir -Filter '*.md' -File -Recurse | ForEach-Object FullName)
}
if ($agentFiles.Count -eq 0) {
    $failures.Add("::error::Keine Agents gefunden unter '$agentsDir'.")
}

$skillNames = @($skillFiles | ForEach-Object { Split-Path -Leaf (Split-Path -Parent $_) })
$mcpToolPattern = @(Get-McpToolPattern -PluginRoot $PluginRoot)
foreach ($file in $agentFiles) {
    foreach ($err in Test-AgentFrontmatter -Path $file -SkillNames $skillNames -McpToolPattern $mcpToolPattern) {
        $failures.Add("::error file=$file::$err")
    }
}

Write-Output "$($skillFiles.Count) Skill-Koepfe geprueft."
Write-Output "Skill-descriptions zusammen: $total von $($script:SkillDescriptionTotalMax) Zeichen."
Write-Output "$($agentFiles.Count) Agent-Koepfe geprueft."
if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output $_ }
    Write-Output "::error::Frontmatter-Pruefung fehlgeschlagen ($($failures.Count) Fehler)."
    exit 1
}
Write-Output 'Frontmatter-Pruefung: alles in Ordnung.'
exit 0
