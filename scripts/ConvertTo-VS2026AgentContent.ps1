#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Gemeinsame Funktion fuer die Agent-Datei-Anpassung bei VS Code → VS 2026.

.DESCRIPTION
    Wird per Dot-Sourcing in Install-KAgentsVS.ps1 und Update-KAgentsVS.ps1 eingebunden.
    Transformiert Agent-Dateien fuer VS 2026 Kompatibilitaet.

    Die plattformuebergreifenden Tool-Aliase (search, read, edit, execute, web, agent)
    werden von allen Copilot-Clients (VS Code, VS 2026, JetBrains etc.) nativ
    aufgeloest und bleiben unveraendert.

    Entfernt werden die Claude-Code-Namen in 'tools' und das Feld 'model', weil VS 2026
    beide nicht kennt (siehe Kommentare unten).

    MCP-Tools (z. B. Microsoft Learn) werden automatisch entdeckt und muessen NICHT
    in der tools:-Zeile aufgefuehrt werden; die Claude-Code-Namen (mcp__...) fallen weg. GitHub laeuft ueber die gh-CLI, nicht
    ueber einen MCP-Server (#284).

    Referenz: https://docs.github.com/en/copilot/reference/custom-agents-configuration#tools
#>

Set-StrictMode -Version Latest

# Tools, die in VS 2026 entfernt werden.
# Die plattformuebergreifenden Tool Sets (search, read, edit, execute, web, agent)
# werden von VS Code, VS 2026 und JetBrains nativ aufgeloest.
# Referenz: https://docs.github.com/en/copilot/reference/custom-agents-configuration#tools
#
# Die Agent-Dateien nennen zusaetzlich die Claude-Code-Namen (#287). Fuer VS 2026 ist
# nicht dokumentiert, was mit unbekannten Namen geschieht (erwartet: ignoriert, aber
# ungeprueft); deshalb fallen sie hier weg.
# Vergleich immer mit Gross-/Kleinschreibung: 'Read' faellt weg, 'read' bleibt.
$script:VS2026DropTools = @(
    'Agent', 'Bash', 'Edit', 'Glob', 'Grep', 'PowerShell', 'Read', 'WebFetch', 'WebSearch', 'Write'
)

# Endungen der Dateien in kopierten Skills, in denen der Platzhalter ersetzt wird.
$script:VS2026TextExtensions = @('.md', '.txt', '.json', '.yml', '.yaml', '.ps1', '.psm1', '.psd1', '.xml', '.csv')

function Resolve-VS2026ToolsPath {
    <#
    .SYNOPSIS
        Loest ToolsPath zu einem absoluten Pfad auf und prueft ihn, bevor etwas geloescht oder kopiert wird (#363).

    .DESCRIPTION
        Relative Pfade (./tools) werden gegen den aktuellen Ordner aufgeloest. Der Ordner muss
        'tools' heissen. Liegt der Pfad auf oder in der Repo-Quelle der Werkzeuge (oder
        umgekehrt), bricht die Funktion ab: Sonst wuerde die Quelle geloescht.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ToolsPath,

        [string]$SourcePath
    )

    $full = [System.IO.Path]::TrimEndingDirectorySeparator($PSCmdlet.GetUnresolvedProviderPathFromPSPath($ToolsPath))
    if ((Split-Path -Leaf $full) -cne 'tools' -or -not (Split-Path -Parent $full)) {
        throw "ToolsPath muss auf einen Ordner namens 'tools' mit uebergeordnetem Ordner zeigen (die Skills rufen <Ordner>/tools/... auf): $ToolsPath"
    }

    if ($SourcePath) {
        $source = [System.IO.Path]::TrimEndingDirectorySeparator($PSCmdlet.GetUnresolvedProviderPathFromPSPath($SourcePath))
        $comparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
        $separator = [string][System.IO.Path]::DirectorySeparatorChar
        if ($full.Equals($source, $comparison) -or
            ($full + $separator).StartsWith($source + $separator, $comparison) -or
            ($source + $separator).StartsWith($full + $separator, $comparison)) {
            throw "ToolsPath darf nicht die Werkzeug-Quelle des Repos sein oder sie enthalten: $full"
        }
    }
    return $full
}

function Get-VS2026PluginRoot {
    <#
    .SYNOPSIS
        Ermittelt aus dem Zielpfad der Werkzeuge den Ordner, der 'tools' enthaelt (#363).

    .DESCRIPTION
        Der Ordner heisst immer 'tools', weil die Skills '<Platzhalter>/tools/...' aufrufen.
        Ein anderer Name bricht mit einem Fehler ab. Das Ergebnis hat Schraegstriche
        (laufen in pwsh auf allen Systemen und in den Markdown-Codebloecken).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ToolsPath
    )

    $trimmed = [System.IO.Path]::TrimEndingDirectorySeparator($ToolsPath)
    if ((Split-Path -Leaf $trimmed) -cne 'tools') {
        throw "ToolsPath muss auf einen Ordner namens 'tools' zeigen (die Skills rufen <Ordner>/tools/... auf): $ToolsPath"
    }
    $parent = Split-Path -Parent $trimmed
    if (-not $parent) {
        throw "ToolsPath braucht einen uebergeordneten Ordner: $ToolsPath"
    }
    return ($parent -replace '\\', '/')
}

function ConvertTo-VS2026PluginRootContent {
    <#
    .SYNOPSIS
        Ersetzt den Platzhalter ${CLAUDE_PLUGIN_ROOT} durch den Zielordner und entfernt den Erklaersatz (#363).

    .DESCRIPTION
        Visual Studio ersetzt den Platzhalter nicht. Die Kopie traegt deshalb den tatsaechlichen
        Pfad. Der Erklaersatz ("... setzt Claude Code beim Laden des Skills ein ...") ergibt danach
        keinen Sinn mehr und faellt samt einer anschliessenden Leerzeile weg. Gesucht wird der
        Satz, nicht eine Zeilennummer.

    .PARAMETER Content
        Textinhalt eines Skills oder Agents.

    .PARAMETER PluginRoot
        Ordner, der 'tools' enthaelt (Ergebnis von Get-VS2026PluginRoot).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory)]
        [string]$PluginRoot
    )

    $Content = [regex]::Replace(
        $Content,
        '(?m)^`\$\{CLAUDE_PLUGIN_ROOT\}` setzt Claude Code beim Laden des Skills ein\.[^\r\n]*(?:\r?\n(?:\r?\n)?|\z)',
        '')
    return $Content.Replace('${CLAUDE_PLUGIN_ROOT}', $PluginRoot)
}

function Copy-VS2026Skill {
    <#
    .SYNOPSIS
        Kopiert einen Skill-Ordner und ersetzt in seinen Textdateien den Platzhalter (#363).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$PluginRoot
    )

    # In einen vorhandenen Ordner wuerde Copy-Item hineinkopieren (security-audit/security-audit)
    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force

    foreach ($file in Get-ChildItem -LiteralPath $Destination -Recurse -File -Force) {
        if ($file.Extension -cnotin $script:VS2026TextExtensions) { continue }
        $text = Get-Content -LiteralPath $file.FullName -Raw
        if ([string]::IsNullOrEmpty($text) -or -not $text.Contains('${CLAUDE_PLUGIN_ROOT}')) { continue }
        Set-Content -LiteralPath $file.FullName -Value (ConvertTo-VS2026PluginRootContent -Content $text -PluginRoot $PluginRoot) -NoNewline
    }
}

function Copy-VS2026ToolFolder {
    <#
    .SYNOPSIS
        Ersetzt den Werkzeugordner im Ziel vollstaendig durch plugins/kagents/tools (#363).

    .DESCRIPTION
        Kopiert den ganzen Ordner unveraendert (auch Unterordner, die spaeter dazukommen).
        Der Zielordner wird vorher entfernt, damit entfallene Dateien verschwinden.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )

    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force
}

function ConvertTo-VS2026AgentContent {
    <#
    .SYNOPSIS
        Entfernt Claude-Code-Tools und das Modell aus dem Agent-Dateiinhalt fuer VS 2026.

    .PARAMETER Content
        Der vollstaendige Inhalt einer .agent.md-Datei.

    .PARAMETER PluginRoot
        Optional. Ordner, der 'tools' enthaelt; ersetzt den Platzhalter ${CLAUDE_PLUGIN_ROOT}.

    .OUTPUTS
        Den bereinigten Inhalt ohne Claude-Code-Tools und ohne 'model'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Content,

        # Ordner, der 'tools' enthaelt: ersetzt ${CLAUDE_PLUGIN_ROOT} (#363). Ohne Angabe bleibt der Platzhalter.
        [string]$PluginRoot
    )

    if ($PluginRoot) {
        $Content = ConvertTo-VS2026PluginRootContent -Content $Content -PluginRoot $PluginRoot
    }

    # 'model' nennt Claude-Code-Werte (opus, sonnet, haiku). VS 2026 verlangt ein dort
    # verfuegbares Modell; ohne das Feld gilt die Auswahl im Model Picker.
    # Nur im Kopf suchen: keine Zeile vor dem Treffer darf das schliessende '---' sein.
    # Bei einer Modellliste ('model:' mit '- name'-Folgezeilen) fallen die Folgezeilen mit weg.
    $Content = $Content -replace '\A(---\r?\n(?:(?!---).*\n)*?)model:.*\n(?:[ \t]*-[ \t][^\n]*\n)*', '$1'

    if ($Content -notmatch '(?m)^tools:\s*\[(.+)\]') {
        return $Content
    }

    $toolsLine = $Matches[0]
    $toolsList = $Matches[1]

    # Tool-Namen aus dem YAML-Array parsen und Claude-Code-Namen entfernen
    $tools = @($toolsList -split ',' | ForEach-Object {
        $_.Trim().Trim("'").Trim('"')
    } | Where-Object { $_ -and $_ -cnotin $script:VS2026DropTools -and $_ -cnotlike 'mcp__*' })

    if ($tools.Count -eq 0) {
        # Keine Tools uebrig → tools-Zeile entfernen
        return $Content.Replace($toolsLine + "`n", '').Replace($toolsLine, '')
    }

    $newToolsLine = "tools: ['" + ($tools -join "', '") + "']"
    return $Content.Replace($toolsLine, $newToolsLine)
}
