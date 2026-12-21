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

        # -WhatIf meldet ueber den Host ("What If: ..."), das laesst sich im selben Prozess nicht
        # umleiten (*>&1 faengt es nicht). Deshalb laeuft der Aufruf in einem Kindprozess; die Ausgabe
        # des Kindprozesses wird zurueckgegeben und kann geprueft werden.
        function script:Invoke-ScriptWhatIf {
            param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$Arguments)
            $list = foreach ($key in $Arguments.Keys) {
                "-$key"
                if ($Arguments[$key] -isnot [bool]) { [string]$Arguments[$key] }
            }
            $output = & pwsh -NoProfile -NonInteractive -File $Path @list -WhatIf -InformationAction Continue 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) { throw "WhatIf-Aufruf von $Path endete mit Exitcode ${LASTEXITCODE}: $output" }
            return $output
        }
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
        $expected = Get-ChildItem -Path $source -Recurse -File -Force | ForEach-Object { [System.IO.Path]::GetRelativePath($source, $_.FullName) } | Sort-Object
        $actual = Get-ChildItem -Path $script:SkillsPath -Recurse -File -Force | ForEach-Object { [System.IO.Path]::GetRelativePath($script:SkillsPath, $_.FullName) } |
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
        Invoke-ScriptWhatIf -Path $script:InstallScript -Arguments $script:InstallArguments | Out-Null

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

        & $script:UninstallScript -AgentsPath $script:UAgents -SkillsPath $script:USkills -ToolsPath (Join-Path $script:UninstallRoot 'kagents' 'tools') *>&1 | Out-Null

        Test-Path (Join-Path $script:USkills 'maui-patterns') | Should -BeFalse
        Test-Path (Join-Path $script:USkills 'database-performance') | Should -BeFalse
        Test-Path (Join-Path $script:USkills 'eigener-skill') | Should -BeTrue
    }
}

Describe 'Install/Update/Uninstall-KAgentsVS.ps1 - Werkzeuge und Platzhalter (#363)' {

    BeforeAll {
        $script:InstallScript = Join-Path $PSScriptRoot '..' 'Install-KAgentsVS.ps1'
        $script:UpdateScript = Join-Path $PSScriptRoot '..' 'Update-KAgentsVS.ps1'
        $script:UninstallScript = Join-Path $PSScriptRoot '..' 'Uninstall-KAgentsVS.ps1'
        $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $script:PluginSource = Join-Path $script:RepoRoot 'plugins' 'kagents'
        $script:ToolsSource = Join-Path $script:PluginSource 'tools'
        $script:SkillsSource = Join-Path $script:PluginSource 'skills'
        $script:Placeholder = '${CLAUDE_PLUGIN_ROOT}'

        function script:Get-RelativeFileList {
            param([Parameter(Mandatory)][string]$Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force |
                ForEach-Object { [System.IO.Path]::GetRelativePath($Root, $_.FullName) } | Sort-Object)
        }

        $script:OriginalUserProfile = $env:USERPROFILE
        $script:OriginalHome = $env:HOME

        # -WhatIf meldet ueber den Host ("What If: ..."), das laesst sich im selben Prozess nicht
        # umleiten (*>&1 faengt es nicht). Deshalb laeuft der Aufruf in einem Kindprozess; die Ausgabe
        # des Kindprozesses wird zurueckgegeben und kann geprueft werden.
        function script:Invoke-ScriptWhatIf {
            param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$Arguments)
            $list = foreach ($key in $Arguments.Keys) {
                "-$key"
                if ($Arguments[$key] -isnot [bool]) { [string]$Arguments[$key] }
            }
            $output = & pwsh -NoProfile -NonInteractive -File $Path @list -WhatIf -InformationAction Continue 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) { throw "WhatIf-Aufruf von $Path endete mit Exitcode ${LASTEXITCODE}: $output" }
            return $output
        }
    }

    AfterAll {
        $env:USERPROFILE = $script:OriginalUserProfile
        $env:HOME = $script:OriginalHome
    }

    BeforeEach {
        # Alle Zielpfade liegen im Temp-Ordner; USERPROFILE/HOME zeigen ebenfalls dorthin
        $script:TmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-363-test-$(New-Guid)"
        New-Item -ItemType Directory -Path $script:TmpRoot -Force | Out-Null
        $env:USERPROFILE = $script:TmpRoot
        $env:HOME = $script:TmpRoot

        $script:AgentsPath = Join-Path $script:TmpRoot '.github' 'agents'
        $script:SkillsPath = Join-Path $script:TmpRoot '.github' 'skills'
        $script:KagentsDir = Join-Path $script:TmpRoot '.github' 'kagents'
        $script:ToolsPath = Join-Path $script:KagentsDir 'tools'
        $script:Arguments = @{
            AgentsPath = $script:AgentsPath; SkillsPath = $script:SkillsPath
            ToolsPath = $script:ToolsPath; SkipInstructions = $true
        }
    }

    AfterEach {
        Remove-Item -Path $script:TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    Context 'Install-KAgentsVS.ps1' {

        It 'kopiert den ganzen tools-Ordner nach ToolsPath (alle Unterordner, auch kuenftige)' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            Get-RelativeFileList -Root $script:ToolsPath | Should -Be (Get-RelativeFileList -Root $script:ToolsSource)
            Test-Path (Join-Path $script:ToolsPath 'releaseflow' 'Get-ReleaseTrain.ps1') | Should -BeTrue
            Test-Path (Join-Path $script:ToolsPath 'github' 'Set-GhText.ps1') | Should -BeTrue
        }

        It 'laesst die kopierten Werkzeuge unveraendert (auch Dateien, die den Platzhalter nennen)' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            foreach ($rel in Get-RelativeFileList -Root $script:ToolsSource) {
                (Get-FileHash -LiteralPath (Join-Path $script:ToolsPath $rel)).Hash |
                    Should -Be (Get-FileHash -LiteralPath (Join-Path $script:ToolsSource $rel)).Hash -Because $rel
            }
        }

        It 'laesst in kopierten Skills keinen Platzhalter zurueck' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            $left = @(Get-ChildItem -LiteralPath $script:SkillsPath -Recurse -File -Force |
                Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -like "*$($script:Placeholder)*" })
            $left | Should -BeNullOrEmpty
        }

        It 'setzt in den Skills den Ordner ueber ToolsPath ein, sodass tools/... aufloest' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            $expectedRoot = ($script:KagentsDir -replace '\\', '/')
            $skill = Get-Content -LiteralPath (Join-Path $script:SkillsPath 'releaseflow-train-status' 'SKILL.md') -Raw
            $skill | Should -BeLike "*$expectedRoot/tools/releaseflow/Get-ReleaseTrain.ps1*"
            $skill | Should -Not -Match '\\'
            (Join-Path $expectedRoot 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1') | Should -Exist
        }

        It 'laesst in allen kopierten Skills und Agents weder Platzhalter noch Erklaersatz zurueck' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            $copies = @(Get-ChildItem -LiteralPath $script:SkillsPath, $script:AgentsPath -Recurse -File -Force)
            $copies.Count | Should -BeGreaterThan 0
            foreach ($file in $copies) {
                $text = Get-Content -LiteralPath $file.FullName -Raw
                $text | Should -Not -BeLike "*$($script:Placeholder)*" -Because $file.FullName
                $text | Should -Not -Match 'setzt Claude Code beim Laden des Skills ein' -Because $file.FullName
                $text | Should -Not -Match 'Pfad des installierten Plugins' -Because $file.FullName
            }
        }
        It 'laesst die Quelldateien im Repo unveraendert' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            Get-Content -LiteralPath (Join-Path $script:SkillsSource 'releaseflow-push' 'SKILL.md') -Raw |
                Should -BeLike "*$($script:Placeholder)*"
        }

        It 'ersetzt den Platzhalter auch in den kopierten Agents' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            $planning = Get-Content -LiteralPath (Join-Path $script:AgentsPath 'planning.agent.md') -Raw
            $planning | Should -Not -BeLike "*$($script:Placeholder)*"
            $planning | Should -BeLike "*$($script:KagentsDir -replace '\\', '/')/tools/github/Set-GhText.ps1*"
        }

        It 'kopiert Skills und Werkzeuge auch bei installiertem Copilot-Plugin, aber keine Agents' {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:TmpRoot '.copilot' 'installed-plugins' 'kagents' 'kagents' 'agents') | Out-Null

            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            Test-Path (Join-Path $script:AgentsPath 'planning.agent.md') | Should -BeFalse
            Test-Path (Join-Path $script:ToolsPath 'github' 'Set-GhText.ps1') | Should -BeTrue
            Get-Content -LiteralPath (Join-Path $script:SkillsPath 'github-text' 'SKILL.md') -Raw |
                Should -Not -BeLike "*$($script:Placeholder)*"
        }

        It 'aendert mit -WhatIf nichts' {
            Invoke-ScriptWhatIf -Path $script:InstallScript -Arguments $script:Arguments | Out-Null

            Test-Path $script:ToolsPath | Should -BeFalse
            Test-Path $script:KagentsDir | Should -BeFalse
        }

        It 'weist einen ToolsPath ohne Ordnernamen tools ab und loescht nichts' {
            $bad = Join-Path $script:KagentsDir 'werkzeuge'
            New-Item -ItemType Directory -Force -Path $bad | Out-Null
            Set-Content -LiteralPath (Join-Path $bad 'bleibt.txt') -Value 'x'
            $a = $script:Arguments.Clone(); $a.ToolsPath = $bad

            { & $script:InstallScript @a *>&1 | Out-Null } | Should -Throw -ExpectedMessage "*Ordner namens 'tools'*"
            Test-Path (Join-Path $bad 'bleibt.txt') | Should -BeTrue
            Test-Path $script:SkillsPath | Should -BeFalse
        }

        It 'weist die Repo-Quelle als ToolsPath ab, die Quelle bleibt erhalten' {
            $before = Get-RelativeFileList -Root $script:ToolsSource
            $a = $script:Arguments.Clone(); $a.ToolsPath = $script:ToolsSource

            { & $script:InstallScript @a *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:ToolsSource | Should -Be $before
        }

        It 'loest einen relativen ToolsPath gegen den aktuellen Ordner auf' {
            New-Item -ItemType Directory -Force -Path $script:KagentsDir | Out-Null
            Push-Location $script:KagentsDir
            try {
                $a = $script:Arguments.Clone(); $a.ToolsPath = './tools'
                & $script:InstallScript @a *>&1 | Out-Null
            } finally { Pop-Location }

            Test-Path (Join-Path $script:ToolsPath 'github' 'Set-GhText.ps1') | Should -BeTrue
            $text = Get-Content -LiteralPath (Join-Path $script:SkillsPath 'github-text' 'SKILL.md') -Raw
            $text | Should -BeLike "*$($script:KagentsDir -replace '\\', '/')/tools/github/Set-GhText.ps1*"
            $text | Should -Not -BeLike '*"./tools*'
        }

        It 'meldet das Kopieren der Werkzeuge mit -WhatIf nicht' {
            $output = Invoke-ScriptWhatIf -Path $script:InstallScript -Arguments $script:Arguments
            $output | Should -Match 'What If' -Because 'der Aufruf lief wirklich mit -WhatIf'
            $output | Should -Not -Match 'Werkzeuge kopiert'
        }
    }

    Context 'Update-KAgentsVS.ps1' {

        It 'ersetzt die Werkzeuge vollstaendig: veraltete Dateien verschwinden, fremde Ordner daneben bleiben' {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:ToolsPath 'alt') | Out-Null
            Set-Content -LiteralPath (Join-Path $script:ToolsPath 'alt' 'veraltet.ps1') -Value 'alt'
            Set-Content -LiteralPath (Join-Path $script:ToolsPath 'Stale.ps1') -Value 'alt'
            Set-Content -LiteralPath (Join-Path $script:KagentsDir 'fremd.txt') -Value 'bleibt'

            & $script:UpdateScript @script:Arguments *>&1 | Out-Null

            Test-Path (Join-Path $script:ToolsPath 'Stale.ps1') | Should -BeFalse
            Test-Path (Join-Path $script:ToolsPath 'alt') | Should -BeFalse
            Get-RelativeFileList -Root $script:ToolsPath | Should -Be (Get-RelativeFileList -Root $script:ToolsSource)
            Test-Path (Join-Path $script:KagentsDir 'fremd.txt') | Should -BeTrue
        }

        It 'ersetzt den Platzhalter in Skills und Agents und entfernt den Erklaersatz' {
            & $script:UpdateScript @script:Arguments *>&1 | Out-Null

            $left = @(Get-ChildItem -LiteralPath $script:SkillsPath, $script:AgentsPath -Recurse -File -Force |
                Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -like "*$($script:Placeholder)*" })
            $left | Should -BeNullOrEmpty
            Get-Content -LiteralPath (Join-Path $script:SkillsPath 'github-text' 'SKILL.md') -Raw |
                Should -Not -Match 'setzt Claude Code beim Laden des Skills ein'
            Get-Content -LiteralPath (Join-Path $script:SkillsPath 'github-text' 'SKILL.md') -Raw |
                Should -BeLike "*$($script:KagentsDir -replace '\\', '/')/tools/github/Set-GhText.ps1*"
        }

        It 'weist einen ToolsPath ohne Ordnernamen tools ab und loescht nichts' {
            $bad = Join-Path $script:KagentsDir 'werkzeuge'
            New-Item -ItemType Directory -Force -Path $bad | Out-Null
            Set-Content -LiteralPath (Join-Path $bad 'bleibt.txt') -Value 'x'
            $a = $script:Arguments.Clone(); $a.ToolsPath = $bad

            { & $script:UpdateScript @a *>&1 | Out-Null } | Should -Throw -ExpectedMessage "*Ordner namens 'tools'*"
            Test-Path (Join-Path $bad 'bleibt.txt') | Should -BeTrue
        }

        It 'weist die Repo-Quelle als ToolsPath ab, die Quelle bleibt erhalten' {
            $before = Get-RelativeFileList -Root $script:ToolsSource
            $a = $script:Arguments.Clone(); $a.ToolsPath = $script:ToolsSource

            { & $script:UpdateScript @a *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:ToolsSource | Should -Be $before
        }

        It 'loest einen relativen ToolsPath gegen den aktuellen Ordner auf (#375)' {
            New-Item -ItemType Directory -Force -Path (Join-Path $script:ToolsPath 'alt') | Out-Null
            Set-Content -LiteralPath (Join-Path $script:ToolsPath 'Stale.ps1') -Value 'alt'
            Set-Content -LiteralPath (Join-Path $script:KagentsDir 'fremd.txt') -Value 'bleibt'
            Push-Location $script:KagentsDir
            try {
                $a = $script:Arguments.Clone(); $a.ToolsPath = './tools'
                & $script:UpdateScript @a *>&1 | Out-Null
            } finally { Pop-Location }

            Test-Path (Join-Path $script:ToolsPath 'Stale.ps1') | Should -BeFalse
            Get-RelativeFileList -Root $script:ToolsPath | Should -Be (Get-RelativeFileList -Root $script:ToolsSource)
            Test-Path (Join-Path $script:KagentsDir 'fremd.txt') | Should -BeTrue
            Get-Content -LiteralPath (Join-Path $script:SkillsPath 'github-text' 'SKILL.md') -Raw |
                Should -BeLike "*$($script:KagentsDir -replace '\\', '/')/tools/github/Set-GhText.ps1*"
        }

        It 'aendert mit -WhatIf nichts an vorhandenen Werkzeugen' {
            New-Item -ItemType Directory -Force -Path $script:ToolsPath | Out-Null
            Set-Content -LiteralPath (Join-Path $script:ToolsPath 'Stale.ps1') -Value 'alt'

            Invoke-ScriptWhatIf -Path $script:UpdateScript -Arguments $script:Arguments | Out-Null

            Test-Path (Join-Path $script:ToolsPath 'Stale.ps1') | Should -BeTrue
        }
    }

    Context 'Uninstall-KAgentsVS.ps1' {

        It 'entfernt die Werkzeuge und den leeren Ordner kagents' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath $script:ToolsPath *>&1 | Out-Null

            Test-Path $script:ToolsPath | Should -BeFalse
            Test-Path $script:KagentsDir | Should -BeFalse
        }

        It 'laesst den Ordner kagents stehen, wenn dort noch etwas anderes liegt' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:KagentsDir 'fremd.txt') -Value 'bleibt'

            & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath $script:ToolsPath *>&1 | Out-Null

            Test-Path $script:ToolsPath | Should -BeFalse
            Test-Path (Join-Path $script:KagentsDir 'fremd.txt') | Should -BeTrue
        }

        It 'weist einen ToolsPath ohne Ordnernamen tools ab und loescht nichts' {
            $bad = Join-Path $script:KagentsDir 'werkzeuge'
            New-Item -ItemType Directory -Force -Path $bad | Out-Null
            Set-Content -LiteralPath (Join-Path $bad 'bleibt.txt') -Value 'x'

            { & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath $bad *>&1 | Out-Null } |
                Should -Throw -ExpectedMessage "*Ordner namens 'tools'*"
            Test-Path (Join-Path $bad 'bleibt.txt') | Should -BeTrue
        }

        It 'weist die Repo-Quelle als ToolsPath ab, die Quelle bleibt erhalten' {
            $before = Get-RelativeFileList -Root $script:ToolsSource

            { & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath $script:ToolsSource *>&1 | Out-Null } |
                Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:ToolsSource | Should -Be $before
        }

        It 'loest einen relativen ToolsPath gegen den aktuellen Ordner auf (#375)' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null
            Set-Content -LiteralPath (Join-Path $script:KagentsDir 'fremd.txt') -Value 'bleibt'

            Push-Location $script:KagentsDir
            try {
                & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath './tools' *>&1 | Out-Null
            } finally { Pop-Location }

            Test-Path $script:ToolsPath | Should -BeFalse
            Test-Path (Join-Path $script:KagentsDir 'fremd.txt') | Should -BeTrue
        }

        It 'kommt ohne installierte Werkzeuge zurecht' {
            { & $script:UninstallScript -AgentsPath $script:AgentsPath -SkillsPath $script:SkillsPath -ToolsPath $script:ToolsPath *>&1 | Out-Null } |
                Should -Not -Throw
        }

        It 'aendert mit -WhatIf nichts' {
            & $script:InstallScript @script:Arguments *>&1 | Out-Null

            Invoke-ScriptWhatIf -Path $script:UninstallScript -Arguments @{ AgentsPath = $script:AgentsPath; SkillsPath = $script:SkillsPath; ToolsPath = $script:ToolsPath } | Out-Null

            Test-Path (Join-Path $script:ToolsPath 'github' 'Set-GhText.ps1') | Should -BeTrue
        }
    }
}

Describe 'Install/Update/Uninstall-KAgentsVS.ps1 - Links in der Quellpruefung (#375)' {

    BeforeAll {
        $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $script:RealScripts = Join-Path $script:RepoRoot 'scripts'
        $script:RealPlugin = Join-Path $script:RepoRoot 'plugins' 'kagents'

        function script:Get-RelativeFileList {
            param([Parameter(Mandatory)][string]$Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force |
                ForEach-Object { [System.IO.Path]::GetRelativePath($Root, $_.FullName) } | Sort-Object)
        }

        # Windows: Junction (ohne Adminrechte), sonst symbolischer Link
        function script:New-TestLink {
            param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target)
            $type = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            New-Item -ItemType $type -Path $Path -Target $Target | Out-Null
            $script:TestLinks += $Path
        }

        $script:OriginalUserProfile = $env:USERPROFILE
        $script:OriginalHome = $env:HOME
    }

    AfterAll {
        $env:USERPROFILE = $script:OriginalUserProfile
        $env:HOME = $script:OriginalHome
    }

    BeforeEach {
        # Die Skripte laufen NUR als Kopie im Temp-Ordner: Ihre Quelle ($PSScriptRoot/../plugins/kagents)
        # ist dann die Kopie. Ein roter Test kann so keine Dateien im echten Repo loeschen.
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-375-test-$(New-Guid)"
        $script:TestLinks = @()
        $script:CopyRoot = Join-Path $script:Work 'kopie'
        $copyScripts = Join-Path $script:CopyRoot 'scripts'
        $copyPlugin = Join-Path $script:CopyRoot 'plugins' 'kagents'
        New-Item -ItemType Directory -Path $copyScripts, $copyPlugin -Force | Out-Null
        Get-ChildItem -LiteralPath $script:RealScripts -Filter '*.ps1' -File | Copy-Item -Destination $copyScripts
        foreach ($folder in 'agents', 'skills', 'tools') {
            Copy-Item -LiteralPath (Join-Path $script:RealPlugin $folder) -Destination (Join-Path $copyPlugin $folder) -Recurse
        }
        $script:CopiedPlugin = $copyPlugin
        $script:CopiedTools = Join-Path $copyPlugin 'tools'
        $script:SourceBefore = Get-RelativeFileList -Root $script:CopiedTools

        $profileRoot = Join-Path $script:Work 'profil'
        $env:USERPROFILE = $profileRoot
        $env:HOME = $profileRoot
        $script:AgentsPath = Join-Path $profileRoot 'agents'
        $script:SkillsPath = Join-Path $profileRoot 'skills'

        # Ruft die KOPIE eines Skripts auf (Install, Update oder Uninstall)
        function script:Invoke-CopiedScript {
            param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$ToolsPath)
            $arguments = @{ AgentsPath = $script:AgentsPath; SkillsPath = $script:SkillsPath; ToolsPath = $ToolsPath }
            if ($Name -ne 'Uninstall') { $arguments.SkipInstructions = $true }
            & (Join-Path $script:CopyRoot 'scripts' "$Name-KAgentsVS.ps1") @arguments *>&1 | Out-Null
        }
    }

    AfterEach {
        # Links zuerst und ohne Rekursion entfernen, damit nie ueber einen Link in ein Ziel geloescht wird
        foreach ($link in $script:TestLinks) {
            if ([System.IO.Directory]::Exists($link)) { [System.IO.Directory]::Delete($link, $false) }
        }
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'arbeitet nur mit einer Kopie: Skripte und Quelle liegen im Temp-Ordner, nicht im Repo' {
        $script:CopyRoot | Should -BeLike "$([System.IO.Path]::GetTempPath())*"
        $script:CopyRoot | Should -Not -BeLike "$($script:RepoRoot)*"
        $script:SourceBefore | Should -Not -BeNullOrEmpty
    }

    Context '<Action>' -ForEach @(
        @{ Action = 'Install' }
        @{ Action = 'Update' }
        @{ Action = 'Uninstall' }
    ) {

        It 'weist einen Link auf den Quellordner des Plugins als Elternordner von ToolsPath ab' {
            $link = Join-Path $script:Work 'link'
            New-TestLink -Path $link -Target $script:CopiedPlugin

            { Invoke-CopiedScript -Name $Action -ToolsPath (Join-Path $link 'tools') } |
                Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:CopiedTools | Should -Be $script:SourceBefore
        }

        It 'weist einen Link auf einen uebergeordneten Ordner der Quelle ab' {
            $link = Join-Path $script:Work 'link'
            New-TestLink -Path $link -Target (Join-Path $script:CopyRoot 'plugins')

            { Invoke-CopiedScript -Name $Action -ToolsPath (Join-Path $link 'kagents' 'tools') } |
                Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:CopiedTools | Should -Be $script:SourceBefore
        }

        It 'weist einen Link namens tools auf die Quelle ab' {
            $parent = Join-Path $script:Work 'eltern'
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
            $link = Join-Path $parent 'tools'
            New-TestLink -Path $link -Target $script:CopiedTools

            { Invoke-CopiedScript -Name $Action -ToolsPath $link } |
                Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:CopiedTools | Should -Be $script:SourceBefore
        }

        It 'weist eine Kette von Links ab, die auf die Quelle endet' {
            $inner = Join-Path $script:Work 'innen'
            $outer = Join-Path $script:Work 'aussen'
            New-TestLink -Path $inner -Target $script:CopiedPlugin
            New-TestLink -Path $outer -Target $inner

            { Invoke-CopiedScript -Name $Action -ToolsPath (Join-Path $outer 'tools') } |
                Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
            Get-RelativeFileList -Root $script:CopiedTools | Should -Be $script:SourceBefore
        }

        It 'erlaubt einen Link auf einen fremden Ordner' {
            $foreign = Join-Path $script:Work 'fremd'
            New-Item -ItemType Directory -Path $foreign -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $foreign 'bleibt.txt') -Value 'x'
            $link = Join-Path $script:Work 'link'
            New-TestLink -Path $link -Target $foreign

            { Invoke-CopiedScript -Name $Action -ToolsPath (Join-Path $link 'tools') } | Should -Not -Throw
            Test-Path (Join-Path $foreign 'bleibt.txt') | Should -BeTrue
            Get-RelativeFileList -Root $script:CopiedTools | Should -Be $script:SourceBefore
            if ($Action -ne 'Uninstall') {
                Test-Path (Join-Path $foreign 'tools' 'github' 'Set-GhText.ps1') | Should -BeTrue
            }
        }
    }
}
