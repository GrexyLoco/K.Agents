#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer #279: Test-PowerShellRootDelete (HookHelpers.ps1) erkennt rekursives, erzwungenes
# Loeschen von Wurzelpfaden in PowerShell-Syntax. Die Faelle stehen in
# PowerShellRootDelete.cases.txt. Es werden nur Zeichenketten geprueft, nie Befehle
# ausgefuehrt. Alle Faelle laufen in einem einzigen pwsh-Prozess.

BeforeDiscovery {
    $block = [System.Collections.Generic.List[hashtable]]::new()
    $allow = [System.Collections.Generic.List[hashtable]]::new()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'PowerShellRootDelete.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -eq '[block]') { $section = 'block'; continue }
        if ($line -eq '[allow]') { $section = 'allow'; continue }
        $line = $line.Replace('<NL>', "`n")
        if ($section -eq 'block') { $block.Add(@{ Cmd = $line; Idx = $block.Count }) }
        elseif ($section -eq 'allow') { $allow.Add(@{ Cmd = $line; Idx = $allow.Count }) }
    }
    $script:BlockCases = $block.ToArray()
    $script:AllowCases = $allow.ToArray()
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:Helpers = Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1'
    $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-psrd-$(New-Guid)"
    $null = New-Item -ItemType Directory -Path $script:Work

    # Liefert je Befehl true/false (Block ja/nein) aus einem pwsh-Prozess.
    function script:Get-RootDeleteResult([string[]]$Commands) {
        $in  = Join-Path $script:Work "in-$(New-Guid).json"
        $run = Join-Path $script:Work "run-$(New-Guid).ps1"
        ConvertTo-Json -InputObject @($Commands) | Set-Content -LiteralPath $in -Encoding utf8
        @'
param([string]$Helpers, [string]$In)
. $Helpers
$cmds = Get-Content -LiteralPath $In -Raw -Encoding utf8 | ConvertFrom-Json
ConvertTo-Json -InputObject @($cmds | ForEach-Object { [bool](Test-PowerShellRootDelete -Command $_) })
'@ | Set-Content -LiteralPath $run -Encoding utf8
        $out = pwsh -NoProfile -NonInteractive -File $run $script:Helpers $in 2>$null
        @($out -join "`n" | ConvertFrom-Json)
    }

    # BeforeDiscovery-Variablen sind in der Laufphase nicht sichtbar: Datei hier erneut lesen.
    $script:BlockLines = [System.Collections.Generic.List[string]]::new()
    $script:AllowLines = [System.Collections.Generic.List[string]]::new()
    $sec = ''
    $script:StrayLines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'PowerShellRootDelete.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -eq '[block]') { $sec = 'block'; continue }
        if ($line -eq '[allow]') { $sec = 'allow'; continue }
        $line = $line.Replace('<NL>', "`n")
        if ($sec -eq 'block') { $script:BlockLines.Add($line) } elseif ($sec -eq 'allow') { $script:AllowLines.Add($line) } else { $script:StrayLines.Add($line) }
    }
    $script:Blocked = Get-RootDeleteResult $script:BlockLines.ToArray()
    $script:Allowed = Get-RootDeleteResult $script:AllowLines.ToArray()
}

AfterAll {
    Remove-Item $script:Work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Test-PowerShellRootDelete' {
    It 'hat keine Faelle vor dem ersten Abschnitt' {
        $script:StrayLines | Should -BeNullOrEmpty
    }
    It 'liefert ein Ergebnis je Fall' {
        $script:Blocked.Count | Should -Be $script:BlockLines.Count
        $script:Allowed.Count | Should -Be $script:AllowLines.Count
    }
    It 'erkennt: <Cmd>' -ForEach $script:BlockCases {
        $script:Blocked[$Idx] | Should -BeTrue
    }
    It 'laesst durch: <Cmd>' -ForEach $script:AllowCases {
        $script:Allowed[$Idx] | Should -BeFalse
    }
    Context 'Laufzeit' {
        It 'wertet 3000 rm-Tokens in einer Zeile ohne quadratischen Aufwand aus' {
            $line = ('rm ' * 3000) + 'C:\Temp\x'
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $res = Get-RootDeleteResult @($line)
            $sw.Stop()
            $res[0] | Should -BeFalse
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
            Write-Information "3000 rm-Tokens: $($sw.ElapsedMilliseconds) ms (inkl. pwsh-Start)" -InformationAction Continue
        }
        It 'wertet 2000 Pipeline-Stufen ohne quadratischen Aufwand aus' {
            $line = ('rm -r -fo | ' * 2000) + 'rm'
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $res = Get-RootDeleteResult @($line)
            $sw.Stop()
            $res[0] | Should -BeFalse
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
            Write-Information "2000 Pipeline-Stufen: $($sw.ElapsedMilliseconds) ms (inkl. pwsh-Start)" -InformationAction Continue
        }
        It 'wertet 3000 getrennte rm-Aufrufe ohne quadratischen Aufwand aus' {
            $line = ('rm -Recurse -Force C:\Temp\x; ' * 3000)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $res = Get-RootDeleteResult @($line)
            $sw.Stop()
            $res[0] | Should -BeFalse
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
            Write-Information "3000 rm-Aufrufe: $($sw.ElapsedMilliseconds) ms (inkl. pwsh-Start)" -InformationAction Continue
        }
    }
}
