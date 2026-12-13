#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Test-PluginFrontmatter.ps1'
    $script:RepoRoot   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:RealPlugin = Join-Path $script:RepoRoot 'plugins' 'kagents'

    # Ruft das Skript in einem eigenen pwsh-Prozess auf, damit Exitcode und Ausgabe
    # geprueft werden koennen, ohne den Pester-Lauf zu beenden.
    function script:Invoke-FrontmatterCheck {
        param([Parameter(Mandatory)][string]$PluginRoot)
        $out = & pwsh -NoProfile -File $script:ScriptPath -PluginRoot $PluginRoot 2>&1 |
            ForEach-Object { "$_" }
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($out -join "`n") }
    }

    # Legt einen Skill unter <root>/skills/<name>/SKILL.md an.
    function script:New-TestSkill {
        param(
            [Parameter(Mandatory)][string]$Root,
            [Parameter(Mandatory)][string]$Name,
            [Parameter(Mandatory)][string]$Content
        )
        $dir = Join-Path $Root 'skills' $Name
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -Path (Join-Path $dir 'SKILL.md') -Value $Content -NoNewline
    }
}

Describe 'Test-PluginFrontmatter.ps1 - Skill-Koepfe' {

    Context 'Fixtures' {
        BeforeEach {
            # Frisches Plugin-Verzeichnis je Test, damit sich Fixtures nicht beeinflussen
            $script:Root = Join-Path $TestDrive "plugin-$(New-Guid)"
            New-Item -ItemType Directory -Path $script:Root -Force | Out-Null
        }

        It 'akzeptiert einen gueltigen Skill-Kopf' {
            New-TestSkill -Root $script:Root -Name 'good' -Content "---`nname: good`ndescription: `"Eine Beschreibung. USE FOR: tests`"`n---`n# Body`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 0
        }

        It 'akzeptiert CRLF-Zeilenenden' {
            New-TestSkill -Root $script:Root -Name 'crlf' -Content "---`r`nname: crlf`r`ndescription: `"ok`"`r`n---`r`n# Body`r`n"
            (Invoke-FrontmatterCheck -PluginRoot $script:Root).ExitCode | Should -Be 0
        }

        It 'schlaegt fehl und nennt die Datei bei ungueltigem YAML (Doppelpunkt ohne Anfuehrungszeichen)' {
            New-TestSkill -Root $script:Root -Name 'broken-yaml' -Content "---`nname: broken-yaml`ndescription: Text. USE FOR: etwas`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'broken-yaml'
            $r.Output | Should -Match "Ungueltiges YAML"
        }

        It 'schlaegt fehl, wenn der Kopf fehlt' {
            New-TestSkill -Root $script:Root -Name 'no-head' -Content "# Nur Body`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'no-head'
            $r.Output | Should -Match "Kein YAML-Kopf"
        }

        It 'schlaegt fehl, wenn der Kopf nicht geschlossen ist' {
            New-TestSkill -Root $script:Root -Name 'unclosed' -Content "---`nname: unclosed`ndescription: `"x`"`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'unclosed'
            $r.Output | Should -Match "nicht geschlossen"
        }

        It 'schlaegt fehl, wenn name fehlt' {
            New-TestSkill -Root $script:Root -Name 'no-name' -Content "---`ndescription: `"x`"`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'no-name'
            $r.Output | Should -Match "Pflichtfeld 'name' fehlt"
        }

        It 'schlaegt fehl, wenn description leer ist' {
            New-TestSkill -Root $script:Root -Name 'empty-desc' -Content "---`nname: empty-desc`ndescription: `"  `"`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'empty-desc'
            $r.Output | Should -Match "Pflichtfeld 'description' ist leer"
        }

        It 'schlaegt fehl, wenn description null ist' {
            New-TestSkill -Root $script:Root -Name 'null-desc' -Content "---`nname: null-desc`ndescription:`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'null-desc'
            $r.Output | Should -Match "Pflichtfeld 'description' ist leer"
        }

        It 'meldet alle fehlerhaften Dateien, nicht nur die erste' {
            New-TestSkill -Root $script:Root -Name 'bad-one' -Content "# kein Kopf`n"
            New-TestSkill -Root $script:Root -Name 'bad-two' -Content "---`nname: bad-two`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'bad-one'
            $r.Output | Should -Match 'bad-two'
        }

        It 'schlaegt fehl, wenn ein Skill-Ordner keine SKILL.md hat' {
            New-TestSkill -Root $script:Root -Name 'fine' -Content "---`nname: fine`ndescription: `"ok`"`n---`n"
            New-Item -ItemType Directory -Path (Join-Path $script:Root 'skills' 'no-file') -Force | Out-Null
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'no-file'
            $r.Output | Should -Match 'SKILL.md fehlt'
        }

        It 'schlaegt fehl, wenn kein Skill gefunden wird' {
            New-Item -ItemType Directory -Path (Join-Path $script:Root 'skills') -Force | Out-Null
            (Invoke-FrontmatterCheck -PluginRoot $script:Root).ExitCode | Should -Be 1
        }
    }

    Context 'Echte Skills' {
        It 'alle Skills haben einen gueltigen Kopf mit name und description' {
            $expected = @(Get-ChildItem -LiteralPath (Join-Path $script:RealPlugin 'skills') -Directory).Count
            $expected | Should -BeGreaterThan 0
            $r = Invoke-FrontmatterCheck -PluginRoot $script:RealPlugin
            $r.Output | Should -Match "^$expected Skill-Koepfe geprueft"
            $r.Output | Should -Not -Match '::error'
            $r.ExitCode | Should -Be 0
        }

    }
}
