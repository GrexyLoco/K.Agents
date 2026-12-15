#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Install-Hooks.ps1 leitet die Eintraege aus hooks.json ab (#307): Quelle, Pfade, aktives Plugin, Ersetzen.
# Alles laeuft gegen Testdateien in einem Temp-Ordner.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:ToolsDir        = Join-Path $script:KAgentsPlugin 'tools'
    $script:HooksDir        = (Resolve-Path (Join-Path $script:KAgentsPlugin 'hooks')).Path
    $script:InstallScript   = Join-Path $script:KAgentsPlugin 'tools' 'Install-Hooks.ps1'
    $script:UninstallScript = Join-Path $script:KAgentsPlugin 'tools' 'Uninstall-Hooks.ps1'

    $script:TmpHome = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-hooksjson-test-$(New-Guid)"
    $script:SettingsPath  = Join-Path $script:TmpHome '.claude' 'settings.json'
    $script:InstalledPath = Join-Path $script:TmpHome '.claude' 'plugins' 'installed_plugins.json'
    New-Item -ItemType Directory -Path $script:TmpHome -Force | Out-Null

    # USERPROFILE und HOME auf Temp umleiten, damit nie die echte settings.json gelesen oder geschrieben wird
    $script:SavedEnv = @{}
    foreach ($name in 'USERPROFILE', 'HOME') {
        $script:SavedEnv[$name] = [System.Environment]::GetEnvironmentVariable($name)
        [System.Environment]::SetEnvironmentVariable($name, $script:TmpHome)
    }

    function Write-TestFile {
        param([string]$Path, [string]$Text)
        New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
    }
    function Read-Setting {
        param([string]$Path = $script:SettingsPath)
        Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 100
    }
    function Get-FileText { param([string]$Path = $script:SettingsPath) [System.IO.File]::ReadAllText($Path) }

    # Ausgabe als Text, Exit-Code in $script:Code (0, wenn das Skript keinen setzt)
    function Invoke-Script {
        param([string]$Path = $script:InstallScript, [hashtable]$With = @{})
        $global:LASTEXITCODE = 0
        $text = & $Path @With *>&1 | Out-String -Width 4000
        $script:Code = $LASTEXITCODE
        $text
    }

    # Kopie der Werkzeuge und Hooks unter einem frei gewaehlten Ordnernamen, auf Wunsch mit eigener hooks.json
    function New-PluginCopy {
        param([string]$Name = 'copy', [string]$HooksJson)
        $root = Join-Path $script:TmpHome "p-$(New-Guid)" $Name
        New-Item -ItemType Directory -Path (Join-Path $root 'tools'), (Join-Path $root 'hooks') -Force | Out-Null
        Get-ChildItem -LiteralPath $script:ToolsDir -Filter '*.ps1' -File |
            ForEach-Object { [System.IO.File]::Copy($_.FullName, (Join-Path $root 'tools' $_.Name)) }
        Get-ChildItem -LiteralPath $script:HooksDir -File |
            ForEach-Object { [System.IO.File]::Copy($_.FullName, (Join-Path $root 'hooks' $_.Name)) }
        if ($HooksJson) { Write-TestFile (Join-Path $root 'hooks' 'hooks.json') $HooksJson }
        $root
    }
    function New-HookNode {
        param([string]$File, [hashtable]$Extra = @{})
        $tok = '${CLAUDE_PLUGIN_ROOT}/hooks/' + $File
        @{
            type    = 'command'
            command = 'pwsh -NoProfile -File "' + $tok + '"'
            windows = 'pwsh -NoProfile -File "' + $tok + '"'
            linux   = "pwsh -NoProfile -File '$tok'"
            osx     = "pwsh -NoProfile -File '$tok'"
        } + $Extra
    }

    # Shell, mit der Claude Code einen Hook-Befehl startet: sh, unter Windows Git Bash
    function Get-HookShell {
        if (-not $IsWindows) { return 'sh' }
        $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        $dir = if ($git) { Split-Path $git.Source -Parent } else { '' }
        while ($dir) {
            $bash = Join-Path $dir 'bin' 'bash.exe'
            if (Test-Path -LiteralPath $bash) { return $bash }
            $dir = Split-Path $dir -Parent
        }
    }
    function Invoke-HookCommand {
        param([string]$Shell, [string[]]$Before = @('-c'), [string]$Command, [string]$InputText = '')
        $psi = [System.Diagnostics.ProcessStartInfo]::new($Shell)
        foreach ($a in $Before) { $psi.ArgumentList.Add($a) }
        $psi.ArgumentList.Add($Command)
        $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
        # Ein Hook aus der settings.json bekommt weder Plugin-Ordner noch Datenordner
        foreach ($n in 'CLAUDE_PLUGIN_ROOT', 'CLAUDE_PLUGIN_DATA', 'KAGENTS_DESTRUCTIVE_BYPASS', 'KAGENTS_SECRET_BYPASS') { [void]$psi.Environment.Remove($n) }
        $p = [System.Diagnostics.Process]::Start($psi)
        $err = $p.StandardError.ReadToEndAsync()
        $p.StandardInput.Write($InputText); $p.StandardInput.Close()
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        [pscustomobject]@{ Out = $out.Trim(); Err = $err.Result.Trim(); Code = $p.ExitCode }
    }

    function Set-PluginState {
        param([object]$User, [object]$Project, [object]$Local, [string]$Id = 'kagents@some-market', [switch]$NotInstalled, [hashtable]$Record = @{})
        if (-not $NotInstalled) {
            $rec = @{ scope = 'user'; installPath = '/x/kagents/1.0.0'; version = '1.0.0' } + $Record
            Write-TestFile $script:InstalledPath (@{ version = 2; plugins = @{ $Id = @($rec) } } | ConvertTo-Json -Depth 10)
        }
        foreach ($pair in @(@($script:SettingsPath, $User), @($script:ProjectSettings, $Project), @($script:LocalSettings, $Local))) {
            if ($null -ne $pair[1]) { Write-TestFile $pair[0] (@{ enabledPlugins = @{ $Id = $pair[1] } } | ConvertTo-Json) }
        }
    }
}

AfterAll {
    foreach ($name in $script:SavedEnv.Keys) { [System.Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name]) }
    Remove-Item -LiteralPath $script:TmpHome -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Install-Hooks.ps1 aus hooks.json (#307)' {
    BeforeEach {
        $claude = Join-Path $script:TmpHome '.claude'
        if (Test-Path -LiteralPath $claude) { Remove-Item -LiteralPath $claude -Recurse -Force }
        $script:Project         = Join-Path $script:TmpHome "proj-$(New-Guid)"
        $script:ProjectSettings = Join-Path $script:Project '.claude' 'settings.json'
        $script:LocalSettings   = Join-Path $script:Project '.claude' 'settings.local.json'
        New-Item -ItemType Directory -Path $script:Project -Force | Out-Null
        Push-Location $script:Project
    }
    AfterEach { Pop-Location }

    Context 'Quelle der Eintraege' {
        It 'traegt genau die PreToolUse-Eintraege mit denselben Matchern ein, kein anderes Ereignis' {
            Invoke-Script | Out-Null
            $source = @((Read-Setting (Join-Path $script:HooksDir 'hooks.json'))['hooks']['PreToolUse'])
            $hooks = (Read-Setting)['hooks']
            @($hooks.Keys) | Should -Be @('PreToolUse')
            $got = @($hooks['PreToolUse'])
            $got | Should -HaveCount $source.Count
            for ($i = 0; $i -lt $source.Count; $i++) {
                $got[$i].ContainsKey('matcher') | Should -Be $source[$i].ContainsKey('matcher')
                if ($source[$i].ContainsKey('matcher')) { $got[$i]['matcher'] | Should -Be $source[$i]['matcher'] }
                @($got[$i]['hooks']) | Should -HaveCount @($source[$i]['hooks']).Count
                foreach ($field in 'command', 'windows', 'linux', 'osx') {
                    $name = [regex]::Match($source[$i]['hooks'][0][$field], '[\w-]+\.ps1').Value
                    $got[$i]['hooks'][0][$field] | Should -Match ([regex]::Escape($name))
                    $got[$i]['hooks'][0][$field] | Should -Match ([regex]::Escape((Split-Path $script:HooksDir -Parent)))
                }
            }
            Get-FileText | Should -Not -Match 'CLAUDE_'
        }

        It 'uebernimmt onFailure und timeout aus hooks.json (#317)' {
            Invoke-Script | Out-Null
            $source = (Read-Setting (Join-Path $script:HooksDir 'hooks.json'))['hooks']['PreToolUse'][0]['hooks'][0]
            $got = (Read-Setting)['hooks']['PreToolUse'][0]['hooks'][0]
            $got['onFailure'] | Should -BeExactly 'block'
            $got['onFailure'] | Should -BeExactly $source['onFailure']
            $got['timeout'] | Should -Be 180
            $got['timeout'] | Should -Be $source['timeout']
        }

        It 'ersetzt einen Eintrag aus v1.22.0 ohne onFailure, Uninstall entfernt den neuen (#317)' {
            Invoke-Script | Out-Null
            $s = [System.Text.Json.Nodes.JsonNode]::Parse((Get-FileText))
            $hook = $s['hooks']['PreToolUse'][0]['hooks'][0]
            $null = $hook.AsObject().Remove('onFailure')
            $null = $hook.AsObject().Remove('timeout')
            Write-TestFile $script:SettingsPath $s.ToJsonString()
            $out = Invoke-Script
            $script:Code | Should -Be 0
            $out | Should -Not -Match 'aktuell'
            $got = (Read-Setting)['hooks']['PreToolUse']
            @($got) | Should -HaveCount 1
            $got[0]['hooks'][0]['onFailure'] | Should -BeExactly 'block'
            $got[0]['hooks'][0]['timeout'] | Should -Be 180
            Invoke-Script $script:UninstallScript | Out-Null
            (Read-Setting).ContainsKey('hooks') | Should -BeFalse
        }

        It 'ein neuer Waechter in hooks.json wird ohne Aenderung am Skript eingetragen' {
            $json = @{ hooks = @{
                SessionStart = @(@{ hooks = @(New-HookNode 'start-neu.ps1') })
                PreToolUse   = @(
                    @{ hooks = @(New-HookNode 'pre_tool_use.ps1') }
                    @{ matcher = 'Write|Edit'; hooks = @(New-HookNode 'brandneu-guard.ps1' @{ timeout = 7 }) }
                )
                PostToolUse  = @(@{ matcher = 'Bash'; hooks = @(New-HookNode 'post-neu.ps1') })
            } } | ConvertTo-Json -Depth 20
            $root = New-PluginCopy -HooksJson $json
            Write-TestFile (Join-Path $root 'hooks' 'brandneu-guard.ps1') ''
            $install = Join-Path $root 'tools' 'Install-Hooks.ps1'
            $out = Invoke-Script $install
            $out | Should -Match 'brandneu-guard'
            $out | Should -Match 'Write\|Edit'
            $hooks = (Read-Setting)['hooks']
            @($hooks.Keys) | Should -Be @('PreToolUse')
            $pre = @($hooks['PreToolUse'])
            $pre | Should -HaveCount 2
            $pre[0].ContainsKey('matcher') | Should -BeFalse
            $pre[1]['matcher'] | Should -Be 'Write|Edit'
            $pre[1]['hooks'][0]['timeout'] | Should -Be 7
            $first = Get-FileText
            Invoke-Script $install | Out-Null
            Get-FileText | Should -BeExactly $first
        }

        It 'nennt keinen Waechter im Skript' {
            $text = Get-FileText $script:InstallScript
            $named = foreach ($file in Get-ChildItem -LiteralPath $script:HooksDir -Filter '*.ps1' -File) {
                if ($file.Name -ne 'commit-msg.ps1' -and $text.Contains($file.BaseName)) { $file.BaseName }
            }
            $named | Should -BeNullOrEmpty
        }

        It 'ersetzt den Platzhalter auch in der Exec-Form (args), dort ohne Anfuehrungszeichen' {
            $node = @{ type = 'command'; command = 'pwsh'; args = @('-NoProfile', '-File', '${CLAUDE_PLUGIN_ROOT}/hooks/pre_tool_use.ps1') }
            $root = New-PluginCopy -Name "it's x" -HooksJson (@{ hooks = @{ PreToolUse = @(@{ hooks = @($node) }) } } | ConvertTo-Json -Depth 20)
            $install = Join-Path $root 'tools' 'Install-Hooks.ps1'
            Invoke-Script $install | Out-Null
            $h = (Read-Setting)['hooks']['PreToolUse'][0]['hooks'][0]
            $h['command'] | Should -Be 'pwsh'
            Test-Path -LiteralPath $h['args'][2] | Should -BeTrue
            Invoke-Script $install | Out-Null
            @((Read-Setting)['hooks']['PreToolUse']) | Should -HaveCount 1
        }

        It '<Name>: Abbruch, nichts geaendert' -ForEach @(
            @{ Name = 'uebriger Platzhalter';        Json = '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"pwsh -File \"${CLAUDE_PLUGIN_DATA}/x.ps1\""}]}]}}' }
            @{ Name = 'Platzhalter in anderem Feld'; Json = '{"hooks":{"PreToolUse":[{"hooks":[{"type":"http","url":"http://x/${CLAUDE_PLUGIN_ROOT}"}]}]}}' }
            @{ Name = 'Platzhalter mitten im Text';  Json = '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"pwsh -Command \"& ''${CLAUDE_PLUGIN_ROOT}/x.ps1''\""}]}]}}' }
            @{ Name = 'defekte hooks.json';          Json = '{"hooks":' }
            @{ Name = 'kein PreToolUse';             Json = '{"hooks":{"PostToolUse":[]}}' }
            @{ Name = 'leeres PreToolUse';           Json = '{"hooks":{"PreToolUse":[]}}' }
            @{ Name = 'Eintrag ohne hooks';          Json = '{"hooks":{"PreToolUse":[{"matcher":"Bash"}]}}' }
        ) {
            $root = New-PluginCopy -HooksJson $Json
            Write-TestFile $script:SettingsPath '{"a":1}'
            { & (Join-Path $root 'tools' 'Install-Hooks.ps1') *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*nichts geaendert*'
            Get-FileText | Should -BeExactly '{"a":1}'
        }
    }

    Context 'Pfade mit Sonderzeichen' {
        It 'Ordner <Name>: Befehl startet, zweiter Lauf aendert nichts, Uninstall raeumt auf' -ForEach @(
            @{ Name = 'mit leer' }
            @{ Name = "it's mine" }
            @{ Name = 'a $HOME (b) & c' }
            @{ Name = 'back' + [char]96 + 'tick' + [char]96 }
            @{ Name = 'Gr' + [char]0xFC + [char]0xDF + 'e ' + [char]0x2019 + 'x' + [char]0x2019 }
            @{ Name = "o''k `$(x) " + [char]96 + "'" + [char]0xE4 }
        ) {
            $root = New-PluginCopy -Name $Name
            Write-TestFile (Join-Path $root 'hooks' 'pre_tool_use.ps1') '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); "GOT[$PSCommandPath]"'
            $install = Join-Path $root 'tools' 'Install-Hooks.ps1'
            Invoke-Script $install | Out-Null
            $hook = (Read-Setting)['hooks']['PreToolUse'][0]['hooks'][0]
            $want = 'GOT[' + (Join-Path $root 'hooks' 'pre_tool_use.ps1') + ']'

            $shell = Get-HookShell
            $shell | Should -Not -BeNullOrEmpty
            (Invoke-HookCommand -Shell $shell -Command $hook['command']).Out | Should -BeExactly $want
            (Invoke-HookCommand -Shell $shell -Command $hook['linux']).Out | Should -BeExactly $want
            (Invoke-HookCommand -Shell $shell -Command $hook['osx']).Out | Should -BeExactly $want
            if ($IsWindows) {
                # Ohne Git Bash nimmt Claude Code PowerShell; das Feld windows laeuft ebenfalls dort
                foreach ($field in 'command', 'windows') {
                    (Invoke-HookCommand -Shell 'pwsh' -Before '-NoProfile', '-Command' -Command $hook[$field]).Out | Should -BeExactly $want
                }
            }

            $first = Get-FileText
            Invoke-Script $install | Out-Null
            Get-FileText | Should -BeExactly $first
            Invoke-Script (Join-Path $root 'tools' 'Uninstall-Hooks.ps1') | Out-Null
            (Read-Setting).ContainsKey('hooks') | Should -BeFalse
        }

        It 'ersetzt Eintraege der alten Schreibweise auch bei Apostroph im Pfad' {
            $root = New-PluginCopy -Name "it's old"
            $old = Join-Path $root 'hooks' 'pre_tool_call.ps1'
            $node = @{ type = 'command'; command = "pwsh -NoProfile -File `"$old`""; linux = "pwsh -NoProfile -File '$old'" }
            Write-TestFile $script:SettingsPath (@{ hooks = @{ PostToolUse = @(@{ matcher = ''; hooks = @($node) }) } } | ConvertTo-Json -Depth 10)
            Invoke-Script (Join-Path $root 'tools' 'Install-Hooks.ps1') | Should -Not -Match 'Nicht eindeutig'
            @((Read-Setting)['hooks'].Keys) | Should -Be @('PreToolUse')
        }
    }

    Context 'Eingetragener Befehl arbeitet' {
        It 'harmloser Aufruf bleibt ohne Antwort, gefaehrlicher wird blockiert' {
            $root = New-PluginCopy -Name "e2e it's (x)"
            Invoke-Script (Join-Path $root 'tools' 'Install-Hooks.ps1') | Out-Null
            $cmd = (Read-Setting)['hooks']['PreToolUse'][0]['hooks'][0]['command']
            $mk = { param($c) @{ session_id = 't'; tool_name = 'Bash'; tool_input = @{ command = $c } } | ConvertTo-Json -Compress }
            $ok = Invoke-HookCommand -Shell (Get-HookShell) -Command $cmd -InputText (& $mk 'ls -la')
            $ok.Code | Should -Be 0
            $ok.Out | Should -BeNullOrEmpty
            $bad = Invoke-HookCommand -Shell (Get-HookShell) -Command $cmd -InputText (& $mk ('rm -rf ' + '/'))
            ($bad.Out | ConvertFrom-Json).decision | Should -Be 'block'
        }
    }

    Context 'Plugin installiert und aktiv' {
        It 'aendert nichts, erklaert warum, nennt -Force, Exit-Code 3' {
            Set-PluginState -User $true
            $before = Get-FileText
            $out = Invoke-Script
            $script:Code | Should -Be 3
            Get-FileText | Should -BeExactly $before
            $out | Should -Match 'kagents@some-market'
            $out | Should -Match 'doppelt'
            $out | Should -Match '-Force'
            $out | Should -Not -Match 'Registrierte Hooks \('
        }

        It 'aendert auch Eintraege aelterer Versionen nicht' {
            Set-PluginState -User $true
            $s = Read-Setting
            $s['hooks'] = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; shell = 'powershell'; command = '& "/r/kagents/hooks/pre_tool_call.ps1"' }) }) }
            Write-TestFile $script:SettingsPath ($s | ConvertTo-Json -Depth 10)
            $before = Get-FileText
            Invoke-Script | Out-Null
            $script:Code | Should -Be 3
            Get-FileText | Should -BeExactly $before
        }

        It '-Force traegt trotzdem ein, Exit-Code 0' {
            Set-PluginState -User $true
            Invoke-Script -With @{ Force = $true } | Out-Null
            $script:Code | Should -Be 0
            $s = Read-Setting
            $s.ContainsKey('hooks') | Should -BeTrue
            $s['enabledPlugins']['kagents@some-market'] | Should -BeTrue
        }

        It '<Name>: Scope <Scope> -> Exit-Code <Code>' -ForEach @(
            @{ Name = 'user an';                    Scope = 'project'; State = @{ User = $true };                                    Code = 3 }
            @{ Name = 'user aus';                   Scope = 'user';    State = @{ User = $false };                                   Code = 0 }
            @{ Name = 'nirgends genannt';           Scope = 'user';    State = @{ };                                                 Code = 0 }
            @{ Name = 'nur Projekt an';             Scope = 'project'; State = @{ Project = $true };                                 Code = 3 }
            @{ Name = 'nur Projekt an';             Scope = 'user';    State = @{ Project = $true };                                 Code = 3 }
            @{ Name = 'nur lokal an';               Scope = 'project'; State = @{ Local = $true };                                   Code = 3 }
            @{ Name = 'user an, Projekt aus';       Scope = 'project'; State = @{ User = $true; Project = $false };                  Code = 0 }
            @{ Name = 'user an, lokal aus';         Scope = 'project'; State = @{ User = $true; Local = $false };                    Code = 0 }
            @{ Name = 'Projekt an, lokal aus';      Scope = 'project'; State = @{ Project = $true; Local = $false };                 Code = 0 }
            @{ Name = 'Projekt an, lokal aus';      Scope = 'user';    State = @{ Project = $true; Local = $false };                 Code = 0 }
            @{ Name = 'user aus, Projekt an';       Scope = 'project'; State = @{ User = $false; Project = $true };                  Code = 3 }
            @{ Name = 'Projekt aus, lokal an';      Scope = 'project'; State = @{ Project = $false; Local = $true };                 Code = 3 }
            @{ Name = 'user an, hier aus: anderswo weiter aktiv'; Scope = 'user'; State = @{ User = $true; Project = $false };       Code = 3 }
            @{ Name = 'an, aber nicht installiert'; Scope = 'user';    State = @{ User = $true; NotInstalled = $true };              Code = 0 }
            @{ Name = 'fremdes Plugin';             Scope = 'user';    State = @{ User = $true; Id = 'my-kagents@kagents' };         Code = 0 }
            @{ Name = 'anderer Marktplatz';         Scope = 'user';    State = @{ User = $true; Id = 'kagents@K.Agents' };           Code = 3 }
            @{ Name = 'nur fuer anderes Projekt installiert'; Scope = 'project'; State = @{ Project = $true; Record = @{ projectPath = '/somewhere/else' } }; Code = 0 }
        ) {
            Set-PluginState @State
            Invoke-Script -With @{ Scope = $Scope } | Out-Null
            $script:Code | Should -Be $Code
            $target = if ($Scope -eq 'user') { $script:SettingsPath } else { $script:ProjectSettings }
            $written = (Test-Path -LiteralPath $target) -and (Read-Setting $target).ContainsKey('hooks')
            $written | Should -Be ($Code -eq 0)
        }

        It 'fuer dieses Projekt installiert (projectPath): aktiv' {
            Set-PluginState -Project $true -Record @{ projectPath = $script:Project }
            Invoke-Script -With @{ Scope = 'project' } | Out-Null
            $script:Code | Should -Be 3
        }

        It 'settings.local.json im Wurzelordner des Repos zaehlt auch aus einem Unterordner' {
            Set-PluginState -User $true -Local $false
            git init -q $script:Project
            $sub = Join-Path $script:Project 'sub'
            New-Item -ItemType Directory -Path $sub | Out-Null
            Push-Location $sub
            try { Invoke-Script -With @{ Scope = 'project' } | Out-Null } finally { Pop-Location }
            $script:Code | Should -Be 0
        }

        It 'im Worktree zaehlt settings.local.json des Haupt-Checkouts' {
            Set-PluginState -User $true -Local $false
            git init -q $script:Project
            git -C $script:Project -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
            $tree = Join-Path $script:TmpHome "tree-$(New-Guid)"
            git -C $script:Project worktree add -q $tree 2>&1 | Out-Null
            Push-Location $tree
            try { Invoke-Script -With @{ Scope = 'project' } | Out-Null } finally { Pop-Location }
            $script:Code | Should -Be 0
            Join-Path $tree '.claude' 'settings.json' | Should -Exist
        }

        It '<File> <Name>: nichts geaendert und gemeldet, -Force uebergeht das' -ForEach @(
            foreach ($file in 'InstalledPath', 'ProjectSettings', 'LocalSettings') {
                @{ File = $file; Name = 'defekt'; Text = '{ "a": ' }
                @{ File = $file; Name = 'mit falschem Typ'; Text = '{ "plugins": 1, "enabledPlugins": 1 }' }
            }
            @{ File = 'InstalledPath'; Name = 'leer'; Text = '' }
            @{ File = 'InstalledPath'; Name = 'ohne plugins'; Text = '{ "version": 2 }' }
            @{ File = 'LocalSettings'; Name = 'mit unklarem Wert'; Text = '{ "enabledPlugins": { "kagents@x": "ja" } }' }
        ) {
            Write-TestFile $script:SettingsPath '{"a":1}'
            $path = Get-Variable -Name $File -Scope Script -ValueOnly
            Write-TestFile $path $Text
            $out = Invoke-Script
            $script:Code | Should -Be 4
            Get-FileText | Should -BeExactly '{"a":1}'
            $out | Should -Match 'nichts geaendert'
            $out | Should -Match ([regex]::Escape($path))
            $out | Should -Match '-Force'
            Invoke-Script -With @{ Force = $true } | Out-Null
            $script:Code | Should -Be 0
            (Read-Setting).ContainsKey('hooks') | Should -BeTrue
        }

        It '-Target All und -GitHooks laufen trotzdem, der Exit-Code bleibt 3' {
            Set-PluginState -User $true
            git init -q $script:Project
            $out = Invoke-Script -With @{ Target = 'All'; GitHooks = $true }
            $script:Code | Should -Be 3
            $out | Should -Match 'VS Code Copilot Integration'
            Join-Path $script:Project '.git' 'hooks' 'commit-msg' | Should -Exist
        }

        It '-Target VSCode kennt keine Sperre' {
            Set-PluginState -User $true
            Invoke-Script -With @{ Target = 'VSCode' } | Should -Match 'VS Code Copilot Integration'
            $script:Code | Should -Be 0
        }

        It '-Uninstall wird nie gesperrt' {
            Set-PluginState -User $true
            Invoke-Script -With @{ Force = $true } | Out-Null
            Invoke-Script -With @{ Uninstall = $true } | Out-Null
            $script:Code | Should -Be 0
            (Read-Setting).ContainsKey('hooks') | Should -BeFalse
            Write-TestFile $script:InstalledPath '{ defekt'
            Invoke-Script -With @{ Uninstall = $true } | Out-Null
            $script:Code | Should -Be 0
        }
    }

    Context 'Aeltere Eintraege ersetzen' {
        It 'ersetzt alle frueheren Skripte und Formen ohne -Force, Fremdes und Reihenfolge bleiben' {
            $own = { param($n) @{ type = 'command'; command = ('pwsh -NoProfile -File "/r/kagents/1.20.0/hooks/{0}.ps1"' -f $n) } }
            $legacy = { param($n) @{ type = 'command'; shell = 'powershell'; command = ('& "/r/K.Agents/plugins/kagents/hooks/{0}.ps1"' -f $n) } }
            $f = { param($n) @{ type = 'command'; command = "foreign-$n" } }
            $sameName = @{ type = 'command'; command = 'pwsh -File "/work/other/hooks/pre_tool_use.ps1"' }
            $settings = [ordered]@{
                zeta  = 1
                hooks = [ordered]@{
                    Stop               = @(@{ hooks = @(& $f 's') })
                    PreToolUse         = @(
                        @{ matcher = 'A'; hooks = @(& $f '1') }
                        @{ matcher = 'Bash'; hooks = @((& $own 'releaseflow-guardrail')) }
                        @{ matcher = 'Bash'; note = 'n'; hooks = @((& $own 'destructive-command-guard'), (& $f '2')) }
                        @{ hooks = @((& $own 'secret-scanner'), (& $own 'crossplatform-lint-guard'), (& $own 'pre_tool_use'), (& $legacy 'pre_tool_call')) }
                        @{ matcher = 'B'; hooks = @($sameName) }
                    )
                    PostToolUse        = @(@{ matcher = ''; hooks = @(& $own 'post_tool_call') })
                    PostToolUseFailure = @(@{ matcher = ''; hooks = @(& $legacy 'on_error') })
                    Notification       = @()
                }
                alpha = @{ x = @(1) }
            }
            Write-TestFile $script:SettingsPath ($settings | ConvertTo-Json -Depth 20)
            Invoke-Script | Out-Null
            $script:Code | Should -Be 0
            $text = Get-FileText
            $node = [System.Text.Json.Nodes.JsonNode]::Parse($text)
            @($node.GetEnumerator() | ForEach-Object Key) | Should -Be @('zeta', 'hooks', 'alpha')
            @($node['hooks'].GetEnumerator() | ForEach-Object Key) | Should -Be @('Stop', 'PreToolUse', 'Notification')
            $pre = @((Read-Setting)['hooks']['PreToolUse'])
            $cmds = @($pre | ForEach-Object { $_['hooks'] } | ForEach-Object { $_['command'] })
            $cmds | Should -HaveCount 4
            @($cmds | Where-Object { $_ -match '^foreign|/other/' }) | Should -Be @('foreign-1', 'foreign-2', $sameName['command'])
            @($cmds | Where-Object { $_.Contains((Split-Path $script:HooksDir -Parent)) }) | Should -HaveCount 1
            @($pre | Where-Object { $_.ContainsKey('note') })[0]['note'] | Should -Be 'n'
            $text | Should -Not -Match 'on_error|post_tool_call|pre_tool_call|1\.20\.0'
            Invoke-Script | Out-Null
            Get-FileText | Should -BeExactly $text
            Invoke-Script -With @{ Force = $true } | Out-Null
            Get-FileText | Should -BeExactly $text
        }

        It 'fremder Hook hinter dem eigenen und Schluessel hinter hooks: zweiter Lauf schreibt nicht' {
            Invoke-Script | Out-Null
            $s = [System.Text.Json.Nodes.JsonNode]::Parse((Get-FileText))
            $s['hooks']['PreToolUse'].Add([System.Text.Json.Nodes.JsonNode]::Parse('{"matcher":"Edit","hooks":[{"type":"command","command":"foreign"}]}'))
            $s['model'] = [System.Text.Json.Nodes.JsonNode]::Parse('"x"')
            Write-TestFile $script:SettingsPath $s.ToJsonString()
            $before = Get-FileText
            $out = Invoke-Script
            $script:Code | Should -Be 0
            $out | Should -Match 'aktuell'
            Get-FileText | Should -BeExactly $before
        }

        It 'Uninstall entfernt pre_tool_use.ps1 aus bekannten Ordnern, gleichnamige fremde bleiben' {
            $cmds = 'pwsh -NoProfile -File "/c/kagents/1.22.0/hooks/pre_tool_use.ps1"', 'pwsh -NoProfile -File "/work/hooks/pre_tool_use.ps1"'
            Write-TestFile $script:SettingsPath (@{ hooks = @{ PreToolUse = @(@{ hooks = @($cmds | ForEach-Object { @{ type = 'command'; command = $_ } }) }) } } | ConvertTo-Json -Depth 10)
            Invoke-Script $script:UninstallScript | Out-Null
            $left = @((Read-Setting)['hooks']['PreToolUse'][0]['hooks'])
            $left | Should -HaveCount 1
            $left[0]['command'] | Should -Be $cmds[1]
        }
    }

    # Fix-Runde 1 (#307)
    Context 'Nur der Git-Hook: -GitHooks ohne -Target' {
        BeforeEach { git init -q $script:Project }

        It 'Plugin aktiv: <Active> -> nur commit-msg, keine Claude-Hooks, Exit-Code 0' -ForEach @(@{ Active = $true }, @{ Active = $false }) {
            if ($Active) { Set-PluginState -User $true } else { Write-TestFile $script:SettingsPath '{"a":1}' }
            $before = Get-FileText
            $out = Invoke-Script -With @{ GitHooks = $true }
            $script:Code | Should -Be 0
            Get-FileText | Should -BeExactly $before
            $out | Should -Match 'commit-msg Hook installiert'
            $out | Should -Not -Match 'nichts geaendert|Registrierte Hooks \(|Protokoll:'
            Join-Path $script:Project '.git' 'hooks' 'commit-msg' | Should -Exist
        }

        It 'mit -Target <Target> und aktivem Plugin: beides, Exit-Code 3, Ablehnung nennt nur die Claude-Code-Hooks' -ForEach @(@{ Target = 'ClaudeCode' }, @{ Target = 'All' }) {
            Set-PluginState -User $true
            $out = Invoke-Script -With @{ GitHooks = $true; Target = $Target }
            $script:Code | Should -Be 3
            $out | Should -Match 'Claude-Code-Hooks: nichts geaendert'
            Join-Path $script:Project '.git' 'hooks' 'commit-msg' | Should -Exist
        }

        It 'mit -Target ClaudeCode ohne aktives Plugin: beides, Exit-Code 0' {
            Invoke-Script -With @{ GitHooks = $true; Target = 'ClaudeCode' } | Out-Null
            $script:Code | Should -Be 0
            (Read-Setting).ContainsKey('hooks') | Should -BeTrue
            Join-Path $script:Project '.git' 'hooks' 'commit-msg' | Should -Exist
        }

        It 'mit -Uninstall ohne -Target: entfernt weiterhin die Claude-Hooks' {
            Invoke-Script | Out-Null
            Invoke-Script -With @{ GitHooks = $true; Uninstall = $true } | Out-Null
            (Read-Setting).ContainsKey('hooks') | Should -BeFalse
            Join-Path $script:Project '.git' 'hooks' 'commit-msg' | Should -Exist
        }
    }

    Context 'Alte Eintraege neben aktivem Plugin' {
        It 'Scope <Scope>: aendert nichts, nennt sie und -Uninstall' -ForEach @(@{ Scope = 'user' }, @{ Scope = 'project' }) {
            Set-PluginState -User $true
            $path = if ($Scope -eq 'user') { $script:SettingsPath } else { $script:ProjectSettings }
            $s = if ($Scope -eq 'user') { Read-Setting } else { @{} }
            $s['hooks'] = @{
                PreToolUse  = @(@{ hooks = @(@{ type = 'command'; command = 'pwsh -File "/r/kagents/hooks/secret-scanner.ps1"' }, @{ type = 'command'; command = 'foreign-x' }) })
                PostToolUse = @(@{ hooks = @(@{ type = 'command'; command = 'pwsh -File "/r/kagents/hooks/post_tool_call.ps1"' }) })
            }
            Write-TestFile $path ($s | ConvertTo-Json -Depth 10)
            $before = Get-FileText $path
            $out = Invoke-Script -With @{ Scope = $Scope }
            $script:Code | Should -Be 3
            Get-FileText $path | Should -BeExactly $before
            $out | Should -Match 'secret-scanner\.ps1'
            $out | Should -Match 'post_tool_call\.ps1'
            $out | Should -Not -Match 'foreign-x'
            $out | Should -Match 'laufen.*doppelt'
            $out | Should -Match $(if ($Scope -eq 'user') { '-Uninstall' } else { '-Uninstall -Scope project' })
        }

        It 'ohne alte Eintraege kein Hinweis auf -Uninstall' {
            Set-PluginState -User $true
            Invoke-Script | Should -Not -Match '-Uninstall'
        }
    }

    Context 'Eintraege mit zusaetzlichen Argumenten' {
        It '<Form>: zweiter Lauf aendert nichts, Uninstall entfernt sie' -ForEach @(@{ Form = 'Shell-Form' }, @{ Form = 'Exec-Form' }) {
            $node = if ($Form -eq 'Exec-Form') {
                @{ type = 'command'; command = 'pwsh'; args = @('-NoProfile', '-File', '${CLAUDE_PLUGIN_ROOT}/hooks/pre_tool_use.ps1', '-Mode', 'sehr strikt') }
            } else {
                $n = New-HookNode 'pre_tool_use.ps1'
                foreach ($f in 'command', 'windows', 'linux', 'osx') { $n[$f] += ' -Mode strict "a b"' }
                $n
            }
            $root = New-PluginCopy -Name "it's `$x" -HooksJson (@{ hooks = @{ PreToolUse = @(@{ hooks = @($node) }) } } | ConvertTo-Json -Depth 20)
            $install = Join-Path $root 'tools' 'Install-Hooks.ps1'
            Invoke-Script $install | Out-Null
            $first = Get-FileText
            $first | Should -Match 'strict|strikt'
            Invoke-Script $install | Out-Null
            Get-FileText | Should -BeExactly $first
            Invoke-Script (Join-Path $root 'tools' 'Uninstall-Hooks.ps1') | Out-Null
            (Read-Setting).ContainsKey('hooks') | Should -BeFalse
        }

        It 'mehr als unser Skript bleibt erhalten: <Cmd>' -ForEach @(
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" -Mode strict; node audit.js' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" -Mode strict && node audit.js' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" & node audit.js' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" | tee log' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" > log' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" "$(node audit.js)"' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" ' + [char]96 + 'node audit.js' + [char]96 }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1"' + "`n" + 'node audit.js' }
            @{ Cmd = 'pwsh -File "/r/kagents/hooks/pre_tool_use.ps1" -Then /work/audit.ps1' }
            @{ Cmd = 'node audit.js "/r/kagents/hooks/pre_tool_use.ps1" -Mode strict' }
            @{ Cmd = 'pwsh -File "/work/hooks/pre_tool_use.ps1" -Mode strict' }
        ) {
            Write-TestFile $script:SettingsPath (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $Cmd }) }) } } | ConvertTo-Json -Depth 10)
            $before = Get-FileText
            Invoke-Script $script:UninstallScript | Out-Null
            Get-FileText | Should -BeExactly $before
            Invoke-Script | Out-Null
            @((Read-Setting)['hooks']['PreToolUse'] | ForEach-Object { $_['hooks'] } | ForEach-Object { $_['command'] }) | Should -Contain $Cmd
        }

        It 'Eintrag, den Uninstall nicht als eigenen erkennen wuerde (<Name>): Abbruch, nichts geaendert' -ForEach @(
            @{ Name = 'verkettet';      Cmd = 'pwsh -File "${CLAUDE_PLUGIN_ROOT}/hooks/pre_tool_use.ps1" ; node audit.js' }
            @{ Name = 'anderes Skript'; Cmd = 'node "${CLAUDE_PLUGIN_ROOT}/hooks/guard.js"' }
            @{ Name = 'Datei fehlt';    Cmd = 'pwsh -File "${CLAUDE_PLUGIN_ROOT}/hooks/gibt-es-nicht.ps1"' }
        ) {
            $root = New-PluginCopy -HooksJson (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $Cmd }) }) } } | ConvertTo-Json -Depth 20)
            Write-TestFile $script:SettingsPath '{"a":1}'
            { & (Join-Path $root 'tools' 'Install-Hooks.ps1') *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*nichts geaendert*'
            Get-FileText | Should -BeExactly '{"a":1}'
        }
    }

    Context 'Eckige Klammern im Pfad' {
        It 'Plugin und Projekt in [x]-Ordnern: eintragen, pruefen, Git-Hook, entfernen' {
            $root = New-PluginCopy -Name 'repo [x]'
            $proj = Join-Path $script:TmpHome "proj [y] $(New-Guid)"
            New-Item -ItemType Directory -Path $proj | Out-Null
            git init -q $proj
            $install = Join-Path $root 'tools' 'Install-Hooks.ps1'
            Push-Location -LiteralPath $proj
            try {
                Invoke-Script $install -With @{ Scope = 'project'; Target = 'ClaudeCode'; GitHooks = $true } | Out-Null
                $script:Code | Should -Be 0
                $path = Join-Path $proj '.claude' 'settings.json'
                $cmd = (Read-Setting $path)['hooks']['PreToolUse'][0]['hooks'][0]['command']
                Test-Path -LiteralPath (Join-Path $proj '.git' 'hooks' 'commit-msg') | Should -BeTrue
                $json = @{ session_id = 't'; tool_name = 'Bash'; tool_input = @{ command = 'rm -rf ' + '/' } } | ConvertTo-Json -Compress
                ((Invoke-HookCommand -Shell (Get-HookShell) -Command $cmd -InputText $json).Out | ConvertFrom-Json).reason | Should -Match 'Destructive Command Guard'
                Invoke-Script (Join-Path $root 'tools' 'Uninstall-Hooks.ps1') -With @{ Scope = 'project' } | Out-Null
                (Read-Setting $path).ContainsKey('hooks') | Should -BeFalse
            } finally { Pop-Location }
        }
    }

    Context 'Texte' {
        It 'Meldung fuer <Name> nennt hooks.json und den ganzen Platzhalter' -ForEach @(
            @{ Name = 'defektes JSON';  Json = '{"hooks":'; Want = '*hooks.json ist kein gueltiges JSON*nichts geaendert*' }
            @{ Name = 'hooks als Text'; Json = '{"hooks":"x"}'; Want = "*hooks.json: 'hooks' muss ein Objekt sein*nichts geaendert*" }
            @{ Name = 'CLAUDE_';        Json = '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"pwsh -File \"${CLAUDE_PLUGIN_DATA}/x.ps1\""}]}]}}'; Want = '*Platzhalter ${CLAUDE_PLUGIN_DATA} laesst*nichts geaendert*' }
            @{ Name = 'user_config';    Json = '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"pwsh","args":["-File","${CLAUDE_PLUGIN_ROOT}/hooks/pre_tool_use.ps1","${user_config.mode}"]}]}]}}'; Want = '*Platzhalter ${user_config.mode} laesst*nichts geaendert*' }
        ) {
            $root = New-PluginCopy -HooksJson $Json
            $msg = ''
            try { & (Join-Path $root 'tools' 'Install-Hooks.ps1') *>&1 | Out-Null } catch { $msg = $_.Exception.Message }
            $msg | Should -BeLike ($Want -replace '([\[\]])', '`$1')
            $msg | Should -Not -Match 'Settings-Datei'
            $script:SettingsPath | Should -Not -Exist
        }

        It 'Hilfe beschreibt jeden Parameter' {
            $help = Get-FileText $script:InstallScript
            foreach ($p in (Get-Command $script:InstallScript).ScriptBlock.Ast.ParamBlock.Parameters) {
                $help | Should -Match ('(?m)^\.PARAMETER ' + $p.Name.VariablePath.UserPath + '\s*$')
            }
        }

        It 'Protokoll-Hinweis nur beim Eintragen' {
            Invoke-Script | Should -Match 'Protokoll: keines'
            Invoke-Script -With @{ Uninstall = $true } | Should -Not -Match 'Protokoll: keines'
            Invoke-Script -With @{ Target = 'VSCode' } | Should -Not -Match 'Protokoll: keines'
        }
    }
}
