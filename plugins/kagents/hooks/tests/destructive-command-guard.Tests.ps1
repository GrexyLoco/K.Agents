#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $env:CLAUDE_PLUGIN_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-test-$(New-Guid)"
    $env:CLAUDE_PLUGIN_DATA = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-data-$(New-Guid)"
    $script:GuardPath = Join-Path $PSScriptRoot '..' 'destructive-command-guard.ps1'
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
