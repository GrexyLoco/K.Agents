#Requires -Version 7.4
Set-StrictMode -Version Latest

# Pruefregeln fuer Skill-Struktur, Verweise, Zaehler und Agent-Startlast (#318),
# genutzt von SkillStructure.Tests.ps1. Jede Funktion liefert die Verstoesse als
# Texte; eine leere Ausgabe heisst bestanden. Die Funktionen nehmen Wurzelpfade
# entgegen, damit die Tests sie auch an kaputten Fixtures pruefen koennen.

. (Join-Path $PSScriptRoot '..' 'Measure-SkillLoad.ps1') -NoRun

$script:NamePattern = '[a-z0-9]+(?:-[a-z0-9]+)+'

# Liefert die Zeilen eines Markdown-Texts; Zeilen in Codebloecken (und die
# Zaunzeilen selbst) werden leer. Zaeune nach CommonMark wie im Commit-Parser.
function Get-MarkdownProseLine {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $lines = ($Text -replace "`r`n", "`n") -split "`n"
    $inFence = $false; $fenceChar = ''; $fenceLen = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (-not $inFence) {
            if ($line -match '^ {0,3}(`{3,}|~{3,})') {
                $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); $fenceLen = $Matches[1].Length
                $lines[$i] = ''
            }
            continue
        }
        if ($line -match '^ {0,3}(`{3,}|~{3,})[ \t]*$' -and $Matches[1].Substring(0, 1) -eq $fenceChar -and $Matches[1].Length -ge $fenceLen) {
            $inFence = $false
        }
        $lines[$i] = ''
    }
    , $lines
}

function Get-SkillDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PluginRoot)
    $d = Join-Path $PluginRoot 'skills'
    if (-not (Test-Path -LiteralPath $d)) { return @() }
    @(Get-ChildItem -LiteralPath $d -Directory | Sort-Object Name)
}

function Get-AgentName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PluginRoot)
    $d = Join-Path $PluginRoot 'agents'
    if (-not (Test-Path -LiteralPath $d)) { return @() }
    @(Get-ChildItem -LiteralPath $d -File -Filter '*.md' | ForEach-Object { $_.Name -replace '(\.agent)?\.md$', '' })
}

# (0) Der gepruefte Stand ist nicht leer: genau so viele Skill-Ordner und Agents wie erwartet.
function Get-PluginPopulationViolation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [Parameter(Mandatory)][int]$SkillCount,
        [Parameter(Mandatory)][int]$AgentCount
    )
    $skills = @(Get-SkillDirectory -PluginRoot $PluginRoot).Count
    $agents = @(Get-AgentName -PluginRoot $PluginRoot).Count
    if ($skills -ne $SkillCount) { "$skills Skills statt $SkillCount unter $PluginRoot" }
    if ($agents -ne $AgentCount) { "$agents Agents statt $AgentCount unter $PluginRoot" }
}

# (1) Groesse: jede SKILL.md hoechstens $MaxLines Zeilen und $MaxChars Zeichen;
# Skills in $Ratchet duerfen ihre dort eingetragene Groesse nicht ueberschreiten.
function Get-SkillSizeViolation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [Parameter(Mandatory)][hashtable]$Ratchet,
        [int]$MaxLines = 150,
        [int]$MaxChars = 4500
    )
    $names = @()
    foreach ($dir in Get-SkillDirectory -PluginRoot $PluginRoot) {
        $names += $dir.Name
        $file = Join-Path $dir.FullName 'SKILL.md'
        if (-not (Test-Path -LiteralPath $file)) { "$($dir.Name): SKILL.md fehlt"; continue }
        $m = Measure-SkillText -Text (Get-Content -LiteralPath $file -Raw -Encoding utf8)
        if ($Ratchet.ContainsKey($dir.Name)) {
            $r = $Ratchet[$dir.Name]
            if ($m.Lines -gt $r.Lines -or $m.Chars -gt $r.Chars) {
                "$($dir.Name): $($m.Lines) Zeilen / $($m.Chars) Zeichen, Obergrenze (Ratchet) $($r.Lines) / $($r.Chars)"
            }
        } elseif ($m.Lines -gt $MaxLines -or $m.Chars -gt $MaxChars) {
            "$($dir.Name): $($m.Lines) Zeilen / $($m.Chars) Zeichen, erlaubt $MaxLines / $MaxChars"
        }
    }
    foreach ($k in $Ratchet.Keys) {
        if ($names -notcontains $k) { "Ratchet-Eintrag ohne Skill-Ordner: $k" }
    }
}

# Relative Markdown-Links ausserhalb von Codebloecken und Inline-Code.
function Get-RelativeLink {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    foreach ($line in Get-MarkdownProseLine -Text $Text) {
        $prose = $line -replace '`[^`]*`', ''
        foreach ($m in [regex]::Matches($prose, '\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')) {
            $target = $m.Groups[1].Value
            if ($target -match '^[a-zA-Z][a-zA-Z0-9+.-]*:' -or $target.StartsWith('#') -or $target.StartsWith('${')) { continue }
            $target
        }
    }
}

# (2) references/: eine Ebene tief, jede Datei aus SKILL.md verlinkt, Inhaltsverzeichnis
# ab $TocThreshold Zeilen; alle relativen Links in Skills (und Agents) loesen auf.
function Get-ReferenceViolation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [int]$TocThreshold = 100
    )
    $files = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    foreach ($dir in Get-SkillDirectory -PluginRoot $PluginRoot) {
        $skillFile = Join-Path $dir.FullName 'SKILL.md'
        $skillText = if (Test-Path -LiteralPath $skillFile) { Get-Content -LiteralPath $skillFile -Raw -Encoding utf8 } else { '' }
        if ($skillText) { $files.Add((Get-Item -LiteralPath $skillFile)) }
        $refDir = Join-Path $dir.FullName 'references'
        if (-not (Test-Path -LiteralPath $refDir)) { continue }
        foreach ($sub in Get-ChildItem -LiteralPath $refDir -Directory) {
            "$($dir.Name)/references/$($sub.Name): Unterordner nicht erlaubt (eine Ebene tief)"
        }
        $linked = @(Get-RelativeLink -Text $skillText | ForEach-Object { ($_ -replace '#.*$', '') -replace '^\./', '' })
        foreach ($ref in Get-ChildItem -LiteralPath $refDir -File) {
            $rel = "references/$($ref.Name)"
            if ($linked -notcontains $rel) { "$($dir.Name)/${rel}: nicht aus SKILL.md verlinkt" }
            if ($ref.Extension -ne '.md') { continue }
            $files.Add($ref)
            $lines = (Get-Content -LiteralPath $ref.FullName -Raw -Encoding utf8) -replace "`r`n", "`n"
            $all = $lines.TrimEnd("`n") -split "`n"
            if ($all.Count -gt $TocThreshold) {
                $head = $all | Select-Object -First 15
                if (-not ($head -match '^#{2,3} (Inhalt|Inhaltsverzeichnis|Contents)\s*$')) {
                    "$($dir.Name)/${rel}: $($all.Count) Zeilen ohne Inhaltsverzeichnis ('## Inhalt' in den ersten 15 Zeilen)"
                }
            }
        }
    }
    $agentsDir = Join-Path $PluginRoot 'agents'
    if (Test-Path -LiteralPath $agentsDir) {
        foreach ($a in Get-ChildItem -LiteralPath $agentsDir -File -Filter '*.md') { $files.Add($a) }
    }
    $root = (Resolve-Path -LiteralPath $PluginRoot).ProviderPath
    foreach ($f in $files) {
        foreach ($target in Get-RelativeLink -Text (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)) {
            $path = [uri]::UnescapeDataString(($target -replace '#.*$', ''))
            if (-not $path) { continue }
            if (-not (Test-Path -LiteralPath (Join-Path $f.DirectoryName $path))) {
                $shown = [IO.Path]::GetRelativePath($root, $f.FullName) -replace '\\', '/'
                "${shown}: Link '$target' loest nicht auf"
            }
        }
    }
}

# (3) Skill-Namen in Agents, Skills und Doku: 'use X' / 'load X' muss ein Skill oder
# Agent sein, 'skills/X/' ein Skill; in Doku-Dateien jeder Name in Backticks auf Zeilen,
# die von Skills handeln. Der Abschnitt "Zusammengelegte Skills" nennt absichtlich alte
# Namen; dort muss links ein entfernter und rechts ein vorhandener Skill stehen.
function Get-UnknownSkillReference {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [string[]]$DocFile = @()
    )
    $skills = @(Get-SkillDirectory -PluginRoot $PluginRoot | ForEach-Object Name)
    $agents = @(Get-AgentName -PluginRoot $PluginRoot)
    $root = (Resolve-Path -LiteralPath $PluginRoot).ProviderPath
    $pluginFiles = foreach ($dir in 'skills', 'agents') {
        $d = Join-Path $PluginRoot $dir
        if (Test-Path -LiteralPath $d) { Get-ChildItem -LiteralPath $d -Recurse -File -Filter '*.md' }
    }
    foreach ($f in $pluginFiles) {
        $shown = [IO.Path]::GetRelativePath($root, $f.FullName) -replace '\\', '/'
        $lines = Get-MarkdownProseLine -Text (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)
        for ($i = 0; $i -lt $lines.Count; $i++) {
            foreach ($m in [regex]::Matches($lines[$i], "\b(?:use|load|Use|Load|USE|LOAD) ($script:NamePattern)\b")) {
                $n = $m.Groups[1].Value
                if ($skills -notcontains $n -and $agents -notcontains $n) { "${shown}:$($i + 1): unbekannter Skill '$n'" }
            }
            foreach ($m in [regex]::Matches($lines[$i], "skills/($script:NamePattern)/")) {
                $n = $m.Groups[1].Value
                if ($skills -notcontains $n) { "${shown}:$($i + 1): unbekannter Skill '$n'" }
            }
        }
    }
    foreach ($doc in $DocFile) {
        if (-not (Test-Path -LiteralPath $doc)) { "${doc}: Datei fehlt"; continue }
        $shown = Split-Path -Leaf (Split-Path -Parent $doc)
        $shown = "$shown/$(Split-Path -Leaf $doc)"
        $lines = Get-MarkdownProseLine -Text (Get-Content -LiteralPath $doc -Raw -Encoding utf8)
        $heading = ''
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($line -match '^#{1,6} (.+)$') { $heading = $Matches[1]; continue }
            if ($heading -match 'Zusammengelegte Skills') {
                if ($line -match '^\|\s*`(?<old>[^`]+)`\s*\|\s*(?<new>[^|]+)\|') {
                    $old = $Matches['old']; $new = $Matches['new']
                    if ($skills -contains $old) { "${shown}:$($i + 1): '$old' steht als entfernt, existiert aber" }
                    foreach ($m in [regex]::Matches($new, '`([^`]+)`')) {
                        if ($skills -notcontains $m.Groups[1].Value) { "${shown}:$($i + 1): Ziel '$($m.Groups[1].Value)' existiert nicht" }
                    }
                }
                continue
            }
            $aboutSkills = $line -match 'Skill' -or ($line.StartsWith('|') -and $heading -match 'Skill')
            if (-not $aboutSkills) { continue }
            foreach ($m in [regex]::Matches($line, "``($script:NamePattern)``")) {
                $n = $m.Groups[1].Value
                if ($skills -notcontains $n -and $agents -notcontains $n) { "${shown}:$($i + 1): unbekannter Skill '$n'" }
            }
        }
    }
}

# (4) Skill-Zahl in Doku und Manifesten = Zahl der Skill-Ordner. $Rule: Liste von
# @{ File = <Pfad>; Pattern = <Regex mit einer Gruppe> }; jede Regel muss treffen.
function Get-SkillCountMismatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [Parameter(Mandatory)][object[]]$Rule,
        [string]$CopilotManifest
    )
    $count = @(Get-SkillDirectory -PluginRoot $PluginRoot).Count
    foreach ($r in $Rule) {
        if (-not (Test-Path -LiteralPath $r.File)) { "$($r.File): Datei fehlt"; continue }
        $text = Get-Content -LiteralPath $r.File -Raw -Encoding utf8
        $hits = [regex]::Matches($text, $r.Pattern)
        $leaf = Split-Path -Leaf $r.File
        if ($hits.Count -eq 0) { "${leaf}: Muster '$($r.Pattern)' trifft nicht"; continue }
        foreach ($h in $hits) {
            if ([int]$h.Groups[1].Value -ne $count) { "${leaf}: '$($h.Value)' statt $count" }
        }
    }
    if ($CopilotManifest) {
        $listed = @((Get-Content -LiteralPath $CopilotManifest -Raw | ConvertFrom-Json).skills | ForEach-Object { ($_ -replace '\\', '/') -replace '^.*/', '' })
        $actual = @(Get-SkillDirectory -PluginRoot $PluginRoot | ForEach-Object Name)
        foreach ($n in $actual) { if ($listed -notcontains $n) { "plugin.json (Copilot): Skill '$n' fehlt in 'skills'" } }
        foreach ($n in $listed) { if ($actual -notcontains $n) { "plugin.json (Copilot): '$n' ist kein Skill-Ordner" } }
    }
}

# Zeichen des Agent-Koerpers (nach dem schliessenden '---' des Kopfs), LF-normalisiert.
function Measure-AgentBody {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $n = $Text -replace "`r`n", "`n"
    if ($n -match '(?s)^---\n.*?\n---\n(.*)$') { return $Matches[1].Length }
    $n.Length
}

# (5) Startlast je Agent = Zeichen aller unter 'skills:' genannten SKILL.md + Koerper.
# Jeder Agent braucht einen Eintrag in $Budget und darf ihn nicht ueberschreiten.
function Get-AgentLoadViolation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PluginRoot,
        [Parameter(Mandatory)][hashtable]$Budget
    )
    $rows = @(Measure-SkillLoad -Root $PluginRoot | Where-Object Kind -eq 'Agent')
    $agentsDir = Join-Path $PluginRoot 'agents'
    foreach ($a in $rows) {
        if ($a.Missing) { "$($a.Name): Skill(s) nicht gefunden: $($a.Missing)"; continue }
        $file = Get-ChildItem -LiteralPath $agentsDir -File -Filter '*.md' |
            Where-Object { ($_.Name -replace '(\.agent)?\.md$', '') -eq $a.Name } | Select-Object -First 1
        $total = $a.Chars + (Measure-AgentBody -Text (Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8))
        if (-not $Budget.ContainsKey($a.Name)) { "$($a.Name): kein Budget-Eintrag (Startlast $total)"; continue }
        if ($total -gt $Budget[$a.Name]) { "$($a.Name): Startlast $total > Budget $($Budget[$a.Name])" }
    }
}
