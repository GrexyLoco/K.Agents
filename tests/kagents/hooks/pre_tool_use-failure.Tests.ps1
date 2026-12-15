#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Tests fuer #306: faellt ein Waechter aus, endet pre_tool_use.ps1 nie still in 'erlaubt', und die uebrigen pruefen weiter.
.DESCRIPTION
    Jeder Aufruf startet den echten Prozess auf einer Kopie der Hooks im Temp-Ordner. Die Zug-Abfrage antwortet dort fest
    'kein Zug', gh ist eine Attrappe ohne Antwort. Es werden nur Zeichenketten geprueft, nie Befehle ausgefuehrt.
#>

BeforeDiscovery {
    $script:Guards = @(
        @{ Guard = 'secret-scanner'; Bypass = 'KAGENTS_SECRET_BYPASS' }
        @{ Guard = 'destructive-command-guard'; Bypass = 'KAGENTS_DESTRUCTIVE_BYPASS' }
        @{ Guard = 'releaseflow-guardrail'; Bypass = 'RELEASEFLOW_BYPASS' }
        @{ Guard = 'crossplatform-lint-guard'; Bypass = 'KAGENTS_LINT_BYPASS' }
    )
}

BeforeAll { . (Join-Path $PSScriptRoot 'pre_tool_use.setup.ps1') }

AfterAll { Clear-HookTest }

Describe 'Fehler in einem Waechter (#306)' {
    BeforeAll {
        $script:Functions = @{
            'secret-scanner' = 'Invoke-SecretScannerGuard'; 'destructive-command-guard' = 'Invoke-DestructiveCommandGuard'
            'releaseflow-guardrail' = 'Invoke-ReleaseFlowGuard'; 'crossplatform-lint-guard' = 'Invoke-LintGuard'
        }
        # Liefert eine Kopie, in der ein Waechter fehlt oder defekt ist
        function script:New-BrokenPlugin([string]$Guard, [string]$State) {
            $hooks = New-Plugin
            $file = Join-Path $hooks "$Guard.ps1"
            $function = { param([string]$Body) "param([switch]`$DefineOnly)`nfunction $($script:Functions[$Guard]) { param(`$HookData) $Body }" }
            switch ($State) {
                'fehlt' { Remove-Item -LiteralPath $file }
                'Syntaxfehler' { Set-Content -LiteralPath $file -Value 'function defekt {' }
                'leer' { Set-Content -LiteralPath $file -Value '' }
                'Ausnahme' { Set-Content -LiteralPath $file -Value (& $function "throw 'Testfehler'") }
                'exit 0' { Set-Content -LiteralPath $file -Value (& $function 'exit 0') }
                'exit beim Laden' { Set-Content -LiteralPath $file -Value 'exit 1' }
                'break' { Set-Content -LiteralPath $file -Value (& $function 'break') }
            }
            $hooks
        }
    }
    Context 'Zustaende' {
        BeforeAll {
            # Zwei Aufrufe je Zustand, parallel, sonst dauern die pwsh-Starts zu lange
            $inputs = foreach ($case in $StateList) {
                $hooks = New-BrokenPlugin $case.Guard $case.State
                foreach ($call in @{ Kind = 'riskant'; Cmd = $script:ThreeBlocks }, @{ Kind = 'harmlos'; Cmd = 'ls -la' }) {
                    [pscustomobject]@{ Key = "$($case.Guard) $($case.State) $($call.Kind)"; Hook = Join-Path $hooks 'pre_tool_use.ps1'; Json = ConvertTo-HookInput 'Bash' @{ command = $call.Cmd } }
                }
            }
            $pwsh = $script:Pwsh
            $script:StateResults = @{}
            $inputs | ForEach-Object -ThrottleLimit 8 -Parallel {
                $out = $_.Json | & $using:pwsh -NoProfile -NonInteractive -File $_.Hook 2>$null
                [pscustomobject]@{ Key = $_.Key; Exit = $LASTEXITCODE; Out = @($out) -join "`n"; Lines = @($out).Count }
            } | ForEach-Object { $script:StateResults[$_.Key] = $_ }
        }
        It '<Guard>, <State>: blockiert mit Namen, die uebrigen pruefen weiter' -ForEach $StateList {
            $reason = Get-Reason $script:StateResults["$Guard $State riskant"]
            $reason | Should -MatchExactly "$Guard konnte nicht pruefen"
            $reason | Should -Not -Match 'Testfehler'
            foreach ($other in 'secret-scanner', 'destructive-command-guard', 'releaseflow-guardrail') {
                if ($other -ne $Guard) { $reason | Should -MatchExactly $script:Mark[$other] } else { $reason | Should -Not -MatchExactly $script:Mark[$other] }
            }
            # Ohne Hinweis haetten diese Waechter nichts zu pruefen. Der secret-scanner prueft jeden Aufruf.
            $harmless = Get-Reason $script:StateResults["$Guard $State harmlos"]
            if ($Guard -eq 'secret-scanner') { $harmless | Should -Match 'secret-scanner konnte nicht pruefen' } else { $harmless | Should -BeNullOrEmpty }
        }
    } -ForEach @(@{ StateList = @(
                foreach ($guard in 'secret-scanner', 'destructive-command-guard', 'releaseflow-guardrail') {
                    foreach ($state in 'fehlt', 'Syntaxfehler', 'leer', 'Ausnahme', 'exit 0', 'exit beim Laden', 'break') { @{ Guard = $guard; State = $state } }
                }
            ) })
    It 'Ausgaben vor <_> zerstoeren die Antwort nicht' -ForEach 'exit 1', 'throw 1', 'break' {
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'secret-scanner.ps1') -Value "param([switch]`$DefineOnly)`nfunction Invoke-SecretScannerGuard { param(`$HookData) 'Grund'; Write-Warning 'Muell'; Write-Information 'Muell' -InformationAction Continue; $_ }"
        $reason = Invoke-Shell 'git reset --hard' 'Bash' $hooks
        $reason | Should -Match '^Grund\n\nDestructive Command Guard'
        $reason | Should -Not -Match 'Muell'
    }
    It 'crossplatform-lint-guard, <_>: blockiert nur das Schreiben von .ps1-Dateien' -ForEach 'fehlt', 'Ausnahme', 'exit 0' {
        $hooks = New-BrokenPlugin 'crossplatform-lint-guard' $_
        Get-Reason (Invoke-Hook $script:OneBlock['crossplatform-lint-guard'] $hooks) | Should -Match 'crossplatform-lint-guard konnte nicht pruefen'
        Get-Reason (Invoke-Hook (ConvertTo-HookInput 'Write' @{ file_path = 'x.md'; content = 'x' }) $hooks) | Should -BeNullOrEmpty
    }
    It 'destructive-command-guard defekt: blockiert Remove-Item im PowerShell-Werkzeug' {
        Invoke-Shell 'ri -r -fo ~' 'PowerShell' (New-BrokenPlugin 'destructive-command-guard' 'Ausnahme') | Should -Match 'destructive-command-guard konnte nicht pruefen'
    }
    It 'die eigene Umgehungsvariable hebt auch die Blockade durch einen defekten Waechter auf: <Guard>' -ForEach $script:Guards {
        $hooks = New-BrokenPlugin $Guard 'Ausnahme'
        [Environment]::SetEnvironmentVariable($Bypass, '1')
        try { Get-Reason (Invoke-Hook $script:OneBlock[$Guard] $hooks) | Should -BeNullOrEmpty } finally { [Environment]::SetEnvironmentVariable($Bypass, $null) }
    }
    It 'HookHelpers.ps1 <_>: blockiert, statt still durchzulassen' -ForEach 'fehlt', 'Syntaxfehler', 'leer' {
        $hooks = New-BrokenPlugin 'HookHelpers' $_
        $reason = Invoke-Shell 'git reset --hard' 'Bash' $hooks
        $reason | Should -Match 'Secret Scanner: Pruefung nicht moeglich'
        $reason | Should -Not -Match 'Entferne den Secret'
        $env:KAGENTS_SECRET_BYPASS = '1'
        try {
            # Der destructive-command-guard hat seine eigene grobe Pruefung und braucht die Hilfsdatei nicht
            Invoke-Shell 'git reset --hard' 'Bash' $hooks | Should -Match 'nicht verfuegbar'
            Invoke-Shell 'git push' 'Bash' $hooks | Should -Match 'releaseflow-guardrail konnte nicht pruefen'
        } finally { $env:KAGENTS_SECRET_BYPASS = $null }
    }
    It '<File> <State>, Werkzeug <Tool>: nennt die Datei und genau die Variablen, die zusammen aufheben (#308)' -TestCases @(
        @{ File = 'HookHelpers'; State = 'fehlt'; Tool = 'PowerShell'; ToolInput = @{ command = 'git push --force' } }
        @{ File = 'HookHelpers'; State = 'Syntaxfehler'; Tool = 'Bash'; ToolInput = @{ command = 'ls' } }
        @{ File = 'HookHelpers'; State = 'leer'; Tool = 'Write'; ToolInput = @{ file_path = 'x.ps1'; content = 'x' } }
        @{ File = 'secret-scanner'; State = 'fehlt'; Tool = 'Read'; ToolInput = @{ file_path = 'x.md' } }
        @{ File = 'secret-scanner'; State = 'Ausnahme'; Tool = 'Bash'; ToolInput = @{ command = 'git reset --hard' } }
        @{ File = 'releaseflow-guardrail'; State = 'Syntaxfehler'; Tool = 'Bash'; ToolInput = @{ command = 'git push' } }
        @{ File = 'crossplatform-lint-guard'; State = 'exit 0'; Tool = 'Write'; ToolInput = @{ file_path = 'x.ps1'; content = 'x' } }
    ) {
        $hooks = New-BrokenPlugin $File $State
        $json = ConvertTo-HookInput $Tool $ToolInput
        $reason = Get-Reason (Invoke-Hook $json $hooks)
        $reason | Should -Match 'kagents-Plugin ist beschaedigt'
        $reason | Should -Match ([regex]::Escape("hooks/$File.ps1"))
        $reason | Should -Not -Match 'Entferne den Secret'
        $summary = @($reason -split "`n" | Where-Object { $_ -match 'kagents-Plugin ist beschaedigt' })
        $summary.Count | Should -Be 1
        $names = @([regex]::Matches($summary[0], '\b[A-Z_]+_BYPASS(?==1)') | ForEach-Object Value)
        $names.Count | Should -BeGreaterThan 0
        try {
            foreach ($name in $names) {
                Get-Reason (Invoke-Hook $json $hooks) | Should -Not -BeNullOrEmpty -Because "$name fehlt noch"
                [Environment]::SetEnvironmentVariable($name, '1')
            }
            Get-Reason (Invoke-Hook $json $hooks) | Should -BeNullOrEmpty
        } finally { foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $null) } }
    }
    It 'nennt alle fehlenden und defekten Dateien: <Name> (#308)' -TestCases @(
        @{ Name = 'zwei Waechter'; Cmd = 'git push --force'; Missing = 'secret-scanner', 'releaseflow-guardrail'; Broken = @(); Empty = @() }
        @{ Name = 'Hilfsdatei, Waechter und Zerlegung'; Cmd = 'git push --force'; Missing = 'HookHelpers', 'secret-scanner', 'BashCommand'; Broken = @('releaseflow-guardrail'); Empty = @('DestructiveCommand') }
        @{ Name = 'zwei Dateien der Zerlegung'; Cmd = 'git reset --hard'; Missing = @('ExecutedCommand'); Broken = @('DestructiveCommand'); Empty = @() }
        @{ Name = 'eine Datei der Zerlegung'; Cmd = 'git reset --hard'; Missing = @('DestructiveCommand'); Broken = @(); Empty = @() }
        @{ Name = 'leere Datei der Zerlegung'; Cmd = 'git reset --hard'; Missing = @(); Broken = @(); Empty = @('DestructiveCommand') }
        @{ Name = 'Textsuche statt Zerlegung'; Cmd = 'git push'; Missing = @(); Broken = @('ExecutedCommand'); Empty = @() }
    ) {
        $hooks = New-Plugin
        foreach ($file in $Missing) { Remove-Item -LiteralPath (Join-Path $hooks "$file.ps1") }
        foreach ($file in $Broken) { Set-Content -LiteralPath (Join-Path $hooks "$file.ps1") -Value 'function defekt {' }
        foreach ($file in $Empty) { Set-Content -LiteralPath (Join-Path $hooks "$file.ps1") -Value '' }
        $summary = @((Invoke-Shell $Cmd 'Bash' $hooks) -split "`n" | Where-Object { $_ -match 'kagents-Plugin ist beschaedigt' })
        $summary.Count | Should -Be 1
        $named = @([regex]::Matches($summary[0], 'hooks/([\w-]+)\.ps1 \((fehlt|defekt)') | ForEach-Object { "$($_.Groups[1].Value) $($_.Groups[2].Value)" } | Sort-Object)
        $expected = @(@($Missing | ForEach-Object { "$_ fehlt" }) + @(@($Broken) + @($Empty) | ForEach-Object { "$_ defekt" }) | Sort-Object)
        $named | Should -Be $expected
        $summary[0] | Should -Match '_BYPASS=1'
    }
    It 'BashCommand.ps1 <_>: nennt bei einer Commit-Nummer die Datei statt nur ein Geheimnis (#308)' -ForEach 'fehlt', 'leer' {
        $hooks = New-BrokenPlugin 'BashCommand' $_
        $command = "git show $('a1' * 20)"
        $reason = Invoke-Shell $command 'Bash' $hooks
        $reason | Should -Match 'hooks/BashCommand\.ps1'
        $reason | Should -Match 'beschaedigt'
        $env:KAGENTS_SECRET_BYPASS = '1'
        try { Invoke-Shell $command 'Bash' $hooks | Should -BeNullOrEmpty } finally { $env:KAGENTS_SECRET_BYPASS = $null }
        Invoke-Shell $command | Should -BeNullOrEmpty
    }
    It 'ein echtes Geheimnis behaelt bei heilem Plugin seinen Hinweis (#308)' {
        $reason = Invoke-Shell "echo $script:Token"
        $reason | Should -Match 'Entferne den Secret'
        $reason | Should -Not -Match 'beschaedigt'
    }
    It '<File> fehlt: blockiert riskante Befehle, laesst harmlose durch' -TestCases @(
        @{ File = 'BashCommand.ps1' }, @{ File = 'ExecutedCommand.ps1' }, @{ File = 'DestructiveCommand.ps1' }
    ) {
        $hooks = New-Plugin
        Remove-Item -LiteralPath (Join-Path $hooks $File)
        $reason = Invoke-Shell 'git push origin feature/x --force' 'Bash' $hooks
        $reason | Should -Match 'nicht verfuegbar'
        $reason | Should -Match 'ReleaseFlow-Guardrail'
        Invoke-Shell 'ls -la' 'Bash' $hooks | Should -BeNullOrEmpty
    }
    It 'schreibt ein Waechter direkt auf die Konsole, bleibt die Antwort gueltig: <_>' -ForEach @(
        "[Console]::WriteLine('Muell')"
        "[Console]::Out.Write('Muell')"
        "`$Host.UI.WriteLine('Muell')"
        "'Muell' | Out-Host"
        "[Console]::WriteLine('Muell'); throw 1"
        "[Console]::WriteLine('Muell'); exit 1"
    ) {
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'secret-scanner.ps1') -Value "param([switch]`$DefineOnly)`nfunction Invoke-SecretScannerGuard { param(`$HookData) $_ }"
        $result = Invoke-Hook (ConvertTo-HookInput 'Bash' @{ command = 'git reset --hard' }) $hooks
        $result.Out | Should -Not -Match 'Muell'
        Get-Reason $result | Should -MatchExactly 'Destructive Command Guard'
    }
    It 'schreibt das Protokoll direkt auf die Konsole, bleibt die Antwort gueltig' {
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'pre_tool_call.ps1') -Value "param([switch]`$DefineOnly)`nfunction Write-PreToolLog { param(`$HookData) [Console]::WriteLine('Muell') }"
        $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = 'true'
        try {
            Invoke-Shell 'git reset --hard' 'Bash' $hooks | Should -MatchExactly 'Destructive Command Guard'
            (Invoke-Hook (ConvertTo-HookInput 'Bash' @{ command = 'ls' }) $hooks).Out | Should -BeNullOrEmpty
        } finally { $env:CLAUDE_PLUGIN_OPTION_TOOL_LOGGING = $null }
    }
}

Describe 'Unlesbare Eingabe (#306)' {
    It 'blockiert: <Name>' -TestCases @(
        @{ Name = 'leer'; Json = '' }
        @{ Name = 'kein JSON'; Json = 'x' }
        @{ Name = 'abgeschnitten'; Json = '{"tool_name":"Bash","tool_input":{"command":"ls' }
        @{ Name = 'Liste'; Json = '[1]' }
        @{ Name = 'ohne Werkzeugnamen'; Json = '{"tool_input":{"command":"ls"}}' }
        @{ Name = 'zu tief verschachtelt'; Json = '{"tool_name":"Bash","tool_input":' + ('[' * 3000) + (']' * 3000) + '}' }
    ) {
        Get-Reason (Invoke-Hook $Json) | Should -Match 'Eingabe nicht lesbar'
    }
    It 'laesst nur durch, wenn alle Waechter umgangen werden' {
        $names = 'KAGENTS_SECRET_BYPASS', 'KAGENTS_DESTRUCTIVE_BYPASS', 'RELEASEFLOW_BYPASS', 'KAGENTS_LINT_BYPASS'
        try {
            foreach ($name in $names) {
                Get-Reason (Invoke-Hook 'x') | Should -Match 'Eingabe nicht lesbar'
                [Environment]::SetEnvironmentVariable($name, '1')
            }
            Get-Reason (Invoke-Hook 'x') | Should -BeNullOrEmpty
        } finally { foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $null) } }
    }
}

Describe 'Trennung der Waechter (#306)' {
    It 'Ordner, Umgebung, Fehlerverhalten und Variablen eines Waechters wirken nicht auf die anderen' {
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'secret-scanner.ps1') -Value @'
param([switch]$DefineOnly)
$ErrorActionPreference = 'SilentlyContinue'
$script:ErrorActionPreference = 'SilentlyContinue'
function Invoke-SecretScannerGuard {
    param($HookData)
    Set-StrictMode -Off
    Set-Location ([System.IO.Path]::GetTempPath())
    $env:KAGENTS_DESTRUCTIVE_BYPASS = '1'
    $env:RELEASEFLOW_BYPASS = '1'
    $env:KAGENTS_TEST_TRACE = 'neu'
    [Console]::OutputEncoding = [System.Text.Encoding]::Latin1
    $HookData['tool_name'] = 'Read'
    $HookData['tool_input']['command'] = 'ls'
}
'@
        Set-Content -LiteralPath (Join-Path $hooks 'destructive-command-guard.ps1') -Value @'
param([switch]$DefineOnly)
function Invoke-DestructiveCommandGuard {
    param($HookData)
    $strict = try { $null = $gibtEsNicht; 'aus' } catch { 'an' }
    "[ort=$((Get-Location).Path)][eap=$ErrorActionPreference][strict=$strict][env=$env:KAGENTS_TEST_TRACE][bypass=$env:KAGENTS_DESTRUCTIVE_BYPASS][enc=$([Console]::OutputEncoding.WebName)]"
}
'@
        Push-Location -LiteralPath $script:TempRoot
        try {
            $expected = (Get-Location).Path
            $reason = Invoke-Shell 'gh pr create --base master; rm x' 'Bash' $hooks
        } finally { Pop-Location }
        $reason | Should -Match ([regex]::Escape("[ort=$expected][eap=Stop][strict=an][env=][bypass=][enc=utf-8]"))
        $reason | Should -Match 'ReleaseFlow-Guardrail'
    }
    It 'globale Funktionen und Aliase eines Waechters wirken nicht auf die anderen: <_>' -ForEach @(
        'function global:git { $global:LASTEXITCODE = 1 }'
        'Set-Alias -Name git -Value Get-Date -Scope Global'
        "function global:Get-ShellToolCommand { '' }; function script:Get-ShellToolCommand { '' }"
    ) {
        # Ohne Trennung faende der releaseflow-guardrail keinen Branch oder keinen Befehl
        $hooks = New-Plugin
        Set-Content -LiteralPath (Join-Path $hooks 'secret-scanner.ps1') -Value "param([switch]`$DefineOnly)`nfunction Invoke-SecretScannerGuard { param(`$HookData) $_ }"
        Invoke-Shell 'git push' 'Bash' $hooks | Should -Match "Branch 'feature/x'"
    }
    It 'laedt jede Datei der Zerlegung hoechstens einmal und nur bei Bedarf' {
        $hooks = New-Plugin
        $trace = Join-Path $script:TempRoot "trace-$(New-Guid).log"
        $files = 'BashCommand.ps1', 'DestructiveCommand.ps1', 'ExecutedCommand.ps1'
        foreach ($file in $files) { Add-Content -LiteralPath (Join-Path $hooks $file) -Value "`nAdd-Content -LiteralPath `$env:KAGENTS_TEST_TRACE -Value '$file'" }
        $env:KAGENTS_TEST_TRACE = $trace
        try {
            $null = Invoke-Shell 'ls -la' 'Bash' $hooks
            $null = Invoke-Shell 'git status' 'PowerShell' $hooks
            Test-Path -LiteralPath $trace | Should -BeFalse
            # Alle drei Waechter brauchen die Zerlegung: Commit-Nummer, riskantes Wort, git push
            $sha = 'a1' * 20
            Invoke-Shell "git show $sha; rm -rf ./bin; git push" 'Bash' $hooks | Should -Match '^.{0,4}ReleaseFlow-Guardrail'
            Get-Content -LiteralPath $trace | Sort-Object | Should -Be $files
        } finally { $env:KAGENTS_TEST_TRACE = $null }
    }
}
