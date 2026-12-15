#Requires -Version 7.4

<#
.SYNOPSIS
    Misst die Groesse der Plugin-Skills und die Startlast jedes Agents.

.DESCRIPTION
    Liest skills/*/SKILL.md und agents/*.md unter -PluginRoot und liefert:
      - je Skill: Zeilen und Zeichen der SKILL.md (Kopf eingeschlossen)
      - je Agent: die Startlast, also die Summe der Zeichen aller SKILL.md,
        die der Agent unter 'skills:' nennt. Claude Code laedt diese Dateien
        beim Start des Subagents vollstaendig; Dateien unter references/
        werden erst bei Bedarf gelesen und zaehlen nicht mit.

    Zeichen werden nach dem Vereinheitlichen der Zeilenenden auf LF gezaehlt,
    damit Windows-Arbeitskopien (CRLF) und git-Stand (LF) gleich messen.

    Mit -Ref liest das Skript den Stand aus git (z. B. einen Basis-Commit)
    statt aus dem Dateisystem. So laesst sich BASE gegen HEAD vergleichen.

    Ausgabe sind Objekte (Kind = 'Skill' oder 'Agent'); Format-Table zeigt sie
    als Tabelle. Die Funktionen sind auch fuer Tests per Dot-Sourcing nutzbar
    (-NoRun).

.PARAMETER PluginRoot
    Wurzel des Plugins (enthaelt 'skills' und 'agents'), relativ zum Repo
    oder absolut.

.PARAMETER Ref
    Optional: git-Ref, dessen Stand gemessen wird. Ohne -Ref zaehlt die
    Arbeitskopie.

.PARAMETER View
    Skills, Agents oder All (Vorgabe).

.PARAMETER NoRun
    Nur die Funktionen definieren (fuer Dot-Sourcing in Tests).

.EXAMPLE
    pwsh -File scripts/Measure-SkillLoad.ps1 -PluginRoot plugins/kagents | Format-Table

.EXAMPLE
    pwsh -File scripts/Measure-SkillLoad.ps1 -PluginRoot plugins/kagents -Ref 82c7f4f -View Agents
#>
[CmdletBinding()]
param(
    [string]$PluginRoot = 'plugins/kagents',
    [string]$Ref,
    [ValidateSet('Skills', 'Agents', 'All')]
    [string]$View = 'All',
    [switch]$NoRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Zeilen und Zeichen eines Texts; CRLF zaehlt wie LF, ein Zeilenumbruch am Ende
# erzeugt keine zusaetzliche Zeile. Zeichen = .NET-String-Laenge, also UTF-16-
# Codeeinheiten: Umlaute zaehlen 1, Zeichen ausserhalb der BMP (z. B. Emoji) 2.
function Measure-SkillText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $norm = $Text -replace "`r`n", "`n"
    $lines = if ($norm.Length -eq 0) { 0 } else { ($norm.TrimEnd("`n") -split "`n").Count }
    [pscustomobject]@{ Lines = $lines; Chars = $norm.Length }
}

# Liest die Eintraege unter 'skills:' aus dem YAML-Kopf eines Agents.
# Bewusst ohne YAML-Modul, damit das Skript auch auf git-Staenden ohne
# Abhaengigkeiten laeuft. Unterstuetzt Block-Listen und [a, b].
function Get-AgentSkillList {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $lines = ($Text -replace "`r`n", "`n") -split "`n"
    if ($lines.Count -lt 2 -or $lines[0].Trim() -ne '---') { return @() }
    $result = [System.Collections.Generic.List[string]]::new()
    $inSkills = $false
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line.Trim() -eq '---') { break }
        if ($line -match '^skills:[ \t]*\[(.*)\][ \t]*$') {
            foreach ($s in $Matches[1] -split ',') {
                $n = $s.Trim().Trim('"', "'")
                if ($n) { $result.Add($n) }
            }
            $inSkills = $false
            continue
        }
        if ($line -match '^skills:[ \t]*$') { $inSkills = $true; continue }
        if ($inSkills) {
            # YAML erlaubt Listenpunkte auch ohne Einrueckung unter dem Schluessel
            if ($line -match '^[ \t]*-[ \t]+(.+?)[ \t]*$') { $result.Add($Matches[1].Trim('"', "'")); continue }
            if ($line -match '^\S') { $inSkills = $false }
        }
    }
    $result.ToArray()
}

# Liefert die Dateien (relativer Pfad -> Inhalt) aus Arbeitskopie oder git-Ref.
function Get-PluginMarkdown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$GitRef
    )
    $files = [ordered]@{}
    if (-not $GitRef) {
        $skillsDir = Join-Path $Root 'skills'
        if (Test-Path -LiteralPath $skillsDir) {
            foreach ($d in Get-ChildItem -LiteralPath $skillsDir -Directory | Sort-Object Name) {
                $f = Join-Path $d.FullName 'SKILL.md'
                if (Test-Path -LiteralPath $f -PathType Leaf) {
                    $files["skills/$($d.Name)/SKILL.md"] = Get-Content -LiteralPath $f -Raw -Encoding utf8
                }
            }
        }
        $agentsDir = Join-Path $Root 'agents'
        if (Test-Path -LiteralPath $agentsDir) {
            foreach ($a in Get-ChildItem -LiteralPath $agentsDir -File -Filter '*.md' | Sort-Object Name) {
                $files["agents/$($a.Name)"] = Get-Content -LiteralPath $a.FullName -Raw -Encoding utf8
            }
        }
        return $files
    }

    # git-Stand: Pfade relativ zum Repo bestimmen, Inhalte als UTF-8 lesen
    $repo = (& git -C $Root rev-parse --show-toplevel).Trim()
    if ($LASTEXITCODE -ne 0) { throw "Kein git-Repository: $Root" }
    $prefix = [IO.Path]::GetRelativePath($repo, (Resolve-Path -LiteralPath $Root).Path) -replace '\\', '/'
    $oldEnc = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $all = & git -C $repo ls-tree -r --name-only $GitRef -- "$prefix/skills" "$prefix/agents"
        if ($LASTEXITCODE -ne 0) { throw "git ls-tree fuer '$GitRef' fehlgeschlagen" }
        foreach ($p in $all | Sort-Object) {
            $rel = $p.Substring($prefix.Length + 1)
            if ($rel -notmatch '^skills/[^/]+/SKILL\.md$' -and $rel -notmatch '^agents/[^/]+\.md$') { continue }
            $content = (& git -C $repo show "${GitRef}:$p") -join "`n"
            if ($LASTEXITCODE -ne 0) { throw "git show ${GitRef}:$p fehlgeschlagen" }
            $files[$rel] = $content + "`n"
        }
    } finally {
        [Console]::OutputEncoding = $oldEnc
    }
    $files
}

# Misst Skills und Agents; liefert Objekte mit Kind = Skill | Agent.
function Measure-SkillLoad {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$GitRef
    )
    $files = Get-PluginMarkdown -Root $Root -GitRef $GitRef
    $skillSize = @{}
    foreach ($key in $files.Keys) {
        if ($key -match '^skills/([^/]+)/SKILL\.md$') {
            $m = Measure-SkillText -Text $files[$key]
            $skillSize[$Matches[1]] = $m
            [pscustomobject]@{ Kind = 'Skill'; Name = $Matches[1]; Lines = $m.Lines; Chars = $m.Chars; Skills = ''; Missing = '' }
        }
    }
    foreach ($key in $files.Keys) {
        if ($key -match '^agents/(.+)\.md$') {
            $name = $Matches[1] -replace '\.agent$', ''
            $list = @(Get-AgentSkillList -Text $files[$key])
            $sum = 0
            $missing = foreach ($s in $list) {
                if ($skillSize.ContainsKey($s)) { $sum += $skillSize[$s].Chars } else { $s }
            }
            [pscustomobject]@{
                Kind = 'Agent'; Name = $name; Lines = $null; Chars = $sum
                Skills = ($list -join ', '); Missing = (@($missing) -join ', ')
            }
        }
    }
}

if ($NoRun) { return }

$rows = Measure-SkillLoad -Root $PluginRoot -GitRef $Ref
switch ($View) {
    'Skills' { $rows | Where-Object Kind -eq 'Skill' }
    'Agents' { $rows | Where-Object Kind -eq 'Agent' }
    default { $rows }
}
