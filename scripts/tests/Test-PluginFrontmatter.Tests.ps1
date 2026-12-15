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

    # Legt einen Agent unter <root>/agents/<Path> an; Kopf aus Standardwerten,
    # einzelne Zeilen per Parameter ersetzbar ('' laesst die Zeile weg).
    function script:New-TestAgent {
        param(
            [Parameter(Mandatory)][string]$Root,
            [Parameter(Mandatory)][string]$Path,
            [string]$Name = 'name: Test Agent',
            [string]$Description = 'description: "Ein Agent. USE FOR: tests"',
            [string]$Tools = "tools: ['search', 'read', 'Read', 'Grep', 'Glob']",
            [string]$Model = 'model: sonnet',
            [string]$Extra = ''
        )
        $file = Join-Path $Root 'agents' $Path
        New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
        $head = @($Name, $Description, $Tools, $Model, $Extra) | Where-Object { $_ }
        Set-Content -Path $file -Value "---`n$($head -join "`n")`n---`n# Body`n" -NoNewline
    }

    # Liest den Kopf eines echten Agents als Hashtable.
    function script:Get-AgentHead {
        param([Parameter(Mandatory)][string]$Path)
        $raw = (Get-Content -LiteralPath $Path -Raw -Encoding utf8) -replace '\r\n', "`n"
        ConvertFrom-Yaml -Yaml ($raw -split '(?m)^---$')[1]
    }
}

Describe 'Test-PluginFrontmatter.ps1 - Skill-Koepfe' {

    Context 'Fixtures' {
        BeforeEach {
            # Frisches Plugin-Verzeichnis je Test, damit sich Fixtures nicht beeinflussen
            $script:Root = Join-Path $TestDrive "plugin-$(New-Guid)"
            New-Item -ItemType Directory -Path $script:Root -Force | Out-Null
            New-TestAgent -Root $script:Root -Path 'valid.agent.md'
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

        It 'schlaegt fehl, wenn description weit ueber der Grenze von 400 Zeichen liegt und nennt die Laenge' {
            New-TestSkill -Root $script:Root -Name 'long-desc' -Content "---`nname: long-desc`ndescription: `"$('x' * 1025)`"`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'long-desc'
            $r.Output | Should -Match "'description' hat 1025 Zeichen"
        }

        It 'schlaegt fehl und nennt den Skill, wenn description laenger als 400 Zeichen ist (#319)' {
            New-TestSkill -Root $script:Root -Name 'wordy-desc' -Content "---`nname: wordy-desc`ndescription: `"$('x' * 401)`"`n---`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match "::error file=[^\n]*wordy-desc[^\n]*::'description' hat 401 Zeichen, erlaubt sind 400"
        }

        It 'akzeptiert eine description mit genau 400 Zeichen (#319)' {
            New-TestSkill -Root $script:Root -Name 'max-desc' -Content "---`nname: max-desc`ndescription: `"$('x' * 400)`"`n---`n"
            (Invoke-FrontmatterCheck -PluginRoot $script:Root).ExitCode | Should -Be 0
        }

        It 'schlaegt fehl, wenn alle descriptions zusammen mehr als 8000 Zeichen haben, und nennt die Summe und die laengsten Skills (#319)' {
            # 21 x 390 = 8190; jede einzelne liegt unter der Grenze je Skill
            foreach ($i in 1..21) {
                $len = if ($i -eq 7) { 399 } else { 390 }
                New-TestSkill -Root $script:Root -Name ('sum-{0:00}' -f $i) -Content "---`nname: sum-$i`ndescription: `"$('x' * $len)`"`n---`n"
            }
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match '::error::Alle Skill-descriptions zusammen haben 8199 Zeichen, erlaubt sind 8000'
            $r.Output | Should -Match 'sum-07 \(399\)'
        }

        It 'akzeptiert genau 8000 Zeichen fuer alle descriptions zusammen (#319)' {
            foreach ($i in 1..20) {
                New-TestSkill -Root $script:Root -Name ('sum-{0:00}' -f $i) -Content "---`nname: sum-$i`ndescription: `"$('x' * 400)`"`n---`n"
            }
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.Output | Should -Not -Match '::error'
            $r.ExitCode | Should -Be 0
        }

        It 'zaehlt die Summe wie die Grenze je Skill (Zeichen nach dem YAML-Parser, Umlaute einfach) (#319)' {
            # 20 x 400 Zeichen, davon Umlaute und Escape-Folgen: in Bytes oder Rohtext waeren es mehr
            # Umlaut zur Laufzeit, damit die Datei ASCII bleibt; YAML macht aus \u2014 ein Zeichen
            $text = ([string][char]0xE4 * 200) + ('\u2014' * 200)
            foreach ($i in 1..20) {
                New-TestSkill -Root $script:Root -Name ('uml-{0:00}' -f $i) -Content "---`nname: uml-$i`ndescription: `"$text`"`n---`n"
            }
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.Output | Should -Not -Match '::error'
            $r.ExitCode | Should -Be 0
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

Describe 'Test-PluginFrontmatter.ps1 - Agent-Koepfe' {

    Context 'Fixtures' {
        BeforeEach {
            $script:Root = Join-Path $TestDrive "plugin-$(New-Guid)"
            New-TestSkill -Root $script:Root -Name 'good' -Content "---`nname: good`ndescription: `"ok`"`n---`n"
            # Der Punkt im Namen wird in Werkzeugnamen zu _
            $null = New-Item -ItemType Directory -Path (Join-Path $script:Root '.claude-plugin')
            Set-Content -LiteralPath (Join-Path $script:Root '.claude-plugin' 'plugin.json') -Value '{ "name": "my.plugin" }'
            Set-Content -LiteralPath (Join-Path $script:Root '.mcp.json') -Value '{ "mcpServers": { "microsoftdocs": { "type": "http" } } }'
        }

        It 'akzeptiert <Case>' -ForEach @(
            @{ Case = 'eine gemischte Werkzeugliste'; Set = @{} }
            @{ Case = 'Schreibwerkzeuge zusammen mit edit'; Set = @{ Tools = "tools: ['edit', 'Edit', 'Write']" } }
            @{ Case = 'Werkzeuge als Text mit Komma'; Set = @{ Tools = 'tools: Read, Grep' } }
            @{ Case = 'Agent mit Typliste und Copilot-MCP-Werkzeuge'; Set = @{ Tools = "tools: ['agent', 'Agent(worker, helper)', 'github/*']" } }
            @{ Case = 'MCP-Werkzeuge eines Plugin-Servers'; Set = @{ Tools = "tools: ['Read', 'mcp__plugin_my_plugin_microsoftdocs__microsoft_docs_search', 'mcp__plugin_my_plugin_microsoftdocs__*']" } }
            @{ Case = 'MCP-Werkzeuge desselben Servers ohne Plugin'; Set = @{ Tools = "tools: ['Read', 'mcp__microsoftdocs__microsoft_docs_fetch']" } }
            @{ Case = 'MCP-Werkzeuge desselben Servers als claude.ai-Connector'; Set = @{ Tools = "tools: ['Read', 'mcp__claude_ai_Microsoft_Learn__microsoft_docs_search']" } }
            @{ Case = 'eine volle Modellkennung'; Set = @{ Model = 'model: claude-opus-5-5' } }
            @{ Case = 'model inherit'; Set = @{ Model = 'model: inherit' } }
            @{ Case = 'einen vorhandenen Skill'; Set = @{ Extra = "skills:`n  - good" } }
        ) {
            New-TestAgent -Root $script:Root -Path 'sample.agent.md' @Set
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.Output | Should -Not -Match '::error'
            $r.Output | Should -Match '(?m)^1 Agent-Koepfe geprueft'
            $r.ExitCode | Should -Be 0
        }

        It 'schlaegt fehl und nennt die Datei: <Case>' -ForEach @(
            @{ Case = 'name fehlt'; Set = @{ Name = '' }; Message = "Pflichtfeld 'name' fehlt" }
            @{ Case = 'description fehlt'; Set = @{ Description = '' }; Message = "Pflichtfeld 'description' fehlt" }
            @{ Case = 'tools fehlt'; Set = @{ Tools = '' }; Message = "Pflichtfeld 'tools' fehlt" }
            @{ Case = 'tools leer'; Set = @{ Tools = 'tools: []' }; Message = 'kein gueltiger Claude-Code-Werkzeugname' }
            @{ Case = 'nur Copilot-Namen'; Set = @{ Tools = "tools: ['search', 'read', 'web']" }; Message = 'kein gueltiger Claude-Code-Werkzeugname' }
            @{ Case = 'falsche Gross-/Kleinschreibung'; Set = @{ Tools = "tools: ['Read', 'Webfetch']" }; Message = "Unbekannter Werkzeugname 'Webfetch' (Gross-/Kleinschreibung zaehlt; nicht in der erlaubten Liste, bei einem gueltigen Namen `$ClaudeCodeTools erweitern)." }
            @{ Case = 'Tippfehler im MCP-Werkzeug'; Set = @{ Tools = "tools: ['Read', 'mcp__plugin_my_plugin_microsoftdocs__microsoft_doc_search']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__plugin_my_plugin_microsoftdocs__microsoft_doc_search'" }
            @{ Case = 'Tippfehler im MCP-Server'; Set = @{ Tools = "tools: ['Read', 'mcp__plugin_my_plugin_microsoftdoc__microsoft_docs_search']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__plugin_my_plugin_microsoftdoc__" }
            @{ Case = 'Tippfehler im Plugin-Namen'; Set = @{ Tools = "tools: ['Read', 'mcp__plugin_myplugin_microsoftdocs__microsoft_docs_search']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__plugin_myplugin_" }
            @{ Case = 'nur ein Unterstrich vor dem MCP-Werkzeug'; Set = @{ Tools = "tools: ['Read', 'mcp__microsoftdocs_microsoft_docs_search']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__microsoftdocs_" }
            @{ Case = 'Tippfehler im Connector'; Set = @{ Tools = "tools: ['Read', 'mcp__claude_ai_Microsoft_Lern__microsoft_docs_search']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__claude_ai_Microsoft_Lern__" }
            @{ Case = 'Tippfehler im Connector-Werkzeug'; Set = @{ Tools = "tools: ['Read', 'mcp__claude_ai_Microsoft_Learn__microsoft_docs_serch']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__claude_ai_Microsoft_Learn__microsoft_docs_serch'" }
            @{ Case = 'MCP-Server, den das Plugin nicht mitliefert'; Set = @{ Tools = "tools: ['Read', 'mcp__srv__*']" }; Message = "Unbekanntes MCP-Werkzeug 'mcp__srv__*'" }
            @{ Case = 'MCP-Werkzeug in falscher Schreibweise'; Set = @{ Tools = "tools: ['Read', 'Mcp__microsoftdocs__microsoft_docs_search']" }; Message = "Unbekannter Werkzeugname 'Mcp__microsoftdocs__" }
            @{ Case = 'Schreibwerkzeug ohne edit'; Set = @{ Tools = "tools: ['read', 'Read', 'Write']" }; Message = "'Write' ohne 'edit'" }
            @{ Case = 'NotebookEdit ohne edit'; Set = @{ Tools = "tools: ['read', 'Read', 'NotebookEdit']" }; Message = "'NotebookEdit' ohne 'edit'" }
            @{ Case = 'model fehlt'; Set = @{ Model = '' }; Message = "Pflichtfeld 'model' fehlt" }
            @{ Case = 'Anzeigename als Modell'; Set = @{ Model = 'model: Claude Sonnet 4.6' }; Message = "Ungueltiges Modell 'Claude Sonnet 4.6'" }
            @{ Case = 'Modell in Grossschreibung'; Set = @{ Model = 'model: Sonnet' }; Message = "Ungueltiges Modell 'Sonnet'" }
            @{ Case = 'Modellkennung ohne Version'; Set = @{ Model = 'model: claude-opus-latest' }; Message = "Ungueltiges Modell 'claude-opus-latest'" }
            @{ Case = 'Modell als Liste'; Set = @{ Model = "model:`n  - local-coder`n  - sonnet" }; Message = "Pflichtfeld 'model' ist leer oder kein Text" }
            @{ Case = 'unbekannter Skill'; Set = @{ Extra = "skills:`n  - good`n  - missing-skill" }; Message = "Skill 'missing-skill' nicht gefunden" }
        ) {
            New-TestAgent -Root $script:Root -Path 'sample.agent.md' @Set
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match "::error file=[^\n]*sample\.agent\.md::[^\n]*$([regex]::Escape($Message))"
        }

        It 'prueft auch Markdown-Dateien in Unterordnern von agents' {
            New-TestAgent -Root $script:Root -Path 'sample.agent.md'
            $dir = Join-Path $script:Root 'agents' 'sample' 'evals'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -Path (Join-Path $dir 'README.md') -Value "# kein Agent`n"
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'README\.md::Kein YAML-Kopf'
        }

        It 'schlaegt fehl, wenn kein Agent gefunden wird' {
            $r = Invoke-FrontmatterCheck -PluginRoot $script:Root
            $r.ExitCode | Should -Be 1
            $r.Output | Should -Match 'Keine Agents gefunden'
        }
    }

    Context 'Echte Agents' {
        BeforeAll {
            Import-Module powershell-yaml
            $script:AgentsDir = Join-Path $script:RealPlugin 'agents'
            $script:AgentFiles = @(Get-ChildItem -LiteralPath $script:AgentsDir -Filter '*.agent.md' -File)
        }

        It 'alle Agents haben einen gueltigen Kopf' {
            $script:AgentFiles.Count | Should -BeGreaterThan 0
            $r = Invoke-FrontmatterCheck -PluginRoot $script:RealPlugin
            $r.Output | Should -Not -Match '::error'
            $r.Output | Should -Match "(?m)^$($script:AgentFiles.Count) Agent-Koepfe geprueft"
            $r.ExitCode | Should -Be 0
        }

        It 'die Claude-Code-Namen entsprechen genau den Copilot-Namen' {
            $map = @{
                search = 'Grep', 'Glob'; read = , 'Read'; edit = 'Edit', 'Write'
                execute = 'Bash', 'PowerShell'; web = 'WebFetch', 'WebSearch'
                # Nur der Orchestrator: er weist zu und liest dafuer hoechstens nach
                agent = 'Agent', 'Read', 'Grep', 'Glob'
            }
            foreach ($file in $script:AgentFiles) {
                $tools = @((Get-AgentHead -Path $file.FullName).tools)
                $copilot = @($tools | Where-Object { $map.Keys -ccontains $_ })
                $expected = @($copilot | ForEach-Object { $map[$_] } | Sort-Object)
                $actual = @($tools | Where-Object { $copilot -cnotcontains $_ -and $_ -cnotlike 'mcp__*' } | Sort-Object)
                ($actual -join ',') | Should -BeExactly ($expected -join ',') -Because $file.Name
            }
        }

        It 'genau die Agents, deren Text Microsoft Learn nennt, haben dessen Werkzeuge unter allen drei Namen (#308)' {
            $names = 'microsoft_docs_search', 'microsoft_code_sample_search', 'microsoft_docs_fetch'
            $expected = @(foreach ($prefix in 'mcp__plugin_kagents_microsoftdocs__', 'mcp__microsoftdocs__', 'mcp__claude_ai_Microsoft_Learn__') { foreach ($name in $names) { "$prefix$name" } }) | Sort-Object
            $found = foreach ($file in $script:AgentFiles) {
                $text = Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8
                $mcp = @((Get-AgentHead -Path $file.FullName).tools | Where-Object { $_ -clike 'mcp__*' } | Sort-Object)
                if ($text -notmatch 'Microsoft Learn') { $mcp | Should -BeNullOrEmpty -Because $file.Name; continue }
                $file.Name -replace '\.agent\.md$'
                ($mcp -join ',') | Should -BeExactly ($expected -join ',') -Because $file.Name
                $body = ($text -split '(?m)^---\r?$', 3)[2]
                foreach ($name in $names) { $body | Should -MatchExactly "``$name``" -Because $file.Name }
            }
            $found | Sort-Object | Should -Be 'azure-specialist', 'database-engineer', 'dotnet-developer', 'powershell-engineer'
        }

        It 'die Routing-Tabelle des Orchestrators nennt jeden anderen Agent mit beiden Namen' {
            $body = Get-Content -LiteralPath (Join-Path $script:AgentsDir 'orchestrator.agent.md') -Raw -Encoding utf8
            $rows = @([regex]::Matches($body, '(?m)^\|.*\| `(?<file>[a-z-]+)` \| `(?<type>kagents:[^`]+)` \|\s*$'))
            $actual = @($rows | ForEach-Object { "$($_.Groups['file'].Value)=$($_.Groups['type'].Value)" } | Sort-Object)
            $expected = @($script:AgentFiles | Where-Object Name -NE 'orchestrator.agent.md' | ForEach-Object {
                    "$($_.Name -replace '\.agent\.md$')=kagents:$((Get-AgentHead -Path $_.FullName).name)"
                } | Sort-Object)
            ($actual -join "`n") | Should -BeExactly ($expected -join "`n")
        }
    }
}
