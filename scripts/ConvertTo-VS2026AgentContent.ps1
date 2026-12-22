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

function Resolve-VS2026LinkedPath {
    <#
    .SYNOPSIS
        Loest Links (Junctions, symbolische Links) in einem Pfad zu ihrem echten Ziel auf (#375).

    .DESCRIPTION
        Jeder vorhandene Abschnitt wird von der Wurzel an geprueft: Der gefaehrliche Link sitzt oft
        auf einem uebergeordneten Ordner, waehrend 'tools' selbst noch fehlt. Relative Linkziele
        werden gegen den Ordner des Links gerechnet, Ketten von Links werden verfolgt (mit Obergrenze
        gegen Zyklen). Vorhandene Abschnitte erhalten ihren echten Namen auf der Platte (8.3-Kurznamen,
        Schreibweise). Nicht vorhandene Restabschnitte bleiben unveraendert. Laesst sich ein
        vorhandener Abschnitt nicht aufloesen, bricht die Funktion mit einem Fehler ab.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $maxLinks = 40
    $separators = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $links = 0
    $Path = [System.IO.Path]::GetFullPath($Path)
    $resolved = [System.IO.Path]::GetPathRoot($Path)
    $pending = [System.Collections.Generic.Queue[string]]::new(
        [string[]]@($Path.Substring($resolved.Length).Split($separators, [System.StringSplitOptions]::RemoveEmptyEntries)))

    while ($pending.Count -gt 0) {
        $segment = $pending.Dequeue()
        $candidate = Join-Path $resolved $segment
        try {
            $exists = $false
            $target = [System.IO.FileInfo]::new($candidate).LinkTarget
            $exists = $target -or [System.IO.Path]::Exists($candidate)
            if ($exists) {
                # 8.3-Kurznamen (Windows) loest GetFullPath oben auf (muss bleiben); die Aufzaehlung hier gleicht
                # nur die Schreibweise an den Namen auf der Platte an (Windows, macOS) und bricht bei 0 oder
                # mehr als 1 Treffer ab. Platzhalterzeichen im Namen (Linux erlaubt * und ?) duerfen nie als
                # Suchmuster wirken: dann wird der Elternordner aufgelistet.
                $entries = @(if ($segment.IndexOfAny([char[]]@('*', '?')) -ge 0) {
                    @([System.IO.Directory]::GetFileSystemEntries($resolved) |
                        Where-Object { [System.IO.Path]::GetFileName($_) -ceq $segment })
                } else {
                    @([System.IO.Directory]::GetFileSystemEntries($resolved, $segment))
                })
            }
        } catch {
            throw "Pfad laesst sich nicht aufloesen (Link-Pruefung): $candidate ($($_.Exception.Message))"
        }
        if ($exists) {
            if ($entries.Count -ne 1) {
                throw "Pfad laesst sich nicht aufloesen (Abschnitt nicht eindeutig, $($entries.Count) Treffer): $candidate"
            }
            $candidate = Join-Path $resolved ([System.IO.Path]::GetFileName($entries[0]))
        }
        if (-not $target) {
            $resolved = $candidate
            continue
        }

        $links++
        if ($links -gt $maxLinks) {
            throw "Pfad laesst sich nicht aufloesen (mehr als $maxLinks Links, Zyklus?): $Path"
        }
        $target = [System.IO.Path]::GetFullPath($target, $resolved)
        $targetRoot = [System.IO.Path]::GetPathRoot($target)
        $rest = @($target.Substring($targetRoot.Length).Split($separators, [System.StringSplitOptions]::RemoveEmptyEntries)) + @($pending)
        $resolved = $targetRoot
        $pending = [System.Collections.Generic.Queue[string]]::new([string[]]$rest)
    }
    return [System.IO.Path]::TrimEndingDirectorySeparator($resolved)
}

function Test-VS2026PathOverlap {
    <#
    .SYNOPSIS
        Prueft per Textvergleich, ob zwei (bereits aufgeloeste) Pfade gleich sind oder einer im anderen liegt (#379).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$PathA,

        [Parameter(Mandatory)]
        [string]$PathB
    )

    $comparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    $separator = [string][System.IO.Path]::DirectorySeparatorChar
    # Eine Laufwerks- oder Dateisystemwurzel (C:\, /) endet schon auf den Trenner: nicht doppelt anhaengen
    $withA = if ($PathA.EndsWith($separator, $comparison)) { $PathA } else { $PathA + $separator }
    $withB = if ($PathB.EndsWith($separator, $comparison)) { $PathB } else { $PathB + $separator }
    return ($PathA.Equals($PathB, $comparison) -or
        $withA.StartsWith($withB, $comparison) -or
        $withB.StartsWith($withA, $comparison))
}

function Test-VS2026ProbeVisible {
    <#
    .SYNOPSIS
        Legt eine Probe-Datei in einem Ordner an und sucht sie unter einer Wurzel (#379).

    .DESCRIPTION
        Liefert $true, wenn die Probe unter der Wurzel auftaucht (der Ordner ist dann ueber einen zweiten
        Namen Teil der Wurzel). Anlegen und Loeschen laufen mit .NET und nicht mit New-Item/Remove-Item:
        Die Aufrufer laufen mit -WhatIf, und $WhatIfPreference wuerde New-Item unterdruecken; die Probe
        fehlte, die Suche fiele stumm durch. Die Suche folgt keinen Links. Laesst sich die Probe nicht
        anlegen oder die Wurzel nicht durchsuchen, bricht die Funktion ab (lieber abbrechen als durchlassen).
        Die Probe wird in jedem Fall wieder geloescht.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$ProbeFolder,

        [Parameter(Mandatory)]
        [string]$SearchRoot
    )

    $name = ".kagents-toolspath-probe-$([guid]::NewGuid().ToString('N'))"
    $probe = Join-Path $ProbeFolder $name
    try {
        try {
            [System.IO.File]::WriteAllText($probe, 'kagents toolspath probe')
        } catch {
            throw "Quellschutz: Probe-Datei laesst sich nicht anlegen, Abbruch (lieber abbrechen als durchlassen; wahrscheinlich fehlt der Ordner oder ist nicht beschreibbar): $probe ($($_.Exception.Message))"
        }
        try {
            $found = @(Get-ChildItem -LiteralPath $SearchRoot -Recurse -Force -Filter $name -ErrorAction Stop)
        } catch {
            throw "Quellschutz: Suche nach der Probe-Datei unter '$SearchRoot' ist fehlgeschlagen, Abbruch: $($_.Exception.Message)"
        }
        return ($found.Count -gt 0)
    } finally {
        try {
            [System.IO.File]::Delete($probe)
        } catch {
            Write-Warning "Probe-Datei laesst sich nicht loeschen, bitte entfernen: $probe ($($_.Exception.Message))"
        }
    }
}

function Resolve-VS2026ToolsPath {
    <#
    .SYNOPSIS
        Loest ToolsPath zu einem absoluten Pfad auf und prueft ihn, bevor etwas geloescht oder kopiert wird (#363).

    .DESCRIPTION
        Relative Pfade (./tools) werden gegen den aktuellen Ordner aufgeloest. Der Ordner muss
        'tools' heissen. Liegt der Pfad auf oder in der Repo-Quelle der Werkzeuge (oder
        umgekehrt), bricht die Funktion ab: Sonst wuerde die Quelle geloescht. Verglichen werden
        die Pfade mit aufgeloesten Links (Resolve-VS2026LinkedPath, #375); zurueckgegeben wird der
        Pfad, den der Nutzer gemeint hat.

        Mit -RepoRoot (die Aufrufer uebergeben immer die Repo-Wurzel) gilt zusaetzlich (#379):
        1. Textvergleich gegen die Repo-Wurzel in beide Richtungen: ToolsPath darf nicht die Repo-Wurzel
           sein, nicht darin liegen und sie nicht enthalten (sonst loescht der Installer beliebige
           Repo-Ordner).
        2. Probe-Datei gegen einen zweiten Namen ohne Link (subst, eingehaengte Volumes, Bind-Mounts):
           (a) Probe in ToolsPath (oder, falls es ihn nicht gibt, im naechsten vorhandenen Elternordner)
           anlegen und unter RepoRoot rekursiv suchen; gefunden -> Abbruch. (b) Existiert ToolsPath:
           Probe in RepoRoot anlegen und unter ToolsPath suchen; gefunden -> Abbruch. Die Probe heisst
           '.kagents-toolspath-probe-<Guid>', laeuft auch bei -WhatIf und wird immer geloescht.
           Laesst sie sich nicht anlegen, bricht die Funktion ab.
        Ohne -RepoRoot bleibt es bei der Pruefung gegen SourcePath.

        Restrisiko: Eingehaengte Volumes sind nicht durch einen eigenen Test abgedeckt (brauchen
        Adminrechte, in CI nicht testbar), werden aber vom selben Probe-Mechanismus erfasst. Links
        innerhalb des Repos und innerhalb von ToolsPath (Junction oder Symlink in ToolsPath, der ins
        Repo zeigt) werden bei der Suche nicht verfolgt. Der Installer legt kurz eine
        Probe-Datei in ToolsPath (bzw. dessen Elternordner) und in der Repo-Wurzel an.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ToolsPath,

        [string]$SourcePath,

        [string]$RepoRoot
    )

    $full = [System.IO.Path]::TrimEndingDirectorySeparator($PSCmdlet.GetUnresolvedProviderPathFromPSPath($ToolsPath))
    if ((Split-Path -Leaf $full) -cne 'tools' -or -not (Split-Path -Parent $full)) {
        throw "ToolsPath muss auf einen Ordner namens 'tools' mit uebergeordnetem Ordner zeigen (die Skills rufen <Ordner>/tools/... auf): $ToolsPath"
    }

    $realFull = $null
    if ($SourcePath) {
        $source = [System.IO.Path]::TrimEndingDirectorySeparator($PSCmdlet.GetUnresolvedProviderPathFromPSPath($SourcePath))
        $realFull = Resolve-VS2026LinkedPath -Path $full
        $realSource = Resolve-VS2026LinkedPath -Path $source
        if (Test-VS2026PathOverlap -PathA $realFull -PathB $realSource) {
            throw "ToolsPath darf nicht die Werkzeug-Quelle des Repos sein oder sie enthalten: $full"
        }
    }

    if ($RepoRoot) {
        $repo = [System.IO.Path]::TrimEndingDirectorySeparator($PSCmdlet.GetUnresolvedProviderPathFromPSPath($RepoRoot))
        if (-not $realFull) { $realFull = Resolve-VS2026LinkedPath -Path $full }
        $realRepo = Resolve-VS2026LinkedPath -Path $repo
        if (Test-VS2026PathOverlap -PathA $realFull -PathB $realRepo) {
            throw "ToolsPath darf nicht die Repo-Wurzel sein, darin liegen oder sie enthalten (Quellschutz): $full"
        }

        # Probe (a): ToolsPath (oder naechster vorhandener Elternordner) liegt ueber einen zweiten Namen im Repo
        $probeFolder = $full
        while (-not [System.IO.Directory]::Exists($probeFolder)) {
            $parent = Split-Path -Parent $probeFolder
            if (-not $parent -or $parent -ceq $probeFolder) {
                throw "Quellschutz: kein vorhandener Ordner oberhalb von ToolsPath gefunden, Abbruch: $full"
            }
            $probeFolder = $parent
        }
        if (Test-VS2026ProbeVisible -ProbeFolder $probeFolder -SearchRoot $repo) {
            throw "ToolsPath liegt ueber einen zweiten Namen (Laufwerk, Mount) im Repo, Abbruch (Quellschutz): $full"
        }

        # Probe (b): das Repo liegt ueber einen zweiten Namen in ToolsPath
        if ([System.IO.Directory]::Exists($full) -and (Test-VS2026ProbeVisible -ProbeFolder $repo -SearchRoot $full)) {
            throw "Das Repo liegt ueber einen zweiten Namen (Laufwerk, Mount) in ToolsPath, Abbruch (Quellschutz): $full"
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
