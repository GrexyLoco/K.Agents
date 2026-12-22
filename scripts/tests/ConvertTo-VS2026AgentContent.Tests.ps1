#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

Describe 'ConvertTo-VS2026AgentContent' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
        $script:AgentsSource = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'agents'
    }

    It 'entfernt die Claude-Code-Namen und behaelt die gleich lautenden Copilot-Namen' {
        $content = "---`nname: X`ntools: ['search', 'read', 'edit', 'execute', 'web', 'Read', 'Grep', 'Glob', 'Edit', 'Write', 'Bash', 'PowerShell', 'WebFetch', 'WebSearch']`n---`n# Body`n"
        ConvertTo-VS2026AgentContent -Content $content |
            Should -BeExactly "---`nname: X`ntools: ['search', 'read', 'edit', 'execute', 'web']`n---`n# Body`n"
    }

    It 'entfernt MCP-Werkzeuge in Claude-Code-Schreibweise (#308)' {
        ConvertTo-VS2026AgentContent -Content "---`nname: X`ntools: ['read', 'Read', 'mcp__plugin_kagents_microsoftdocs__microsoft_docs_search', 'mcp__microsoftdocs__microsoft_docs_fetch']`n---`n" |
            Should -BeExactly "---`nname: X`ntools: ['read']`n---`n"
    }

    It 'entfernt die Modellzeile nur aus dem Kopf (Zeilenende <Name>)' -ForEach @(
        @{ Name = 'LF'; Nl = "`n" }
        @{ Name = 'CRLF'; Nl = "`r`n" }
    ) {
        $content = @('---', 'name: X', "tools: ['read', 'Read']", 'model: sonnet', '---', 'model: im Text', '') -join $Nl
        $expected = @('---', 'name: X', "tools: ['read']", '---', 'model: im Text', '') -join $Nl
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $expected
    }

    It 'entfernt bei einer Modellliste auch die Folgezeilen' {
        $content = "---`nname: X`nmodel:`n  - local-coder`n  - sonnet`ntools: ['read', 'Read']`n---`n- Liste im Text`n"
        ConvertTo-VS2026AgentContent -Content $content |
            Should -BeExactly "---`nname: X`ntools: ['read']`n---`n- Liste im Text`n"
    }

    It 'laesst eine Modellzeile im Text stehen, wenn der Kopf keine hat' {
        $content = "---`nname: X`n---`nmodel: im Text`n"
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $content
    }

    It 'laesst in echten Agents nur Copilot-Namen und kein Modell uebrig' {
        $files = @(Get-ChildItem -LiteralPath $script:AgentsSource -Filter '*.agent.md' -File)
        $files.Count | Should -BeGreaterThan 0
        foreach ($file in $files) {
            $head = ((ConvertTo-VS2026AgentContent -Content (Get-Content -LiteralPath $file.FullName -Raw)) -split '(?m)^---\r?$')[1]
            $head | Should -MatchExactly "(?m)^tools: \['(search|read|edit|execute|web|agent)'(, '(search|read|edit|execute|web|agent)')*\]" -Because $file.Name
            $head | Should -Not -Match '(?m)^model:' -Because $file.Name
        }
    }
}

Describe 'ConvertTo-VS2026PluginRootContent und Get-VS2026PluginRoot (#363)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
    }

    It 'ersetzt jeden Platzhalter und entfernt den Erklaersatz samt Leerzeile (LF und CRLF)' -ForEach @(
        @{ Nl = "`n" }
        @{ Nl = "`r`n" }
    ) {
        $sentence = '`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.'
        $content = @('# Titel', '', $sentence, '', '& "${CLAUDE_PLUGIN_ROOT}/tools/a.ps1"', '& "${CLAUDE_PLUGIN_ROOT}/tools/b.ps1"', '') -join $Nl
        $expected = @('# Titel', '', '& "C:/x/kagents/tools/a.ps1"', '& "C:/x/kagents/tools/b.ps1"', '') -join $Nl
        ConvertTo-VS2026PluginRootContent -Content $content -PluginRoot 'C:/x/kagents' | Should -BeExactly $expected
    }

    It 'entfernt den Erklaersatz auch als letzte Zeile ohne Zeilenumbruch (LF und CRLF)' -ForEach @(
        @{ Nl = "`n" }
        @{ Nl = "`r`n" }
    ) {
        $sentence = '`${CLAUDE_PLUGIN_ROOT}` setzt Claude Code beim Laden des Skills ein. In Programmen, die den Platzhalter nicht ersetzen (z. B. Copilot), den Pfad des installierten Plugins verwenden.'
        $content = "# Titel$Nl$Nl$sentence"
        $result = ConvertTo-VS2026PluginRootContent -Content $content -PluginRoot 'C:/x/kagents'
        $result | Should -Not -Match 'setzt Claude Code beim Laden des Skills ein'
        $result | Should -BeExactly "# Titel$Nl$Nl"
    }

    It 'Copy-VS2026Skill ersetzt den Platzhalter auch in Punkt-Dateien' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-dot-$(New-Guid)"
        try {
            $src = Join-Path $tmp 'quelle'
            New-Item -ItemType Directory -Path $src -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $src '.versteckt.md') -Value 'Pfad ${CLAUDE_PLUGIN_ROOT}/tools/a.ps1' -NoNewline
            $dst = Join-Path $tmp 'ziel'
            Copy-VS2026Skill -Source $src -Destination $dst -PluginRoot 'C:/x/kagents'
            Get-Content -LiteralPath (Join-Path $dst '.versteckt.md') -Raw | Should -BeExactly 'Pfad C:/x/kagents/tools/a.ps1'
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    It 'laesst Text ohne Platzhalter unveraendert' {
        ConvertTo-VS2026PluginRootContent -Content "Nur Text`n" -PluginRoot 'C:/x' | Should -BeExactly "Nur Text`n"
    }

    It 'ConvertTo-VS2026AgentContent ersetzt den Platzhalter nur mit -PluginRoot' {
        $content = "---`nname: X`n---`nPfad `${CLAUDE_PLUGIN_ROOT}/tools/y.ps1`n"
        ConvertTo-VS2026AgentContent -Content $content | Should -BeExactly $content
        ConvertTo-VS2026AgentContent -Content $content -PluginRoot 'D:/k' |
            Should -BeExactly "---`nname: X`n---`nPfad D:/k/tools/y.ps1`n"
    }

    It 'Get-VS2026PluginRoot liefert den Elternordner mit Schraegstrichen' {
        # Pfade unter dem Temp-Ordner: kein Laufwerksbuchstabe, laeuft auf Windows und Linux
        $base = Join-Path ([System.IO.Path]::GetTempPath()) 'a'
        $expected = (Join-Path $base 'kagents') -replace '\\', '/'
        Get-VS2026PluginRoot -ToolsPath (Join-Path $base 'kagents' 'tools') | Should -Be $expected
        Get-VS2026PluginRoot -ToolsPath ((Join-Path $base 'kagents' 'tools') + [System.IO.Path]::DirectorySeparatorChar) | Should -Be $expected
    }

    It 'Get-VS2026PluginRoot weist Pfade ohne Ordnernamen tools ab' {
        { Get-VS2026PluginRoot -ToolsPath (Join-Path ([System.IO.Path]::GetTempPath()) 'a' 'werkzeuge') } | Should -Throw
    }
}

Describe 'Textendungen der Platzhalter-Ersetzung (#375)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
        $script:PluginSource = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents'

        # Liefert Dateien unter den Wurzeln, die den Platzhalter nennen, deren Endung aber nicht in der Liste steht.
        # Die Liste kommt aus dem Skript ($script:VS2026TextExtensions), nicht aus einer Kopie.
        function script:Get-PlaceholderFilesWithoutTextExtension {
            param([Parameter(Mandatory)][string[]]$Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force |
                Where-Object { $_.Extension -cnotin $script:VS2026TextExtensions } |
                Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -like '*${CLAUDE_PLUGIN_ROOT}*' } |
                ForEach-Object { $_.FullName })
        }
    }

    It 'kennt fuer jede Datei in tools und skills mit Platzhalter die Endung' {
        $roots = @('tools', 'skills') | ForEach-Object { Join-Path $script:PluginSource $_ }
        Get-PlaceholderFilesWithoutTextExtension -Root $roots | Should -BeNullOrEmpty
    }

    It 'meldet eine Datei mit Platzhalter, deren Endung fehlt (Probeordner)' {
        $probe = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-ext-$(New-Guid)"
        try {
            New-Item -ItemType Directory -Path $probe -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $probe 'bekannt.md') -Value '${CLAUDE_PLUGIN_ROOT}/tools/a.ps1'
            Set-Content -LiteralPath (Join-Path $probe 'fehlt.sh') -Value '${CLAUDE_PLUGIN_ROOT}/tools/a.sh'
            Set-Content -LiteralPath (Join-Path $probe 'ohne-platzhalter.sh') -Value 'nichts'
            $found = @(Get-PlaceholderFilesWithoutTextExtension -Root $probe)
            $found | Should -HaveCount 1
            $found[0] | Should -BeLike '*fehlt.sh'
        } finally {
            Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Resolve-VS2026LinkedPath und Resolve-VS2026ToolsPath mit Links (#375)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')
        $script:LinkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    }

    BeforeEach {
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-link-$(New-Guid)"
        $script:Target = Join-Path $script:Work 'ziel'
        New-Item -ItemType Directory -Path $script:Target -Force | Out-Null
        $script:Links = @()
    }

    AfterEach {
        # Links zuerst ohne Rekursion entfernen, damit nie ueber einen Link ins Ziel geloescht wird
        foreach ($link in $script:Links) {
            if ([System.IO.Directory]::Exists($link)) { [System.IO.Directory]::Delete($link, $false) }
        }
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'loest einen Link auf einem uebergeordneten Ordner auf, auch wenn der Rest nicht existiert' {
        $link = Join-Path $script:Work 'link'
        New-Item -ItemType $script:LinkType -Path $link -Target $script:Target | Out-Null
        $script:Links += $link

        $resolved = Resolve-VS2026LinkedPath -Path (Join-Path $link 'neu' 'tools')
        $resolved | Should -Be (Join-Path (Resolve-VS2026LinkedPath -Path $script:Target) 'neu' 'tools')
    }

    It 'bricht bei einem Zyklus von Links mit einem Fehler ab' {
        $a = Join-Path $script:Work 'a'
        $b = Join-Path $script:Work 'b'
        New-Item -ItemType $script:LinkType -Path $a -Target $script:Target | Out-Null
        New-Item -ItemType $script:LinkType -Path $b -Target $a | Out-Null
        [System.IO.Directory]::Delete($a, $false)
        New-Item -ItemType $script:LinkType -Path $a -Target $b | Out-Null
        $script:Links += $a, $b

        { Resolve-VS2026LinkedPath -Path (Join-Path $a 'tools') } | Should -Throw -ExpectedMessage '*Zyklus*'
    }

    It 'Resolve-VS2026ToolsPath gibt den gemeinten, nicht den aufgeloesten Pfad zurueck' {
        $link = Join-Path $script:Work 'link'
        New-Item -ItemType $script:LinkType -Path $link -Target $script:Target | Out-Null
        $script:Links += $link
        $source = Join-Path $script:Work 'quelle' 'tools'

        Resolve-VS2026ToolsPath -ToolsPath (Join-Path $link 'tools') -SourcePath $source | Should -Be (Join-Path $link 'tools')
    }

    It 'loest ein relatives Linkziel gegen den Ordner des Links auf' {
        $sub = Join-Path $script:Work 'sub'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        $link = Join-Path $sub 'link'
        try {
            # Unter Windows braucht ein Verzeichnis-Symlink Adminrechte oder den Entwicklermodus
            New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path '..' 'ziel') -ErrorAction Stop | Out-Null
        } catch {
            Set-ItResult -Skipped -Because "Symlink nicht erstellbar: $($_.Exception.Message)"
            return
        }
        $script:Links += $link

        Resolve-VS2026LinkedPath -Path (Join-Path $link 'tools') |
            Should -Be (Join-Path (Resolve-VS2026LinkedPath -Path $script:Target) 'tools')
    }

    It 'normalisiert . und .. im Pfad' {
        Resolve-VS2026LinkedPath -Path (Join-Path $script:Target 'a' '..' '.' 'b') |
            Should -Be (Join-Path (Resolve-VS2026LinkedPath -Path $script:Target) 'b')
    }

    It 'weist die Quelle auch ueber einen Windows-Kurznamen (8.3) ab' {
        if (-not $IsWindows) {
            Set-ItResult -Skipped -Because 'Kurznamen gibt es nur unter Windows'
            return
        }
        $long = Join-Path $script:Work 'ein langer ordnername' 'tools'
        New-Item -ItemType Directory -Path $long -Force | Out-Null
        $longParent = Split-Path -Parent $long
        $short = (& cmd /c "for %I in (`"$longParent`") do @echo %~sI") | Select-Object -First 1
        if (-not $short -or $short -eq $longParent) {
            Set-ItResult -Skipped -Because 'Auf diesem Laufwerk gibt es keine 8.3-Kurznamen'
            return
        }

        { Resolve-VS2026ToolsPath -ToolsPath (Join-Path $short 'tools') -SourcePath $long } |
            Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
        { Resolve-VS2026ToolsPath -ToolsPath $long -SourcePath (Join-Path $short 'tools') } |
            Should -Throw -ExpectedMessage '*Werkzeug-Quelle*'
    }

    It 'gleicht die Gross-/Kleinschreibung vorhandener Abschnitte an die Platte an' {
        $mixed = Join-Path $script:Work 'MiXeD'
        New-Item -ItemType Directory -Path $mixed -Force | Out-Null
        if (-not [System.IO.Directory]::Exists((Join-Path $script:Work 'mixed'))) {
            Set-ItResult -Skipped -Because 'Dateisystem unterscheidet Gross-/Kleinschreibung'
            return
        }
        Resolve-VS2026LinkedPath -Path (Join-Path $script:Work 'mixed' 'tools') |
            Should -BeExactly (Join-Path (Resolve-VS2026LinkedPath -Path $script:Work) 'MiXeD' 'tools')
    }

    It 'behandelt Platzhalterzeichen im Ordnernamen als Literal (nur Linux/macOS)' -Skip:$IsWindows {
        $wild = Join-Path $script:Work 'a*b'
        $plain = Join-Path $script:Work 'axb'
        [System.IO.Directory]::CreateDirectory($wild) | Out-Null
        [System.IO.Directory]::CreateDirectory($plain) | Out-Null
        $expected = Join-Path (Resolve-VS2026LinkedPath -Path $script:Work) 'a*b' 'tools'
        { Resolve-VS2026LinkedPath -Path (Join-Path $wild 'tools') } | Should -Not -Throw
        Resolve-VS2026LinkedPath -Path (Join-Path $wild 'tools') | Should -BeExactly $expected
    }
}

Describe 'Resolve-VS2026ToolsPath Quellschutz mit -RepoRoot und Probe-Datei (#379)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'ConvertTo-VS2026AgentContent.ps1')

        # Liefert Probe-Dateien, die in den Ordnern liegen (nicht rekursiv, Punkt-Dateien mit -Force)
        function script:Get-ProbeLeftover {
            param([Parameter(Mandatory)][string[]]$Folder)
            @(foreach ($f in $Folder) {
                if (Test-Path -LiteralPath $f -PathType Container) {
                    Get-ChildItem -LiteralPath $f -Force -Filter '.kagents-toolspath-probe-*'
                }
            })
        }

        # Freier Laufwerksbuchstabe (nur Windows)
        function script:Get-FreeDriveLetter {
            $used = @([System.IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
            $subst = @(& subst | ForEach-Object { $_.Substring(0, 1).ToUpperInvariant() })
            foreach ($l in [char[]]'ZYXWVUTSRQPONMLKJIHGFED') {
                if ("$l" -notin $used -and "$l" -notin $subst) { return "$l" }
            }
            throw 'Kein freier Laufwerksbuchstabe'
        }

        # Werden erst in der Laufphase gebraucht (Skip per Set-ItResult im Test, nicht per -Skip: bei der Entdeckung)
        $script:IsRoot = $false
        $script:CanMount = $false
        if ($IsLinux) {
            $script:IsRoot = ((& id -u) -eq '0')
            if ($script:IsRoot) {
                $script:CanMount = $true
            } else {
                & sudo -n true 2>$null
                $script:CanMount = ($LASTEXITCODE -eq 0)
            }
        }

        # Fuehrt einen Befehl als root aus: direkt, wenn schon root, sonst ueber sudo -n
        function script:Invoke-Privileged {
            param([Parameter(Mandatory)][string]$Command, [string[]]$Argument)
            if ($script:IsRoot) { & $Command @Argument } else { & sudo -n $Command @Argument }
        }
    }

    BeforeEach {
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-guard-$(New-Guid)"
        $script:Repo = Join-Path $script:Work 'repo'
        [System.IO.Directory]::CreateDirectory((Join-Path $script:Repo 'plugins' 'kagents' 'tools')) | Out-Null
        [System.IO.Directory]::CreateDirectory((Join-Path $script:Repo 'tests' 'kagents')) | Out-Null
        $script:Source = Join-Path $script:Repo 'plugins' 'kagents' 'tools'
        $script:Drive = $null
        $script:Mount = $null
    }

    AfterEach {
        if ($script:Drive) { & subst "$($script:Drive):" /D | Out-Null }
        if ($script:Mount) {
            script:Invoke-Privileged -Command 'umount' -Argument @($script:Mount) 2>$null
            & mountpoint -q $script:Mount
            if ($LASTEXITCODE -eq 0) {
                # Noch eingehaengt: Remove-Item wuerde durch den Mount ins Repo loeschen, deshalb nichts loeschen
                throw "Aufraeumen abgebrochen: $($script:Mount) ist noch eingehaengt (umount fehlgeschlagen). Nichts geloescht."
            }
        }
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'bricht ab, wenn ToolsPath im Repo liegt (anderer Ordner als die Quelle)' {
        $tools = Join-Path $script:Repo 'tests' 'kagents' 'tools'
        { Resolve-VS2026ToolsPath -ToolsPath $tools -SourcePath $script:Source -RepoRoot $script:Repo } |
            Should -Throw -ExpectedMessage '*Repo-Wurzel*'
    }

    It 'bricht ab, wenn die Repo-Wurzel in ToolsPath liegt' {
        $tools = Join-Path $script:Work 'tools'
        $repo = Join-Path $tools 'repo'
        [System.IO.Directory]::CreateDirectory($repo) | Out-Null
        { Resolve-VS2026ToolsPath -ToolsPath $tools -RepoRoot $repo } |
            Should -Throw -ExpectedMessage '*Repo-Wurzel*'
    }

    It 'laesst ToolsPath ausserhalb zu und hinterlaesst keine Probe' {
        $tools = Join-Path $script:Work 'aussen' 'tools'
        [System.IO.Directory]::CreateDirectory($tools) | Out-Null
        Resolve-VS2026ToolsPath -ToolsPath $tools -SourcePath $script:Source -RepoRoot $script:Repo | Should -Be $tools
        script:Get-ProbeLeftover -Folder @($tools, (Split-Path -Parent $tools), $script:Repo) | Should -BeNullOrEmpty
    }

    It 'laesst ein nicht vorhandenes ToolsPath ausserhalb zu und hinterlaesst keine Probe im Elternordner' {
        $parent = Join-Path $script:Work 'aussen'
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
        $tools = Join-Path $parent 'neu' 'tools'
        Resolve-VS2026ToolsPath -ToolsPath $tools -SourcePath $script:Source -RepoRoot $script:Repo | Should -Be $tools
        script:Get-ProbeLeftover -Folder @($parent, $script:Repo) | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Join-Path $parent 'neu') | Should -BeFalse
    }

    It 'laeuft ohne -RepoRoot wie bisher (nur Quellpruefung)' {
        $tools = Join-Path $script:Repo 'tests' 'kagents' 'tools'
        Resolve-VS2026ToolsPath -ToolsPath $tools -SourcePath $script:Source | Should -Be $tools
        script:Get-ProbeLeftover -Folder @($script:Repo, (Split-Path -Parent $tools)) | Should -BeNullOrEmpty
    }

    It 'subst auf plugins/kagents, ToolsPath L:\tools -> Abbruch (zweiter Name der Quelle)' -Skip:(-not $IsWindows) {
        $script:Drive = script:Get-FreeDriveLetter
        & subst "$($script:Drive):" (Join-Path $script:Repo 'plugins' 'kagents') | Out-Null
        { Resolve-VS2026ToolsPath -ToolsPath "$($script:Drive):\tools" -SourcePath $script:Source -RepoRoot $script:Repo } |
            Should -Throw -ExpectedMessage '*zweiten Namen*'
        script:Get-ProbeLeftover -Folder @("$($script:Drive):\", $script:Repo) | Should -BeNullOrEmpty
    }

    It 'subst auf die Repo-Wurzel, nicht vorhandenes ToolsPath L:\...\tools -> Abbruch' -Skip:(-not $IsWindows) {
        $script:Drive = script:Get-FreeDriveLetter
        & subst "$($script:Drive):" $script:Repo | Out-Null
        { Resolve-VS2026ToolsPath -ToolsPath "$($script:Drive):\nirgends\tools" -SourcePath $script:Source -RepoRoot $script:Repo } |
            Should -Throw -ExpectedMessage '*zweiten Namen*'
        script:Get-ProbeLeftover -Folder @("$($script:Drive):\", $script:Repo) | Should -BeNullOrEmpty
    }

    It 'Fall (b): Repo liegt ueber subst in ToolsPath -> Abbruch, auch mit WhatIf' -Skip:(-not $IsWindows) -ForEach @(
        @{ WhatIf = $false }
        @{ WhatIf = $true }
    ) {
        $outer = Join-Path $script:Work 'outer'
        $repo = Join-Path $outer 'tools' 'repo'
        [System.IO.Directory]::CreateDirectory((Join-Path $repo 'plugins' 'kagents' 'tools')) | Out-Null
        $script:Drive = script:Get-FreeDriveLetter
        & subst "$($script:Drive):" $outer | Out-Null
        $old = $WhatIfPreference
        try {
            $WhatIfPreference = $WhatIf
            { Resolve-VS2026ToolsPath -ToolsPath "$($script:Drive):\tools"  -RepoRoot $repo } |
                Should -Throw -ExpectedMessage '*zweiten Namen*'
        } finally {
            $WhatIfPreference = $old
        }
        script:Get-ProbeLeftover -Folder @("$($script:Drive):\tools", $repo) | Should -BeNullOrEmpty
    }

    It 'Bind-Mount von plugins/kagents als Elternordner von ToolsPath -> Abbruch (nur Linux, root oder sudo)' -Skip:(-not $IsLinux) {
        if (-not $script:CanMount) {
            Set-ItResult -Skipped -Because 'weder root noch sudo -n verfuegbar'
            return
        }
        $script:Mount = Join-Path $script:Work 'mnt'
        [System.IO.Directory]::CreateDirectory($script:Mount) | Out-Null
        script:Invoke-Privileged -Command 'mount' -Argument @('--bind', (Join-Path $script:Repo 'plugins' 'kagents'), $script:Mount)
        $LASTEXITCODE | Should -Be 0
        { Resolve-VS2026ToolsPath -ToolsPath (Join-Path $script:Mount 'tools') -SourcePath $script:Source -RepoRoot $script:Repo } |
            Should -Throw -ExpectedMessage '*zweiten Namen*'
        script:Get-ProbeLeftover -Folder @($script:Mount, $script:Repo) | Should -BeNullOrEmpty
    }

    It 'bricht ab, wenn die Probe nicht angelegt werden kann (nur Linux, nicht root)' -Skip:(-not $IsLinux) {
        if ($script:IsRoot) {
            Set-ItResult -Skipped -Because 'als root ist jeder Ordner beschreibbar'
            return
        }
        $tools = Join-Path $script:Work 'aussen' 'tools'
        [System.IO.Directory]::CreateDirectory($tools) | Out-Null
        & chmod 555 $tools
        try {
            { Resolve-VS2026ToolsPath -ToolsPath $tools -SourcePath $script:Source -RepoRoot $script:Repo } |
                Should -Throw -ExpectedMessage '*Probe*'
        } finally {
            & chmod 755 $tools
        }
        script:Get-ProbeLeftover -Folder @($tools, $script:Repo) | Should -BeNullOrEmpty
    }

    It 'Textvergleich erkennt eine Wurzel (Laufwerk, /) als Eltern jedes Pfads' {
        $x = Join-Path ([System.IO.Path]::GetTempPath()) 'a' 'b'
        $root = [System.IO.Path]::GetPathRoot($x)
        Test-VS2026PathOverlap -PathA $x -PathB $root | Should -BeTrue
        Test-VS2026PathOverlap -PathA $root -PathB $x | Should -BeTrue
        Test-VS2026PathOverlap -PathA $root -PathB $root | Should -BeTrue
        Test-VS2026PathOverlap -PathA $x -PathB (Join-Path ([System.IO.Path]::GetTempPath()) 'ab') | Should -BeFalse
    }
}
