#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Commit-Beispiele in Skills und Agents muessen den eigenen Hook bestehen (#318).
# Ein Beispiel ist ein Code-Block direkt nach der Markierung
#   <!-- commit-msg-example -->
# Jeder Code-Block, der wie eine echte Commit-Nachricht beginnt, braucht die
# Markierung; Kopfzeilen in Inline-Code (`feat(x): ...`) muessen die
# Kopfzeilen-Regeln des Hooks erfuellen.

BeforeDiscovery {
    $root   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $plugin = Join-Path $root 'plugins' 'kagents'
    $marker = '<!-- commit-msg-example -->'
    $header = '^(feat|fix|docs|style|refactor|perf|test|chore|ci)(\([^)]+\))?!?: \S'

    $script:Examples = [System.Collections.Generic.List[hashtable]]::new()
    $script:Unmarked = [System.Collections.Generic.List[hashtable]]::new()
    $script:Inline   = [System.Collections.Generic.List[hashtable]]::new()

    $files = foreach ($dir in 'skills', 'agents') {
        Get-ChildItem -LiteralPath (Join-Path $plugin $dir) -Recurse -File -Filter '*.md'
    }
    foreach ($f in $files) {
        $rel   = $f.FullName.Substring($plugin.Length + 1) -replace '\\', '/'
        $lines = (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8) -replace "`r`n", "`n" -split "`n"
        $inFence = $false; $marked = $false; $pendingMarker = $false; $start = 0
        $block = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if (-not $inFence) {
                if ($line.Trim() -eq $marker) { $pendingMarker = $true; continue }
                if ($line -match '^\s*```') {
                    $inFence = $true; $marked = $pendingMarker; $pendingMarker = $false
                    $start = $i + 1; $block.Clear(); continue
                }
                if ($line.Trim() -ne '') { $pendingMarker = $false }
                foreach ($m in [regex]::Matches($line, '`([^`]+)`')) {
                    if ($m.Groups[1].Value -match $header) {
                        $script:Inline.Add(@{ File = $rel; Line = $i + 1; Header = $m.Groups[1].Value })
                    }
                }
                continue
            }
            if ($line -match '^\s*```\s*$') {
                $inFence = $false
                $text = ($block -join "`n")
                if ($marked) {
                    $script:Examples.Add(@{ File = $rel; Line = $start; Text = $text })
                } elseif ($block.Count -gt 0 -and $block[0] -match $header) {
                    $script:Unmarked.Add(@{ File = $rel; Line = $start; First = $block[0] })
                }
                continue
            }
            $block.Add($line)
        }
    }
}

BeforeAll {
    $script:Root   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Plugin = Join-Path $script:Root 'plugins' 'kagents'
    $script:Hook   = Join-Path $script:Plugin 'hooks' 'commit-msg.ps1'
    $script:Marker = '<!-- commit-msg-example -->'

    # Fuehrt den Hook in einem eigenen Prozess aus (er beendet sich mit exit).
    # Der Notausgang KAGENTS_COMMIT_BYPASS darf das Ergebnis nicht verfaelschen.
    function script:Invoke-CommitHook {
        param([Parameter(Mandatory)][string]$Message)
        $file = Join-Path $TestDrive "msg-$(New-Guid).txt"
        Set-Content -LiteralPath $file -Value $Message -NoNewline -Encoding utf8NoBOM
        $saved = $env:KAGENTS_COMMIT_BYPASS
        try {
            $env:KAGENTS_COMMIT_BYPASS = $null
            $out = & pwsh -NoProfile -File $script:Hook $file 2>&1 | ForEach-Object { "$_" }
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($out -join "`n") }
        } finally {
            $env:KAGENTS_COMMIT_BYPASS = $saved
        }
    }
}

Describe 'Commit-Beispiele bestehen hooks/commit-msg.ps1 (#318)' {

    It 'erkennt eine ungueltige Nachricht (Selbsttest der Hook-Anbindung)' {
        (Invoke-CommitHook -Message "feat(api): Grossbuchstabe`n`n- punkt`n").ExitCode | Should -Be 1
        (Invoke-CommitHook -Message "feat(api): klein`n`n- punkt`n`nRef #1`n").ExitCode | Should -Be 0
    }

    It '<File> enthaelt mindestens ein markiertes Beispiel' -ForEach @(
        @{ File = 'skills/conventional-commits/SKILL.md' }
        @{ File = 'skills/git-forensics/SKILL.md' }
        @{ File = 'agents/commit-messenger.agent.md' }
    ) {
        $text = Get-Content -LiteralPath (Join-Path $script:Plugin $File) -Raw -Encoding utf8
        $text | Should -Match ([regex]::Escape($script:Marker))
    }

    It '<File>:<Line> besteht den Hook' -ForEach $script:Examples {
        $r = Invoke-CommitHook -Message ($Text + "`n")
        $r.Output | Should -Not -Match 'COMMIT ABGELEHNT'
        $r.ExitCode | Should -Be 0
    }

    It '<File>:<Line> ist als Beispiel markiert (<First>)' -ForEach $script:Unmarked {
        "$File`:$Line ohne $script:Marker" | Should -BeNullOrEmpty
    }

    It '<File>:<Line> Kopfzeile <Header> erfuellt die Hook-Regeln' -ForEach $script:Inline {
        $r = Invoke-CommitHook -Message "$Header`n`n- beispiel`n"
        $r.Output | Should -Not -Match 'COMMIT ABGELEHNT'
        $r.ExitCode | Should -Be 0
    }
}
