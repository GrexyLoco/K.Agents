#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer #277: Zerlegung von Bash-Befehlen und Pruefung je Segment (BashCommand.ps1).
# Die Faelle stehen in BashCommand.cases.txt. Es werden nur Zeichenketten geprueft, nie Befehle ausgefuehrt.

BeforeDiscovery {
    $cases = [System.Collections.Generic.List[hashtable]]::new()
    $section = ''
    foreach ($line in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'BashCommand.cases.txt') -Encoding utf8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('##')) { continue }
        if ($line -in '[block]', '[allow]', '[ps-block]', '[ps-allow]') { $section = $line.Trim('[', ']'); continue }
        $cases.Add(@{ Section = $section; Cmd = $line.Replace('<NL>', "`n"); Tool = if ($section.StartsWith('ps-')) { 'PowerShell' } else { 'Bash' } })
    }
    $script:BlockCases = @($cases | Where-Object { $_.Section -like '*block' })
    $script:AllowCases = @($cases | Where-Object { $_.Section -like '*allow' })
    $script:StrayCount = @($cases | Where-Object { -not $_.Section }).Count
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    . (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1')
    . (Join-Path $script:KAgentsPlugin 'hooks' 'BashCommand.ps1')
}

Describe 'Find-DestructiveShellCommand' {
    It 'hat keine Faelle vor dem ersten Abschnitt' -TestCases @(@{ Count = $script:StrayCount }) {
        $Count | Should -Be 0
    }
    It 'erkennt (<Tool>): <Cmd>' -ForEach $script:BlockCases {
        Find-DestructiveShellCommand -Command $Cmd -PowerShell:($Tool -eq 'PowerShell') | Should -Not -BeNullOrEmpty
        # Die Vorpruefung des Waechters darf keinen dieser Befehle aussortieren
        Test-DestructiveHint -Command $Cmd | Should -BeTrue
    }
    It 'laesst durch (<Tool>): <Cmd>' -ForEach $script:AllowCases {
        Find-DestructiveShellCommand -Command $Cmd -PowerShell:($Tool -eq 'PowerShell') | Should -BeNullOrEmpty
    }
    It 'sortiert Alltagsbefehle schon in der Vorpruefung aus: <Cmd>' -TestCases @(
        @{ Cmd = 'ls -la' }, @{ Cmd = 'git status && git add -A && git commit -m "feat: neu" && git push -u origin x' }, @{ Cmd = 'dotnet format' }
    ) {
        Test-DestructiveHint -Command $Cmd | Should -BeFalse
    }
    It 'nennt den Musternamen <Name>' -TestCases @(
        @{ Cmd = 'rm -rf /'; Name = 'rm -rf /' }
        @{ Cmd = 'rm -fr ~'; Name = 'rm -rf ~' }
        @{ Cmd = 'rm -rf "$HOME"'; Name = 'rm -rf $HOME' }
        @{ Cmd = 'rm -rf *'; Name = 'rm -rf *' }
        @{ Cmd = 'git push -f'; Name = 'git push --force' }
    ) {
        Find-DestructiveShellCommand -Command $Cmd | Should -Be $Name
    }
    It 'behandelt CRLF wie LF' {
        Find-DestructiveShellCommand -Command "echo a`r`nrm -rf /`r`n" | Should -Be 'rm -rf /'
        Find-DestructiveShellCommand -Command "cat > x.md <<'EOF'`r`nrm -rf /`r`nEOF`r`n" | Should -BeNullOrEmpty
    }
    It 'zerlegt im PowerShell-Werkzeug mit dessen Regeln fuer Anfuehrungszeichen' {
        $cmd = 'echo "a' + [char]92 + '"; rm -rf / ; echo "b"'
        Find-DestructiveShellCommand -Command $cmd -PowerShell | Should -Be 'rm -rf /'
        Find-DestructiveShellCommand -Command 'rm -rf /c/Temp/x' -PowerShell | Should -BeNullOrEmpty
    }
    It 'liest PowerShell-Parameter nicht als Bash-Kurzoptionen' {
        Find-DestructiveShellCommand -Command 'rm -Force *' -PowerShell | Should -BeNullOrEmpty
        Find-DestructiveShellCommand -Command 'rm -Recurse -Force -WhatIf ~' -PowerShell | Should -BeNullOrEmpty
    }
    It 'faellt bei einer Ausnahme im Zerleger auf die bisherige Textpruefung zurueck' {
        Mock Split-BashCommand { throw 'Testfehler' }
        Find-DestructiveShellCommand -Command 'echo "rm -rf /"' | Should -Be 'rm -rf /'
        Find-DestructiveShellCommand -Command 'rm -rf node_modules && rm -rf /c/Temp/x' | Should -Be 'rm -rf /'
        Find-DestructiveShellCommand -Command 'git reset --hard' | Should -Be 'git reset --hard'
        Find-DestructiveShellCommand -Command 'ls -la' | Should -BeNullOrEmpty
    }
}

Describe 'Split-BashCommand' {
    It 'trennt Segmente und entfernt Anfuehrungszeichen' {
        $r = Split-BashCommand -Command 'cd "a b" && rm -rf x''y''z; ls | wc -l'
        $r.Segments.Count | Should -Be 4
        $r.Segments[0].Words.Value | Should -Be @('cd', 'a b')
        $r.Segments[1].Words.Value | Should -Be @('rm', '-rf', 'xyz')
    }
    It 'trennt nicht an Zeichen in Anfuehrungszeichen' {
        (Split-BashCommand -Command 'echo "a;b|c&d" ''e;f''').Segments.Count | Should -Be 1
    }
    It 'liest Umleitungen nicht als Argumente' {
        $r = Split-BashCommand -Command 'ls x 2>&1 > /dev/null'
        @($r.Segments[0].Words | Where-Object { -not $_.Redirect }).Value | Should -Be @('ls', 'x')
    }
    It 'ordnet Heredocs ihrem Segment zu und liest danach weiter' {
        $r = Split-BashCommand -Command "cat <<'EOF' | wc -l`nrm x`nEOF`nls"
        $r.Segments.Count | Should -Be 3
        ($r.Segments | Where-Object { $_.Words[0].Value -eq 'cat' }).Heredocs.Count | Should -Be 1
    }
    It 'liefert Befehle aus Ersetzungen als eigene Segmente' {
        $names = (Split-BashCommand -Command 'echo "a $(ls "b c") d" `pwd`').Segments | ForEach-Object { $_.Words[0].Value }
        $names | Sort-Object | Should -Be @('echo', 'ls', 'pwd')
    }
    It 'bricht bei nicht zerlegbarem Text mit einer Ausnahme ab: <Name>' -TestCases @(
        @{ Name = 'offenes doppeltes Zeichen'; Cmd = 'echo "offen' }
        @{ Name = 'offenes einfaches Zeichen'; Cmd = "echo 'offen" }
        @{ Name = 'offene Ersetzung'; Cmd = 'echo $(ls' }
        @{ Name = 'Heredoc ohne Ende'; Cmd = "cat <<EOF`nx" }
        @{ Name = '5000 Ebenen'; Cmd = ('$(' * 5000) }
    ) {
        { Split-BashCommand -Command $Cmd } | Should -Throw
    }
}

Describe 'Laufzeit' {
    It 'bleibt linear: <Name>' -TestCases @(
        @{ Name = 'Segmente'; Head = ''; Unit = 'rm -rf /c/Temp/x; '; Tail = ''; Count = 1000 }
        @{ Name = 'rm-Woerter'; Head = ''; Unit = 'rm '; Tail = ''; Count = 2000 }
        @{ Name = 'Zeichenketten'; Head = 'echo '; Unit = '"a b" '; Tail = ''; Count = 1500 }
        @{ Name = 'Pipeline-Stufen'; Head = 'ls rm'; Unit = ' | cat'; Tail = ''; Count = 1000 }
        @{ Name = 'Heredoc-Zeilen'; Head = "cat <<'EOF'`n"; Unit = "rm -rf /`n"; Tail = 'EOF'; Count = 5000 }
    ) {
        $measure = {
            param([int]$Factor)
            # Der Kommentar macht jeden Text neu: derselbe Text kaeme aus dem Zwischenspeicher (#306)
            $cmd = $Head + ($Unit * ($Count * $Factor)) + $Tail + "`n# $(New-Guid)"
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Find-DestructiveShellCommand -Command $cmd | Should -BeNullOrEmpty
            $sw.Elapsed.TotalMilliseconds
        }
        $null = & $measure 1
        $small = & $measure 1
        $large = & $measure 4
        Write-Information "${Name}: $([int]$small) ms, vierfache Menge $([int]$large) ms" -InformationAction Continue
        # Vierfache Menge: linear etwa 4, quadratisch etwa 16
        ($large / $small) | Should -BeLessThan 10
    }
}
