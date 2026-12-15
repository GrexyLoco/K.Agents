#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# CI-Pruefungen nach der Zusammenlegung der Skills (#318): Groesse, references/,
# Skill-Namen, Skill-Zahl in der Doku und Startlast je Agent. Jede Regel wird
# auch an einem kaputten Fixture geprueft, damit sie nicht still durchlaeuft.

BeforeAll {
    . (Join-Path $PSScriptRoot 'SkillStructure.ps1')

    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Plugin = Join-Path $script:RepoRoot 'plugins' 'kagents'

    # Skills, die schon vor #318 groesser als 150 Zeilen / 4.500 Zeichen waren. Sie
    # werden in #318 nicht geteilt und duerfen nicht wachsen; Aufteilung: #327.
    $script:Ratchet = @{
        'releaseflow-domain'          = @{ Lines = 297; Chars = 15083 }
        'releaseflow-coding-patterns' = @{ Lines = 290; Chars = 9667 }
        'git-forensics'               = @{ Lines = 250; Chars = 6757 }
        'pester-patterns'             = @{ Lines = 219; Chars = 6018 }
        'setup-identity'              = @{ Lines = 135; Chars = 4545 }
    }

    # Startlast je Agent beim Train-Start 82c7f4f: Zeichen aller unter 'skills:'
    # genannten SKILL.md plus Agent-Koerper (LF). Einmalig gemessen mit
    # scripts/Measure-SkillLoad.ps1 -Ref 82c7f4f; im CI ist 82c7f4f nicht ausgecheckt.
    $script:Budget = @{
        'app-architect'        = 13024
        'automation-architect' = 28311
        'azure-specialist'     = 7067
        'code-reviewer'        = 22476
        'commit-messenger'     = 17509
        'database-engineer'    = 6917
        'documentation'        = 8838
        'dotnet-architect'     = 447
        'dotnet-developer'     = 26970
        'git-forensics'        = 25559
        'orchestrator'         = 3947
        'pester-tester'        = 11284
        'planning'             = 31662
        'powershell-engineer'  = 25979
        'security-auditor'     = 9128
        'tunit-tester'         = 13312
    }

    $script:DocFiles = @(
        (Join-Path $script:RepoRoot 'README.md')
        (Join-Path $script:RepoRoot 'AGENTS.md')
        (Join-Path $script:RepoRoot '.github' 'copilot-instructions.md')
        (Join-Path $script:Plugin 'README.md')
    )

    $script:CountRules = @(
        @{ File = (Join-Path $script:RepoRoot 'README.md'); Pattern = 'Skills-(\d+)-' }
        @{ File = (Join-Path $script:RepoRoot 'README.md'); Pattern = '\*\*(\d+) Skills\*\*' }
        @{ File = (Join-Path $script:Plugin 'README.md'); Pattern = '(\d+) Skills\*\*' }
        @{ File = (Join-Path $script:Plugin 'README.md'); Pattern = '(?m)^## [\d.]+ Skills \((\d+)\)' }
        @{ File = (Join-Path $script:RepoRoot '.claude-plugin' 'marketplace.json'); Pattern = '(\d+) Skills' }
        @{ File = (Join-Path $script:RepoRoot '.github' 'plugin' 'marketplace.json'); Pattern = '(\d+) Skills' }
        @{ File = (Join-Path $script:Plugin '.claude-plugin' 'plugin.json'); Pattern = '(\d+) Skills' }
        @{ File = (Join-Path $script:Plugin '.github' 'plugin' 'plugin.json'); Pattern = '(\d+) Skills' }
        # Bereiche wie '1-3 Skills' (pro Prompt geladen) sind keine Gesamtzahl
        @{ File = (Join-Path $script:RepoRoot 'INSTALLATION.md'); Pattern = '(?<![\d\u2013-])(\d+) Skills' }
        @{ File = (Join-Path $script:RepoRoot 'INSTALLATION.md'); Pattern = 'alle (\d+)[.)]' }
        @{ File = (Join-Path $script:Plugin 'templates' 'copilot-instructions.md'); Pattern = '(\d+) Skills' }
        @{ File = (Join-Path $script:Plugin 'templates' 'copilot-instructions.md'); Pattern = 'Skills \((\d+)\)' }
    )
    $script:CopilotManifest = Join-Path $script:Plugin '.github' 'plugin' 'plugin.json'

    # Legt eine Datei mit exakt diesem Inhalt an.
    function script:New-FixtureFile {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
        [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    }

    function script:New-SkillText {
        param([string]$Name, [string]$Body = '# Titel')
        "---`nname: $Name`ndescription: `"x`"`n---`n$Body`n"
    }
}

Describe 'Geprueft wird der echte Plugin-Stand (#318)' {
    # Ohne diese Pruefung liefen die Regeln unten auf einem leeren Ordner still gruen.
    It 'findet 31 Skills und 16 Agents' {
        @(Get-PluginPopulationViolation -PluginRoot $script:Plugin -SkillCount 31 -AgentCount 16) | Should -BeNullOrEmpty
    }

    It 'meldet einen leeren Plugin-Ordner' {
        $root = Join-Path $TestDrive 'leer'
        $null = New-Item -ItemType Directory -Path $root -Force
        $v = @(Get-PluginPopulationViolation -PluginRoot $root -SkillCount 31 -AgentCount 16)
        ($v -join "`n") | Should -Match '0 Skills statt 31'
        ($v -join "`n") | Should -Match '0 Agents statt 16'
    }
}

Describe 'Skill-Groesse (#318)' {
    It 'jede SKILL.md hat hoechstens 150 Zeilen und 4.500 Zeichen (Ratchet-Skills: nicht groesser als ihr Stand)' {
        @(Get-SkillSizeViolation -PluginRoot $script:Plugin -Ratchet $script:Ratchet) | Should -BeNullOrEmpty
    }

    It 'meldet eine zu grosse SKILL.md, einen gewachsenen Ratchet-Skill und einen verwaisten Ratchet-Eintrag' {
        $root = Join-Path $TestDrive 'groesse'
        New-FixtureFile (Join-Path $root 'skills' 'klein' 'SKILL.md') (New-SkillText 'klein')
        New-FixtureFile (Join-Path $root 'skills' 'gross' 'SKILL.md') (New-SkillText 'gross' ('x' * 4500))
        New-FixtureFile (Join-Path $root 'skills' 'lang' 'SKILL.md') (New-SkillText 'lang' (("z`n") * 150))
        New-FixtureFile (Join-Path $root 'skills' 'alt' 'SKILL.md') (New-SkillText 'alt' ('y' * 5000))
        $ratchet = @{ alt = @{ Lines = 5; Chars = 5000 }; weg = @{ Lines = 1; Chars = 1 } }
        $v = @(Get-SkillSizeViolation -PluginRoot $root -Ratchet $ratchet)
        $v | Should -HaveCount 4
        ($v -join "`n") | Should -Match 'gross:'
        ($v -join "`n") | Should -Match 'lang:'
        ($v -join "`n") | Should -Match 'alt:.*Ratchet'
        ($v -join "`n") | Should -Match 'weg'
    }
}

Describe 'references/ und Links (#318)' {
    It 'references/ ist eine Ebene tief, verlinkt, ab 100 Zeilen mit Inhaltsverzeichnis; relative Links loesen auf' {
        @(Get-ReferenceViolation -PluginRoot $script:Plugin) | Should -BeNullOrEmpty
    }

    It 'meldet Unterordner, unverlinkte Datei, fehlendes Inhaltsverzeichnis und toten Link' {
        $root = Join-Path $TestDrive 'refs'
        $body = "# T`n- [ok](references/kurz.md)`n- [lang](references/lang.md#teil)`n- [tot](references/fehlt.md)`n- [fremd](../anderer/SKILL.md)`n- [web](https://example.com/x.md)`n"
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'SKILL.md') (New-SkillText 'eins' $body)
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'references' 'kurz.md') "# Kurz`n``````md`n[im Code](LICENSE)`n```````n"
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'references' 'lang.md') ("# Lang`n" + ("zeile`n" * 101))
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'references' 'lose.md') "# Lose`n"
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'references' 'tief' 'x.md') "# X`n"
        New-FixtureFile (Join-Path $root 'skills' 'anderer' 'SKILL.md') (New-SkillText 'anderer')
        $v = @(Get-ReferenceViolation -PluginRoot $root)
        ($v -join "`n") | Should -Match 'references/tief: Unterordner'
        ($v -join "`n") | Should -Match 'references/lose\.md: nicht aus SKILL\.md verlinkt'
        ($v -join "`n") | Should -Match 'references/lang\.md: 102 Zeilen ohne Inhaltsverzeichnis'
        ($v -join "`n") | Should -Match "Link 'references/fehlt\.md' loest nicht auf"
        $v | Should -HaveCount 4
    }

    It 'akzeptiert ein Inhaltsverzeichnis am Anfang einer langen Datei' {
        $root = Join-Path $TestDrive 'toc'
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'SKILL.md') (New-SkillText 'eins' '[l](references/lang.md)')
        New-FixtureFile (Join-Path $root 'skills' 'eins' 'references' 'lang.md') ("# Lang`n`n## Inhalt`n1. A`n" + ("zeile`n" * 120))
        @(Get-ReferenceViolation -PluginRoot $root) | Should -BeNullOrEmpty
    }
}

Describe 'Skill-Namen in Agents, Skills und Doku (#318)' {
    It 'jeder genannte Skill existiert' {
        @(Get-UnknownSkillReference -PluginRoot $script:Plugin -DocFile $script:DocFiles) | Should -BeNullOrEmpty
    }

    It 'meldet unbekannte Namen, laesst Agents, Codebloecke und die Zusammenlegungs-Tabelle zu' {
        $root = Join-Path $TestDrive 'namen'
        $body = "DO NOT USE FOR: x (use gibt-es-nicht) or y (use echter-skill), z (use dotnet-developer agent).`n``````text`nuse auch-nicht`n```````n[a](../skills/weg-skill/SKILL.md)"
        New-FixtureFile (Join-Path $root 'skills' 'echter-skill' 'SKILL.md') (New-SkillText 'echter-skill' $body)
        New-FixtureFile (Join-Path $root 'agents' 'dotnet-developer.agent.md') "---`nname: D`n---`nLoad echter-skill skill.`n"
        $doc = Join-Path $root 'README.md'
        New-FixtureFile $doc ("## Skills`n| Kategorie | Skills |`n|---|---|`n| A | ``echter-skill``, ``alter-skill`` |`n`n" +
            "## Zusammengelegte Skills`n| Alt | Neu |`n|---|---|`n| ``alter-skill`` | ``echter-skill`` |`n| ``echter-skill`` | ``fehlt-ziel`` |`n")
        $v = @(Get-UnknownSkillReference -PluginRoot $root -DocFile $doc)
        ($v -join "`n") | Should -Match "unbekannter Skill 'gibt-es-nicht'"
        ($v -join "`n") | Should -Match "unbekannter Skill 'weg-skill'"
        ($v -join "`n") | Should -Match "README.md:4: unbekannter Skill 'alter-skill'"
        ($v -join "`n") | Should -Match "'echter-skill' steht als entfernt"
        ($v -join "`n") | Should -Match "Ziel 'fehlt-ziel' existiert nicht"
        $v | Should -HaveCount 5
    }
}

Describe 'Skill-Zahl in Doku und Manifesten (#318)' {
    It 'jede genannte Skill-Zahl entspricht der Zahl der Skill-Ordner; plugin.json (Copilot) listet genau diese' {
        @(Get-SkillCountMismatch -PluginRoot $script:Plugin -Rule $script:CountRules -CopilotManifest $script:CopilotManifest) | Should -BeNullOrEmpty
    }

    It 'meldet falsche Zahl, nicht treffendes Muster und abweichende Copilot-Liste' {
        $root = Join-Path $TestDrive 'zahl'
        New-FixtureFile (Join-Path $root 'skills' 'a-a' 'SKILL.md') (New-SkillText 'a-a')
        New-FixtureFile (Join-Path $root 'skills' 'b-b' 'SKILL.md') (New-SkillText 'b-b')
        New-FixtureFile (Join-Path $root 'doc.md') "2 Skills hier, 3 Skills dort"
        New-FixtureFile (Join-Path $root 'plugin.json') '{ "skills": [ "../skills/a-a", "../skills/c-c" ] }'
        $rules = @(
            @{ File = (Join-Path $root 'doc.md'); Pattern = '(\d+) Skills' }
            @{ File = (Join-Path $root 'doc.md'); Pattern = 'Skills \((\d+)\)' }
        )
        $v = @(Get-SkillCountMismatch -PluginRoot $root -Rule $rules -CopilotManifest (Join-Path $root 'plugin.json'))
        ($v -join "`n") | Should -Match "'3 Skills' statt 2"
        ($v -join "`n") | Should -Match 'trifft nicht'
        ($v -join "`n") | Should -Match "Skill 'b-b' fehlt"
        ($v -join "`n") | Should -Match "'c-c' ist kein Skill-Ordner"
        $v | Should -HaveCount 4
    }
}

Describe 'Startlast je Agent (#318)' {
    It 'kein Agent laedt beim Start mehr als beim Train-Start 82c7f4f' {
        @(Get-AgentLoadViolation -PluginRoot $script:Plugin -Budget $script:Budget) | Should -BeNullOrEmpty
    }

    It 'meldet Ueberschreitung, fehlenden Budget-Eintrag und fehlenden Skill' {
        $root = Join-Path $TestDrive 'last'
        New-FixtureFile (Join-Path $root 'skills' 's-a' 'SKILL.md') ('x' * 100)
        New-FixtureFile (Join-Path $root 'agents' 'gross.agent.md') "---`nskills:`n  - s-a`n---`nkoerper`n"
        New-FixtureFile (Join-Path $root 'agents' 'neu.agent.md') "---`nskills:`n  - s-a`n---`n"
        New-FixtureFile (Join-Path $root 'agents' 'kaputt.agent.md') "---`nskills:`n  - s-weg`n---`n"
        New-FixtureFile (Join-Path $root 'agents' 'passt.agent.md') "---`nskills:`n  - s-a`n---`nab`n"
        $budget = @{ gross = 107; kaputt = 1000; passt = 103 }
        $v = @(Get-AgentLoadViolation -PluginRoot $root -Budget $budget)
        ($v -join "`n") | Should -Match 'gross: Startlast 108 > Budget 107'
        ($v -join "`n") | Should -Match 'neu: kein Budget-Eintrag'
        ($v -join "`n") | Should -Match 'kaputt: Skill\(s\) nicht gefunden: s-weg'
        $v | Should -HaveCount 3
    }

    It 'zaehlt den Agent-Koerper ohne Kopf und mit LF' {
        Measure-AgentBody -Text "---`r`nname: x`r`n---`r`nab`r`n" | Should -Be 3
    }
}
