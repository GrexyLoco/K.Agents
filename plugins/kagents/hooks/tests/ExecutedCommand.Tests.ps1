#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer Get-ExecutedCommand (ExecutedCommand.ps1, #304). Es werden nur Zeichenketten geprueft, nie Befehle ausgefuehrt.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'HookHelpers.ps1')
    . (Join-Path $PSScriptRoot '..' 'BashCommand.ps1')
    . (Join-Path $PSScriptRoot '..' 'ExecutedCommand.ps1')

    # Ein Befehl je Zeile: Name und Argumente, dynamische Woerter mit * davor
    function script:Format-Result($Result) {
        foreach ($call in $Result.Commands) {
            (@($call.Name) + @(foreach ($word in $call.Arguments) { "$(if ($word.Dynamic) { '*' })$($word.Value)" })) -join '|'
        }
    }
}

Describe 'Get-ExecutedCommand' {
    It 'Bash: <Cmd>' -TestCases @(
        @{ Cmd = 'ls -la "a b" ''c'' \$d'; Expect = @('ls|-la|a b|c|$d') }
        @{ Cmd = 'a "$X" ''$X'' $(b c) `d` ${Y} $1 $((1+2)) "x$"'; Expect = @('a|*$X|$X|*$()|*$()|*${Y}|*$1|*$()|x$', 'b|c', 'd') }
        @{ Cmd = 'sudo -u root env -u A B=1 timeout -k 5 60 nice -n 5 rm -r x'; Expect = @('rm|-r|x') }
        @{ Cmd = '/usr/bin/git.exe status > out.txt 2>&1'; Expect = @('git|status') }
        @{ Cmd = 'for i in a b; do ls "$i"; done; if x; then y; else z; fi'; Expect = @('ls|*$i', 'x', 'y', 'z') }
        @{ Cmd = 'bash -lc "git -C x reset --hard"'; Expect = @('bash|-lc|git -C x reset --hard', 'git|-C|x|reset|--hard') }
        @{ Cmd = 'cmd //c "dir a\x"'; Expect = @('cmd|//c|dir a\x', 'dir|a/x') }
        @{ Cmd = 'pwsh -NoProfile -c "Remove-Item -Recurse x"'; Expect = @('pwsh|-NoProfile|-c|Remove-Item -Recurse x', 'Remove-Item|-Recurse|x') }
        @{ Cmd = 'find / -name x -exec chmod 755 {} \; -exec rm {} +'; Expect = @('find|/|-name|x|-exec|chmod|755|{}|;|-exec|rm|{}|+', 'chmod|755|*{}', 'rm|*{}') }
        @{ Cmd = 'ls | xargs -n1 rm -f'; Expect = @('ls', 'rm|-f|*$()') }
        @{ Cmd = 'command -v git'; Expect = @('command|-v|git') }
        @{ Cmd = 'X=1'; Expect = @() }
        @{ Cmd = '# git push'; Expect = @() }
        @{ Cmd = ''; Expect = @() }
        @{ Cmd = "git commit -F - <<'EOF'`nrm x`nEOF`nls"; Expect = @('git|commit|-F|-', 'ls') }
        @{ Cmd = "bash <<'EOF'`nrm x`nEOF"; Expect = @('bash', 'rm|x') }
    ) {
        $actual = @(Format-Result (Get-ExecutedCommand -Command $Cmd)) | Sort-Object
        $actual | Should -Be ($Expect | Sort-Object)
    }
    It 'PowerShell: <Cmd>' -TestCases @(
        @{ Cmd = 'git -C ./x push --force -c a=b'; Expect = @('git|-C|./x|push|--force|-c|a=b') }
        @{ Cmd = '& "/opt/x y/git.exe" $a "b$c" "d" --base="e f"'; Expect = @('git|*$a|*b$c|d|--base=e f') }
        @{ Cmd = 'if ($x) { ls 1 } ; foo { bar }'; Expect = @('ls|1', 'foo|{ bar }', 'bar') }
        @{ Cmd = 'iex "git push"'; Expect = @('iex|git push', 'git|push') }
        @{ Cmd = 'bash -c "git push"'; Expect = @('bash|-c|git push', 'git|push') }
        @{ Cmd = 'pwsh -c { git push }'; Expect = @('pwsh|-c|{ git push }', 'git|push') }
        @{ Cmd = 'Write-Output "git push" # git push'; Expect = @('Write-Output|git push') }
    ) {
        $actual = @(Format-Result (Get-ExecutedCommand -Command $Cmd -PowerShell)) | Sort-Object
        $actual | Should -Be ($Expect | Sort-Object)
    }
    It 'meldet unvollstaendig (<Tool>): <Name>' -TestCases @(
        @{ Tool = 'Bash'; Name = 'offenes Zeichen'; Cmd = 'echo "offen' }
        @{ Tool = 'Bash'; Name = 'Befehl aus Variable'; Cmd = '$X push' }
        @{ Tool = 'Bash'; Name = 'eval mit Variable'; Cmd = 'eval "$X"' }
        @{ Tool = 'Bash'; Name = 'Datei in bash'; Cmd = 'cat x | bash' }
        @{ Tool = 'Bash'; Name = 'bash < Datei'; Cmd = 'bash < x' }
        @{ Tool = 'Bash'; Name = 'geschriebenes Skript'; Cmd = 'echo a > x.sh; ./x.sh' }
        @{ Tool = 'Bash'; Name = 'Variable an unbekanntes Programm'; Cmd = 'foo "$X"' }
        @{ Tool = 'Bash'; Name = 'tiefes eval'; Cmd = ('eval ' * 8) + 'ls' }
        @{ Tool = 'Bash'; Name = '5000 Ebenen'; Cmd = ('$(' * 5000) }
        @{ Tool = 'Bash'; Name = 'verschachteltes find'; Cmd = ('find . -exec ' * 50) + 'ls' }
        @{ Tool = 'PowerShell'; Name = 'Syntaxfehler'; Cmd = 'if (' }
        @{ Tool = 'PowerShell'; Name = 'Befehl aus Variable'; Cmd = '& $x push' }
        @{ Tool = 'PowerShell'; Name = 'iex mit Variable'; Cmd = 'iex $x' }
        @{ Tool = 'PowerShell'; Name = 'pwsh -c mit Variable'; Cmd = 'pwsh -c "$x"' }
        @{ Tool = 'PowerShell'; Name = 'scriptblock'; Cmd = '[scriptblock]::Create("ls")' }
        @{ Tool = 'PowerShell'; Name = '5000 Klammern'; Cmd = ('(' * 5000) }
    ) {
        (Get-ExecutedCommand -Command $Cmd -PowerShell:($Tool -eq 'PowerShell')).Complete | Should -BeFalse
    }
    It 'meldet vollstaendig (<Tool>): <Cmd>' -TestCases @(
        @{ Tool = 'Bash'; Cmd = 'cd "$DIR" && git commit -m "$MSG"' }
        @{ Tool = 'Bash'; Cmd = 'dotnet build && bash run.sh' }
        @{ Tool = 'PowerShell'; Cmd = '$m = "a"; git commit -m $m; Get-ChildItem | Where-Object { $_.Name }' }
    ) {
        (Get-ExecutedCommand -Command $Cmd -PowerShell:($Tool -eq 'PowerShell')).Complete | Should -BeTrue
    }
    It 'kennzeichnet Programme, die ihre Argumente ausfuehren koennten' {
        $commands = (Get-ExecutedCommand -Command 'ssh host "rm x"; git status; ./x.sh a; grep b c').Commands
        $commands.Opaque | Should -Be @($true, $false, $true, $false)
        $commands[0].Text | Should -Be 'ssh host "rm x"'
    }
    It 'wirft nicht, wenn der Zerleger scheitert' {
        Mock Split-BashCommand { throw 'Testfehler' }
        (Get-ExecutedCommand -Command 'ls').Complete | Should -BeFalse
    }
    It 'bleibt linear: <Name>' -TestCases @(
        @{ Name = 'Bash-Segmente'; Unit = 'git status x; '; Head = ''; Count = 400; PowerShell = $false }
        @{ Name = 'Bash-Pipeline'; Unit = ' | cat'; Head = 'ls'; Count = 400; PowerShell = $false }
        @{ Name = 'Bash-Woerter'; Unit = '"a b" '; Head = 'foo '; Count = 1500; PowerShell = $false }
        @{ Name = 'PowerShell-Pipeline'; Unit = ' | cat'; Head = 'ls'; Count = 400; PowerShell = $true }
    ) {
        $measure = {
            param([int]$Factor)
            $text = $Head + ($Unit * ($Count * $Factor))
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Get-ExecutedCommand -Command $text -PowerShell:$PowerShell
            $watch.Elapsed.TotalMilliseconds
        }
        $null = & $measure 1
        $small = & $measure 1
        $large = & $measure 4
        # Vierfache Menge: linear etwa 4, quadratisch etwa 16
        ($large / $small) | Should -BeLessThan 10
    }
}
