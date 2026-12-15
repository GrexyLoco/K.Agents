#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Messskript fuer Skill-Groessen und Agent-Startlast (#318). Grundlage der
# CI-Pruefungen zu Groesse und Startlast, daher Parser und Summen hier fest.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'Measure-SkillLoad.ps1') -NoRun

    # Legt eine Datei mit exakt diesem Inhalt an (ohne BOM, ohne Zusatzumbruch).
    function script:New-FixtureFile {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
        [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    }
}

Describe 'Measure-SkillText' {
    It 'zaehlt CRLF und LF gleich' {
        $lf   = Measure-SkillText -Text "a`nbc`n"
        $crlf = Measure-SkillText -Text "a`r`nbc`r`n"
        $crlf.Chars | Should -Be $lf.Chars
        $crlf.Lines | Should -Be $lf.Lines
        $lf.Chars | Should -Be 5
        $lf.Lines | Should -Be 2
    }

    It 'zaehlt Umlaute als ein Zeichen' {
        (Measure-SkillText -Text "`u{00E4}`u{00F6}`u{00FC}").Chars | Should -Be 3
    }

    It 'liefert 0 Zeilen fuer leeren Text' {
        (Measure-SkillText -Text '').Lines | Should -Be 0
    }
}

Describe 'Get-AgentSkillList' {
    It 'liest eine Block-Liste und endet am naechsten Schluessel' {
        $text = "---`nname: A`nskills:`n  - eins`n  - `"zwei`"`n  - 'drei'`ntools: ['Read']`n  - kein-skill`n---`n# Body`n"
        @(Get-AgentSkillList -Text $text) | Should -Be @('eins', 'zwei', 'drei')
    }

    It 'liest eine Block-Liste ohne Einrueckung (gueltiges YAML)' {
        $text = "---`nname: A`nskills:`n- eins`n- zwei`nmodel: sonnet`n---`n"
        @(Get-AgentSkillList -Text $text) | Should -Be @('eins', 'zwei')
    }

    It 'liest eine Flow-Liste' {
        $text = "---`nname: A`nskills: [eins, `"zwei`"]`nmodel: sonnet`n---`n"
        @(Get-AgentSkillList -Text $text) | Should -Be @('eins', 'zwei')
    }

    It 'liest CRLF-Dateien' {
        $text = "---`r`nskills:`r`n  - eins`r`n---`r`n"
        @(Get-AgentSkillList -Text $text) | Should -Be @('eins')
    }

    It 'ignoriert skills: im Body und Dateien ohne Kopf' {
        @(Get-AgentSkillList -Text "---`nname: A`n---`nskills:`n  - eins`n").Count | Should -Be 0
        @(Get-AgentSkillList -Text "# kein Kopf`nskills:`n  - eins`n").Count | Should -Be 0
    }
}

Describe 'Measure-SkillLoad (Arbeitskopie)' {
    BeforeAll {
        $script:Root = Join-Path $TestDrive 'plugin'
        New-FixtureFile -Path (Join-Path $script:Root 'skills' 'alpha' 'SKILL.md') -Text "---`nname: alpha`n---`nabc`n"
        New-FixtureFile -Path (Join-Path $script:Root 'skills' 'beta' 'SKILL.md') -Text "---`r`nname: beta`r`n---`r`n"
        # Referenzdateien zaehlen nicht zur Startlast
        New-FixtureFile -Path (Join-Path $script:Root 'skills' 'alpha' 'references' 'x.md') -Text ('x' * 500)
        New-FixtureFile -Path (Join-Path $script:Root 'agents' 'one.agent.md') -Text "---`nname: One`nskills:`n  - alpha`n  - beta`n  - gamma`n---`n"
        New-FixtureFile -Path (Join-Path $script:Root 'agents' 'none.agent.md') -Text "---`nname: None`n---`n"
        $script:Rows = @(Measure-SkillLoad -Root $script:Root)
    }

    It 'misst jeden Skill' {
        $alpha = $script:Rows | Where-Object { $_.Kind -eq 'Skill' -and $_.Name -eq 'alpha' }
        $alpha.Chars | Should -Be 24
        $alpha.Lines | Should -Be 4
        @($script:Rows | Where-Object Kind -eq 'Skill').Count | Should -Be 2
    }

    It 'summiert die gelisteten SKILL.md und meldet unbekannte als Missing' {
        $one = $script:Rows | Where-Object { $_.Kind -eq 'Agent' -and $_.Name -eq 'one' }
        $beta = (Measure-SkillText -Text "---`nname: beta`n---`n").Chars
        $one.Chars | Should -Be (24 + $beta)
        $one.Missing | Should -Be 'gamma'
        $one.Skills | Should -Be 'alpha, beta, gamma'
    }

    It 'gibt Agents ohne skills: die Last 0' {
        ($script:Rows | Where-Object { $_.Kind -eq 'Agent' -and $_.Name -eq 'none' }).Chars | Should -Be 0
    }
}

Describe 'Measure-SkillLoad (git-Stand mit -Ref)' {
    BeforeAll {
        $script:Repo = Join-Path $TestDrive 'repo'
        $plugin = Join-Path $script:Repo 'plugin'
        New-FixtureFile -Path (Join-Path $plugin 'skills' 'alpha' 'SKILL.md') -Text "---`r`nname: alpha`r`n---`r`nabc`r`n"
        New-FixtureFile -Path (Join-Path $plugin 'agents' 'one.agent.md') -Text "---`nskills:`n  - alpha`n---`n"
        $null = & git -C $script:Repo init -q 2>$null
        $null = & git -C $script:Repo add -A 2>$null
        $null = & git -C $script:Repo -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false commit -q -m 'fixture' 2>$null
        # Arbeitskopie danach aendern: -Ref HEAD muss den committeten Stand messen
        New-FixtureFile -Path (Join-Path $plugin 'skills' 'alpha' 'SKILL.md') -Text ('y' * 100)
        $script:Rows = @(Measure-SkillLoad -Root $plugin -GitRef HEAD)
        $script:Work = @(Measure-SkillLoad -Root $plugin)
    }

    It 'misst den git-Stand, nicht die Arbeitskopie' {
        ($script:Rows | Where-Object { $_.Kind -eq 'Skill' -and $_.Name -eq 'alpha' }).Chars | Should -Be 24
        ($script:Work | Where-Object { $_.Kind -eq 'Skill' -and $_.Name -eq 'alpha' }).Chars | Should -Be 100
    }

    It 'summiert die Startlast aus dem git-Stand' {
        ($script:Rows | Where-Object { $_.Kind -eq 'Agent' -and $_.Name -eq 'one' }).Chars | Should -Be 24
    }

    It 'bricht bei unbekanntem Ref ab' {
        { Measure-SkillLoad -Root (Join-Path $script:Repo 'plugin') -GitRef 'gibt-es-nicht' } | Should -Throw
    }
}

Describe 'Measure-SkillLoad (echtes Plugin)' {
    It 'findet jeden gelisteten Skill' {
        $plugin = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents'
        $missing = Measure-SkillLoad -Root $plugin | Where-Object { $_.Kind -eq 'Agent' -and $_.Missing }
        @($missing | ForEach-Object { "$($_.Name): $($_.Missing)" }) | Should -BeNullOrEmpty
    }
}
