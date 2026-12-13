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

    Beide IDEs (VS Code + VS 2026) nutzen dieselben MCP Server:
      - GitHub MCP     (Issues, PRs, Repos, Advisory Database)
      - NuGet MCP      (Package-Versionen, Kompatibilitaet, CVEs)
      - Microsoft Learn MCP (Docs-Suche, API-Referenzen, Code-Beispiele)

    MCP-Tools werden automatisch entdeckt und muessen NICHT in der
    tools:-Zeile aufgefuehrt werden. Seit der Umstellung auf MCP-basiertes
    GitHub werden keine VS Code-spezifischen Tools mehr verwendet.

    Referenz: https://docs.github.com/en/copilot/reference/custom-agents-configuration#tools
#>

Set-StrictMode -Version Latest

# Tools, die in VS 2026 entfernt werden.
# Die plattformuebergreifenden Tool Sets (search, read, edit, execute, web, agent)
# werden von VS Code, VS 2026 und JetBrains nativ aufgeloest.
# Referenz: https://docs.github.com/en/copilot/reference/custom-agents-configuration#tools
#
# Die Agent-Dateien nennen zusaetzlich die Claude-Code-Namen (#287). Fuer VS 2026 ist
# nicht dokumentiert, was mit unbekannten Namen geschieht; deshalb fallen sie hier weg.
# Vergleich immer mit Gross-/Kleinschreibung: 'Read' faellt weg, 'read' bleibt.
$script:VS2026DropTools = @(
    'Agent', 'Bash', 'Edit', 'Glob', 'Grep', 'PowerShell', 'Read', 'WebFetch', 'WebSearch', 'Write'
)

function ConvertTo-VS2026AgentContent {
    <#
    .SYNOPSIS
        Entfernt Claude-Code-Tools und das Modell aus dem Agent-Dateiinhalt fuer VS 2026.

    .PARAMETER Content
        Der vollstaendige Inhalt einer .agent.md-Datei.

    .OUTPUTS
        Den bereinigten Inhalt ohne Claude-Code-Tools und ohne 'model'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Content
    )

    # 'model' nennt Claude-Code-Werte (opus, sonnet, haiku). VS 2026 verlangt ein dort
    # verfuegbares Modell; ohne das Feld gilt die Auswahl im Model Picker.
    # Nur im Kopf suchen: keine Zeile vor dem Treffer darf das schliessende '---' sein.
    $Content = $Content -replace '\A(---\r?\n(?:(?!---).*\n)*?)model:.*\n', '$1'

    if ($Content -notmatch '(?m)^tools:\s*\[(.+)\]') {
        return $Content
    }

    $toolsLine = $Matches[0]
    $toolsList = $Matches[1]

    # Tool-Namen aus dem YAML-Array parsen und Claude-Code-Namen entfernen
    $tools = @($toolsList -split ',' | ForEach-Object {
        $_.Trim().Trim("'").Trim('"')
    } | Where-Object { $_ -and $_ -cnotin $script:VS2026DropTools })

    if ($tools.Count -eq 0) {
        # Keine Tools uebrig → tools-Zeile entfernen
        return $Content.Replace($toolsLine + "`n", '').Replace($toolsLine, '')
    }

    $newToolsLine = "tools: ['" + ($tools -join "', '") + "']"
    return $Content.Replace($toolsLine, $newToolsLine)
}
