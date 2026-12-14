#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests fuer Get-ExecutedCommand (ExecutedCommand.ps1, #304). Es werden nur Zeichenketten geprueft, nie Befehle ausgefuehrt.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    . (Join-Path $script:KAgentsPlugin 'hooks' 'HookHelpers.ps1')
    . (Join-Path $script:KAgentsPlugin 'hooks' 'BashCommand.ps1')
    . (Join-Path $script:KAgentsPlugin 'hooks' 'ExecutedCommand.ps1')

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
        @{ Cmd = 'fd -e md -x rm -f'; Expect = @('fd|-e|md|-x|rm|-f', 'rm|-f|*$()') }
        @{ Cmd = 'fd md -X git add {} \; y'; Expect = @('fd|md|-X|git|add|{}|;|y', 'git|add|*{}|*$()') }
        @{ Cmd = 'fd -0x git push'; Expect = @('fd|-0x|git|push', 'git|push|*$()') }
        @{ Cmd = 'fd -e md -H0X rm'; Expect = @('fd|-e|md|-H0X|rm', 'rm|*$()') }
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
        @{ Cmd = 'git push, origin $a,b'; Expect = @('git|push|origin|*$a,b') }
        @{ Cmd = 'git -c core.whitespace=trailing-space,space-before-tab push'; Expect = @('git|-c|core.whitespace=trailing-space,space-before-tab|push') }
        @{ Cmd = 'sudo git -c user.name=a,b push a,b c, d'; Expect = @('git|-c|user.name=a,b|push|a,b|c|d') }
        @{ Cmd = 'git ''push'',''origin'''; Expect = @('git|push|origin') }
        @{ Cmd = 'Remove-Item a,b, c'; Expect = @('Remove-Item|a|b|c') }
        @{ Cmd = 'rm a,b -r'; Expect = @('rm|a|b|-r') }
        @{ Cmd = 'pwsh -Command ''Remove-Item'', ''x'''; Expect = @('pwsh|-Command|Remove-Item|x', 'Remove-Item|x') }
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
        @{ Tool = 'Bash'; Name = 'pwsh mit Variable im Heredoc'; Cmd = "pwsh -Command - <<EOF`n`$CMD`nEOF" }
        @{ Tool = 'Bash'; Name = 'maskiertes Zeichen im Heredoc'; Cmd = "pwsh -Command - <<EOF`niex \`$x`nEOF" }
        @{ Tool = 'PowerShell'; Name = 'iex mit Summe'; Cmd = 'iex (''Remove-Item -Recurse '' + $b)' }
        @{ Tool = 'PowerShell'; Name = 'iex mit -f'; Cmd = 'iex (''Remove-Item {0}'' -f $t)' }
        @{ Tool = 'PowerShell'; Name = 'iex mit Format'; Cmd = 'iex ([string]::Format(''Remove-Item {0}'', $b))' }
        @{ Tool = 'PowerShell'; Name = 'iex mit -join'; Cmd = 'iex (''Remove-Item'', $b -join '' '')' }
        @{ Tool = 'PowerShell'; Name = 'iex -Command mit Summe'; Cmd = 'Invoke-Expression -Command (''Remove-Item '' + $b)' }
        @{ Tool = 'PowerShell'; Name = 'iex mit Umwandlung'; Cmd = 'iex [string]$c' }
        @{ Tool = 'PowerShell'; Name = 'pwsh -Command mit Summe'; Cmd = 'pwsh -Command (''Remove-Item '' + $b)' }
        @{ Tool = 'PowerShell'; Name = 'geschriebenes Modul'; Cmd = 'Set-Content x.psm1 1; Import-Module ./x.psm1' }
        @{ Tool = 'PowerShell'; Name = 'geschriebener Test'; Cmd = 'Set-Content x.Tests.ps1 1; Invoke-Pester' }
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
        @{ Tool = 'Bash'; Cmd = "pwsh -Command - <<'EOF'`n`$x = 1`nEOF" }
        @{ Tool = 'PowerShell'; Cmd = 'iex "git push $b"' }
        @{ Tool = 'PowerShell'; Cmd = '[IO.Directory]::Delete("x"); Get-ChildItem | ForEach-Object Delete' }
        @{ Tool = 'PowerShell'; Cmd = '$m = "a"; git commit -m $m; Get-ChildItem | Where-Object { $_.Name }' }
    ) {
        (Get-ExecutedCommand -Command $Cmd -PowerShell:($Tool -eq 'PowerShell')).Complete | Should -BeTrue
    }
    It 'kennzeichnet Programme, die ihre Argumente ausfuehren koennten' {
        $commands = (Get-ExecutedCommand -Command 'ssh host "rm x"; git status; ./x.sh a; grep b c').Commands
        $commands.Opaque | Should -Be @($true, $false, $true, $false)
        $commands[0].Text | Should -Be 'ssh host "rm x"'
    }
    It 'kennzeichnet Datenbefehle mit einer Option, die ein Programm startet: <Cmd>' -TestCases @(
        @{ Opaque = $true; Cmd = 'rg --pre cat x' }
        @{ Opaque = $true; Cmd = 'rg --hostname-bin=x y' }
        @{ Opaque = $true; Cmd = 'sort --compress-program=gzip x' }
        @{ Opaque = $true; Cmd = 'sort --comp=gzip x' }
        @{ Opaque = $true; Cmd = 'less "+!ls" x' }
        @{ Opaque = $true; Cmd = 'more "+!ls" x' }
        @{ Opaque = $true; Cmd = 'ag --pager less x' }
        @{ Opaque = $true; Cmd = 'ack --pager=less x' }
        @{ Opaque = $true; Cmd = 'wget -e use_askpass=x y' }
        @{ Opaque = $true; Cmd = 'yq --security-enable-system-operator x' }
        @{ Opaque = $true; Cmd = 'sed "1e ls" x' }
        @{ Opaque = $true; Cmd = 'sed "/a/e ls" x' }
        @{ Opaque = $true; Cmd = 'awk -E x.awk y' }
        @{ Opaque = $true; Cmd = 'fd --exec=ls' }
        @{ Opaque = $true; Cmd = 'git clone -u x y' }
        @{ Opaque = $true; Cmd = 'git rebase -ix ls' }
        @{ Opaque = $true; Cmd = 'gh config set pager x' }
        @{ Opaque = $true; Cmd = 'fd -0xls' }
        @{ Opaque = $true; Cmd = 'sed -n -e p -e "s/a/b/ge" x' }
        @{ Opaque = $true; Cmd = 'sed -E "s#a#b#; s|c|d|Ie" x' }
        @{ Opaque = $true; Cmd = 'sed -ne "/a b/,$ e" x' }
        @{ Opaque = $true; Cmd = 'sed --expression="1,3!e ls" x' }
        @{ Opaque = $true; Cmd = 'sed "{p;e ls}" x' }
        @{ Opaque = $true; Cmd = 'sed "s/a/b" x' }
        @{ Opaque = $true; Cmd = 'git rebase -m -x ls main' }
        @{ Opaque = $true; Cmd = 'git rebase --exec=ls main' }
        @{ Opaque = $true; Cmd = 'git clone --config a=b x' }
        @{ Opaque = $true; Cmd = 'git -c core.pager=ls log' }
        @{ Opaque = $true; Cmd = 'git commit -m x -c alias.y=z' }
        @{ Opaque = $false; Cmd = 'sed -i "s/gh pr create/e2e test/" a.md' }
        @{ Opaque = $false; Cmd = 'sed -i "s#git push#e mail#" a.md' }
        @{ Opaque = $false; Cmd = 'sed "s/git push, e /x/" a.md' }
        @{ Opaque = $false; Cmd = 'sed -i.bak -E -e "/^# e /,+2d" -e "s/[/]e x/y/g" a.md' }
        @{ Opaque = $false; Cmd = 'sed "1,3{s/a/ e /;d}" a.md' }
        @{ Opaque = $false; Cmd = 'sed "1a e ls" a.md' }
        @{ Opaque = $false; Cmd = 'sed -i "" "s/a/e b/" a.md' }
        @{ Opaque = $false; Cmd = 'git log -Sindex --grep "a"' }
        @{ Opaque = $false; Cmd = 'git log -S "--config" x' }
        @{ Opaque = $false; Cmd = 'git commit -m "-x flag" -m "a"' }
        @{ Opaque = $false; Cmd = 'git commit -am "--config note: a"' }
        @{ Opaque = $false; Cmd = 'git commit --message "--exec a"' }
        @{ Opaque = $false; Cmd = 'git tag -a v1 -m "config"' }
        @{ Opaque = $false; Cmd = 'git clean -fdx' }
        @{ Opaque = $false; Cmd = 'fd -tx a' }
        @{ Opaque = $false; Cmd = 'rg --pre-glob x y' }
        @{ Opaque = $false; Cmd = 'fd push' }
        @{ Opaque = $false; Cmd = 'sort --check x' }
        @{ Opaque = $false; Cmd = 'git push -u origin x' }
        @{ Opaque = $false; Cmd = 'less +G x' }
    ) {
        (Get-ExecutedCommand -Command $Cmd).Commands[0].Opaque | Should -Be $Opaque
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
            # Der Kommentar macht jeden Text neu: derselbe Text kaeme aus dem Zwischenspeicher (#306)
            $text = $Head + ($Unit * ($Count * $Factor)) + "`n# $(New-Guid)"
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
