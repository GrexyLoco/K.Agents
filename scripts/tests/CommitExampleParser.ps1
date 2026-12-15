#Requires -Version 7.4
Set-StrictMode -Version Latest

# Parser fuer Commit-Beispiele in Markdown (#318), genutzt von
# CommitExamples.Tests.ps1 in Discovery- und Laufphase.

$script:CommitExampleMarker = '<!-- commit-msg-example -->'
$script:CommitHeaderPattern = '^(feat|fix|docs|style|refactor|perf|test|chore|ci)(\([^)]+\))?!?: \S'

function Get-CommitExampleScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $lines = ($Text -replace "`r`n", "`n") -split "`n"
    $examples = [System.Collections.Generic.List[object]]::new()
    $unmarked = [System.Collections.Generic.List[object]]::new()
    $inline   = [System.Collections.Generic.List[object]]::new()
    # Zaeune nach CommonMark: mindestens drei ` oder ~; geschlossen wird nur mit
    # demselben Zeichen in mindestens gleicher Laenge und ohne Info-Text.
    $inFence = $false; $fenceChar = ''; $fenceLen = 0
    $marked = $false; $pendingMarker = $false; $start = 0
    $block = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (-not $inFence) {
            if ($line.Trim() -eq $script:CommitExampleMarker) { $pendingMarker = $true; continue }
            if ($line -match '^ {0,3}(`{3,}|~{3,})') {
                $fence = $Matches[1]
                $inFence = $true; $fenceChar = $fence.Substring(0, 1); $fenceLen = $fence.Length
                $marked = $pendingMarker; $pendingMarker = $false
                $start = $i + 1; $block.Clear(); continue
            }
            if ($line.Trim() -ne '') { $pendingMarker = $false }
            foreach ($m in [regex]::Matches($line, '`([^`]+)`')) {
                if ($m.Groups[1].Value -match $script:CommitHeaderPattern) {
                    $inline.Add([pscustomobject]@{ Line = $i + 1; Header = $m.Groups[1].Value })
                }
            }
            continue
        }
        if ($line -match '^ {0,3}(`{3,}|~{3,})[ \t]*$' -and $Matches[1].Substring(0, 1) -eq $fenceChar -and $Matches[1].Length -ge $fenceLen) {
            $inFence = $false
            if ($marked) {
                $examples.Add([pscustomobject]@{ Line = $start; Text = ($block -join "`n") })
            } elseif ($block.Count -gt 0 -and $block[0] -match $script:CommitHeaderPattern) {
                $unmarked.Add([pscustomobject]@{ Line = $start; First = $block[0] })
            }
            continue
        }
        $block.Add($line)
    }
    $markers = @($lines | Where-Object { $_.Trim() -eq $script:CommitExampleMarker }).Count
    [pscustomobject]@{ Markers = $markers; Examples = $examples.ToArray(); Unmarked = $unmarked.ToArray(); Inline = $inline.ToArray() }
}

# Scannt alle Markdown-Dateien unter skills/ und agents/ eines Plugins.
function Get-PluginCommitExample {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PluginRoot)
    foreach ($dir in 'skills', 'agents') {
        $d = Join-Path $PluginRoot $dir
        if (-not (Test-Path -LiteralPath $d)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $d -Recurse -File -Filter '*.md' | Sort-Object FullName) {
            $scan = Get-CommitExampleScan -Text (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)
            $scan | Add-Member -NotePropertyName File -NotePropertyValue ($f.FullName.Substring($PluginRoot.Length).TrimStart('\', '/') -replace '\\', '/') -PassThru
        }
    }
}
