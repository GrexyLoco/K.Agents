#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Tests fuer #304: der releaseflow-guardrail reagiert auf ausgefuehrte Befehle, nicht auf Text.
.DESCRIPTION
    Die Faelle stehen in releaseflow-guardrail.cases.txt. gh ist durch Fake-Gh.ps1 ersetzt, das echte GitHub wird nie
    angesprochen. Alle Faelle laufen einmal parallel in BeforeAll durch den Hook.
#>

BeforeDiscovery {
    $cases = [System.Collections.Generic.List[hashtable]]::new()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'releaseflow-guardrail.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -match '^\[(?:(?:ps|both)-)?(?:block|allow)\]$') { $section = $line.Trim('[', ']'); continue }
        foreach ($tool in 'Bash', 'PowerShell') {
            if ($section -notlike 'both-*' -and ($tool -eq 'PowerShell') -ne ($section -like 'ps-*')) { continue }
            $cases.Add(@{ Id = $cases.Count; Cmd = $line; Tool = $tool; Block = $section -like '*block' })
        }
    }
    $script:Cases = $cases
}

BeforeAll {
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $script:PrevPath = $env:PATH
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-cmd-$(New-Guid)"
    $script:FakeBin = Join-Path $script:TempRoot 'bin'
    New-Item -ItemType Directory -Path $script:FakeBin -Force | Out-Null
    $env:CLAUDE_PLUGIN_ROOT = Join-Path $script:TempRoot 'plugin-root'
    $env:CLAUDE_PLUGIN_DATA = Join-Path $script:TempRoot 'plugin-data'
    Remove-Item Env:RELEASEFLOW_BYPASS -ErrorAction SilentlyContinue
    $script:GuardPath = (Resolve-Path (Join-Path $PSScriptRoot '..' 'releaseflow-guardrail.ps1')).Path

    Copy-Item (Join-Path $PSScriptRoot 'Fake-Gh.ps1') (Join-Path $script:FakeBin 'Fake-Gh.ps1')
    if ($IsWindows) {
        Copy-Item (Join-Path $PSScriptRoot 'Fake-Gh.ps1') (Join-Path $script:FakeBin 'gh.ps1')
    } else {
        $shim = Join-Path $script:FakeBin 'gh'
        Set-Content -LiteralPath $shim -Encoding utf8NoBOM -Value @('#!/bin/sh', 'exec pwsh -NoProfile -NonInteractive -File "$(dirname "$0")/Fake-Gh.ps1" "$@"')
        chmod +x $shim
    }
    $script:DataFile = Join-Path $script:TempRoot 'scenario.json'
    function script:Set-Scenario([string]$Name, [hashtable]$PrBases = @{}) {
        $scenario = . (Join-Path $PSScriptRoot 'train-scenarios.ps1') | Where-Object { $_.Name -eq $Name }
        $scenario.Data['prBases'] = $PrBases
        $scenario.Data['calls'] = Join-Path $script:TempRoot 'calls.log'
        $scenario.Data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:DataFile -Encoding utf8
    }
    Set-Scenario 'Milestone ohne Draft'
    $env:KAGENTS_FAKE_GH_DATA = $script:DataFile
    $env:PATH = $script:FakeBin + [System.IO.Path]::PathSeparator + $env:PATH

    function script:New-Repo([string]$Name, [string]$Branch, [switch]$NoMarker) {
        $path = Join-Path $script:TempRoot $Name
        New-Item -ItemType Directory -Path (Join-Path $path '.github'), (Join-Path $path 'src') -Force | Out-Null
        if (-not $NoMarker) { Set-Content -LiteralPath (Join-Path $path '.github' 'releaseflow.json') -Value '{}' }
        Set-Content -LiteralPath (Join-Path $path 'README.md') -Value '# test'
        git -C $path init --quiet 2>$null | Out-Null
        git -C $path add . 2>$null | Out-Null
        git -C $path -c user.email=test@test.com -c user.name=Test commit -m init --quiet 2>$null | Out-Null
        git -C $path checkout -B $Branch --quiet 2>$null | Out-Null
        git -C $path remote add origin 'https://github.com/Owner/Repo.git' 2>$null | Out-Null
        $path
    }
    $script:Repo = New-Repo 'repo' 'feature/x'
    $script:Other = New-Repo 'other' 'feature/y'
    $script:Master = New-Repo 'main' 'master'
    $script:Release = New-Repo 'rel' 'release/v1.0.0'
    $script:Plain = New-Repo 'plain' 'feature/z' -NoMarker

    function script:ConvertTo-HookInput([string]$Command, [string]$ToolName, [string]$Cwd) {
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes('gh pr create'))
        $text = $Command.Replace('<NL>', "`n").Replace('<OTHER>', $script:Other.Replace('\', '/')).Replace('<B64>', $encoded)
        @{ tool_name = $ToolName; session_id = 'test'; cwd = $Cwd; tool_input = @{ command = $text } } | ConvertTo-Json -Compress -Depth 10
    }
    function script:Invoke-Guard([string]$Command, [string]$ToolName = 'Bash', [string]$Cwd = $script:Repo, [string]$GuardPath = $script:GuardPath) {
        $out = ConvertTo-HookInput $Command $ToolName $Cwd | pwsh -NoProfile -NonInteractive -File $GuardPath 2>$null
        $LASTEXITCODE | Should -Be 0
        if ($out) { (@($out) -join '' | ConvertFrom-Json).reason } else { '' }
    }
}

AfterAll {
    $env:PATH = $script:PrevPath
    Remove-Item Env:KAGENTS_FAKE_GH_DATA -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
}

Describe 'releaseflow-guardrail: Befehl oder Text (#304)' {
    BeforeAll {
        $inputs = foreach ($case in $CaseList) { [pscustomobject]@{ Id = $case.Id; Json = ConvertTo-HookInput $case.Cmd $case.Tool $script:Repo } }
        # Kopie des Hooks mit fester Antwort 'kein Zug': spart je git push mehrere Aufrufe der gh-Attrappe
        $plugin = Join-Path $script:TempRoot 'plugin'
        New-Item -ItemType Directory -Path (Join-Path $plugin 'hooks'), (Join-Path $plugin 'tools' 'releaseflow') -Force | Out-Null
        Copy-Item (Join-Path $PSScriptRoot '..' '*.ps1') (Join-Path $plugin 'hooks')
        Set-Content -LiteralPath (Join-Path $plugin 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1') -Value @(
            'param([string]$Repo, [switch]$ActiveOnly)'
            "[pscustomobject]@{ State = 'None'; Reason = 'Test' }"
        )
        $guard = Join-Path $plugin 'hooks' 'releaseflow-guardrail.ps1'
        $script:Results = @{}
        $inputs | ForEach-Object -ThrottleLimit 8 -Parallel {
            $out = $_.Json | pwsh -NoProfile -NonInteractive -File $using:guard 2>$null
            [pscustomobject]@{ Id = $_.Id; Exit = $LASTEXITCODE; Out = @($out) -join '' }
        } | ForEach-Object { $script:Results[$_.Id] = $_ }
    }
    It '<Tool>, blockiert=<Block>: <Cmd>' -ForEach $CaseList {
        $result = $script:Results[$Id]
        $result.Exit | Should -Be 0
        if ($Block) { ($result.Out | ConvertFrom-Json).decision | Should -Be 'block' } else { $result.Out | Should -BeNullOrEmpty }
    }
} -ForEach @(@{ CaseList = $script:Cases })

Describe 'releaseflow-guardrail: Ziel und Repo' {
    It 'prueft bei git -C das genannte Repo, nicht den Arbeitsordner' {
        $target = $script:Other.Replace('\', '/')
        Invoke-Guard "git -C '$target' push" 'Bash' $script:Master | Should -Match "Branch 'feature/y'"
        Invoke-Guard "git -C '$target' push" 'PowerShell' $script:Plain | Should -Match "Branch 'feature/y'"
        Invoke-Guard 'git -C ../other push' 'Bash' $script:Master | Should -Match "Branch 'feature/y'"
        Invoke-Guard 'git -C .. -C other push' 'Bash' $script:Master | Should -Match "Branch 'feature/y'"
        Invoke-Guard "git -C '$($script:Plain.Replace('\', '/'))' push" 'Bash' $script:Repo | Should -BeNullOrEmpty
        Invoke-Guard "git -C '$($script:Master.Replace('\', '/'))' push" 'Bash' $script:Repo | Should -BeNullOrEmpty
    }
    It 'sucht bei git -C in einem Unterordner die Marker im Stammordner des Repos' {
        $target = "$($script:Other.Replace('\', '/'))/src"
        Invoke-Guard "git -C '$target' push" 'Bash' $script:Master | Should -Match "Branch 'feature/y'"
        Invoke-Guard 'git -C ../other/src push' 'PowerShell' $script:Plain | Should -Match "Branch 'feature/y'"
        Invoke-Guard 'git -C src push' 'Bash' $script:Plain | Should -BeNullOrEmpty
    }
    It 'nimmt den Arbeitsordner, wenn der Ordner von git -C in keinem Repo liegt' {
        Invoke-Guard 'cd src && git -C .. push' | Should -Match "Branch 'feature/x'"
    }
    It 'nimmt bei git -C mit Variable den Arbeitsordner' {
        Invoke-Guard 'git -C "$DIR" push' | Should -Match "Branch 'feature/x'"
    }
    It 'behaelt die Meldungen der drei Pruefungen' {
        Invoke-Guard 'gh -R o/r pr create -B main' | Should -Match 'Direkter main-Merge blockiert'
        Invoke-Guard 'gh pr create -t x' | Should -Match 'Kein --base angegeben'
        Invoke-Guard 'gh pr merge --squash 12' | Should -Match 'gh pr merge auf master/main \(unbekannt\) blockiert'
    }
    It 'fragt bei gh pr merge das Ziel der genannten Nummer ab, auch hinter Optionen' {
        Set-Scenario 'Milestone ohne Draft' @{ '12' = 'dev/v1.0.0'; '13' = 'master' }
        try {
            Invoke-Guard 'gh pr merge 12 --squash' | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr merge --squash -t 13 12' | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr merge --squash 13' | Should -Match 'gh pr merge auf master blockiert'
            Invoke-Guard 'gh pr merge 12 && gh pr merge 13' | Should -Match 'gh pr merge auf master blockiert'
            Invoke-Guard 'gh -R Owner/Other pr merge 13' 'PowerShell' | Should -Match 'gh pr merge auf master blockiert'
            Get-Content (Join-Path $script:TempRoot 'calls.log') | Select-Object -Last 1 | Should -Match 'pr view 13 --repo Owner/Other'
        } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'laesst auf release/v* den Stable-PR und den Merge durch' {
        Invoke-Guard 'gh pr create -B master' 'Bash' $script:Release | Should -BeNullOrEmpty
        Invoke-Guard 'gh -R o/r pr merge 3' 'PowerShell' $script:Release | Should -BeNullOrEmpty
    }
    It 'laesst git push bei laufendem Zug und auf master durch' {
        Invoke-Guard 'git push' 'Bash' $script:Master | Should -BeNullOrEmpty
        Set-Scenario 'Alpha'
        try { Invoke-Guard 'git -C . push' | Should -BeNullOrEmpty } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'prueft ohne die Zerlegung den Text wie bisher: <Name>' -TestCases @(
        @{ Name = 'Dateien fehlen'; Broken = $false }
        @{ Name = 'Datei defekt'; Broken = $true }
    ) {
        $copy = Join-Path $script:TempRoot "hooks-$(New-Guid)"
        New-Item -ItemType Directory -Path $copy | Out-Null
        Copy-Item $script:GuardPath, (Join-Path $PSScriptRoot '..' 'HookHelpers.ps1') $copy
        if ($Broken) { foreach ($file in 'BashCommand.ps1', 'ExecutedCommand.ps1') { Set-Content -LiteralPath (Join-Path $copy $file) -Value "throw 'kaputt'" } }
        $guard = Join-Path $copy 'releaseflow-guardrail.ps1'
        Invoke-Guard 'gh pr create --title x' 'Bash' $script:Repo $guard | Should -Match 'Kein --base'
        Invoke-Guard 'echo "gh pr create --base master"' 'PowerShell' $script:Repo $guard | Should -Match 'Direkter master-Merge'
        Invoke-Guard 'git status' 'Bash' $script:Repo $guard | Should -BeNullOrEmpty
    }
}
