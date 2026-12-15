#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

Describe 'Install/Update-KAgentsVS.ps1 - Legacy-Cleanup bei aktivem Plugin' {

    BeforeAll {
        $script:InstallScript = Join-Path $PSScriptRoot '..' 'Install-KAgentsVS.ps1'
        $script:UpdateScript = Join-Path $PSScriptRoot '..' 'Update-KAgentsVS.ps1'
        $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $script:AgentsSource = Join-Path $script:RepoRoot 'plugins' 'kagents' 'agents'

        $script:KnownAgentNames = Get-ChildItem -Path $script:AgentsSource -Filter '*.agent.md' | Select-Object -ExpandProperty Name
        $script:KnownAgentName = $script:KnownAgentNames[0]

        $script:OriginalUserProfile = $env:USERPROFILE
        $script:OriginalHome = $env:HOME
    }

    AfterAll {
        $env:USERPROFILE = $script:OriginalUserProfile
        $env:HOME = $script:OriginalHome
    }

    BeforeEach {
        $script:TmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-190-test-$(New-Guid)"
        New-Item -ItemType Directory -Path $script:TmpRoot -Force | Out-Null

        # Beide Variablen umleiten: unter Linux ist nur HOME gesetzt
        $env:USERPROFILE = $script:TmpRoot
        $env:HOME = $script:TmpRoot

        $script:AgentsPath = Join-Path $script:TmpRoot '.github' 'agents'
        $script:SkillsPath = Join-Path $script:TmpRoot '.github' 'skills'
        New-Item -ItemType Directory -Path $script:AgentsPath -Force | Out-Null
        New-Item -ItemType Directory -Path $script:SkillsPath -Force | Out-Null

        $script:LegacyAgentPath = Join-Path $script:AgentsPath $script:KnownAgentName
        Set-Content -Path $script:LegacyAgentPath -Value 'legacy-agent-content' -NoNewline

        $script:ForeignAgentPath = Join-Path $script:AgentsPath 'foreign-custom.agent.md'
        Set-Content -Path $script:ForeignAgentPath -Value 'foreign-agent-content' -NoNewline

        $script:CopilotPluginAgentsPath = Join-Path $script:TmpRoot '.copilot' 'installed-plugins' 'kagents' 'kagents' 'agents'
        New-Item -ItemType Directory -Path $script:CopilotPluginAgentsPath -Force | Out-Null
    }

    AfterEach {
        Remove-Item -Path $script:TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    Context 'Install-KAgentsVS.ps1' {

    It 'entfernt nur bekannte Legacy-K.Agents-Dateien und laesst fremde Agent-Dateien bestehen' {
        & $script:InstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null

        Test-Path $script:LegacyAgentPath | Should -BeFalse
        Test-Path $script:ForeignAgentPath | Should -BeTrue
    }

    It 'ist idempotent bei wiederholter Ausfuehrung' {
        & $script:InstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null
        & $script:InstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null

        Test-Path $script:LegacyAgentPath | Should -BeFalse
        Test-Path $script:ForeignAgentPath | Should -BeTrue

        $remaining = Get-ChildItem -Path $script:AgentsPath -Filter '*.agent.md' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        @($remaining | Where-Object { $_ -in $script:KnownAgentNames }).Count | Should -Be 0
    }

    Context 'ueber einer Installation von v1.22.0 (#318)' {

    BeforeEach {
        # Nachbau: aktuelle Skills ohne references/, ein zusammengelegter Skill, ein eigener
        foreach ($name in 'releaseflow-domain', 'security-audit', 'solution-layer-design', 'eigener-skill') {
            New-Item -ItemType Directory -Path (Join-Path $script:SkillsPath $name) -Force | Out-Null
            Set-Content -Path (Join-Path $script:SkillsPath $name 'SKILL.md') -Value 'alt' -NoNewline
        }
        $script:InstallArguments = @{ AgentsPath = $script:AgentsPath; SkillsPath = $script:SkillsPath; SkipInstructions = $true }
    }

    It 'ersetzt vorhandene Skill-Ordner, statt den neuen Stand hineinzuverschachteln' {
        & $script:InstallScript @script:InstallArguments *>&1 | Out-Null

        $source = Join-Path $script:RepoRoot 'plugins' 'kagents' 'skills'
        $expected = Get-ChildItem -Path $source -Recurse -File | ForEach-Object { [System.IO.Path]::GetRelativePath($source, $_.FullName) } | Sort-Object
        $actual = Get-ChildItem -Path $script:SkillsPath -Recurse -File | ForEach-Object { [System.IO.Path]::GetRelativePath($script:SkillsPath, $_.FullName) } |
            Where-Object { $_ -notlike 'eigener-skill*' } | Sort-Object
        $actual | Should -Be $expected
        Get-Content -Path (Join-Path $script:SkillsPath 'security-audit' 'SKILL.md') -Raw |
            Should -BeExactly (Get-Content -Path (Join-Path $source 'security-audit' 'SKILL.md') -Raw)
    }

    It 'entfernt die zusammengelegten Skill-Ordner und laesst fremde Skills bestehen' {
        & $script:InstallScript @script:InstallArguments *>&1 | Out-Null

        Test-Path (Join-Path $script:SkillsPath 'solution-layer-design') | Should -BeFalse
        Get-Content -Path (Join-Path $script:SkillsPath 'eigener-skill' 'SKILL.md') -Raw | Should -BeExactly 'alt'
        Test-Path (Join-Path $script:SkillsPath 'app-architecture' 'SKILL.md') | Should -BeTrue
    }

    It 'aendert mit -WhatIf nichts' {
        & $script:InstallScript @script:InstallArguments -WhatIf *>&1 | Out-Null

        (Get-ChildItem -Path $script:SkillsPath -Directory | Sort-Object Name).Name |
            Should -Be @('eigener-skill', 'releaseflow-domain', 'security-audit', 'solution-layer-design')
        Get-Content -Path (Join-Path $script:SkillsPath 'security-audit' 'SKILL.md') -Raw | Should -BeExactly 'alt'
        Test-Path $script:LegacyAgentPath | Should -BeTrue
    }
    }

    It 'laesst einen eigenen Skill mit dem Namen eines zusammengelegten stehen, auch beim zweiten Lauf (#318)' {
        $own = Join-Path $script:SkillsPath 'readme-patterns'
        New-Item -ItemType Directory -Path $own -Force | Out-Null
        Set-Content -Path (Join-Path $own 'SKILL.md') -Value 'eigener Text' -NoNewline

        # Der zweite Lauf findet K.Agents vor, aber einen Stand, der diesen Ordner nie angelegt hat
        foreach ($run in 1, 2) {
            & $script:InstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null
            Get-Content -Path (Join-Path $own 'SKILL.md') -Raw -ErrorAction SilentlyContinue | Should -BeExactly 'eigener Text' -Because "Lauf $run"
        }
    }
    }

    Context 'Update-KAgentsVS.ps1' {

    It 'entfernt bekannte Legacy-Dateien und kopiert sie bei aktivem Plugin nicht erneut' {
        & $script:UpdateScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null

        Test-Path $script:LegacyAgentPath | Should -BeFalse
        Test-Path $script:ForeignAgentPath | Should -BeTrue

        $remaining = Get-ChildItem -Path $script:AgentsPath -Filter '*.agent.md' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        @($remaining | Where-Object { $_ -in $script:KnownAgentNames }).Count | Should -Be 0
    }

    It 'kopiert Agents weiterhin, wenn kein Plugin installiert ist' {
        Remove-Item -Path (Join-Path $script:TmpRoot '.copilot') -Recurse -Force -ErrorAction SilentlyContinue

        & $script:UpdateScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null

        Test-Path $script:LegacyAgentPath | Should -BeTrue
    }

    It 'entfernt die in #318 zusammengelegten Skill-Ordner und laesst fremde Skills bestehen' {
        $retired = Join-Path $script:SkillsPath 'maui-performance'
        $foreign = Join-Path $script:SkillsPath 'eigener-skill'
        New-Item -ItemType Directory -Path $retired, $foreign -Force | Out-Null
        Set-Content -Path (Join-Path $retired 'SKILL.md') -Value 'alt'

        & $script:UpdateScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -SkipInstructions *>&1 | Out-Null

        Test-Path $retired | Should -BeFalse
        Test-Path $foreign | Should -BeTrue
        Test-Path (Join-Path $script:SkillsPath 'maui-patterns' 'SKILL.md') | Should -BeTrue
    }
    }
}

Describe 'Uninstall-KAgentsVS.ps1 und die Liste zusammengelegter Skills (#318)' {

    BeforeAll {
        $script:UninstallScript = Join-Path $PSScriptRoot '..' 'Uninstall-KAgentsVS.ps1'
        $script:UpdateScriptPath = Join-Path $PSScriptRoot '..' 'Update-KAgentsVS.ps1'
        $script:InstallScriptPath = Join-Path $PSScriptRoot '..' 'Install-KAgentsVS.ps1'
        $script:SkillsSource = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'plugins' 'kagents' 'skills'

        # Liest die Liste '$retiredSkills = @(...)' aus einem Skript, ohne es auszufuehren.
        function script:Get-RetiredSkillList {
            param([Parameter(Mandatory)][string]$Path)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
            $assign = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left.Extent.Text -eq '$retiredSkills'
            }, $true)
            if (-not $assign) { return @() }
            @($assign.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) |
                ForEach-Object Value)
        }
    }

    BeforeEach {
        $script:UninstallRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-318-test-$(New-Guid)"
        $script:UAgents = Join-Path $script:UninstallRoot 'agents'
        $script:USkills = Join-Path $script:UninstallRoot 'skills'
        New-Item -ItemType Directory -Path $script:UAgents, $script:USkills -Force | Out-Null
    }

    AfterEach {
        Remove-Item -Path $script:UninstallRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'Install, Update und Uninstall nennen dieselben 18 entfernten Skills, keiner davon existiert noch' {
        $update = @(Get-RetiredSkillList -Path $script:UpdateScriptPath)
        $uninstall = @(Get-RetiredSkillList -Path $script:UninstallScript)
        $install = @(Get-RetiredSkillList -Path $script:InstallScriptPath)
        $update | Should -HaveCount 18
        @($update | Sort-Object -Unique) | Should -HaveCount 18
        ($uninstall | Sort-Object) | Should -Be ($update | Sort-Object)
        ($install | Sort-Object) | Should -Be ($update | Sort-Object)
        $current = Get-ChildItem -LiteralPath $script:SkillsSource -Directory | Select-Object -ExpandProperty Name
        @($update | Where-Object { $_ -in $current }) | Should -BeNullOrEmpty
    }

    It 'Uninstall entfernt aktuelle und zusammengelegte K.Agents-Skills, fremde bleiben' {
        foreach ($name in 'maui-patterns', 'database-performance', 'eigener-skill') {
            New-Item -ItemType Directory -Path (Join-Path $script:USkills $name) -Force | Out-Null
        }

        & $script:UninstallScript -AgentsPath $script:UAgents -SkillsPath $script:USkills *>&1 | Out-Null

        Test-Path (Join-Path $script:USkills 'maui-patterns') | Should -BeFalse
        Test-Path (Join-Path $script:USkills 'database-performance') | Should -BeFalse
        Test-Path (Join-Path $script:USkills 'eigener-skill') | Should -BeTrue
    }
}
