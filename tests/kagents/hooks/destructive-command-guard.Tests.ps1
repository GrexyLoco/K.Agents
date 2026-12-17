#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Faelle zu #305 stehen in destructive-command-guard.cases.txt, weil Laufwerkspfade in Skripten den Lint-Waechter ausloesen.
BeforeDiscovery {
    $cases = [System.Collections.Generic.List[hashtable]]::new()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'destructive-command-guard.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -match '^\[(?:(?:ps|both)-)?(?:block|allow)\]$') { $section = $line.Trim('[', ']'); continue }
        foreach ($tool in 'Bash', 'PowerShell') {
            if ($section -notlike 'both-*' -and ($tool -eq 'PowerShell') -ne ($section -like 'ps-*')) { continue }
            $cases.Add(@{ Id = $cases.Count; Cmd = $line.Replace('<NL>', "`n"); Tool = $tool; Block = $section -like '*block' })
        }
    }
    $script:Cases = $cases
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $env:CLAUDE_PLUGIN_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-test-$(New-Guid)"
    $env:CLAUDE_PLUGIN_DATA = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-data-$(New-Guid)"
    $script:GuardPath = Join-Path $script:KAgentsPlugin 'hooks' 'destructive-command-guard.ps1'
    Remove-Item Env:KAGENTS_DESTRUCTIVE_BYPASS -ErrorAction SilentlyContinue

    function script:Invoke-Guard([string]$Command, [string]$ToolName = 'Bash') {
        @{
            tool_name  = $ToolName
            session_id = 'test'
            tool_input = @{ command = $Command }
        } | ConvertTo-Json -Compress -Depth 10 |
            pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null
    }
}

AfterAll {
    Remove-Item $env:CLAUDE_PLUGIN_ROOT, $env:CLAUDE_PLUGIN_DATA -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
}

Describe 'destructive-command-guard' {
    Context 'Destruktive Kommandos blockiert' {
        It 'blockiert rm -rf /' {
            $result = Invoke-Guard 'rm -rf /' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'rm -rf /'
        }
        It 'blockiert git reset --hard' {
            $result = Invoke-Guard 'git reset --hard' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'git reset --hard'
        }
        It 'blockiert DROP TABLE' {
            $result = Invoke-Guard 'DROP TABLE users' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'DROP TABLE'
        }
    }
    Context 'Sichere Kommandos durchgelassen' {
        It 'laesst git clean -fd durch' {
            Invoke-Guard 'git clean -fd' | Should -BeNullOrEmpty
        }
        It 'laesst ls -la durch' {
            Invoke-Guard 'ls -la' | Should -BeNullOrEmpty
        }
        It 'laesst rm -rf node_modules durch (Allowlist)' {
            Invoke-Guard 'rm -rf node_modules' | Should -BeNullOrEmpty
        }
        It 'laesst git push --force-with-lease durch (Allowlist)' {
            Invoke-Guard 'git push --force-with-lease' | Should -BeNullOrEmpty
        }
    }
    Context 'Nicht-Bash Tools werden ignoriert' {
        It 'laesst rm -rf / durch wenn Tool nicht Bash ist' {
            @{
                tool_name  = 'Write'
                session_id = 'test'
                tool_input = @{ command = 'rm -rf /' }
            } | ConvertTo-Json -Compress -Depth 10 |
                pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null |
                Should -BeNullOrEmpty
        }
    }
    Context 'PowerShell-Werkzeug (#279)' {
        It 'blockiert git reset --hard wie im Bash-Werkzeug' {
            $result = Invoke-Guard 'git reset --hard' 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'git reset --hard'
        }
        It 'blockiert rm -rf / ueber das bestehende Muster' {
            $result = Invoke-Guard 'rm -rf /' 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
        }
        It 'blockiert Remove-Item -Recurse -Force auf ein Laufwerk' {
            $result = Invoke-Guard 'Remove-Item -Recurse -Force C:\' 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'Remove-Item'
        }
        It 'laesst Remove-Item auf einen Unterordner durch' {
            Invoke-Guard 'Remove-Item -Recurse -Force C:\Temp\x' 'PowerShell' | Should -BeNullOrEmpty
        }
        It 'laesst Remove-Item -Recurse -Force -WhatIf auf die Wurzel durch' {
            Invoke-Guard 'Remove-Item -Recurse -Force -WhatIf C:\' 'PowerShell' | Should -BeNullOrEmpty
        }
        It 'laesst git status durch' {
            Invoke-Guard 'git status' 'PowerShell' | Should -BeNullOrEmpty
        }
        It 'vergleicht den Werkzeugnamen ohne Beachtung der Schreibweise' {
            (Invoke-Guard 'git reset --hard' 'powershell' | ConvertFrom-Json).decision | Should -Be 'block'
            (Invoke-Guard 'git reset --hard' 'bash' | ConvertFrom-Json).decision | Should -Be 'block'
            (Invoke-Guard 'Remove-Item -Recurse -Force C:\' 'POWERSHELL' | ConvertFrom-Json).decision | Should -Be 'block'
        }
        It 'prueft Remove-Item im Bash-Werkzeug nicht (nur Bash-Muster dort)' {
            Invoke-Guard 'Remove-Item -Recurse -Force C:\' 'Bash' | Should -BeNullOrEmpty
        }
        It 'blockiert den Reset auch hinter 20000 geschachtelten Klammern (Parser-Grenze)' {
            $deep = '(' * 20000
            $result = Invoke-Guard ('git reset --hard ; ' + $deep) 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason | Should -Match 'git reset --hard'
        }
        It 'blockiert Remove-Item auf die Wurzel hinter 20000 geschachtelten Klammern' {
            $deep = '(' * 20000
            $result = Invoke-Guard ('Remove-Item -Recurse -Force ' + 'C:' + [char]92 + ' ; ' + $deep) 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason | Should -Match 'Remove-Item'
        }
        It 'notiert den Block mit Werkzeugname PowerShell, ohne Befehlstext' {
            $r = Invoke-Guard 'git reset --hard' 'PowerShell'
            $r | Should -Not -BeNullOrEmpty
            $log = @(Get-ChildItem (Join-Path $env:CLAUDE_PLUGIN_DATA 'logs') -Filter '*.jsonl' |
                Get-Content -Raw)
            ($log -join '') | Should -Match '"tool_name":"PowerShell"'
            ($log -join '') | Should -Not -Match '"command"'
        }
    }
    Context 'Pruefung je Segment (#277)' {
        It 'laesst Aufraeumen unter einem Git-Bash-Pfad durch' {
            Invoke-Guard 'rm -rf /c/Temp/arbeitsordner' | Should -BeNullOrEmpty
        }
        It 'laesst grep nach dem Muster durch' {
            Invoke-Guard 'grep -rn "rm -rf /" logs' | Should -BeNullOrEmpty
        }
        It 'blockiert <Cmd>' -TestCases @(
            @{ Cmd = 'rm -rf /*'; Name = 'rm -rf /' }
            @{ Cmd = 'rm -rf /c/*'; Name = 'rm -rf /' }
            @{ Cmd = 'rm -rf node_modules && rm -rf /'; Name = 'rm -rf /' }
            @{ Cmd = 'git push --force-with-lease && git reset --hard'; Name = 'git reset --hard' }
            @{ Cmd = 'echo "git reset --hard'; Name = 'git reset --hard' }
        ) {
            $result = Invoke-Guard $Cmd | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason | Should -Match ([regex]::Escape("'$Name'"))
        }
        It 'laesst im PowerShell-Werkzeug die Bash-Muster weiter gelten' {
            (Invoke-Guard 'rm -rf node_modules; git push --force' 'PowerShell' | ConvertFrom-Json).decision | Should -Be 'block'
        }
        It 'prueft wie bisher, wenn die Zerlegung nicht geladen werden kann' {
            $copy = Join-Path $env:CLAUDE_PLUGIN_ROOT 'ohne-zerlegung'
            $null = New-Item -ItemType Directory -Path $copy -Force
            foreach ($f in 'destructive-command-guard.ps1', 'HookHelpers.ps1') {
                Copy-Item -LiteralPath (Join-Path $script:KAgentsPlugin 'hooks' $f) -Destination $copy
            }
            $prev = $script:GuardPath
            $script:GuardPath = Join-Path $copy 'destructive-command-guard.ps1'
            try {
                (Invoke-Guard 'rm -rf /c/Temp/x' | ConvertFrom-Json).decision | Should -Be 'block'
                Invoke-Guard 'ls' | Should -BeNullOrEmpty
            } finally { $script:GuardPath = $prev }
        }
    }
    Context 'Fehler in der Pruefung (#305)' {
        It 'blockiert, wenn die Pruefung selbst scheitert' {
            $copy = Join-Path $env:CLAUDE_PLUGIN_ROOT 'defekt'
            $null = New-Item -ItemType Directory -Path $copy -Force
            Copy-Item -LiteralPath $script:GuardPath -Destination $copy
            $helpers = Get-Content -LiteralPath (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1') -Raw
            Set-Content -LiteralPath (Join-Path $copy 'HookHelpers.ps1') -Value ($helpers + "`nfunction Test-DestructiveHint { throw 'Testfehler' }")
            $prev = $script:GuardPath
            $script:GuardPath = Join-Path $copy 'destructive-command-guard.ps1'
            try { (Invoke-Guard 'git push origin main --force' | ConvertFrom-Json).decision | Should -Be 'block' } finally { $script:GuardPath = $prev }
        }
    }
    Context 'Pruefung nicht verfuegbar (#305)' {
        # Je Zustand eine Kopie der Hooks: eine Datei fehlt oder ist defekt
        It '<File> <State>: blockiert riskante Woerter mit Grund, laesst harmlose Befehle durch' -TestCases @(
            foreach ($file in 'HookHelpers.ps1', 'BashCommand.ps1', 'ExecutedCommand.ps1', 'DestructiveCommand.ps1') {
                foreach ($state in 'fehlt', 'ist defekt') { @{ File = $file; State = $state } }
            }
        ) {
            $copy = Join-Path $env:CLAUDE_PLUGIN_ROOT "ohne-$(New-Guid)"
            $null = New-Item -ItemType Directory -Path $copy -Force
            Copy-Item (Join-Path $script:KAgentsPlugin 'hooks' '*.ps1') $copy
            $broken = Join-Path $copy $File
            if ($State -eq 'fehlt') { Remove-Item -LiteralPath $broken } else { Set-Content -LiteralPath $broken -Value 'function defekt {' }
            $guard = Join-Path $copy 'destructive-command-guard.ps1'
            $calls = @(
                @{ Tool = 'Bash'; Cmd = 'git push origin main --force'; Block = $true }
                @{ Tool = 'Bash'; Cmd = 'git -C x reset --hard'; Block = $true }
                @{ Tool = 'Bash'; Cmd = 'find / -delete'; Block = $true }
                @{ Tool = 'PowerShell'; Cmd = 'Format-Volume -DriveLetter D'; Block = $true }
                @{ Tool = 'Bash'; Cmd = 'ls -la'; Block = $false }
                @{ Tool = 'PowerShell'; Cmd = 'git status'; Block = $false }
                @{ Tool = 'Write'; Cmd = 'git push origin main --force'; Block = $false }
            )
            # Parallel, sonst dauern die pwsh-Starts zu lange
            $results = $calls | ForEach-Object -ThrottleLimit 7 -Parallel {
                $out = @{ tool_name = $_.Tool; session_id = 'test'; tool_input = @{ command = $_.Cmd } } | ConvertTo-Json -Compress |
                    pwsh -NoProfile -NonInteractive -File $using:guard 2>$null
                [pscustomobject]@{ Cmd = "$($_.Tool): $($_.Cmd)"; Block = $_.Block; Exit = $LASTEXITCODE; Out = @($out) -join '' }
            }
            @($results).Count | Should -Be $calls.Count
            foreach ($result in $results) {
                $result.Exit | Should -Be 0 -Because $result.Cmd
                if (-not $result.Block) { $result.Out | Should -BeNullOrEmpty -Because $result.Cmd; continue }
                $answer = $result.Out | ConvertFrom-Json
                $answer.decision | Should -Be 'block' -Because $result.Cmd
                $answer.reason | Should -Match 'nicht verfuegbar' -Because $result.Cmd
                $answer.reason | Should -Match ([regex]::Escape($File)) -Because $result.Cmd
            }
        }
        It 'beachtet Break-Glass auch ohne HookHelpers.ps1' {
            $copy = Join-Path $env:CLAUDE_PLUGIN_ROOT 'ohne-helfer'
            $null = New-Item -ItemType Directory -Path $copy -Force
            Copy-Item -LiteralPath $script:GuardPath -Destination $copy
            $prev = $script:GuardPath
            $script:GuardPath = Join-Path $copy 'destructive-command-guard.ps1'
            $env:KAGENTS_DESTRUCTIVE_BYPASS = '1'
            try { Invoke-Guard 'git push origin main --force' | Should -BeNullOrEmpty } finally {
                Remove-Item Env:KAGENTS_DESTRUCTIVE_BYPASS -ErrorAction SilentlyContinue
                $script:GuardPath = $prev
            }
        }
    }
    Context 'Break-Glass' {
        It 'laesst rm -rf / durch wenn KAGENTS_DESTRUCTIVE_BYPASS=1' {
            $env:KAGENTS_DESTRUCTIVE_BYPASS = '1'
            try {
                Invoke-Guard 'rm -rf /' | Should -BeNullOrEmpty
            } finally {
                Remove-Item Env:KAGENTS_DESTRUCTIVE_BYPASS -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'destructive-command-guard: Faelle aus der Datei (#305)' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'Growth.ps1')
        . (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1')
    }
    It '<Tool>, blockiert=<Block>: <Cmd>' -ForEach $script:Cases {
        # Dieselbe Entscheidung wie im Hook, samt Vorpruefung, aber ohne einen pwsh-Start je Fall
        $name = Get-DestructivePattern -Command $Cmd -PowerShell:($Tool -eq 'PowerShell')
        if ($Block) { $name | Should -Not -BeNullOrEmpty } else { $name | Should -BeNullOrEmpty }
    }
    It 'nennt den Musternamen <Name>' -TestCases @(
        @{ Cmd = 'git push origin +main'; Name = 'git push --force' }
        @{ Cmd = 'git -C x reset --hard'; Name = 'git reset --hard' }
        @{ Cmd = 'chmod -R 777 /'; Name = 'chmod 777' }
        @{ Cmd = 'find / -delete'; Name = 'find -delete (Wurzelpfad)' }
        @{ Cmd = 'git clean -fdx /'; Name = 'git clean -f (Wurzelpfad)' }
    ) {
        Get-DestructivePattern -Command $Cmd | Should -Be $Name
    }
    It 'bleibt mit festen Werten linear: <Name> (#315)' -TestCases @(
        @{ Name = 'eigene Variablen'; Head = ''; Unit = { "`$p$_ = './x$_'; Remove-Item `$p$_ -Recurse -Force; " }; Tail = ''; Count = 60 }
        @{ Name = 'dieselbe Variable'; Head = ''; Unit = { "`$p = './x$_'; Remove-Item `$p -Recurse -Force; " }; Tail = ''; Count = 60 }
        @{ Name = 'bedingte Zuweisungen'; Head = ''; Unit = { "if (`$x) { `$p = './x$_' }; Remove-Item `$p -Recurse -Force; " }; Tail = ''; Count = 30 }
        @{ Name = 'lange Liste'; Head = "foreach (`$d in './x'"; Unit = { ",'./x$_'" }; Tail = ') { Remove-Item $d -Recurse -Force }'; Count = 300 }
        @{ Name = 'angehaengte Eintraege'; Head = "`$a = @('push', 'origin'); "; Unit = { "`$a += 'x$_'; " }; Tail = 'git @a'; Count = 60 }
        @{ Name = 'angehaengter Text'; Head = "`$a = 'x'; "; Unit = { "`$a += 'y'; " }; Tail = 'Remove-Item $a -Recurse -Force'; Count = 60 }
        @{ Name = 'Summe fester Texte'; Head = "`$p = 'a'"; Unit = { " + 'b$_'" }; Tail = '; Remove-Item $p -Recurse -Force'; Count = 60 }
        @{ Name = 'Summe mit Variablen'; Head = "`$p = 'a'"; Unit = { " + 'b' + `$v" }; Tail = '; Remove-Item $p -Recurse -Force'; Count = 60 }
        @{ Name = 'Summe im Ziel'; Head = "Remove-Item ('a'"; Unit = { " + `$v + 'b'" }; Tail = ') -Recurse -Force; $x = 1'; Count = 60 }
        @{ Name = 'Commit-Nachricht als Summe'; Head = "`$m = 'fix: x'"; Unit = { " + `"``n`" + '- zeile $_'" }; Tail = '; git commit -m $m; Remove-Item ./bin -Recurse -Force'; Count = 60 }
    ) {
        $measure = {
            param([int]$Size)
            $command = $Head + (-join (1..$Size | ForEach-Object $Unit)) + $Tail + "`n# $(New-Guid)"
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            Get-DestructivePattern -Command $command -PowerShell | Should -BeNullOrEmpty
            $watch.Elapsed.TotalMilliseconds
        }
        Measure-Growth -Run $measure -Count $Count | Should -BeLessThan 8
    }
    It 'wendet an der Grenze der Aufloesung alle bisherigen Regeln an und nennt den Grund (#315)' {
        $loops = '$l = 1,2,3,4,5,6,7,8,9,0; foreach ($a in $l) { foreach ($b in $l) { foreach ($c in $l) { foreach ($d in $l) { Remove-Item "C:\Temp\$a$b$c$d" -Recurse -Force } } } }'
        Get-DestructivePattern -Command $loops -PowerShell | Should -Match 'Grenze'
        Get-DestructivePattern -Command "$loops; git reset --hard" -PowerShell | Should -Be 'git reset --hard'
    }
    It 'laesst uebliche Schleifen ueber feste Werte frei: <Name> (#315)' -TestCases @(
        @{ Name = '12 x 31'; First = 12; Second = 31 }
        @{ Name = '50 x 50'; First = 50; Second = 50 }
    ) {
        $list = { param($Prefix, $Count) (1..$Count | ForEach-Object { "'$Prefix$_'" }) -join ',' }
        $command = "foreach (`$a in $(& $list 'a' $First)) { foreach (`$b in $(& $list 'b' $Second)) { Remove-Item `"./logs/`$a/`$b`" -Recurse -Force } }"
        Get-DestructivePattern -Command $command -PowerShell | Should -BeNullOrEmpty
    }
    It 'laesst 200 eigene Schleifen frei (#315)' {
        $command = -join (1..200 | ForEach-Object { "foreach (`$d in 'bin','obj') { Remove-Item `"./p$_/`$d`" -Recurse -Force }; " })
        Get-DestructivePattern -Command $command -PowerShell | Should -BeNullOrEmpty
    }
    It 'zaehlt auch den erzeugten Text zum Aufwand (#315)' {
        $values = (1..8 | ForEach-Object { "'./verzeichnis/unterordner/$_'" }) -join ','
        $pairs = -join (1..300 | ForEach-Object { "git clean -n -fdx `"`$d/a$_`"; Remove-Item `"`$d/b$_`" -Recurse -Force; " })
        Get-DestructivePattern -Command "foreach (`$d in $values) { $pairs }" -PowerShell | Should -Match 'Grenze'
    }
    It 'blockiert an der Grenze der Aufloesung auch in <Name> (#326)' -TestCases @(
        @{ Name = 'iex'; Wrap = { "iex '$_'" }; Fill = 0 }
        @{ Name = 'iex, ueber 20.000 Zeichen'; Wrap = { "iex '$_'" }; Fill = 25000 }
        @{ Name = 'Text mit Pipe an iex, ueber 20.000 Zeichen'; Wrap = { "'$_' | iex" }; Fill = 25000 }
        @{ Name = 'iex mit Klammer'; Wrap = { "iex ('$_')" }; Fill = 0 }
        @{ Name = 'verschachteltem iex'; Wrap = { "iex 'iex ''$_'''" }; Fill = 0 }
        @{ Name = '[scriptblock]::Create'; Wrap = { "& ([scriptblock]::Create('$_'))" }; Fill = 0 }
    ) {
        $loops = '$l = 1,2,3,4,5,6,7,8,9,0; foreach ($a in $l) { foreach ($b in $l) { foreach ($c in $l) { foreach ($d in $l) { Remove-Item "./t/$a$b$c$d" -Recurse -Force } } } }'
        if ($Fill) { $loops += "; Write-Output `"$('x' * $Fill)`"" }
        Get-DestructivePattern -Command ($loops | ForEach-Object $Wrap) -PowerShell | Should -Match 'Grenze'
    }
    It 'loest Werte auch in langem Text auf, den iex aus einer Variable ausfuehrt (#326)' {
        $text = '$p = "~"; Remove-Item $p -Recurse -Force; Write-Output "' + 'x' * 2000 + '"'
        Get-DestructivePattern -Command "`$t = '$text'; iex `$t" -PowerShell | Should -Match 'Wurzelpfad'
        Get-DestructivePattern -Command "`$t = '$($text.Replace('~', './x'))'; iex `$t" -PowerShell | Should -BeNullOrEmpty
    }
    It 'prueft 400 Paare, die je Wert noch einmal in iex gepipt werden, in unter 15 Sekunden: <Name> (#326)' -TestCases @(
        # Je Wert entsteht der ganze Text neu. v1.23.0 las so bis zu 110.000 Zeichen und brauchte 16 bis 43 s
        @{ Name = 'rm, 23 KB'; Unit = { "rm ./x/a$_ -Recurse -Force; rm ./x/b$_ -Recurse -Force; " } }
        @{ Name = 'rm -rf, 18 KB'; Unit = { "git clean -n -fdx ./x/a$_; rm -rf ./x/b$_; " } }
    ) {
        $values = (1..8 | ForEach-Object { "'./v/$_'" }) -join ','
        $pairs = -join (1..400 | ForEach-Object $Unit)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        Get-DestructivePattern -Command "foreach (`$e in $values) { `"$pairs rm `$e -r`" | iex }" -PowerShell | Should -Match 'Grenze'
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
    It 'zaehlt jeden aus Werten zusammengesetzten Text, den iex ausfuehrt, mit voller Laenge (#326)' {
        $pairs = -join (1..400 | ForEach-Object { "rm ./x/a$_ -Recurse -Force; rm ./x/b$_ -Recurse -Force; " })
        $values = (1..400 | ForEach-Object { "'$_'" }) -join ','
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        Get-DestructivePattern -Command "`$t = '$pairs `$p = 1'; foreach (`$e in $values) { iex (`$e + `$t) }" -PowerShell | Should -Match 'Grenze'
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
    It 'kennt den Standardwert auch hinter 70 gleichnamigen Parametern (#326)' {
        $blocks = -join (1..70 | ForEach-Object { "& { param(`$p = './o$_') Remove-Item `$p -Recurse -Force }; " })
        Get-DestructivePattern -Command "$blocks & { param(`$p = '~') Remove-Item `$p -Recurse -Force }" -PowerShell | Should -Match 'Wurzelpfad'
        Get-DestructivePattern -Command "$blocks & { param(`$p = './x') Remove-Item `$p -Recurse -Force }" -PowerShell | Should -BeNullOrEmpty
        # Viele Parameter verdecken nicht, dass der Wert der Variable laengst ersetzt ist
        Get-DestructivePattern -Command "`$p = '~'; Get-ChildItem `$p; `$p = './bin'; $blocks Remove-Item `$p -Recurse -Force" -PowerShell | Should -BeNullOrEmpty
    }
    It 'laesst einen einzelnen langen harmlosen Text frei, den iex ausfuehrt: <Name> (#326)' -TestCases @(
        @{ Name = 'direkt'; Wrap = { "iex '$_'" } }
        @{ Name = 'aus einer Variable'; Wrap = { "`$t = '$_'; iex `$t" } }
        @{ Name = 'aus einer Variable, zweimal'; Wrap = { "`$t = '$_'; iex `$t; iex `$t" } }
    ) {
        $text = "`$p = `"./x`"; Remove-Item `$p -Recurse -Force; Write-Output `"$('x' * 60000)`""
        Get-DestructivePattern -Command ($text | ForEach-Object $Wrap) -PowerShell | Should -BeNullOrEmpty
    }
    It 'zaehlt einen ausgefuehrten Text nur einmal: <Count> Werte mal <Size> Zeichen in <Call> bleiben frei (#326)' -TestCases @(
        @{ Count = 8; Size = 2000; Call = 'pwsh -c' }
        @{ Count = 5; Size = 5000; Call = 'pwsh -c' }
        @{ Count = 10; Size = 3000; Call = 'pwsh -c' }
        @{ Count = 10; Size = 3000; Call = 'iex' }
    ) {
        $values = (1..$Count | ForEach-Object { "'proj$_'" }) -join ','
        $fill = 'dotnet build ./src; ' * ($Size / 20)
        $text = "`"```$o = './`$e/bin'; $fill if (Test-Path ```$o) { Remove-Item ```$o -Recurse -Force }`""
        Get-DestructivePattern -Command "foreach (`$e in $values) { $Call $text }" -PowerShell | Should -BeNullOrEmpty
    }
    It 'prueft tief verschachtelten Text mit Variablen nur begrenzt oft (#315)' {
        $text = '$p = "./x"; Remove-Item $p -Recurse -Force'
        foreach ($i in 1..4) { $text = "`$p = './x'; Remove-Item `$p -Recurse -Force; iex '$($text.Replace("'", "''"))'" }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        Get-DestructivePattern -Command $text -PowerShell | Should -BeNullOrEmpty
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 20
    }
    It 'laesst einen langen Befehl nicht ungeprueft durch' {
        $long = "ls; " * 6000
        Get-DestructivePattern -Command ($long + 'git push origin main --force') | Should -Be 'git push --force'
        Get-DestructivePattern -Command ($long + 'git push origin main') | Should -BeNullOrEmpty
    }
    It 'laesst bei einem Fehler in der Zerlegung nichts ungeprueft durch' {
        foreach ($file in 'BashCommand.ps1', 'ExecutedCommand.ps1', 'DestructiveCommand.ps1') { . (Join-Path $script:KAgentsPlugin 'hooks' $file) }
        Mock Split-BashCommand { throw 'Testfehler' }
        Mock Hide-WrittenText { throw 'Testfehler' }
        Find-DestructiveCommand -Command 'git push origin main --force' | Should -Be 'git push --force'
        Find-DestructiveCommand -Command "'DROP TABLE' | Set-Content x.md" -PowerShell | Should -Be 'DROP TABLE'
    }
}

Describe 'destructive-command-guard: neue Formen am ganzen Hook (#305)' {
    It '<Tool>: <Cmd>' -TestCases @(
        @{ Tool = 'Bash'; Cmd = 'git push origin main --force'; Block = $true }
        @{ Tool = 'PowerShell'; Cmd = 'Remove-Item -Recurse -Force ~/Documents'; Block = $true }
        @{ Tool = 'PowerShell'; Cmd = 'Format-Volume -DriveLetter D'; Block = $true }
        @{ Tool = 'PowerShell'; Cmd = "'DROP TABLE x' | Set-Content notiz.md"; Block = $false }
        @{ Tool = 'Bash'; Cmd = 'git push origin feature/x'; Block = $false }
    ) {
        $result = Invoke-Guard $Cmd $Tool
        if ($Block) { ($result | ConvertFrom-Json).decision | Should -Be 'block' } else { $result | Should -BeNullOrEmpty }
    }
}
