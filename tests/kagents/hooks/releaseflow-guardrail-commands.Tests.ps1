#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Tests fuer #304: der releaseflow-guardrail reagiert auf ausgefuehrte Befehle, nicht auf Text.
.DESCRIPTION
    Die Faelle stehen in releaseflow-guardrail.cases.txt. gh ist durch Fake-Gh.ps1 ersetzt, das echte GitHub wird nie
    angesprochen. Die Faelle laufen in diesem Prozess durch Invoke-ReleaseFlowGuard (#306), ein pwsh-Start je Fall dauerte
    Minuten. Dass die Hooks als Prozess dasselbe antworten, pruefen wenige Faelle am echten Waechter und an pre_tool_use.ps1.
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
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $script:PrevPath = $env:PATH
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-cmd-$(New-Guid)"
    $script:FakeBin = Join-Path $script:TempRoot 'bin'
    New-Item -ItemType Directory -Path $script:FakeBin -Force | Out-Null
    $env:CLAUDE_PLUGIN_ROOT = Join-Path $script:TempRoot 'plugin-root'
    $env:CLAUDE_PLUGIN_DATA = Join-Path $script:TempRoot 'plugin-data'
    $script:PrevRepo = $env:GH_REPO
    Remove-Item Env:RELEASEFLOW_BYPASS, Env:GH_REPO -ErrorAction SilentlyContinue
    $script:GuardPath = (Resolve-Path (Join-Path $script:KAgentsPlugin 'hooks' 'releaseflow-guardrail.ps1')).Path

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
    . (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1')
    . $script:GuardPath -DefineOnly
    # In diesem Prozess: liefert die Begruendung oder ''
    function script:Invoke-Guard([string]$Command, [string]$ToolName = 'Bash', [string]$Cwd = $script:Repo) {
        $reason = @(Invoke-ReleaseFlowGuard -HookData (ConvertTo-HookInput $Command $ToolName $Cwd | ConvertFrom-Json -AsHashtable))
        $reason.Count | Should -BeLessOrEqual 1
        if ($reason.Count) { $reason[0] } else { '' }
    }
    # Als eigener Prozess, wie Claude Code den Hook startet
    function script:Invoke-GuardProcess([string]$Command, [string]$ToolName = 'Bash', [string]$Cwd = $script:Repo, [string]$GuardPath = $script:GuardPath) {
        $out = ConvertTo-HookInput $Command $ToolName $Cwd | pwsh -NoProfile -NonInteractive -File $GuardPath 2>$null
        $LASTEXITCODE | Should -Be 0
        if ($out) { (@($out) -join '' | ConvertFrom-Json).reason } else { '' }
    }
}

AfterAll {
    $env:PATH = $script:PrevPath
    $env:GH_REPO = $script:PrevRepo
    Remove-Item Env:KAGENTS_FAKE_GH_DATA -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
}

Describe 'releaseflow-guardrail: Befehl oder Text (#304)' {
    BeforeAll {
        # Feste Antwort 'kein Zug' und gh ohne Antwort: spart die Aufrufe der Attrappe
        Mock Get-TrainState { [pscustomobject]@{ State = 'None'; Reason = 'Test' } }
        Mock gh { $global:LASTEXITCODE = 1 }
    }
    It '<Tool>, blockiert=<Block>: <Cmd>' -ForEach $CaseList {
        $reason = Invoke-Guard $Cmd $Tool
        if ($Block) { $reason | Should -Match 'ReleaseFlow-Guardrail' } else { $reason | Should -BeNullOrEmpty }
    }
} -ForEach @(@{ CaseList = $script:Cases })

Describe 'releaseflow-guardrail: Branch aus dem Push-Befehl (#315)' {
    BeforeAll {
        $script:Fix = New-Repo 'fix' 'fix/y'
        # Lokale Branches fuer --all: OnlyFix hat keinen feature/*
        $script:OnlyFix = New-Repo 'onlyfix' 'fix/z'
        git -C $script:Fix branch feature/alt 2>$null | Out-Null
        Mock gh { $global:LASTEXITCODE = 1 }
        function script:Get-Cwd([string]$Branch) { @{ 'feature/x' = $script:Repo; 'fix/y' = $script:Fix; 'fix/z' = $script:OnlyFix; 'master' = $script:Master }[$Branch] }
    }
    It 'im Freeze von <From> aus, blockiert=<Block>: <Cmd>' -TestCases @(
        # Der genannte Branch zaehlt, nicht der ausgecheckte
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push -u origin feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin HEAD:feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin HEAD:refs/heads/feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin refs/heads/feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin heads/feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin fix/y:feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin +fix/y:feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin +feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin fix/y feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push -o ci.x --repo origin origin feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push --push-opt ci.x origin feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin -- feature/x' }
        # Loeschen ist kein Push, auch der ausgecheckte Branch zaehlt dann nicht
        foreach ($from in 'fix/y', 'feature/x') {
            @{ From = $from; Block = ''; Cmd = 'git push origin --delete feature/x' }
            @{ From = $from; Block = ''; Cmd = 'git push origin --del fix/y feature/x' }
            @{ From = $from; Block = ''; Cmd = 'git push -d origin feature/x' }
            @{ From = $from; Block = ''; Cmd = 'git push origin :feature/x' }
            @{ From = $from; Block = ''; Cmd = 'git push origin :refs/heads/feature/x :release/v1' }
            @{ From = $from; Block = ''; Cmd = 'git push origin --delete $BRANCH' }
            @{ From = $from; Block = 'feature/x'; Cmd = 'git push origin :old feature/x' }
            @{ From = $from; Block = 'feature/x'; Cmd = 'git push origin --delete old && git push origin feature/x' }
        }
        # Schreibweise: unter Windows und macOS ist es derselbe Branch
        @{ From = 'feature/x'; Block = 'Feature/x'; Cmd = 'git push origin Feature/x' }
        @{ From = 'feature/x'; Block = 'Feature/x'; Cmd = 'git push origin Fix/y:Feature/x' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin head' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin head:master' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'bash -c "git push origin feature/x"' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin fix/y && git push origin feature/x' }
        @{ From = 'master'; Block = 'feature/x'; Cmd = 'git push origin feature/x' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push --all' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push --branches origin' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push --mirror origin' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push origin "refs/heads/*:refs/heads/*"' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push origin "feature/*"' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push origin :' }
        # Muster mit Quelle und Ziel: es zaehlt der feste Anfang, auch ohne passenden lokalen Branch
        @{ From = 'feature/x'; Block = 'feature/*'; Cmd = 'git push origin "refs/heads/feature/*:refs/heads/release/*"' }
        @{ From = 'fix/z'; Block = 'feature/*'; Cmd = 'git push origin "+refs/heads/feature/*:refs/heads/release/*"' }
        @{ From = 'fix/y'; Block = 'feature/*'; Cmd = 'git push origin "refs/heads/fix/*:refs/heads/feature/*"' }
        @{ From = 'fix/y'; Block = 'feature/*'; Cmd = 'git push origin "refs/remotes/origin/feature/*:refs/heads/feature/*"' }
        @{ From = 'fix/z'; Block = 'feature/*'; Cmd = 'git push origin "refs/remotes/origin/feature/*:refs/heads/release/*"' }
        @{ From = 'fix/y'; Block = 'feature/alt'; Cmd = 'git push origin "refs/heads/*:refs/heads/release/*"' }
        @{ From = 'fix/z'; Block = ''; Cmd = 'git push origin "refs/heads/*:refs/heads/release/*"' }
        @{ From = 'fix/z'; Block = ''; Cmd = 'git push origin "refs/heads/fix/*:refs/heads/fix/*"' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin "refs/heads/$A/*:refs/heads/$B/*"' }
        # Die letzte der beiden Optionen gilt, geprueft mit git 2.56 gegen ein lokales Repo
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin --delete --no-delete feature/x' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin -d --no-del feature/x' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push origin --no-delete --delete feature/x' }
        @{ From = 'fix/z'; Block = ''; Cmd = 'git push --all' }
        @{ From = 'fix/z'; Block = ''; Cmd = 'git push origin "feature/*"' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push --all' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push origin HEAD' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push origin fix/y' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin fix/y' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin HEAD:fix/y' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push -u origin +refs/heads/fix/y' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin tag v1.0.0' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin main' }
        # Ohne Branch und mit unbekanntem Wert zaehlt der ausgecheckte
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push -u origin' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin HEAD' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin @' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push --tags origin' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin $BRANCH' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push $ARGS fix/y' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin "HEAD:$BRANCH"' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push origin $BRANCH' }
        # feature/* gelangt auch nicht unter anderem Namen in den Zug
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin HEAD:release/v1.22.0' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin HEAD~1:master' }
        @{ From = 'feature/x'; Block = 'feature/x'; Cmd = 'git push origin 0123abc:release/v1.22.0' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin feature/x:release/v1.22.0' }
        @{ From = 'fix/y'; Block = ''; Cmd = 'git push origin HEAD:release/v1.22.0' }
    ) {
        Mock Get-TrainState { [pscustomobject]@{ State = 'Active'; Phase = 'Freeze'; Version = '1.22.0'; ReleaseBranch = 'release/v1.22.0' } }
        foreach ($tool in 'Bash', 'PowerShell') {
            $reason = Invoke-Guard $Cmd $tool (Get-Cwd $From)
            if ($Block) { $reason | Should -Match "Feature-Freeze[\s\S]*Branch '$([regex]::Escape($Block))'" -Because $tool } else { $reason | Should -BeNullOrEmpty -Because $tool }
        }
    }
    It 'ohne Zug von <From> aus, blockiert=<Block>: <Cmd>' -TestCases @(
        @{ From = 'master'; Block = 'feature/x'; Cmd = 'git push origin feature/x' }
        @{ From = 'master'; Block = 'fix/y'; Cmd = 'git push origin HEAD:fix/y' }
        @{ From = 'master'; Block = ''; Cmd = 'git push origin --delete feature/x' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin :feature/alt' }
        @{ From = 'fix/y'; Block = 'feature/x'; Cmd = 'git push origin fix/y feature/x' }
        @{ From = 'fix/y'; Block = 'feature/*'; Cmd = 'git push origin "refs/heads/fix/*:refs/heads/feature/*"' }
        @{ From = 'fix/y'; Block = 'fix/*'; Cmd = 'git push origin "refs/heads/fix/*:refs/heads/release/*"' }
        # Die Meldung nennt das ganze Muster, die Entscheidung braucht keinen passenden lokalen Branch (#326)
        @{ From = 'master'; Block = 'fix/*'; Cmd = 'git push origin "refs/heads/fix/*:refs/heads/fix/*"' }
        @{ From = 'master'; Block = 'fix/3*-x'; Cmd = 'git push origin "+refs/heads/fix/3*-x:refs/heads/fix/3*-x"' }
        @{ From = 'feature/x'; Block = 'fix/y'; Cmd = 'git push origin fix/y' }
        @{ From = 'feature/x'; Block = ''; Cmd = 'git push origin main' }
        @{ From = 'master'; Block = ''; Cmd = 'git push' }
    ) {
        Mock Get-TrainState { [pscustomobject]@{ State = 'None'; Reason = 'Test' } }
        $reason = Invoke-Guard $Cmd 'Bash' (Get-Cwd $From)
        if ($Block) { $reason | Should -Match "Kein aktiver Train[\s\S]*Branch '$([regex]::Escape($Block))'" } else { $reason | Should -BeNullOrEmpty }
    }
    It 'nimmt bei git -C das genannte Repo und den genannten Branch' {
        Mock Get-TrainState { [pscustomobject]@{ State = 'Active'; Phase = 'Freeze'; Version = '1.22.0'; ReleaseBranch = 'release/v1.22.0' } }
        $target = $script:Fix.Replace('\', '/')
        Invoke-Guard "git -C '$target' push" 'Bash' $script:Repo | Should -BeNullOrEmpty
        Invoke-Guard "git -C '$target' push origin feature/x" 'Bash' $script:Plain | Should -Match "Branch 'feature/x'"
        Invoke-Guard "git -C '$($script:Plain.Replace('\', '/'))' push origin feature/x" 'Bash' $script:Repo | Should -BeNullOrEmpty
    }
}

Describe 'releaseflow-guardrail: echter Prozess' {
    BeforeAll {
        # Kopie der Hooks mit fester Antwort 'kein Zug'
        $script:PluginCopy = Join-Path $script:TempRoot 'plugin'
        New-Item -ItemType Directory -Path (Join-Path $script:PluginCopy 'hooks'), (Join-Path $script:PluginCopy 'tools' 'releaseflow') -Force | Out-Null
        Copy-Item (Join-Path $script:KAgentsPlugin 'hooks' '*.ps1') (Join-Path $script:PluginCopy 'hooks')
        Set-Content -LiteralPath (Join-Path $script:PluginCopy 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1') -Value @(
            'param([string]$Repo, [switch]$ActiveOnly)'
            "[pscustomobject]@{ State = 'None'; Reason = 'Test' }"
        )
    }
    It '<Hook>, <Tool>, blockiert=<Block>: <Cmd>' -TestCases @(
        foreach ($hook in 'releaseflow-guardrail.ps1', 'pre_tool_use.ps1') {
            @{ Hook = $hook; Tool = 'Bash'; Cmd = 'git push'; Block = $true }
            @{ Hook = $hook; Tool = 'PowerShell'; Cmd = 'gh pr create --base master'; Block = $true }
            @{ Hook = $hook; Tool = 'Bash'; Cmd = 'bash -c "gh pr merge 12"'; Block = $true }
            @{ Hook = $hook; Tool = 'Bash'; Cmd = 'rg "gh pr create" .'; Block = $false }
            @{ Hook = $hook; Tool = 'PowerShell'; Cmd = 'git commit -m "git push"'; Block = $false }
        }
    ) {
        $reason = Invoke-GuardProcess $Cmd $Tool $script:Repo (Join-Path $script:PluginCopy 'hooks' $Hook)
        if ($Block) { $reason | Should -Match 'ReleaseFlow-Guardrail' } else { $reason | Should -BeNullOrEmpty }
    }
}

Describe 'releaseflow-guardrail: Ziel und Repo' {
    It 'spricht die gh-Attrappe an, keine uebrig gebliebene Funktion einer anderen Testdatei' {
        (Get-Command gh).Source | Should -BeLike "$script:FakeBin*"
    }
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
    It 'fragt bei gh pr merge auch eine feste URL oder einen festen Branch ab (#308)' {
        $url = 'https://github.com/Owner/Repo/pull/'
        Set-Scenario 'Milestone ohne Draft' @{ current = 'dev/v1.0.0'; "${url}12" = 'dev/v1.0.0'; "${url}13" = 'master'; 'fix/a' = 'dev/v1.0.0'; 'fix/b' = 'master' }
        try {
            foreach ($tool in 'Bash', 'PowerShell') {
                Invoke-Guard 'gh pr merge --squash' $tool | Should -BeNullOrEmpty
                Invoke-Guard "gh pr merge ${url}12 --squash" $tool | Should -BeNullOrEmpty
                Invoke-Guard "gh pr merge --squash '${url}13'" $tool | Should -Match 'gh pr merge auf master blockiert'
                Invoke-Guard 'gh pr merge fix/a' $tool | Should -BeNullOrEmpty
                Invoke-Guard 'gh pr merge -s fix/b' $tool | Should -Match 'gh pr merge auf master blockiert'
                Invoke-Guard 'gh pr merge fix/gibt-es-nicht' $tool | Should -Match 'master/main \(unbekannt\) blockiert'
            }
        } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'kennt bei gh pr merge das Ziel nicht sicher und blockiert: <Cmd>' -TestCases @(
        @{ Cmd = 'gh pr merge $PR --squash' }
        @{ Cmd = 'gh pr merge --squash "$PR"' }
        @{ Cmd = 'gh pr merge "https://github.com/Owner/Repo/pull/$PR"' }
        @{ Cmd = 'gh pr merge $(gh pr list --json number --jq ".[0].number")' }
        # Nicht sicher lesbar: Textsuche
        @{ Cmd = 'gh pr merge $PR; $X; echo "a' }
        @{ Cmd = 'gh pr merge --squash 13; $X; echo "a' }
        @{ Cmd = 'gh pr merge 12; gh pr merge 13; $X; echo "a' }
        @{ Cmd = 'gh pr merge fix/b; $X; echo "a' }
    ) {
        Set-Scenario 'Milestone ohne Draft' @{ current = 'dev/v1.0.0'; '12' = 'dev/v1.0.0'; '13' = 'master'; 'fix/b' = 'master' }
        try { Invoke-Guard $Cmd | Should -Match 'gh pr merge auf master' } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'kennt das Ziel einer Variable auch im PowerShell-Werkzeug nicht: <_>' -ForEach 'gh pr merge $pr --squash', 'gh pr merge --squash "$pr"', 'gh pr merge $env:PR', 'gh pr merge (Get-Content nr.txt)' {
        Set-Scenario 'Milestone ohne Draft' @{ current = 'dev/v1.0.0' }
        try { Invoke-Guard $_ 'PowerShell' | Should -Match 'gh pr merge auf master' } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It '<Tool>: kennt bei gh pr merge ein Repo aus einer Variable nicht und blockiert: <Cmd>' -TestCases @(
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 -R $REPO' }
        @{ Tool = 'Bash'; Cmd = 'gh -R "$REPO" pr merge 12 --squash' }
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 --repo=$REPO' }
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 --repo "o/$REPO"' }
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 -sR$REPO' }
        @{ Tool = 'PowerShell'; Cmd = 'gh pr merge 12 -R $repo' }
        @{ Tool = 'PowerShell'; Cmd = 'gh pr merge 12 --repo (Get-Content repo.txt)' }
        # Nicht sicher lesbar: Textsuche
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 -R $REPO; $X; echo "a' }
        @{ Tool = 'Bash'; Cmd = 'gh pr merge 12 -s --repo=$REPO; $X; echo "a' }
        @{ Tool = 'Bash'; Cmd = 'gh pr merge \<NL> 13; $X; echo "a' }
    ) {
        Set-Scenario 'Milestone ohne Draft' @{ current = 'dev/v1.0.0'; '12' = 'dev/v1.0.0'; '13' = 'master' }
        try {
            Invoke-Guard $Cmd $Tool | Should -Match 'gh pr merge auf master'
            Invoke-Guard 'gh pr merge 12 -R Owner/Repo' $Tool | Should -BeNullOrEmpty
        } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'laesst in der Textsuche einen erlaubten Aufruf durch: <Cmd>' -TestCases @(
        @{ Cmd = 'gh pr merge 12 --squash; $X; echo "a' }
        @{ Cmd = 'gh pr merge --squash; $X; echo "a' }
        @{ Cmd = 'gh pr create --base dev/v1.0.0; $X; echo "a' }
        @{ Cmd = 'gh pr create \<NL> --base dev/v1.0.0; $X; echo "a' }
        @{ Cmd = 'gh pr create --base dev/v1.0.0; git rev-list --base=master; $X; echo "a' }
    ) {
        Set-Scenario 'Milestone ohne Draft' @{ current = 'dev/v1.0.0'; '12' = 'dev/v1.0.0' }
        try { Invoke-Guard $Cmd | Should -BeNullOrEmpty } finally { Set-Scenario 'Milestone ohne Draft' }
    }
    It 'findet in einem Unterordner das Repo (#308)' {
        $sub = Join-Path $script:Repo 'src'
        Invoke-Guard 'git push' 'Bash' $sub | Should -Match "Branch 'feature/x'"
        Invoke-Guard 'git push' 'PowerShell' $sub | Should -Match "Branch 'feature/x'"
        Invoke-Guard 'gh pr create --base master' 'Bash' $sub | Should -Match 'Direkter master-Merge'
        Invoke-Guard 'gh pr merge 12' 'Bash' $sub | Should -Match 'gh pr merge auf master'
        # -C zaehlt ab dem Arbeitsordner, nicht ab dem Stammordner
        Invoke-Guard 'git -C ../../other push' 'Bash' $sub | Should -Match "Branch 'feature/y'"
        Invoke-Guard 'git push' 'Bash' (Join-Path $script:Plain 'src') | Should -BeNullOrEmpty
        Invoke-Guard 'git push' 'Bash' (Join-Path $script:Master 'src') | Should -BeNullOrEmpty
    }
    It 'nimmt in einem Unterordner das innerste Repo (#308)' {
        $inner = New-Repo 'repo/inner' 'feature/i' -NoMarker
        try {
            Invoke-Guard 'git push' 'Bash' (Join-Path $inner 'src') | Should -BeNullOrEmpty
        } finally { Remove-Item -LiteralPath $inner -Recurse -Force }
    }
    Context 'GH_REPO (#315)' {
        BeforeEach {
            # Dieselben Nummern in zwei Repos. 12 geht nur hier nach dev/*, 13 nur im anderen
            Set-Scenario 'Milestone ohne Draft' @{
                'Owner/Repo#12' = 'dev/v1.0.0'; 'Owner/Other#12' = 'master'; 'Owner/Repo#13' = 'master'; 'Owner/Other#13' = 'dev/v1.0.0'
                'Owner/Repo#current' = 'dev/v1.0.0'; 'Owner/Other#current' = 'master'
            }
        }
        AfterEach { $env:GH_REPO = $null; Set-Scenario 'Milestone ohne Draft' }
        It '<Tool>, GH_REPO=<Repo>, blockiert=<Block>: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                @{ Tool = $tool; Repo = ''; Cmd = 'gh pr merge 12'; Block = $false }
                @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = 'gh pr merge 12'; Block = $true }
                @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = 'gh pr merge 13'; Block = $false }
                @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = 'gh pr merge'; Block = $true }
                # --repo geht vor
                @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = 'gh pr merge 12 -R Owner/Repo'; Block = $false }
                @{ Tool = $tool; Repo = 'Owner/Repo'; Cmd = 'gh --repo=Owner/Other pr merge 12'; Block = $true }
                # Kein Repo-Name
                @{ Tool = $tool; Repo = 'kein repo'; Cmd = 'gh pr merge 12'; Block = $true }
            }
            # Im Befehl gesetzt
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other gh pr merge 13'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'env GH_REPO="Owner/Other" gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other gh pr merge'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other gh pr list; gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other gh pr merge 12 -R Owner/Repo'; Block = $false }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'GH_REPO=Owner/Repo gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'GH_REPO= gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=$X gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'export GH_REPO=Owner/Other; gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'export GH_REPO=Owner/Other && gh pr merge 13'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'export GH_REPO="$X"; gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other bash -c "gh pr merge 12"'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other bash -c "gh pr merge 13"'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other bash -c "gh pr list"; gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other; export GH_REPO; gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other; export GH_REPO; gh pr merge 13'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'GH_REPO=Owner/Other; gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = 'Owner/Repo'; Cmd = 'GH_REPO=Owner/Other; gh pr merge 12'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = '(export GH_REPO=Owner/Other); gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = ''; Cmd = '(export GH_REPO=Owner/Other); gh pr merge 13'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = '(export GH_REPO=Owner/Other; gh pr merge 12)'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'export GH_REPO=Owner/Other; (gh pr merge 12)'; Block = $true }
            @{ Tool = 'Bash'; Repo = ''; Cmd = 'export GH_REPO=Owner/Other; unset GH_REPO; gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'env -u GH_REPO gh pr merge 12'; Block = $false }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'env -u GH_REPO gh pr merge 13'; Block = $true }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'env --unset=GH_REPO gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = '$env:GH_REPO = $null; gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = '$env:GH_REPO=$null; gh pr merge 13'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = '$env:GH_REPO = ""; gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Other" # Kommentar<NL>gh pr merge 13'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Other" # Kommentar<NL>gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = 'gh pr merge 12; $env:GH_REPO = "Owner/Other"'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Other"; gh pr merge 13; $env:GH_REPO = $null; gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = 'if ($x) { $env:GH_REPO = "Owner/Other" }; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Other"; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = ''Owner/Other''; gh pr merge 13'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = $x; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/$x"; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Repo"; gh pr merge 12; $env:GH_REPO = "Owner/Other"; gh pr merge 12'; Block = $true }
            # Ohne $env:X = ... entfernt (#326): danach gilt das Repo im Arbeitsordner, dort blockiert 13 statt 12
            foreach ($text in 'Remove-Item Env:GH_REPO;', 'Remove-Item -Path Env:\GH_REPO -ErrorAction SilentlyContinue;', 'ri "env:GH_REPO" -Force 2>$null;', 'Remove-Item Env:GH_REPO &&',
                'Set-Item Env:GH_REPO $null;', '[Environment]::SetEnvironmentVariable("GH_REPO", $null);', '[System.Environment]::SetEnvironmentVariable(''GH_REPO'', '''', ''Process'');') {
                @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = "$text gh pr merge 12"; Block = $false }
                @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = "$text gh pr merge 13"; Block = $true }
            }
            # Ebenso gesetzt: es gilt das genannte Repo
            foreach ($text in 'Set-Item Env:GH_REPO Owner/Other;', 'Set-Item -Path Env:GH_REPO -Value "Owner/Other";', 'si ''Env:GH_REPO'' ''Owner/Other'' -Force;',
                '[Environment]::SetEnvironmentVariable("GH_REPO", "Owner/Other");', '[Environment]::SetEnvironmentVariable("GH_REPO", "Owner/Other", [EnvironmentVariableTarget]::Process);') {
                @{ Tool = 'PowerShell'; Repo = ''; Cmd = "$text gh pr merge 12"; Block = $true }
                @{ Tool = 'PowerShell'; Repo = ''; Cmd = "$text gh pr merge 13"; Block = $false }
            }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = '$env:GH_REPO = "Owner/Other"; gh pr merge 13; Remove-Item Env:GH_REPO; gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = 'Remove-Item Env:GH_REPO; $env:GH_REPO = "Owner/Other"; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = 'gh pr merge 12; Set-Item Env:GH_REPO Owner/Other'; Block = $false }
            # Text in pwsh -c zaehlt nicht: wie v1.23.0 das Repo aus der Umgebung
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'pwsh -c "Remove-Item Env:GH_REPO; gh pr merge 13"'; Block = $false }
            # Wirkt nicht auf gh oder steht nicht fest: das bisherige Repo zaehlt weiter
            foreach ($text in '[Environment]::SetEnvironmentVariable("GH_REPO", "Owner/Other", "User");', 'Set-Item Env:GH_REPO Owner/Other -WhatIf;', 'Set-Item Env:GH_REPO $x;',
                'Set-Item Env:GH_REPO "Owner/$x";', '[Environment]::SetEnvironmentVariable("GH_REPO", $x);', 'if ($x) { Set-Item Env:GH_REPO Owner/Other };',
                'Start-Job { Set-Item Env:GH_REPO Owner/Other };', 'Set-Item Env:GH_HOST Owner/Other; <# GH_REPO #>', 'Write-Output "Set-Item Env:GH_REPO Owner/Other";') {
                @{ Tool = 'PowerShell'; Repo = ''; Cmd = "$text gh pr merge 12"; Block = $false }
                @{ Tool = 'PowerShell'; Repo = ''; Cmd = "$text gh pr merge 13"; Block = $true }
            }
            # Nennt eine Stelle GH_REPO auf andere Art, steht das Repo nicht fest: alles wie ohne diese Formen (#326)
            foreach ($text in '$old = $env:GH_REPO; Remove-Item Env:GH_REPO; gh pr list; Set-Item Env:GH_REPO $old;', 'Remove-Item Env:GH_REPO; Set-Item Env:GH_REPO $x;',
                'Remove-Item Env:GH_REPO; [Environment]::SetEnvironmentVariable("GH_REPO", $x);', 'Remove-Item Env:GH_REPO; if ($x) { Set-Item Env:GH_REPO Owner/Other };',
                'Remove-Item Env:GH_REPO; & { Set-Item Env:GH_REPO Owner/Other };', 'Remove-Item Env:GH_REPO; try { Set-Item Env:GH_REPO Owner/Other } catch { };',
                'Remove-Item Env:GH_REPO; git status && Set-Item Env:GH_REPO Owner/Other;', 'Remove-Item Env:GH_REPO; Set-Item Env:GH_REPO Owner/Other -PassThru;',
                'Remove-Item Env:GH_REPO; Set-Item -Value Owner/Other -Path Env:GH_REPO;', 'Remove-Item Env:GH_REPO; Set-Item Env:GH_REPO Owner/Other | Out-Null;',
                'Remove-Item Env:GH_REPO; New-Item Env:GH_REPO -Value Owner/Other;', 'Remove-Item Env:GH_REPO; Set-Content Env:GH_REPO Owner/Other;',
                'Remove-Item Env:GH_REPO &', 'Set-Item Env:GH_REPO Owner/Repo &', 'Remove-Item Env:GH_REPO && Get-Date &',
                'Remove-Item Env:GH_REPO; iex "Set-Item Env:GH_REPO Owner/Other";', 'iex "Remove-Item Env:GH_REPO; gh pr list";', 'iex ''if ($x) { Remove-Item Env:GH_REPO; gh pr list }'';',
                'Remove-Item Env:GH_REPO; $null = [ref]$env:GH_REPO;', 'Remove-Item Env:GH_REPO; [string]$env:GH_REPO = "Owner/Other";', 'Remove-Item Env:GH_REPO; $env:GH_REPO, $b = "Owner/Other", 1;',
                'Set-Alias ri Get-Item; ri Env:GH_REPO;', 'function Remove-Item { }; Remove-Item Env:GH_REPO;', '$WhatIfPreference = $true; Remove-Item Env:GH_REPO;',
                'Remove-Item Env:GH_REPO; [Environment]::SetEnvironmentVariable("GH_$x", "Owner/Other");', 'Remove-Item Env:GH_REPO; Set-Item "Env:$n" Owner/Other;',
                'Remove-Item Env:GH_REPO; . ./umgebung.ps1;', 'Remove-Item Env:GH_REPO; Push-Location ../other;', 'Remove-Item Env:GH_REPO; cd ..;', 'Set-Item Env:GH_REPO Owner/Repo; Get-ChildItem Env: | Remove-Item -Exclude PATH;',
                # Re-Review 2: Skripte im selben Prozess, || und ein Ordnerwechsel ueber .NET
                'Remove-Item Env:GH_REPO; ./tools/set-repo.ps1;', 'Remove-Item Env:GH_REPO; & ./tools/set-repo.ps1;', 'Remove-Item Env:GH_REPO; Import-Module ./tools/repo.psm1;',
                'Remove-Item Env:GH_REPO; Invoke-Command -FilePath ./x.ps1;', 'Set-Item Env:GH_REPO Owner/Repo ||', 'Remove-Item Env:GH_REPO; $ExecutionContext.SessionState.Path.SetLocation("../other");',
                # Nur gh, git, Ausgabe und feste Aenderungen: alles andere faellt auf v1.23.0 zurueck
                '$old = $env:GH_REPO; Remove-Item Env:GH_REPO;', 'Remove-Item Env:GH_REPO; Write-Output "war $env:GH_REPO";', 'Remove-Item Env:GH_REPO; git -C ../other status;',
                'Remove-Item Env:GH_REPO; dotnet build;', 'Remove-Item Env:GH_REPO; gh pr list | Out-Null;', 'Remove-Item Env:GH_REPO; gh pr list $x;', 'Remove-Item Env:GH_REPO; $env:GH_HOST = "example.org";',
                # Re-Review 3: Unterbefehle, die das Repo fuer gh umstellen, nur eine kurze Liste von gh und git zaehlt
                'Remove-Item Env:GH_REPO; gh repo set-default Owner/Other;', 'Remove-Item Env:GH_REPO; git remote set-url origin https://github.com/Owner/Other.git;',
                'Remove-Item Env:GH_REPO; git remote add upstream https://github.com/Owner/Other.git;', 'Remove-Item Env:GH_REPO; git config remote.origin.url https://github.com/Owner/Other.git;',
                'Remove-Item Env:GH_REPO; git config remote.origin.gh-resolved base;', 'Remove-Item Env:GH_REPO; git -c alias.x="!git remote set-url origin x" x;', 'Remove-Item Env:GH_REPO; git x;',
                'Remove-Item Env:GH_REPO; gh alias set m "pr merge";', 'Remove-Item Env:GH_REPO; gh pr checkout 7;', 'Remove-Item Env:GH_REPO; git switch other;', 'Remove-Item Env:GH_REPO; gh api user;',
                'Remove-Item Env:GH_REPO; git --git-dir=../other/.git status;', 'Remove-Item Env:GH_REPO; gh -R Owner/Other pr list;') {
                @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = "$text gh pr merge 12"; Block = $true }
                @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = "$text gh pr merge 13"; Block = $false }
            }
            # Ein Block mit gh kann erst nach der spaeteren Aenderung laufen
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; function f { gh pr merge 12 }; Set-Item Env:GH_REPO Owner/Other; f'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; function f { gh pr merge 12 }; $env:GH_REPO = "Owner/Other"; f'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; $s = { gh pr merge 12 }; $env:GH_REPO = "Owner/Other"; & $s'; Block = $true }
            @{ Tool = 'Bash'; Repo = 'Owner/Other'; Cmd = 'pwsh -c "Remove-Item Env:GH_REPO; $X; gh pr merge 12"'; Block = $true }
            # pwsh mit anderem Arbeitsordner: wie v1.23.0
            foreach ($tool in 'PowerShell', 'Bash') {
                foreach ($option in '-WorkingDirectory', '-wd') {
                    @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = "pwsh $option ../other -c 'Remove-Item Env:GH_REPO; gh pr merge 12'"; Block = $true }
                    @{ Tool = $tool; Repo = 'Owner/Other'; Cmd = "pwsh $option ../other -c 'Remove-Item Env:GH_REPO; gh pr merge 13'"; Block = $false }
                }
            }
            # Flache Folge aus festen Aenderungen, gh, git und Ausgabe: das Repo steht fest
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; Write-Output "los"; git status; gh pr list --state open; gh pr merge 12 --squash'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO<NL>git fetch origin && gh pr merge 13'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; git log -1; git diff --stat; gh pr checks 12; gh pr view 12; gh run list; gh pr merge 12'; Block = $false }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Remove-Item Env:GH_REPO; if ($x) { gh pr merge 12 }; & { gh pr merge 12 }'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'git status && Remove-Item Env:GH_REPO; gh pr merge 12'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = 'Owner/Other'; Cmd = 'Set-Item Env:GH_REPO Owner/Other; Remove-Item Env:GH_REPO; gh pr merge 13'; Block = $true }
            @{ Tool = 'PowerShell'; Repo = ''; Cmd = 'Remove-Item Env:GH_REPO; Set-Item Env:GH_REPO Owner/Other; gh pr merge 13'; Block = $false }
        ) {
            $env:GH_REPO = $Repo
            $reason = Invoke-Guard $Cmd $Tool
            if ($Block) { $reason | Should -Match 'gh pr merge auf master' } else { $reason | Should -BeNullOrEmpty }
            "$env:GH_REPO" | Should -Be $Repo -Because 'der Waechter aendert die Umgebung nicht'
        }
    }
    It 'laesst auf release/v* den Stable-PR und den Merge durch' {
        Invoke-Guard 'gh pr create -B master' 'Bash' $script:Release | Should -BeNullOrEmpty
        Invoke-Guard 'gh -R o/r pr merge 3' 'PowerShell' $script:Release | Should -BeNullOrEmpty
    }
    Context 'gh pr merge: bei festem Ziel entscheidet der Head des PR (#348)' {
        BeforeAll {
            $script:Release124 = New-Repo 'rel124' 'release/v1.24.0'
            function script:Get-MergeCwd([string]$Branch) { @{ 'feature/x' = $script:Repo; 'release/v1.24.0' = $script:Release124 }[$Branch] }
        }
        BeforeEach {
            $url = 'https://github.com/Owner/Repo/pull/'
            $stable = @{ base = 'master'; head = 'release/v1.24.0' }
            Set-Scenario 'Milestone ohne Draft' @{
                current = 'master'
                '347' = $stable; "${url}347" = $stable; 'release/v1.24.0' = $stable; 'Owner/Other#347' = $stable
                '401' = @{ base = 'master'; head = 'feature/x' }; "${url}401" = @{ base = 'master'; head = 'feature/x' }
                'Owner/Other#401' = @{ base = 'master'; head = 'feature/x' }
                '402' = @{ base = 'master'; head = 'fix/x' }
                '403' = @{ base = 'master'; head = 'dev/v1.24.0' }
                '404' = @{ base = 'dev/v1.24.0'; head = 'feature/x' }
                # Fork mit Branch release/v*, falsche Schreibweise, kein Versionsmuster, Antwort ohne isCrossRepository
                '405' = @{ base = 'master'; head = 'release/v1.24.0'; cross = $true }
                '406' = @{ base = 'master'; head = 'Release/V1.24.0' }
                '407' = @{ base = 'master'; head = 'release/vbogus' }
                '408' = @{ base = 'master'; head = 'release/v1.24.0'; cross = $null }
            }
        }
        AfterAll { Set-Scenario 'Milestone ohne Draft' }
        It '<Tool>, Ordner <From>: laesst den PR release/v1.24.0 nach master durch: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                foreach ($from in 'feature/x', 'release/v1.24.0') {
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 347 --merge' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 347 -R Owner/Repo --merge --match-head-commit 0123abc' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge "https://github.com/Owner/Repo/pull/347" --merge' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 347 --repo Owner/Other --merge' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh -R Owner/Other pr merge 347' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge release/v1.24.0 --merge' }
                }
            }
        ) {
            Invoke-Guard $Cmd $Tool (Get-MergeCwd $From) | Should -BeNullOrEmpty
        }
        It '<Tool>, Ordner <From>: blockiert den PR <Head> nach master: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                foreach ($from in 'release/v1.24.0', 'feature/x') {
                    @{ Tool = $tool; From = $from; Head = 'feature/x'; Cmd = 'gh pr merge 401 --squash' }
                    @{ Tool = $tool; From = $from; Head = 'fix/x'; Cmd = 'gh pr merge 402 --squash' }
                    @{ Tool = $tool; From = $from; Head = 'dev/v1.24.0'; Cmd = 'gh pr merge 403 --merge' }
                    @{ Tool = $tool; From = $from; Head = 'feature/x'; Cmd = 'gh pr merge "https://github.com/Owner/Repo/pull/401"' }
                    @{ Tool = $tool; From = $from; Head = 'feature/x'; Cmd = 'gh pr merge 401 --repo Owner/Other' }
                    @{ Tool = $tool; From = $from; Head = 'feature/x'; Cmd = 'gh -R Owner/Other pr merge 401' }
                    @{ Tool = $tool; From = $from; Head = 'release/v1.24.0 (Fork)'; Cmd = 'gh pr merge 405 --merge' }
                    @{ Tool = $tool; From = $from; Head = 'Release/V1.24.0'; Cmd = 'gh pr merge 406 --merge' }
                    @{ Tool = $tool; From = $from; Head = 'release/vbogus'; Cmd = 'gh pr merge 407 --merge' }
                }
            }
        ) {
            $reason = Invoke-Guard $Cmd $Tool (Get-MergeCwd $From)
            $reason | Should -Match 'gh pr merge auf master blockiert'
            $reason | Should -Match "PR-Head:\s+$([regex]::Escape($Head))"
        }
        It '<Tool>, Ordner <From>: laesst den PR feature/x nach dev/v1.24.0 durch' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') { foreach ($from in 'feature/x', 'release/v1.24.0') { @{ Tool = $tool; From = $from } } }
        ) {
            Invoke-Guard 'gh pr merge 404 --squash' $Tool (Get-MergeCwd $From) | Should -BeNullOrEmpty
        }
        It 'blockiert einen nicht abfragbaren PR wie bisher, ausser im Ordner release/v*' {
            Invoke-Guard 'gh pr merge 999' 'Bash' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
            Invoke-Guard 'gh pr merge 999' 'Bash' $script:Release124 | Should -BeNullOrEmpty
            # Antwort ohne isCrossRepository zaehlt wie ein Fehler
            Invoke-Guard 'gh pr merge 408' 'Bash' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
            Invoke-Guard 'gh pr merge 408' 'PowerShell' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
            Invoke-Guard 'gh pr merge 408' 'Bash' $script:Release124 | Should -BeNullOrEmpty
            # Antwort ohne auswertbares JSON zaehlt wie ein Fehler
            $data = Get-Content -LiteralPath $script:DataFile -Raw | ConvertFrom-Json -AsHashtable
            $data['malformed'] = 'prview'
            $data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:DataFile -Encoding utf8
            Invoke-Guard 'gh pr merge 347' 'Bash' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
            Invoke-Guard 'gh pr merge 401' 'PowerShell' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
        }
        It 'bleibt ohne Ziel und bei einer Variable als Ziel wie bisher' {
            Invoke-Guard 'gh pr merge --squash' 'Bash' $script:Release124 | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr merge $PR --squash' 'Bash' $script:Release124 | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr merge $pr' 'PowerShell' $script:Release124 | Should -BeNullOrEmpty
            $reason = Invoke-Guard 'gh pr merge --squash' 'Bash' $script:Repo
            $reason | Should -Match 'gh pr merge auf master blockiert'
            $reason | Should -Not -Match 'PR-Head'
            Invoke-Guard 'gh pr merge $PR --squash' 'Bash' $script:Repo | Should -Match 'master/main \(unbekannt\) blockiert'
        }
        It 'fragt bei festem Ziel Base und Head mit einer Abfrage ab' {
            $log = Join-Path $script:TempRoot 'calls.log'
            Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
            Invoke-Guard 'gh pr merge 347 -R Owner/Other' 'Bash' $script:Release124 | Should -BeNullOrEmpty
            $views = @(Get-Content -LiteralPath $log | Where-Object { $_ -match '^pr view' })
            $views.Count | Should -Be 1
            $views[0] | Should -Match '^pr view 347 --repo Owner/Other --json baseRefName,headRefName,isCrossRepository$'
        }
        It '<Tool>: ein Ziel aus der Textsuche ist nicht fest, wie v1.23.0: <Cmd>' -TestCases @(
            # So wird der Befehl nicht ausgefuehrt: der Text nennt 347 (release/v1.24.0), ausgefuehrt wuerde 401 (feature/x)
            @{ Tool = 'Bash'; Cmd = 'x="gh pr merge 347"; eval "${x/347/401}"' }
            @{ Tool = 'PowerShell'; Cmd = '$c = "gh pr merge 347"; Invoke-Expression ($c -replace "347","401")' }
            @{ Tool = 'Bash'; Cmd = 'npx x "gh pr merge 347"' }
            @{ Tool = 'PowerShell'; Cmd = 'npx x "gh pr merge 347"' }
        ) {
            Invoke-Guard $Cmd $Tool $script:Repo | Should -Match 'gh pr merge auf master blockiert'
            # Im Ordner release/v* wie v1.23.0 erlaubt, auch fuer einen PR feature/x im Text
            Invoke-Guard $Cmd $Tool $script:Release124 | Should -BeNullOrEmpty
            Invoke-Guard $Cmd.Replace('347', '401') $Tool $script:Release124 | Should -BeNullOrEmpty
        }
    }
    Context 'PR von feature/* nach release/v* (#341)' {
        BeforeAll {
            $script:Fix341 = New-Repo 'fix341' 'fix/x'
            $script:Dev341 = New-Repo 'dev341' 'dev/v1.2.0'
            function script:Get-Cwd341([string]$Branch) { @{ 'feature/x' = $script:Repo; 'fix/x' = $script:Fix341; 'dev/v1.2.0' = $script:Dev341 }[$Branch] }
        }
        BeforeEach {
            Set-Scenario 'Milestone ohne Draft' @{
                current = 'release/v1.2.0'
                '501' = @{ base = 'release/v1.2.0'; head = 'feature/x' }
                '502' = @{ base = 'release/v1.2.0'; head = 'fix/x' }
                '503' = @{ base = 'release/v1.2.0'; head = 'dev/v1.2.0' }
                '504' = @{ base = 'release/v1.2.0'; head = 'feature/x'; cross = $true }
                'feature/x' = @{ base = 'release/v1.2.0'; head = 'feature/x' }
                'https://github.com/Owner/Repo/pull/501' = @{ base = 'release/v1.2.0'; head = 'feature/x' }
            }
        }
        AfterAll { Set-Scenario 'Milestone ohne Draft' }
        It '<Tool>: blockiert gh pr create von feature/* nach release/v* mit Hinweis auf dev/v1.2.0: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                @{ Tool = $tool; Cmd = 'gh pr create --base release/v1.2.0 --title x' }
                @{ Tool = $tool; Cmd = 'gh pr create -B release/v1.2.0' }
                @{ Tool = $tool; Cmd = 'gh pr create --base=release/v1.2.0 -t x' }
                @{ Tool = $tool; Cmd = 'gh -R Owner/Repo pr create -B release/v1.2.0' }
                @{ Tool = $tool; Cmd = 'gh pr create --base dev/v1.2.0 --base release/v1.2.0' }
                @{ Tool = $tool; Cmd = 'gh pr create --base release/v1.2.0 && git status' }
                # Nicht sicher lesbar: Textsuche
                @{ Tool = $tool; Cmd = 'gh pr create --base release/v1.2.0; $X; echo "a' }
            }
        ) {
            $reason = Invoke-Guard $Cmd $Tool $script:Repo
            $reason | Should -Match 'ReleaseFlow-Guardrail'
            $reason | Should -Match 'dev/v1\.2\.0'
        }
        It 'nennt allgemein dev/vX.Y.Z, wenn die Base keine saubere Version ist' {
            Invoke-Guard 'gh pr create --base release/v1.2' 'Bash' $script:Repo | Should -Match 'dev/vX\.Y\.Z'
        }
        It 'nimmt bei gh pr create ein festes --head als Head des PR, bei einer Variable den ausgecheckten Branch' {
            Invoke-Guard 'gh pr create --head feature/x --base release/v1.2.0' 'Bash' $script:Fix341 | Should -Match 'dev/v1\.2\.0'
            Invoke-Guard 'gh pr create -H Owner:feature/x -B release/v1.2.0' 'PowerShell' $script:Fix341 | Should -Match 'dev/v1\.2\.0'
            Invoke-Guard 'gh pr create --head "$HEAD" --base release/v1.2.0' 'Bash' $script:Fix341 | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr create --head "$HEAD" --base release/v1.2.0' 'Bash' $script:Repo | Should -Match 'dev/v1\.2\.0'
        }
        It '<_>: laesst gh pr create --head fix/x nach release/v* auch auf feature/* durch (Beta-Fix)' -ForEach 'Bash', 'PowerShell' {
            Invoke-Guard 'gh pr create --head fix/x --base release/v1.2.0' $_ $script:Repo | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr create -H Owner:fix/x -B release/v1.2.0' $_ $script:Repo | Should -BeNullOrEmpty
        }
        It '<Tool>: laesst gh pr create von <From> nach release/v* durch' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') { foreach ($from in 'fix/x', 'dev/v1.2.0') { @{ Tool = $tool; From = $from } } }
        ) {
            Invoke-Guard 'gh pr create --base release/v1.2.0 --title x' $Tool (Get-Cwd341 $From) | Should -BeNullOrEmpty
            Invoke-Guard 'gh pr create -B "release/v1.2.0"' $Tool (Get-Cwd341 $From) | Should -BeNullOrEmpty
        }
        It '<Tool>: nimmt bei gh pr create nach master/main ein festes --head als Head des PR: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                @{ Tool = $tool; Cmd = 'gh pr create --head feature/x --base master'; Block = $true }
                @{ Tool = $tool; Cmd = 'gh pr create -H Owner:fix/x -B main'; Block = $true }
                @{ Tool = $tool; Cmd = 'gh pr create --head release/v1.0.0 --base master'; Block = $false }
                @{ Tool = $tool; Cmd = 'gh pr create --head "$HEAD" --base master'; Block = $false }
            }
        ) {
            $reason = Invoke-Guard $Cmd $Tool $script:Release
            if ($Block) { $reason | Should -Match 'Direkter (master|main)-Merge blockiert' } else { $reason | Should -BeNullOrEmpty }
            # Auf feature/* bleibt es beim Block, auch mit --head release/v*
            Invoke-Guard $Cmd $Tool $script:Repo | Should -Match 'Direkter (master|main)-Merge blockiert'
        }
        It '<Tool>, Ordner <From>: blockiert gh pr merge eines PR feature/x nach release/v1.2.0: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                foreach ($from in 'feature/x', 'fix/x', 'dev/v1.2.0') {
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 501 --squash' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 504 --squash' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge feature/x' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge "https://github.com/Owner/Repo/pull/501"' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 501 -R Owner/Repo' }
                    @{ Tool = $tool; From = $from; Cmd = $(if ($tool -eq 'Bash') { 'GH_REPO=Owner/Repo gh pr merge 501' } else { '$env:GH_REPO = ''Owner/Repo''; gh pr merge 501' }) }
                }
                # Ohne Ziel: PR des ausgecheckten Branches feature/x
                @{ Tool = $tool; From = 'feature/x'; Cmd = 'gh pr merge --squash' }
            }
        ) {
            $reason = Invoke-Guard $Cmd $Tool (Get-Cwd341 $From)
            $reason | Should -Match 'ReleaseFlow-Guardrail'
            $reason | Should -Match 'dev/v1\.2\.0'
        }
        It '<Tool>, Ordner <From>: laesst gh pr merge von fix/* und dev/v* nach release/v* durch: <Cmd>' -TestCases @(
            foreach ($tool in 'Bash', 'PowerShell') {
                foreach ($from in 'feature/x', 'fix/x', 'dev/v1.2.0') {
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 502 --squash' }
                    @{ Tool = $tool; From = $from; Cmd = 'gh pr merge 503 --merge' }
                }
                @{ Tool = $tool; From = 'fix/x'; Cmd = 'gh pr merge --squash' }
                @{ Tool = $tool; From = 'dev/v1.2.0'; Cmd = 'gh pr merge --merge' }
            }
        ) {
            Invoke-Guard $Cmd $Tool (Get-Cwd341 $From) | Should -BeNullOrEmpty
        }
    }
    Context 'Meldung bei Befehlstext in Argumenten (#350)' {
        BeforeAll {
            # Fester Teil des Hinweises: Textsuche, umformulieren, aus einer Datei lesen. Er steht vor Break-Glass
            $script:HintPattern = 'nur als Argument oder in nicht sicher lesbarer Form[\s\S]*Wächter[\s\S]*umformulieren[\s\S]*Datei[\s\S]*Break-Glass'
        }
        BeforeEach { Set-Scenario 'Milestone ohne Draft' @{ current = 'master'; '12' = @{ base = 'master'; head = 'feature/x' }; '501' = @{ base = 'release/v1.2.0'; head = 'feature/x' } } }
        AfterAll { Set-Scenario 'Milestone ohne Draft' }
        It '<Tool>: blockiert weiter und nennt die Textsuche: <Cmd>' -TestCases @(
            # Der Fall aus dem Vorgang: Titel einer Skriptdatei nennt gh pr merge
            @{ Tool = 'PowerShell'; Expect = 'gh pr merge auf'; Cmd = "& 'C:\tools\Set-GhText.ps1' -Repository owner/name -Neu -Titel 'fix(ps): guardrail prüft bei gh pr merge den Head des PR' -Text 'body.md'" }
            @{ Tool = 'Bash'; Expect = 'gh pr merge auf'; Cmd = 'npx x "gh pr merge 1"' }
            @{ Tool = 'PowerShell'; Expect = 'gh pr merge auf'; Cmd = 'npx x "gh pr merge 1"' }
            # eval und Invoke-Expression mit veraenderlichem Text: nicht sicher lesbar
            @{ Tool = 'Bash'; Expect = 'gh pr merge auf'; Cmd = 'x="gh pr merge 1"; eval "${x/1/2}"' }
            @{ Tool = 'PowerShell'; Expect = 'gh pr merge auf'; Cmd = '$c = "gh pr merge 1"; Invoke-Expression ($c -replace "1","2")' }
            # #341: PR feature/x nach release/v1.2.0
            @{ Tool = 'Bash'; Expect = 'dev/v1\.2\.0'; Cmd = 'npx x "gh pr merge 501"' }
            @{ Tool = 'Bash'; Expect = 'Direkter master-Merge'; Cmd = 'npx x "gh pr create --base master"' }
            @{ Tool = 'PowerShell'; Expect = 'Kein aktiver Train'; Cmd = 'npx x "git push"' }
        ) {
            $reason = Invoke-Guard $Cmd $Tool $script:Repo
            $reason | Should -Match $Expect
            $reason | Should -Match $script:HintPattern
            # Nur einmal, nichts hinter Break-Glass
            ([regex]::Matches($reason, 'Hinweis:')).Count | Should -Be 1
            $reason | Should -Not -Match 'Break-Glass[\s\S]*Hinweis:'
        }
        It '<Tool>: ein echter Befehl bekommt die bisherige Meldung ohne Hinweis: <Cmd>' -TestCases @(
            @{ Tool = 'Bash'; Expect = 'gh pr merge auf master'; Cmd = 'gh pr merge 12' }
            # eval und Invoke-Expression mit festem Text fuehren gh pr merge aus: echter Befehl, blockiert weiter
            @{ Tool = 'Bash'; Expect = 'gh pr merge auf'; Cmd = 'eval "gh pr merge 1"' }
            @{ Tool = 'PowerShell'; Expect = 'gh pr merge auf'; Cmd = "Invoke-Expression 'gh pr merge 1'" }
            @{ Tool = 'PowerShell'; Expect = 'dev/v1\.2\.0'; Cmd = 'gh pr merge 501' }
            @{ Tool = 'Bash'; Expect = 'Direkter master-Merge'; Cmd = 'gh pr create --base master' }
            @{ Tool = 'PowerShell'; Expect = 'Kein aktiver Train'; Cmd = 'git push' }
            # Echter Push neben dem Text: der echte Befehl zaehlt
            @{ Tool = 'Bash'; Expect = 'Kein aktiver Train'; Cmd = 'git push; npx x "git push"' }
        ) {
            $reason = Invoke-Guard $Cmd $Tool $script:Repo
            $reason | Should -Match $Expect
            $reason | Should -Not -Match 'nur als Argument'
        }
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
        Copy-Item $script:GuardPath, (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1') $copy
        if ($Broken) { foreach ($file in 'BashCommand.ps1', 'ExecutedCommand.ps1') { Set-Content -LiteralPath (Join-Path $copy $file) -Value "throw 'kaputt'" } }
        $guard = Join-Path $copy 'releaseflow-guardrail.ps1'
        Invoke-GuardProcess 'gh pr create --title x' 'Bash' $script:Repo $guard | Should -Match 'Kein --base'
        Invoke-GuardProcess 'echo "gh pr create --base master"' 'PowerShell' $script:Repo $guard | Should -Match 'Direkter master-Merge'
        Invoke-GuardProcess 'git status' 'Bash' $script:Repo $guard | Should -BeNullOrEmpty
    }
}
