#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer die gemeinsame Uninstall-Logik (#281): Install-Hooks.ps1 -Uninstall und
# Uninstall-Hooks.ps1. Alles laeuft gegen Testdateien in einem Temp-Ordner.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:InstallScript   = Join-Path $script:KAgentsPlugin 'tools' 'Install-Hooks.ps1'
    $script:UninstallScript = Join-Path $script:KAgentsPlugin 'tools' 'Uninstall-Hooks.ps1'
    $script:HooksDir        = (Resolve-Path (Join-Path $script:KAgentsPlugin 'hooks')).Path

    $script:TmpHome = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-uninstall-test-$(New-Guid)"
    New-Item -ItemType Directory -Path $script:TmpHome -Force | Out-Null
    # USERPROFILE und HOME auf Temp umleiten (Install-Hooks.ps1 nutzt unter Linux sonst das echte Home)
    $script:OriginalUserProfile = [System.Environment]::GetEnvironmentVariable('USERPROFILE')
    $script:OriginalHome        = [System.Environment]::GetEnvironmentVariable('HOME')
    [System.Environment]::SetEnvironmentVariable('USERPROFILE', $script:TmpHome)
    [System.Environment]::SetEnvironmentVariable('HOME', $script:TmpHome)
    $script:SettingsPath = Join-Path $script:TmpHome '.claude' 'settings.json'
    # Install-Hooks.ps1 liest auch Projekt-Einstellungen des aktuellen Ordners und seines Repos: nie die echten
    Push-Location $script:TmpHome

    # Laufwerks-Praefix zur Laufzeit bilden, Legacy-Eintraege nutzen Windows-Pfade
    $script:Drv = 'C' + ':'

    # Eigene Hooks (Pfad mit kagents-Segment) und fremde Hooks
    $script:OwnCmd     = 'pwsh -NoProfile -File "/repos/K.Agents/plugins/kagents/hooks/pre_tool_call.ps1"'
    $script:OwnCmdPost = 'pwsh -NoProfile -File "/repos/K.Agents/plugins/kagents/hooks/post_tool_call.ps1"'
    $script:ForeignCmd = 'pwsh -NoProfile -File "/work/my-tool/audit.ps1"'

    function Write-SettingFile {
        param([string]$Json)
        New-Item -ItemType Directory -Path (Split-Path $script:SettingsPath -Parent) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:SettingsPath, $Json, [System.Text.UTF8Encoding]::new($false))
    }
    function Read-SettingFile {
        Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json -AsHashtable -Depth 200
    }
    function Get-SettingsHash {
        (Get-FileHash -LiteralPath $script:SettingsPath -Algorithm SHA256).Hash
    }
    function Invoke-Uninstall {
        param([ValidateSet('Install', 'Uninstall')][string]$Via, [string]$Scope = 'user')
        $target = if ($Via -eq 'Install') { $script:InstallScript } else { $script:UninstallScript }
        $argList = @{ Scope = $Scope }; if ($Via -eq 'Install') { $argList['Uninstall'] = $true }
        (& $target @argList *>&1 | Out-String)
    }
}

AfterAll {
    Pop-Location
    [System.Environment]::SetEnvironmentVariable('USERPROFILE', $script:OriginalUserProfile)
    [System.Environment]::SetEnvironmentVariable('HOME', $script:OriginalHome)
    Remove-Item -LiteralPath $script:TmpHome -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Uninstall entfernt nur K.Agents-Hooks (#281)' -ForEach @(
    @{ Via = 'Install' }
    @{ Via = 'Uninstall' }
) {
    BeforeEach {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
    }

    It 'fremder Hook im selben Matcher bleibt, Matcher und weitere Eigenschaften bleiben' {
        $json = @{
            theme = 'dark'
            hooks = @{
                PreToolUse = @(
                    @{
                        matcher = 'Bash'
                        note    = 'bleibt'
                        hooks   = @(
                            @{ type = 'command'; command = $script:ForeignCmd }
                            @{ type = 'command'; command = $script:OwnCmd; windows = $script:OwnCmd; linux = $script:OwnCmd }
                        )
                    }
                )
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $s = Read-SettingFile
        $s['theme'] | Should -Be 'dark'
        $m = @($s['hooks']['PreToolUse'])
        $m | Should -HaveCount 1
        $m[0]['matcher'] | Should -Be 'Bash'
        $m[0]['note'] | Should -Be 'bleibt'
        @($m[0]['hooks']) | Should -HaveCount 1
        $m[0]['hooks'][0]['command'] | Should -Be $script:ForeignCmd
    }

    It 'eigener Matcher verschwindet, fremder Matcher in anderem Ereignis und Stop bleiben' {
        $json = @{
            hooks = @{
                PreToolUse   = @(
                    @{ matcher = ''; hooks = @(@{ type = 'command'; command = $script:OwnCmd }) }
                    @{ matcher = 'Edit'; hooks = @(@{ type = 'command'; command = $script:ForeignCmd }) }
                )
                PostToolUse  = @(@{ matcher = ''; hooks = @(@{ type = 'command'; command = $script:OwnCmdPost }) })
                SessionStart = @(@{ hooks = @(@{ type = 'command'; command = 'pwsh -File "/repos/K.Agents/plugins/kagents/hooks/session_start.ps1"' }) })
                Stop         = @(@{ hooks = @(@{ type = 'command'; command = $script:ForeignCmd }) })
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $h = (Read-SettingFile)['hooks']
        @($h['PreToolUse']) | Should -HaveCount 1
        $h['PreToolUse'][0]['matcher'] | Should -Be 'Edit'
        $h.ContainsKey('PostToolUse') | Should -BeFalse
        $h.ContainsKey('SessionStart') | Should -BeFalse
        $h['Stop'][0]['hooks'][0]['command'] | Should -Be $script:ForeignCmd
    }

    It 'nur kagents-Hooks: hooks-Block verschwindet, uebrige Schluessel bleiben' {
        $json = @{
            model = 'x'
            hooks = @{
                PreToolUse  = @(@{ matcher = ''; hooks = @(@{ type = 'command'; command = $script:OwnCmd }) })
                PostToolUse = @(@{ matcher = ''; hooks = @(@{ type = 'command'; command = $script:OwnCmdPost }) })
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $s = Read-SettingFile
        $s.ContainsKey('hooks') | Should -BeFalse
        $s['model'] | Should -Be 'x'
    }

    It 'Legacy-Eintraege (& "...", shell) von kagents werden erkannt, nicht zuordenbare bleiben und werden genannt' {
        $legacyOwn     = '& "{0}\repos\K.Agents\plugins\kagents\hooks\pre_tool_call.ps1"' -f $script:Drv
        $legacyUnknown = '& "{0}\otherstuff\pre_tool_call.ps1"' -f $script:Drv
        $json = @{
            hooks = @{
                PreToolUse = @(
                    @{ matcher = ''; hooks = @(@{ type = 'command'; shell = 'powershell'; command = $legacyOwn }) }
                    @{ matcher = ''; hooks = @(@{ type = 'command'; shell = 'powershell'; command = $legacyUnknown }) }
                )
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        $out = Invoke-Uninstall -Via $Via
        $m = @((Read-SettingFile)['hooks']['PreToolUse'])
        $m | Should -HaveCount 1
        $m[0]['hooks'][0]['command'] | Should -Be $legacyUnknown
        $out | Should -Match 'otherstuff'
    }

    It 'Hook-Ordner dieser Installation zaehlt als eigener Pfad' {
        $own = 'pwsh -NoProfile -File "' + (Join-Path $script:HooksDir 'pre_tool_call.ps1') + '"'
        $json = @{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $own }) }) } } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        (Read-SettingFile).ContainsKey('hooks') | Should -BeFalse
    }

    It 'falsche Freunde bleiben: kagents-notes-Ordner, gleicher Dateiname in fremdem Ordner' {
        $friend1 = 'pwsh -NoProfile -File "{0}\work\kagents-notes\my-hook.ps1"' -f $script:Drv
        $friend2 = 'pwsh -NoProfile -File "/opt/other-tool/hooks/post_tool_call.ps1"'
        $friend3 = 'node /home/me/.kagents-backup/hook.js'
        $json = @{
            hooks = @{
                PreToolUse = @(@{ hooks = @(
                    @{ type = 'command'; command = $friend1 }
                    @{ type = 'command'; command = $friend2 }
                    @{ type = 'command'; command = $friend3 }
                    @{ type = 'command'; command = $script:OwnCmd }
                ) })
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        $out = Invoke-Uninstall -Via $Via
        $cmds = @((Read-SettingFile)['hooks']['PreToolUse'][0]['hooks'] | ForEach-Object { $_['command'] })
        $cmds | Should -HaveCount 3
        $cmds | Should -Contain $friend1
        $cmds | Should -Contain $friend2
        $cmds | Should -Contain $friend3
        $out | Should -Match 'post_tool_call'
    }

    It 'Hooks ohne command (http, prompt, agent) bleiben; exec-Form mit args und OS-Felder werden erkannt' {
        $json = @{
            hooks = @{
                Stop = @(@{ hooks = @(
                    @{ type = 'http'; url = 'https://example.invalid/kagents' }
                    @{ type = 'prompt'; prompt = 'kagents pre_tool_call.ps1' }
                    @{ type = 'agent'; prompt = 'x' }
                    @{ type = 'command'; command = 'pwsh'; args = @('-NoProfile', '-File', '/repos/k-agents/hooks/session_start.ps1') }
                    @{ type = 'command'; command = 'pwsh'; args = @('-File', '/work/foo/session_start.ps1') }
                    @{ type = 'command'; windows = 'pwsh -File "/x/kagents/hooks/post_tool_call.ps1"' }
                    @{ type = 'command'; linux = "pwsh -File '/x/kagents/hooks/post_tool_call.ps1'" }
                ) })
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $left = @((Read-SettingFile)['hooks']['Stop'][0]['hooks'])
        $left | Should -HaveCount 4
        ($left | ForEach-Object { $_['type'] }) | Should -Be @('http', 'prompt', 'agent', 'command')
        $left[3]['args'][1] | Should -Be '/work/foo/session_start.ps1'
    }

    It 'schreibt nicht neu, wenn nichts zu entfernen ist' {
        $json = '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"pwsh -File /work/my-tool/audit.ps1"}]}]},  "z":1}'
        Write-SettingFile $json
        $hashBefore = Get-SettingsHash
        (Get-Item -LiteralPath $script:SettingsPath).LastWriteTimeUtc = [datetime]'2020-01-01'
        $out = Invoke-Uninstall -Via $Via
        Get-SettingsHash | Should -Be $hashBefore
        (Get-Item -LiteralPath $script:SettingsPath).LastWriteTimeUtc | Should -Be ([datetime]'2020-01-01')
        $out | Should -Match 'Keine K.Agents Hooks'
    }

    It 'fremder Inhalt bleibt: Reihenfolge, tiefe Verschachtelung, Einzel-Arrays, Unicode, Zahlen' {
        $deep = '1'
        for ($i = 0; $i -lt 30; $i++) { $deep = '{"d":' + $deep + '}' }
        $uni = 'Gr' + [char]0xFC + [char]0xDF + 'e ' + [char]0x65E5 + [char]0x672C + ' <&>'
        $json = '{"zeta":[1],"alpha":{"text":"' + $uni + '"},"num":1.50,"deep":' + $deep + ',' +
                '"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"pwsh -File \"/r/kagents/hooks/pre_tool_call.ps1\""},{"type":"command","command":"foreign"}]}],' +
                '"Custom":{"a":[{"b":[{"c":[2]}]}]}},"last":null}'
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $text = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding utf8
        $text | Should -Match ([regex]::Escape($uni))
        $text | Should -Match '1\.50'
        $docOptions = [System.Text.Json.JsonDocumentOptions]::new()
        $docOptions.MaxDepth = 1000
        $node = [System.Text.Json.Nodes.JsonNode]::Parse($text, $null, $docOptions)
        @($node.AsObject().GetEnumerator() | ForEach-Object { $_.Key }) | Should -Be @('zeta', 'alpha', 'num', 'deep', 'hooks', 'last')
        ($node['zeta'] -is [System.Text.Json.Nodes.JsonArray]) | Should -BeTrue
        $leaf = $node['deep']
        for ($i = 0; $i -lt 30; $i++) { $leaf = $leaf['d'] }
        [int]$leaf | Should -Be 1
        ($node['hooks']['PreToolUse'][0]['hooks'] -is [System.Text.Json.Nodes.JsonArray]) | Should -BeTrue
        $node['hooks']['PreToolUse'][0]['hooks'].Count | Should -Be 1
        [int]$node['hooks']['Custom']['a'][0]['b'][0]['c'][0] | Should -Be 2
    }

    It 'defektes JSON: klarer Fehler, Datei unveraendert' {
        Write-SettingFile '{ "hooks": { "PreToolUse": [ '
        $hashBefore = Get-SettingsHash
        $target = if ($Via -eq 'Install') { $script:InstallScript } else { $script:UninstallScript }
        $argList = @{}; if ($Via -eq 'Install') { $argList['Uninstall'] = $true }
        { & $target @argList *>&1 | Out-Null } | Should -Throw '*kein gueltiges JSON*'
        Get-SettingsHash | Should -Be $hashBefore
    }

    It 'hinterlaesst keine Temp-Dateien' {
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = $script:OwnCmd }) }) } } | ConvertTo-Json -Depth 20)
        Invoke-Uninstall -Via $Via | Out-Null
        @(Get-ChildItem -LiteralPath (Split-Path $script:SettingsPath -Parent) -Force).Name | Should -Be @('settings.json')
    }

    It 'Project-Scope arbeitet nur in .claude/settings.json des aktuellen Ordners' {
        Write-SettingFile '{"marker":"user"}'
        $userHash = Get-SettingsHash
        $proj = Join-Path $script:TmpHome "proj-$(New-Guid)"
        $projSettings = Join-Path $proj '.claude' 'settings.json'
        New-Item -ItemType Directory -Path (Split-Path $projSettings -Parent) -Force | Out-Null
        @{ hooks = @{ Stop = @(@{ hooks = @(
            @{ type = 'command'; command = $script:OwnCmd }
            @{ type = 'command'; command = $script:ForeignCmd }
        ) }) } } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $projSettings -Encoding utf8
        Push-Location $proj
        try { Invoke-Uninstall -Via $Via -Scope project | Out-Null } finally { Pop-Location }
        $p = Get-Content -LiteralPath $projSettings -Raw | ConvertFrom-Json -AsHashtable
        @($p['hooks']['Stop'][0]['hooks']) | Should -HaveCount 1
        Get-SettingsHash | Should -Be $userHash
    }
}

Describe 'Beide Skripte liefern dasselbe Ergebnis' {
    It 'identische Eingabe fuehrt zu identischer Datei' {
        $json = @{
            a     = 1
            hooks = @{
                PreToolUse = @(
                    @{ matcher = 'Bash'; hooks = @(
                        @{ type = 'command'; command = $script:OwnCmd }
                        @{ type = 'command'; command = $script:ForeignCmd }
                    ) }
                )
                Stop = @(@{ hooks = @(@{ type = 'command'; command = $script:OwnCmdPost }) })
            }
        } | ConvertTo-Json -Depth 20
        Write-SettingFile $json
        Invoke-Uninstall -Via 'Install' | Out-Null
        $viaInstall = Get-Content -LiteralPath $script:SettingsPath -Raw
        Write-SettingFile $json
        Invoke-Uninstall -Via 'Uninstall' | Out-Null
        $viaUninstall = Get-Content -LiteralPath $script:SettingsPath -Raw
        $viaUninstall | Should -Be $viaInstall
    }
}

Describe 'Uninstall-Hooks.ps1 -WhatIf' {
    It 'meldet, was entfernt wuerde, und aendert nichts' {
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = $script:OwnCmd }) }) } } | ConvertTo-Json -Depth 20)
        $hashBefore = Get-SettingsHash
        $out = & $script:UninstallScript -WhatIf *>&1 | Out-String
        $out | Should -Match '\[WhatIf\]'
        Get-SettingsHash | Should -Be $hashBefore
    }
}

Describe 'settings.json als Symlink' {
    It 'bleibt ein Symlink, das Ziel wird aktualisiert' {
        $dir = Join-Path $script:TmpHome '.claude'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $real = Join-Path $script:TmpHome "real-$(New-Guid).json"
        [System.IO.File]::WriteAllText($real, (@{ hooks = @{ Stop = @(@{ hooks = @(
            @{ type = 'command'; command = $script:OwnCmd }
            @{ type = 'command'; command = $script:ForeignCmd }) }) } } | ConvertTo-Json -Depth 20))
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
        try {
            New-Item -ItemType SymbolicLink -Path $script:SettingsPath -Target $real -ErrorAction Stop | Out-Null
        } catch {
            Set-ItResult -Skipped -Because 'Symlink kann hier nicht angelegt werden'
            return
        }
        & $script:UninstallScript *>&1 | Out-Null
        (Get-Item -LiteralPath $script:SettingsPath).LinkTarget | Should -Not -BeNullOrEmpty
        ((Get-Content -LiteralPath $real -Raw | ConvertFrom-Json -AsHashtable)['hooks']['Stop'][0]['hooks']).Count | Should -Be 1
        Remove-Item -LiteralPath $script:SettingsPath -Force
    }
}

Describe 'Install-Hooks.ps1: Fremdes mit kagents im Text blockiert die Installation nicht' {
    It 'installiert trotz fremdem Hook im Ordner kagents-notes' {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
        $friend = 'pwsh -NoProfile -File "{0}\work\kagents-notes\my-hook.ps1"' -f $script:Drv
        Write-SettingFile (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $friend }) }) } } | ConvertTo-Json -Depth 20)
        $out = & $script:InstallScript *>&1 | Out-String
        $out | Should -Not -Match 'bereits vorhanden'
        (Read-SettingFile)['hooks']['PreToolUse'].Count | Should -BeGreaterThan 1
    }
}

# =============================================================================
# Fix-Runde 1 (#281): Layouts, Verkettungen, Fehlerfaelle, Install -Force
Describe 'Zuordnung eigener Hooks: Ablageorte und Befehlsform' -ForEach @(
    @{ Via = 'Install' }
    @{ Via = 'Uninstall' }
) {
    BeforeEach {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
    }

    It 'v1.11.3-Eintraege (Pre, Post, PostToolUseFailure, shell powershell) werden vollstaendig entfernt' {
        $mk = { param($n) @{ matcher = ''; hooks = @(@{ type = 'command'; shell = 'powershell'; command = ('& "{0}\Users\x\repos\K.Agents\plugins\kagents\hooks\{1}.ps1"' -f $script:Drv, $n) }) } }
        Write-SettingFile (@{ hooks = @{
            PreToolUse         = @(& $mk 'pre_tool_call')
            PostToolUse        = @(& $mk 'post_tool_call')
            PostToolUseFailure = @(& $mk 'on_error')
        } } | ConvertTo-Json -Depth 20)
        Invoke-Uninstall -Via $Via | Out-Null
        (Read-SettingFile).ContainsKey('hooks') | Should -BeFalse
    }

    It 'bekannte Layouts werden erkannt: kagents/Version/hooks und k_agents/hooks' {
        $a = 'pwsh -NoProfile -File "/home/u/.claude/plugins/cache/kagents/1.2.3/hooks/pre_tool_call.ps1"'
        $b = "pwsh -NoProfile -File '/opt/k_agents/hooks/post_tool_call.ps1'"
        $keep = 'pwsh -File /work/x/audit.ps1'
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @(
            @{ type = 'command'; command = $a }, @{ type = 'command'; command = $b }, @{ type = 'command'; command = $keep }) }) } } | ConvertTo-Json -Depth 20)
        Invoke-Uninstall -Via $Via | Out-Null
        $left = @((Read-SettingFile)['hooks']['Stop'][0]['hooks'])
        $left | Should -HaveCount 1
        $left[0]['command'] | Should -Be $keep
    }

    It 'zu lose Pfade bleiben und werden genannt: K.Agents/.claude/hooks, K.Agents/my-own' {
        $f1 = 'pwsh -File "{0}\repos\K.Agents\.claude\hooks\session_start.ps1"' -f $script:Drv
        $f2 = 'pwsh -File "{0}\repos\K.Agents\my-own\pre_tool_call.ps1"' -f $script:Drv
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = $f1 }, @{ type = 'command'; command = $f2 }) }) } } | ConvertTo-Json -Depth 20)
        $hashBefore = Get-SettingsHash
        $out = Invoke-Uninstall -Via $Via
        Get-SettingsHash | Should -Be $hashBefore
        $out | Should -Match 'session_start'
        $out | Should -Match 'my-own'
    }

    It 'weiteres Skript oder verkettete Befehle neben unserem Skript: behalten und nennen' {
        $w1 = 'pwsh -File wrap.ps1 -Inner "/r/kagents/hooks/pre_tool_call.ps1"'
        $w2 = 'node audit.js && pwsh -File /r/kagents/hooks/pre_tool_call.ps1'
        $w3 = 'pwsh -Command "& /r/kagents/hooks/pre_tool_call.ps1; exit 0"'
        $w4 = 'bash -c "pwsh -File /r/kagents/hooks/pre_tool_call.ps1"'
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @($w1, $w2, $w3, $w4 | ForEach-Object { @{ type = 'command'; command = $_ } }) }) } } | ConvertTo-Json -Depth 20)
        $hashBefore = Get-SettingsHash
        $out = Invoke-Uninstall -Via $Via
        Get-SettingsHash | Should -Be $hashBefore
        foreach ($w in @($w1, $w2, $w3, $w4)) { $out | Should -Match ([regex]::Escape($w)) }
    }

    It 'Formen, die nur unser Skript starten, werden entfernt (-File:"...", -Command "& ''...''")' {
        $c1 = 'pwsh -NoProfile -File:"/r/kagents/hooks/pre_tool_call.ps1"'
        $c2 = 'pwsh -NoProfile -Command "& ''/r/kagents/hooks/post_tool_call.ps1''"'
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @($c1, $c2 | ForEach-Object { @{ type = 'command'; command = $_ } }) }) } } | ConvertTo-Json -Depth 20)
        Invoke-Uninstall -Via $Via | Out-Null
        (Read-SettingFile).ContainsKey('hooks') | Should -BeFalse
    }

    It 'Exec-Form: weiteres Skript in args macht den Eintrag unsicher' {
        $h = @{ type = 'command'; command = 'pwsh'; args = @('-File', 'wrap.ps1', '/r/kagents/hooks/pre_tool_call.ps1') }
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @($h) }) } } | ConvertTo-Json -Depth 20)
        $hashBefore = Get-SettingsHash
        Invoke-Uninstall -Via $Via | Should -Match 'wrap.ps1'
        Get-SettingsHash | Should -Be $hashBefore
    }

    It 'behaelt CRLF der bestehenden Datei' {
        $json = (@{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = $script:OwnCmd }, @{ type = 'command'; command = $script:ForeignCmd }) }) } } | ConvertTo-Json -Depth 20) -replace "`r?`n", "`r`n"
        Write-SettingFile $json
        Invoke-Uninstall -Via $Via | Out-Null
        $raw = [System.IO.File]::ReadAllText($script:SettingsPath)
        $raw | Should -Match "`r`n"
        $raw | Should -Not -Match "(?<!`r)`n"
    }

    It '<Name>: klare Meldung, Datei unveraendert' -ForEach @(
        @{ Name = 'Kommentar';           Json = ("{" + [char]10 + " // c" + [char]10 + " 'x': 1 }" -replace "'", [char]34) }
        @{ Name = 'nachgestelltes Komma'; Json = '{ "hooks": {}, }' }
        @{ Name = 'doppelter Schluessel'; Json = '{ "a": 1, "a": 2 }' }
        @{ Name = 'hooks null';           Json = '{ "hooks": null }' }
        @{ Name = 'hooks Array';          Json = '{ "hooks": [] }' }
        @{ Name = 'hooks String';         Json = '{ "hooks": "x" }' }
    ) {
        Write-SettingFile $Json
        $hashBefore = Get-SettingsHash
        $target = if ($Via -eq 'Install') { $script:InstallScript } else { $script:UninstallScript }
        $argList = @{}; if ($Via -eq 'Install') { $argList['Uninstall'] = $true }
        { & $target @argList *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*nichts geaendert*'
        Get-SettingsHash | Should -Be $hashBefore
    }
}

Describe 'Install-Hooks.ps1 (ohne -Uninstall) bei unbrauchbarer settings.json' {
    It '<Name>: Abbruch, Datei und Kommentare bleiben' -ForEach @(
        @{ Name = 'Kommentar';   Json = ("{" + [char]10 + " // c" + [char]10 + " 'x': 1 }" -replace "'", [char]34) }
        @{ Name = 'hooks String'; Json = '{ "hooks": "x" }' }
        @{ Name = 'hooks null';   Json = '{ "hooks": null }' }
    ) {
        Write-SettingFile $Json
        $hashBefore = Get-SettingsHash
        { & $script:InstallScript *>&1 | Out-Null } | Should -Throw -ExpectedMessage '*nichts geaendert*'
        Get-SettingsHash | Should -Be $hashBefore
    }
}

Describe 'Install-Hooks.ps1 -Force und Hinweise' {
    BeforeEach {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
    }

    It '-Force ersetzt eigene Eintraege statt sie zu verdoppeln, fremde bleiben' {
        & $script:InstallScript *>&1 | Out-Null
        $s = Read-SettingFile
        $s['hooks']['PreToolUse'] += @{ matcher = 'Edit'; hooks = @(@{ type = 'command'; command = $script:ForeignCmd }) }
        $s | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $script:SettingsPath -Encoding utf8
        $count = { param($h) @($h['hooks'].Values | ForEach-Object { $_ } | ForEach-Object { $_['hooks'] } | Where-Object { $_['command'] -match 'pre_tool_use' }).Count }
        $before = & $count (Read-SettingFile)
        $before | Should -BeGreaterThan 0
        & $script:InstallScript -Force *>&1 | Out-Null
        & $script:InstallScript -Force *>&1 | Out-Null
        $after = Read-SettingFile
        (& $count $after) | Should -Be $before
        @($after['hooks']['PreToolUse'] | Where-Object { $_['matcher'] -eq 'Edit' }) | Should -HaveCount 1
    }

    It 'Install nennt nicht zuordenbare Eintraege wie Uninstall' {
        $f = 'pwsh -File "/r/K.Agents/my-own/pre_tool_call.ps1"'
        Write-SettingFile (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $f }) }) } } | ConvertTo-Json -Depth 20)
        $out = & $script:InstallScript *>&1 | Out-String
        $out | Should -Match 'Nicht eindeutig'
        $out | Should -Match 'my-own'
        @((Read-SettingFile)['hooks']['PreToolUse'] | Where-Object { $_['hooks'][0]['command'] -eq $f }) | Should -HaveCount 1
    }

    It 'Hooks-Ordner der Installation in neutralem Ordner (Kopie) wird erkannt' {
        $neutral = Join-Path $script:TmpHome "neutral-$(New-Guid)"
        $tools = Join-Path $neutral 'tools'; $hooks = Join-Path $neutral 'hooks'
        New-Item -ItemType Directory -Path $tools, $hooks -Force | Out-Null
        Copy-Item (Join-Path $script:KAgentsPlugin 'tools' '*.ps1') $tools
        Copy-Item (Join-Path $script:HooksDir '*.ps1') $hooks
        Copy-Item (Join-Path $script:HooksDir 'hooks.json') $hooks
        & (Join-Path $tools 'Install-Hooks.ps1') *>&1 | Out-Null
        (Read-SettingFile)['hooks'].Count | Should -BeGreaterThan 0
        # Aus dem Original-Repo: Pfad ist unbekannt, nichts wird entfernt
        $hashBefore = Get-SettingsHash
        & $script:UninstallScript *>&1 | Out-Null
        Get-SettingsHash | Should -Be $hashBefore
        # Aus der Kopie: eigener Ordner, alles entfernt
        & (Join-Path $tools 'Uninstall-Hooks.ps1') *>&1 | Out-Null
        (Read-SettingFile).ContainsKey('hooks') | Should -BeFalse
    }
}

# =============================================================================
# Fix-Runde 2 (#281)
Describe 'Versions-Ordner: nur versionsartige oder Hash-Segmente' -ForEach @(
    @{ Via = 'Install' }
    @{ Via = 'Uninstall' }
) {
    BeforeEach {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
    }

    It 'beliebige Ordner zwischen kagents und hooks bleiben und werden genannt' {
        $f1 = 'pwsh -File "{0}\repos\kagents\.claude\hooks\session_start.ps1"' -f $script:Drv
        $f2 = 'pwsh -File "/home/kagents/.claude/hooks/pre_tool_call.ps1"'
        $f3 = 'pwsh -File "/r/k-agents/my-own/hooks/pre_tool_call.ps1"'
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = @($f1, $f2, $f3 | ForEach-Object { @{ type = 'command'; command = $_ } }) }) } } | ConvertTo-Json -Depth 20)
        $hashBefore = Get-SettingsHash
        $out = Invoke-Uninstall -Via $Via
        Get-SettingsHash | Should -Be $hashBefore
        foreach ($m in 'session_start', 'home/kagents', 'my-own') { $out | Should -Match ([regex]::Escape($m)) }
    }

    It 'Version und Commit-Hash als Ordner werden erkannt' {
        $paths = @(
            '/home/u/.claude/plugins/cache/kagents/kagents/v1.14.0/hooks/pre_tool_call.ps1',
            '/home/u/.claude/plugins/cache/kagents/kagents/1.22.0/hooks/post_tool_call.ps1',
            '/home/u/.claude/plugins/cache/kagents/kagents/1.22.0-beta.2/hooks/session_start.ps1',
            '/home/u/.claude/plugins/cache/kagents/kagents/91ad2cc9f0e1/hooks/secret-scanner.ps1'
        )
        $keep = 'pwsh -File /work/x/audit.ps1'
        $hooks = @($paths | ForEach-Object { @{ type = 'command'; command = ('pwsh -NoProfile -File "{0}"' -f $_) } }) + @(@{ type = 'command'; command = $keep })
        Write-SettingFile (@{ hooks = @{ Stop = @(@{ hooks = $hooks }) } } | ConvertTo-Json -Depth 20)
        Invoke-Uninstall -Via $Via | Out-Null
        $left = @((Read-SettingFile)['hooks']['Stop'][0]['hooks'])
        $left | Should -HaveCount 1
        $left[0]['command'] | Should -Be $keep
    }
}

Describe 'Install nach Legacy-Migration verdoppelt nichts' {
    It 'alter on_error-Eintrag neben aktuellen Eintraegen: danach gleiche Anzahl wie frisch' {
        if (Test-Path -LiteralPath $script:SettingsPath) { Remove-Item -LiteralPath $script:SettingsPath -Force }
        & $script:InstallScript *>&1 | Out-Null
        $countOwn = { param($s) @($s['hooks'].Values | ForEach-Object { $_ } | ForEach-Object { $_['hooks'] }).Count }
        $fresh = & $countOwn (Read-SettingFile)
        $s = Read-SettingFile
        $s['hooks']['PostToolUseFailure'] = @(@{ matcher = ''; hooks = @(@{ type = 'command'; shell = 'powershell'; command = ('& "{0}\r\K.Agents\plugins\kagents\hooks\on_error.ps1"' -f $script:Drv) }) })
        $s | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $script:SettingsPath -Encoding utf8
        & $script:InstallScript *>&1 | Out-Null
        $after = Read-SettingFile
        (& $countOwn $after) | Should -Be $fresh
        $after['hooks'].ContainsKey('PostToolUseFailure') | Should -BeFalse
    }
}

Describe 'Leere settings.json' -ForEach @(
    @{ Content = '' }
    @{ Content = "  `n " }
) {
    It 'Install behandelt sie wie {}' {
        Write-SettingFile $Content
        & $script:InstallScript *>&1 | Out-Null
        (Read-SettingFile)['hooks'].ContainsKey('PreToolUse') | Should -BeTrue
    }
    It 'Uninstall: nichts zu entfernen, Datei unveraendert' -ForEach @(@{ Via = 'Install' }, @{ Via = 'Uninstall' }) {
        Write-SettingFile $Content
        $hashBefore = Get-SettingsHash
        Invoke-Uninstall -Via $Via | Should -Match 'Keine Hooks'
        Get-SettingsHash | Should -Be $hashBefore
    }
}
