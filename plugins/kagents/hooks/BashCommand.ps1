#Requires -Version 7.4
Set-StrictMode -Version Latest

<#
.SYNOPSIS
    Zerlegt Bash-Befehle und sucht darin destruktive Kommandos (#277).

.DESCRIPTION
    Wird vom destructive-command-guard geladen (nach HookHelpers.ps1) und von Get-HexSecretRange, wenn ein Befehl eine
    Folge von 40 oder 64 Hexzeichen enthaelt (#278). Grundlage von ExecutedCommand.ps1 (#304). Fuehrt nie etwas aus.

    Vertrag des Zerlegers (Split-BashCommand):
    - Er liefert Segmente (einfache Befehle) mit Woertern ohne Anfuehrungszeichen, Heredocs und Kommentaren,
      jeweils mit Position im Text. Befehle in $(...), Backticks, <(...), (...) sind eigene Segmente.
    - Was er nicht sicher versteht, beendet er mit einer Ausnahme. Er raet nie.

    Regeln der Pruefung (Find-DestructiveShellCommand):
    - Die Textpruefung ueber den ganzen Befehl bleibt das Netz. Die Zerlegung prueft zusaetzlich die Woerter
      je Segment und blendet nur aus, was nachweislich Daten sind.
    - Daten (Text in Anfuehrungszeichen, Heredocs) eines bekannten Datenbefehls wie git commit, gh, grep oder echo
      werden ausgeblendet. Nicht, wenn irgendwo im Befehl ein Textausfuehrer steht (bash, eval, ssh, xargs,
      python -c, Skriptdatei ...) oder wenn die Ausgabe per Pipe, Datei, Variable oder $(...) an ein anderes
      Programm geht. Die Argumente unbekannter Programme bleiben immer geprueft.
    - In echten Befehlen zaehlt jedes Ziel von rm, in freiem Text nur das erste hinter den Optionen.
    - Ausnahme oder nicht zerlegbar: die bisherige Textpruefung auf dem unveraenderten Text.
    - Schutz gegen Versehen, keine Sandbox gegen absichtliche Verschleierung.
#>

# Zuletzt zerlegter Befehl (Get-ParsedBashCommand) und seine Pruefung (Get-BashScan)
$script:ParsedBash = $null
$script:ScannedBash = $null
# Lueckenlose Folge einfacher Teile: Umleitung (1) mit Wort (2), Wort (2) oder Trenner (3). Ein einfaches Wort steht ohne
# Anfuehrungszeichen, ganz in "..." oder ganz in '...', hat hoechstens $NAME darin und dahinter Leerraum oder einen Trenner.
$script:SimpleTokenPattern = [regex]('\G[ \t]*(?:(?:\d*(>>|>&|>|<&|<)[ \t]*)?((?>(?:[A-Za-z0-9_./:=,@%+~^*?\[\]!-]|\$[A-Za-z_])+|"(?:[^"\\$`\n]|\$[A-Za-z_])*"|' +
    '''[^''\n]*''))(?=[ \t\n;|&)]|\z)|(&&|\|\||;|\n|\|(?![|&])|&(?![&>])))')

# --- Listen ------------------------------------------------------------------

# Befehle, die ihren Text nachweislich nicht ausfuehren
$script:DataCommands = 'echo', 'printf', 'grep', 'egrep', 'fgrep', 'rg', 'jq', 'cat', 'head', 'tail', 'wc', 'sort', 'uniq', 'cut', 'tr', 'tee',
    'column', 'nl', 'fold', 'fmt', 'tac', 'rev', 'paste', 'comm', 'diff', 'cmp', 'ls', 'cd', 'pwd', 'pushd', 'popd', 'mkdir', 'mktemp',
    'touch', 'cp', 'mv', 'rm', 'rmdir', 'ln', 'chmod', 'true', 'false', ':', 'test', '[', '[[', 'read', 'sleep', 'date', 'basename',
    'dirname', 'realpath', 'cygpath', 'stat', 'file', 'du', 'df', 'which', 'type', 'export', 'local', 'declare', 'unset', 'set',
    'shift', 'return', 'exit', 'break', 'continue', 'wait', 'sha256sum', 'md5sum', 'base64', 'od', 'xxd', 'for', 'case', 'whoami', 'uname'
$script:PowerShellDataCommands = 'Write-Output', 'Write-Information', 'Write-Verbose', 'Write-Warning', 'Write-Host', 'Select-String', 'sls',
    'Select-Object', 'Sort-Object', 'Measure-Object', 'Out-Null', 'Out-String', 'Format-Table', 'Format-List', 'Get-Content', 'Get-ChildItem',
    'Get-Date', 'Get-Item', 'Get-Location', 'Set-Location', 'Test-Path', 'Join-Path', 'Split-Path', 'Resolve-Path'
$script:GitHubDataCommands = 'issue', 'pr', 'release', 'api', 'run', 'search', 'label', 'status', 'auth'
$script:GitExecutePattern = '^(?:-x|--exec.*|-O.+|--open-files.*|--extcmd.*|--upload-pack.*|--receive-pack.*|foreach|config|filter-branch|bisect|difftool|mergetool|daemon)$'
$script:GitSafeConfigPattern = '^(?:user|commit|color|advice|i18n|core\.(?:quotepath|autocrlf|longpaths|safecrlf))\b'

# Befehle, die Text ausfuehren. Shells zaehlen auch als Argument eines anderen Programms (docker exec box sh).
$script:ShellCommands = 'bash', 'sh', 'zsh', 'dash', 'ksh', 'fish', 'pwsh', 'powershell', 'cmd', 'wsl', 'ssh', 'xargs', 'eval'
$script:ExecutorCommands = '.', 'source', 'su', 'watch', 'parallel', 'at', 'batch', 'crontab', 'trap'
$script:InterpreterPattern = '^(?:python[\d.]*|py|node|perl|ruby|php)$'
# python -c "print('...')" gibt nur festen Text aus. Bewusst eng: jeder andere Code koennte etwas ausfuehren (#315)
$script:PrintOnlyPattern = '^\s*print\(\s*(?:''[^''\\$`\n]*''|"[^"\\$`\n]*")\s*\)\s*;?\s*$'
# Frage an claude: beginnt mit einem Fragewort und endet mit einem Fragezeichen. "Kannst du ... ausfuehren?" ist eine Aufforderung (#315)
$script:QuestionPattern = '^\s*(?:was|wie|wieso|weshalb|warum|wozu|wann|welche[mnrs]?|what|how|why|when|which)\s[^\r\n]*\?\s*$'
$script:ScriptExecutePattern = '\bsystem\b|popen|spawn|subprocess|child_process|exec|\beval\b|\bpty\b'

# Vorangestellte Befehle, Schluesselwoerter und Befehle, die Text in eine Variable legen
$script:WrapperCommands = 'sudo', 'nohup', 'time', 'command', 'builtin', 'exec', 'env', 'nice', 'setsid', 'timeout'
$script:KeywordPattern = '^(?:!|\{|\}|if|then|else|elif|fi|do|done|while|until|esac)$'
# Ein Name, der weder Schluesselwort noch vorangestellter Befehl ist (auch nicht in ExecutedCommand.ps1): das erste Wort ist
# der Befehl. Spart je Segment die Suche danach.
$script:PlainCommandPattern = '^(?!(?:if|then|else|elif|fi|do|done|while|until|esac|sudo|doas|nohup|time|command|builtin|exec|env|nice|ionice|setsid|timeout|' +
    'stdbuf|xargs|winpty)$)[a-z][a-z0-9_-]*$'
# DataCommands zum Nachschlagen, Schreibweise zaehlt ($false)
$script:DataCommandTable = [System.Collections.Specialized.HybridDictionary]::new(100, $false)
foreach ($dataCommand in $script:DataCommands) { $script:DataCommandTable[$dataCommand] = $true }
$script:AssigningCommands = 'for', 'read', 'export', 'local', 'declare', 'set', 'printf'
# Fuer Set-PlainSegmentInfo: Datenbefehle, deren Argumente nichts aendern. Nicht tee (schreibt Dateien) und sort (startet mit
# --compress-program ein Programm). Bei git gehen alle Argumente, die eine Regel treffen koennte, den genauen Weg.
$script:PlainDataTable = [System.Collections.Specialized.HybridDictionary]::new(100, $false)
foreach ($dataCommand in $script:DataCommands) {
    if ($dataCommand -cmatch '^(?:[a-z0-9]+|\[|\[\[)$' -and $dataCommand -cnotin $script:AssigningCommands -and $dataCommand -cnotin 'tee', 'sort', 'rg', 'case') { $script:PlainDataTable[$dataCommand] = $true }
}
$script:GitSpecialPattern = '^-[cuxO]|^-\w*x|^--(?:exe|open-files|extcmd|upload-pack|receive-pack|config|to-cmd|cc-cmd|header-cmd|sendmail-cmd|smtp-server|browser|httpd)|^ext::|' +
    '^(?:foreach|config|filter-branch|filter-repo|bisect|difftool|mergetool|daemon|clone|rebase)$'

# Ziele einer Umleitung, aus denen kein Programm Befehle liest
$script:HarmlessFilePattern = '^(?:-|\d+|/dev/(?:null|stdout|stderr|tty)|.*\.(?:md|txt|log|csv))$'

# --- Zerleger ---------------------------------------------------------------

function Get-TextWindow {
    <#
    .SYNOPSIS
        Liefert hoechstens Length Zeichen ab Start. Der ganze Text darf nie Argument einer .NET-Methode sein:
        PowerShell protokolliert Methodenargumente (AMSI), das machte die Zerlegung quadratisch.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Text, [int]$Start, [int]$Length)

    $Text.Substring($Start, [math]::Min($Length, $Text.Length - $Start))
}

function Read-BashDoubleQuote {
    <#
    .SYNOPSIS
        Liest ab einem doppelten Anfuehrungszeichen bis zum schliessenden und liefert den Inhalt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$Context, [System.Collections.Generic.List[int[]]]$Subs, [int]$Depth)

    $text = $Context.Text
    $value = [System.Text.StringBuilder]::new()
    $Context.Pos++
    while ($true) {
        $next = $text.IndexOfAny([char[]]'"\$`', $Context.Pos)
        if ($next -lt 0) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
        $null = $value.Append($text.Substring($Context.Pos, $next - $Context.Pos))
        $Context.Pos = $next
        $c = $text[$next]
        if ($c -eq '"') { $Context.Pos++; return $value.ToString() }
        if ($c -ne '\') { $null = $value.Append((Read-BashExpansion $Context $Subs $Depth $true)); continue }
        if ($next + 1 -ge $text.Length) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
        $escaped = $text[$next + 1]
        if ($Context.InBacktick -and $escaped -in '`', '\') { throw [System.FormatException]::new('Maskierung in Backticks') }
        if ($escaped -notin '"', '\', '$', '`', "`n") { $null = $value.Append('\') }
        if ($escaped -ne "`n") { $null = $value.Append($escaped) }
        $Context.Pos += 2
    }
}

function Read-BashBrace {
    <#
    .SYNOPSIS
        Liest ${...} und liefert den Quelltext unveraendert. Enthaltene Ersetzungen werden zerlegt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$Context, [System.Collections.Generic.List[int[]]]$Subs, [int]$Depth, [bool]$InQuote)

    $text = $Context.Text
    $start = $Context.Pos
    $Context.Pos += 2
    while ($true) {
        $next = $text.IndexOfAny([char[]]'}"''\$`', $Context.Pos)
        if ($next -lt 0) { throw [System.FormatException]::new('Offene Klammer') }
        $Context.Pos = $next
        $c = $text[$next]
        if ($c -eq '}') { $Context.Pos++; return $text.Substring($start, $Context.Pos - $start) }
        if ($c -eq '\') { $Context.Pos += 2; if ($Context.Pos -gt $text.Length) { throw [System.FormatException]::new('Offene Klammer') } }
        elseif ($c -eq '"') { $null = Read-BashDoubleQuote $Context $Subs $Depth }
        elseif ($c -eq "'") {
            if ($InQuote) { $Context.Pos++; continue }
            $end = $text.IndexOf([char]39, $next + 1)
            if ($end -lt 0) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
            $Context.Pos = $end + 1
        } else { $null = Read-BashExpansion $Context $Subs $Depth $InQuote }
    }
}

function Read-BashExpansion {
    <#
    .SYNOPSIS
        Liest ab $ oder Backtick eine Ersetzung und liefert ihren Platz im Wort: $( ) fuer ausgefuehrte
        Befehle und Arithmetik, sonst den Quelltext. Bereiche mit Befehlen kommen in die Liste Subs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$Context, [System.Collections.Generic.List[int[]]]$Subs, [int]$Depth, [bool]$InQuote)

    $text = $Context.Text
    $start = $Context.Pos
    if ($text[$start] -eq '`') {
        if ($Context.InBacktick) { throw [System.FormatException]::new('Verschachtelte Backticks') }
        $Context.InBacktick = $true
        $Context.Pos++
        Read-BashList $Context '`' ($Depth + 1)
        $Context.InBacktick = $false
        $Context.Dynamic = $true
        $Subs.Add(@($start, $Context.Pos))
        # Das aktuelle Verzeichnis bleibt als Ziel erkennbar
        if ($Context.Pos - $start -le 8 -and $text.Substring($start, $Context.Pos - $start) -match '^(?:`|\$\()\s*pwd\s*(?:`|\))$') { return '$PWD' }
        return '$()'
    }
    $following = if ($start + 1 -lt $text.Length) { $text[$start + 1] } else { [char]' ' }
    if ($following -eq '(') {
        $arithmetic = $Context.Arithmetic.Match((Get-TextWindow $text $start 1000))
        if ($arithmetic.Success) { $Context.Dynamic = $true; $Context.Pos += $arithmetic.Length; return '$()' }
        $Context.Pos += 2
        Read-BashList $Context ')' ($Depth + 1)
        $Context.Dynamic = $true
        $Subs.Add(@($start, $Context.Pos))
        # Das aktuelle Verzeichnis bleibt als Ziel erkennbar
        if ($Context.Pos - $start -le 8 -and $text.Substring($start, $Context.Pos - $start) -match '^(?:`|\$\()\s*pwd\s*(?:`|\))$') { return '$PWD' }
        return '$()'
    }
    if ($following -eq '{') { $Context.Dynamic = $true; return (Read-BashBrace $Context $Subs $Depth $InQuote) }
    if (-not $InQuote -and $following -eq "'") {
        $end = $start + 2
        while ($true) {
            $end = $text.IndexOfAny([char[]]'\''', [math]::Min($end, $text.Length))
            if ($end -lt 0) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
            if ($text[$end] -eq "'") { break }
            $end += 2
        }
        $Context.Pos = $end + 1
        $value = $text.Substring($start + 2, $end - $start - 2)
        # $'a\n': Value bleibt der Quelltext, der echte Wert steht nicht fest
        if ($value.Contains('\')) { $Context.Dynamic = $true }
        return $value
    }
    $Context.Pos++
    if (-not $InQuote -and $following -eq '"') { return '' }
    if ([char]::IsAsciiLetterOrDigit($following) -or $following -in '_', '@', '*', '#', '?', '!', '$', '-') { $Context.Dynamic = $true }
    '$'
}

function Read-BashWord {
    <#
    .SYNOPSIS
        Liest ein Wort bis zum naechsten Trennzeichen ausserhalb von Anfuehrungszeichen.
    .OUTPUTS
        PSCustomObject mit Value, Start, End, Quoted, Subs (Bereiche mit ausgefuehrten Befehlen), Redirect,
        Dynamic (enthaelt Variable, Ersetzung o. ae.: der Wert steht nicht fest) und HereString (Text hinter <<<).
        Block und Computed gibt es nur in PowerShell, hier immer $false: so braucht Get-ExecutedCommand keine Kopie.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([hashtable]$Context, [string]$Closer, [int]$Depth, [string]$Redirect = '')

    $text = $Context.Text
    $start = $Context.Pos
    $value = [System.Text.StringBuilder]::new()
    $subs = [System.Collections.Generic.List[int[]]]::new()
    $quoted = $false
    $outerDynamic = $Context.Dynamic
    $Context.Dynamic = $false
    while ($Context.Pos -lt $text.Length) {
        $next = $text.IndexOfAny($Context.WordStops, $Context.Pos)
        if ($next -lt 0) { $next = $text.Length }
        $null = $value.Append($text.Substring($Context.Pos, $next - $Context.Pos))
        $Context.Pos = $next
        if ($next -ge $text.Length) { break }
        $c = $text[$next]
        if ($c -eq "'") {
            $end = $text.IndexOf([char]39, $next + 1)
            if ($end -lt 0) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
            $null = $value.Append($text.Substring($next + 1, $end - $next - 1))
            $Context.Pos = $end + 1
            $quoted = $true
        } elseif ($c -eq '"') {
            $null = $value.Append((Read-BashDoubleQuote $Context $subs $Depth))
            $quoted = $true
        } elseif ($c -eq '\') {
            if ($next + 1 -lt $text.Length) {
                if ($Context.InBacktick -and $text[$next + 1] -in '`', '\', '$') { throw [System.FormatException]::new('Maskierung in Backticks') }
                if ($text[$next + 1] -ne "`n") { $null = $value.Append($text[$next + 1]) }
            }
            $Context.Pos = [math]::Min($next + 2, $text.Length)
        } elseif ($c -eq '$' -or ($c -eq '`' -and $Closer -ne '`')) {
            if ($c -eq '$' -and $next + 1 -lt $text.Length -and $text[$next + 1] -eq "'") { $quoted = $true }
            $null = $value.Append((Read-BashExpansion $Context $subs $Depth $false))
        } else {
            # Erweiterte Suchmuster wie !(a) sehen wie eine Untershell aus: nicht sicher zerlegbar
            if ($c -eq '(' -and $next -gt $start -and $text[$next - 1] -in '?', '*', '+', '@', '!') {
                throw [System.FormatException]::new('Erweitertes Suchmuster')
            }
            break
        }
    }
    $dynamic = $Context.Dynamic
    $Context.Dynamic = $outerDynamic
    [pscustomobject]@{ Value = $value.ToString(); Start = $start; End = $Context.Pos; Quoted = $quoted; Subs = $subs; Redirect = $Redirect; Dynamic = $dynamic; HereString = $false; Block = $false; Computed = $false }
}

function Read-BashHeredoc {
    <#
    .SYNOPSIS
        Liest am Zeilenanfang die Texte aller angekuendigten Heredocs und haengt sie an ihr Segment.
    #>
    [CmdletBinding()]
    param([hashtable]$Context, [System.Collections.Generic.List[pscustomobject]]$Pending, [int]$Depth)

    $text = $Context.Text
    foreach ($doc in $Pending) {
        $bodyStart = $Context.Pos
        $bodyEnd = -1
        $line = $bodyStart
        while ($line -lt $text.Length) {
            $lineEnd = $text.IndexOf([char]10, $line)
            if ($lineEnd -lt 0) { $lineEnd = $text.Length }
            $content = $text.Substring($line, $lineEnd - $line)
            if ($doc.StripTabs) { $content = $content.TrimStart("`t") }
            if ($content -ceq $doc.Delimiter) { $bodyEnd = $line; break }
            $line = $lineEnd + 1
        }
        if ($bodyEnd -lt 0) { throw [System.FormatException]::new('Heredoc ohne Ende') }
        $after = [math]::Min($lineEnd + 1, $text.Length)
        $subs = [System.Collections.Generic.List[int[]]]::new()
        $outerDynamic = $Context.Dynamic
        $Context.Dynamic = $false
        if (-not $doc.Literal) {
            while ($true) {
                $next = $text.IndexOfAny([char[]]'\$`', $Context.Pos)
                if ($next -lt 0 -or $next -ge $bodyEnd) { break }
                $Context.Pos = $next
                # \$x wird zu $x: auch dann ist der Quelltext nicht der echte Text
                if ($text[$next] -eq '\') { $Context.Dynamic = $true; $Context.Pos += 2 } else {
                    $owner = $Context.Owner
                    $Context.Owner = $doc.Segment
                    $null = Read-BashExpansion $Context $subs $Depth $true
                    $Context.Owner = $owner
                }
                if ($Context.Pos -gt $bodyEnd) { throw [System.FormatException]::new('Ersetzung endet nicht im Heredoc') }
            }
        }
        if ($doc.Segment.Heredocs.Count -eq 0) { $doc.Segment.Heredocs = [System.Collections.Generic.List[pscustomobject]]::new() }
        $doc.Segment.Heredocs.Add([pscustomobject]@{ Start = $bodyStart; End = $bodyEnd; Subs = $subs; Dynamic = $Context.Dynamic })
        $Context.Dynamic = $outerDynamic
        $Context.Pos = $after
    }
    $Pending.Clear()
}

function Add-BashWord {
    <#
    .SYNOPSIS
        Haengt ein Wort an ein Segment. Ab 100 Woertern wird das Feld zur Liste, damit der Aufwand linear bleibt.
    #>
    param($Segment, $Word)

    if ($Segment.Words.Count -lt 100) { $Segment.Words += $Word; return }
    if ($Segment.Words -is [array]) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Segment.Words) { $list.Add($item) }
        $Segment.Words = $list
    }
    $Segment.Words.Add($Word)
}

function Read-BashList {
    <#
    .SYNOPSIS
        Liest eine Befehlsliste bis zum Textende oder bis zum schliessenden Zeichen (Klammer, Backtick).
    #>
    [CmdletBinding()]
    param([hashtable]$Context, [string]$Closer, [int]$Depth)

    if ($Depth -gt 30) { throw [System.FormatException]::new('Zu tief verschachtelt') }
    $text = $Context.Text
    $pending = [System.Collections.Generic.List[pscustomobject]]::new()
    # Der Befehl, in dessen $(...) diese Liste steht
    $owner = $Context.Owner
    # (...), $(...) und `...` laufen in einer eigenen Untershell
    $outerShell = $Context.Shell
    $shell = if ($Closer) { [pscustomobject]@{ Parent = $outerShell } } else { $outerShell }
    $Context.Shell = $shell
    $newSegment = { [pscustomobject]@{ Words = @(); Heredocs = $Context.NoDocs; PipeTo = $null; PipeFrom = $null; Owner = $owner; Info = $null; IsPlain = $false; PlainIndex = 0; Safe = $false; Exempt = $false; Shell = $shell } }
    $segment = & $newSegment
    $afterPipe = $false
    while ($true) {
        while ($Context.Pos -lt $text.Length -and $text[$Context.Pos] -in ' ', "`t") { $Context.Pos++ }
        $start = $Context.Pos
        $end = $start -ge $text.Length

        # Schneller Weg (#306): einfache Woerter, Trenner und Umleitungen aus einem einzigen Regex-Aufruf. Methodenaufrufe sind
        # in PowerShell teuer, der genaue Weg darunter braucht viele je Wort. Was das Muster nicht kennt, liest er wie bisher.
        if (-not $end -and $start -ge $Context.SlowUntil) {
            $length = $text.Length - $start
            if ($length -gt 4000) { $length = 4000 }
            $isLast = $start + $length -eq $text.Length
            $position = 0
            foreach ($token in $Context.Simple.Matches($text.Substring($start, $length))) {
                $next = $token.Index + $token.Length
                # Am Rand des Ausschnitts koennte das Wort oder der Trenner weitergehen
                if ($next -ge $length -and -not $isLast) { break }
                $separator = $token.Groups[3]
                if ($separator.Success) {
                    $separator = $separator.Value
                    if ($separator -eq "`n" -and $pending.Count -gt 0) { break }
                    $position = $next
                    $source = $null
                    if ($segment.Words.Count -gt 0) {
                        $source = $segment
                        $Context.Segments[$Context.SegmentCount++] = $segment
                        $segment = [pscustomobject]@{ Words = @(); Heredocs = $Context.NoDocs; PipeTo = $null; PipeFrom = $null; Owner = $owner; Info = $null; IsPlain = $false; PlainIndex = 0; Safe = $false; Exempt = $false; Shell = $shell }
                    }
                    if ($separator -eq '|') {
                        if ($source) { $source.PipeTo = $segment; $segment.PipeFrom = $source } else { $Context.GroupPipe = $true }
                        $afterPipe = $true
                    }
                    continue
                }
                $capture = $token.Groups[2]
                $value = $capture.Value
                if ($Closer -and $value -ceq 'case') { throw [System.FormatException]::new('case in einer Ersetzung') }
                $first = $value[0]
                $quoted = $first -eq '"' -or $first -eq "'"
                $redirect = $token.Groups[1].Value
                $word = [pscustomobject]@{
                    Value = if ($quoted) { $value -replace '^.|.$' } else { $value }; Start = $start + $capture.Index; End = $start + $next; Quoted = $quoted
                    Subs = $Context.NoSubs; Redirect = $redirect; Dynamic = $first -ne "'" -and $value -match '\$'; HereString = $false; Block = $false; Computed = $false
                }
                # Anhaengen an ein kleines Feld ist billiger als List.Add, bei vielen Woertern waere es quadratisch
                if ($segment.Words.Count -lt 100) { $segment.Words += $word } else { Add-BashWord -Segment $segment -Word $word }
                $position = $next
                if (-not $redirect) { $afterPipe = $false }
            }
            if ($position -gt 0) { $Context.Pos = $start + $position; continue }
            # Dieselbe Stelle nicht noch einmal versuchen
            $Context.SlowUntil = $start + 1
        }
        $c = if ($end) { [char]0 } else { $text[$start] }
        $closes = -not $end -and $Closer -and "$c" -eq $Closer

        # Ende eines Segments
        if ($end -or $closes -or $c -in "`n", ';', ')') {
            if ($segment.Words.Count -gt 0) { $Context.Segments[$Context.SegmentCount++] = $segment; $segment = & $newSegment }
            if ($end -or $closes) {
                if ($end -and $Closer) { throw [System.FormatException]::new('Offene Ersetzung oder Untershell') }
                if ($pending.Count -gt 0) { throw [System.FormatException]::new('Heredoc ohne Text') }
                if ($closes) { $Context.Pos++ }
                $Context.Shell = $outerShell
                return
            }
            if ($c -eq ')' -and $Closer) { throw [System.FormatException]::new('Unerwartete Klammer') }
            $Context.Pos++
            if ($c -eq "`n" -and $pending.Count -gt 0) { Read-BashHeredoc $Context $pending $Depth }
            continue
        }
        if ($c -eq '\' -and $start + 1 -lt $text.Length -and $text[$start + 1] -eq "`n") { $Context.Pos += 2; continue }
        if ($c -eq '#') {
            $stop = $text.IndexOfAny($(if ($Closer -eq '`') { [char[]]"`n``" } else { [char[]]"`n" }), $start)
            if ($stop -lt 0) { $stop = $text.Length }
            $Context.Comments.Add(@($start, $stop))
            $Context.Pos = $stop
            continue
        }

        # Umleitung: vor & pruefen, weil &> damit beginnt
        $redirect = if ($c -in '<', '>', '&', '{' -or [char]::IsAsciiDigit($c)) { $Context.Redirect.Match((Get-TextWindow $text $start 60)) } else { $null }
        if ($redirect -and $redirect.Success) {
            $operator = $redirect.Groups['op'].Value
            $Context.Pos += $redirect.Length
            if ($operator.EndsWith('(')) {
                $Context.Owner = $segment
                Read-BashList $Context ')' ($Depth + 1)
                $Context.Owner = $owner
                Add-BashWord -Segment $segment -Word ([pscustomobject]@{ Value = '$()'; Start = $start; End = $start; Quoted = $false; Subs = [System.Collections.Generic.List[int[]]]::new(); Redirect = ''; Dynamic = $true; HereString = $false; Block = $false; Computed = $false })
            } elseif ($operator -in '<<', '<<-') {
                $delimiter = $Context.Delimiter.Match((Get-TextWindow $text $Context.Pos 200))
                if (-not $delimiter.Success) { throw [System.FormatException]::new('Heredoc ohne Kennung') }
                $Context.Pos += $delimiter.Length
                $raw = $delimiter.Groups['word'].Value
                $name = $raw -replace '[''"\\]', ''
                $pending.Add([pscustomobject]@{ Delimiter = $name; Literal = $name -cne $raw; StripTabs = $operator -eq '<<-'; Segment = $segment })
                # Ein Segment nur aus einem Heredoc soll trotzdem zaehlen
                Add-BashWord -Segment $segment -Word ([pscustomobject]@{ Value = $name; Start = $start; End = $start; Quoted = $false; Subs = [System.Collections.Generic.List[int[]]]::new(); Redirect = $operator; Dynamic = $false; HereString = $false; Block = $false; Computed = $false })
                continue
            } else {
                while ($Context.Pos -lt $text.Length -and $text[$Context.Pos] -in ' ', "`t") { $Context.Pos++ }
                # <<< liefert Eingabetext wie ein Argument, alle anderen nennen eine Datei
                $Context.Owner = $segment
                $word = Read-BashWord $Context $Closer $Depth $(if ($operator -eq '<<<') { '' } else { $operator })
                $Context.Owner = $owner
                $word.HereString = $operator -eq '<<<'
                if ($word.End -eq $word.Start) { throw [System.FormatException]::new('Umleitung ohne Ziel') }
                Add-BashWord -Segment $segment -Word $word
            }
        } elseif ($c -in '&', '|') {
            $double = $start + 1 -lt $text.Length -and $text[$start + 1] -eq $c
            $source = $null
            if ($segment.Words.Count -gt 0) { $source = $segment; $Context.Segments[$Context.SegmentCount++] = $segment; $segment = & $newSegment }
            if ($c -eq '|' -and -not $double) {
                # Ohne Quelle davor endet hier eine Untershell: (...) | x
                if ($source) { $source.PipeTo = $segment; $segment.PipeFrom = $source } else { $Context.GroupPipe = $true }
                $afterPipe = $true
                if ($start + 1 -lt $text.Length -and $text[$start + 1] -eq '&') { $Context.Pos++ }
            }
            $Context.Pos += if ($double) { 2 } else { 1 }
            continue
        } elseif ($c -eq '(') {
            if ($segment.Words.Count -gt 0) { $Context.Segments[$Context.SegmentCount++] = $segment; $segment = & $newSegment }
            $Context.Pos++
            if ($afterPipe) { $Context.GroupPipe = $true }
            Read-BashList $Context ')' ($Depth + 1)
        } else {
            $Context.Owner = $segment
            $word = Read-BashWord $Context $Closer $Depth
            $Context.Owner = $owner
            if ($word.End -eq $word.Start) { throw [System.FormatException]::new('Unerwartetes Zeichen') }
            # case ... in a) ...: die Klammer wuerde die Ersetzung zu frueh beenden
            if ($Closer -and $word.Value -ceq 'case') { throw [System.FormatException]::new('case in einer Ersetzung') }
            Add-BashWord -Segment $segment -Word $word
            $afterPipe = $false
        }
        if ($pending.Count -gt 0 -and $text.IndexOf([char]10, $start, $Context.Pos - $start) -ge 0) {
            throw [System.FormatException]::new('Zeilenumbruch vor dem Text eines Heredocs')
        }
    }
}

function Split-BashCommand {
    <#
    .SYNOPSIS
        Zerlegt einen Bash-Befehl in Segmente. Wirft eine Ausnahme, wenn der Text nicht sicher zerlegbar ist.
    .OUTPUTS
        PSCustomObject mit Segments (Words, Heredocs, PipeTo = Empfaenger und PipeFrom = Quelle der Pipe, Owner = umgebender Befehl, Shell = Untershell mit
        Parent, $null = keine),
        Comments (Bereiche als Start/Ende) und GroupPipe (Pipe an oder aus einer Untershell).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    $context = @{
        Text       = $Command
        Pos        = 0
        InBacktick = $false
        Dynamic    = $false
        Owner      = $null
        Shell      = $null
        GroupPipe  = $false
        Segments   = @{}
        SegmentCount = 0
        Comments   = [System.Collections.Generic.List[int[]]]::new()
        WordStops  = [char[]]" `t`n;&|<>()'`"\`$``"
        Redirect   = [regex]'\G(?:\d+|\{\w+\})?(?<op>&>>?|<<<|<<-?|<&|<>|>>|>&|>\||[<>]\(|[<>])'
        Delimiter  = [regex]'\G[ \t]*(?<word>(?:[^\s;&|<>()''"\\`$]|\\.|''[^''\n]*''|"[^"\n]*")+)'
        Simple     = $script:SimpleTokenPattern
        SlowUntil  = 0
        # Gemeinsame leere Listen: die meisten Woerter und Befehle haben keine Ersetzungen und Heredocs
        NoSubs     = [System.Collections.Generic.List[int[]]]::new()
        NoDocs     = [System.Collections.Generic.List[pscustomobject]]::new()
        Arithmetic = [regex]'\G\$\(\([^()''"`;\n]*\)\)'
    }
    Read-BashList $context '' 0
    $segments = @(for ($i = 0; $i -lt $context.SegmentCount; $i++) { $context.Segments[$i] })
    [pscustomobject]@{ Segments = $segments; Comments = $context.Comments; GroupPipe = $context.GroupPipe }
}

function Set-PlainSegmentInfo {
    <#
    .SYNOPSIS
        Setzt Info und IsPlain fuer einfache Datenbefehle (cat, cp, echo, git add ...) ohne Aufruf je Segment (#306).
    .DESCRIPTION
        Nur eine Abkuerzung: Get-BashSegmentInfo und Get-ExecutedKind kaemen zum selben Ergebnis. Einfach ist ein Segment,
        dessen erstes Wort hinter if, then, do usw. der Befehl ist (PlainIndex, -1 = nur fi oder done), ohne Heredoc und
        Here-String, und dessen Argumente nichts an der Einordnung als Datenbefehl aendern. Alles andere bleibt unberuehrt
        und geht den genauen Weg.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Aendert nur Objekte im Speicher')]
    param([AllowEmptyCollection()][object[]]$Segments)

    $known = @{}
    foreach ($segment in $Segments) {
        $words = $segment.Words
        if ($words.Count -eq 0 -or $segment.Heredocs.Count -gt 0) { continue }
        $first = $words[0]
        if ($first.Redirect -or $first.HereString -or $first.Quoted) { continue }
        $index = 0
        $name = $first.Value
        if ($name -cin 'fi', 'done') {
            if ($words.Count -gt 1) { continue }
            $index = -1
            $name = ''
        } else {
            while ($name -cin 'if', 'then', 'else', 'elif', 'do', 'while', 'until' -and $index + 1 -lt $words.Count) {
                $index++
                $name = if ($words[$index].Redirect -or $words[$index].HereString -or $words[$index].Quoted) { '' } else { $words[$index].Value }
            }
            if ($name -cne 'git' -and -not $script:PlainDataTable[$name]) { continue }
        }
        $isGit = $name -ceq 'git'
        $isPlain = $true
        $writes = $false
        foreach ($word in $words) {
            if ($word.HereString) { $isPlain = $false; break }
            if ($word.Redirect) {
                if ($word.Redirect -like '*>*' -and $word.Value -notmatch $script:HarmlessFilePattern) { $writes = $true }
            } elseif (($word.Quoted -and $word.Value -match '=') -or ($isGit -and $word.Value -match $script:GitSpecialPattern)) { $isPlain = $false; break }
        }
        if (-not $isPlain) { continue }
        $opens = $first.Value -cin 'if', 'while', 'until'
        $key = "$name $writes $opens"
        if (-not $known[$key]) {
            $known[$key] = [pscustomobject]@{ Kind = 'data'; Name = $name; WritesFile = $writes; Assigns = $index -lt 0; Exports = $false; Closes = $index -lt 0; Opens = $opens }
        }
        $segment.Info = $known[$key]
        $segment.IsPlain = $true
        $segment.PlainIndex = $index
    }
}

function Get-ParsedBashCommand {
    <#
    .SYNOPSIS
        Wie Split-BashCommand, merkt sich aber den zuletzt zerlegten Text samt Fehler. Mehrere Pruefungen desselben
        Befehls zerlegen ihn so nur einmal (#306). Fuer den ganzen Befehl, nicht fuer Text darin.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    if ($null -eq $script:ParsedBash -or $script:ParsedBash.Text -cne $Command) {
        $entry = @{ Text = $Command; Result = $null; Failure = '' }
        try {
            $entry.Result = Split-BashCommand -Command $Command
            Set-PlainSegmentInfo -Segments $entry.Result.Segments
        } catch { $entry.Failure = "$($_.Exception.Message)" }
        $script:ParsedBash = $entry
    }
    if ($null -eq $script:ParsedBash.Result) { throw [System.FormatException]::new($script:ParsedBash.Failure) }
    $script:ParsedBash.Result
}

# --- Loeschziele --------------------------------------------------------------

function Get-RemoveOption {
    <#
    .SYNOPSIS
        Liefert fuer ein Optionswort von rm, ob es rekursiv (r) und erzwungen (f) enthaelt, als Text aus r und f.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Word)

    if ($Word -match '^--(?<name>[a-z-]+)') {
        if ('recursive'.StartsWith($Matches['name'])) { return 'r' }
        if ('force'.StartsWith($Matches['name'])) { return 'f' }
        return ''
    }
    # Nur echte Kurzoptionen: -Force und -Recurse aus PowerShell prueft Test-PowerShellRootDelete
    if ($Word -cnotmatch '^-[rRfivdI]+$') { return '' }
    "$(if ($Word -match 'r') { 'r' })$(if ($Word -cmatch 'f') { 'f' })"
}

function Find-RootDelete {
    <#
    .SYNOPSIS
        Sucht in den Woertern eines echten Befehls rm mit rekursiv und erzwungen (in jeder Schreibweise) und
        prueft jedes Ziel. Liefert den Musternamen oder ''. Jedes Wort wird nur einmal gelesen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Words)

    for ($i = 0; $i -lt $Words.Count; $i++) {
        if ($Words[$i] -notmatch '(?:^|[\\/])rm(?:\.exe)?$') { continue }
        $options = ''
        $optionsDone = $false
        $targets = [System.Collections.Generic.List[string]]::new()
        for ($i++; $i -lt $Words.Count; $i++) {
            $word = $Words[$i]
            if ($optionsDone -or -not $word.StartsWith('-')) { if ($word) { $targets.Add($word) } }
            elseif ($word -eq '--') { $optionsDone = $true }
            else { $options += Get-RemoveOption -Word $word }
        }
        if (-not ($options.Contains('r') -and $options.Contains('f'))) { continue }
        foreach ($target in $targets) {
            $name = Get-RootDeleteTarget -Target $target
            if ($name) { return $name }
        }
    }
    ''
}

function Find-RootDeleteText {
    <#
    .SYNOPSIS
        Sucht dasselbe in freiem Text. Hier zaehlt nur das erste Ziel direkt hinter den Optionen, sonst waere jeder
        Schraegstrich in einem Satz ("rm -rf im Cleanup / Teardown") ein Ziel. Liest jedes Wort hoechstens zweimal.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)

    # 2>&1 und &> sind keine Trenner
    foreach ($call in (($Text -replace '([<>])&', '$1' -replace '&>', '>') -split '[;|&\r\n]+')) {
        if (-not $call.Contains('rm')) { continue }
        $words = @($call -split '\s+' | Where-Object { $_ })
        for ($i = 0; $i -lt $words.Count; $i++) {
            # Vor dem Namen koennen Klammern, Anfuehrungszeichen oder ein \n haengen
            if ($words[$i] -notmatch '(?:^|[^\w.-]|\\[nrt])rm(?:\.exe)?["'']*$') { continue }
            $options = ''
            $target = ''
            for ($j = $i + 1; $j -lt $words.Count; $j++) {
                $word = $words[$j]
                if ($word -match '^\d*[<>]') { if ($word -match '[<>]$') { $j++ }; continue }
                if ($word -match '^\\?(?<quote>["''])' -and $word.IndexOf($Matches['quote'], $Matches[0].Length) -lt 0) {
                    # "/c/Program Files/x": bis zum schliessenden Zeichen zusammensetzen
                    $quote = $Matches['quote']
                    $limit = [math]::Min($j + 20, $words.Count)
                    for ($k = $j + 1; $k -lt $limit; $k++) {
                        if ($words[$k].Contains($quote)) { $word = $words[$j..$k] -join ' '; break }
                    }
                }
                $word = $word -replace '\\?["'']', ''
                if ($word -eq '--') { continue }
                if ($word.StartsWith('-')) { $options += Get-RemoveOption -Word $word; continue }
                $target = ($word -split '[<>]', 2)[0]
                # $(pwd) behaelt seine Klammer
                if ($target -notmatch '^\$\([^)]*\)$') { $target = $target.TrimEnd(')', '`', ',', ']') }
                if (-not $target.Contains('{')) { $target = $target.TrimEnd('}') }
                if ($target) { break }
            }
            $i = $j - 1
            if (-not $target -or -not ($options.Contains('r') -and $options.Contains('f'))) { continue }
            $name = Get-RootDeleteTarget -Target $target
            # Text aus printf oder $'...': \n hinter dem Ziel gehoert nicht zum Pfad
            if (-not $name -and $target -match '^(?<path>[/~$].*?)\\[nrt]') { $name = Get-RootDeleteTarget -Target $Matches['path'] }
            if ($name) { return $name }
        }
    }
    ''
}

# --- Daten oder Befehl ----------------------------------------------------------

function Get-BashCommandIndex {
    <#
    .SYNOPSIS
        Liefert die Stelle des eigentlichen Befehls in den Argumentwoertern eines Segments: hinter
        Schluesselwoertern, Zuweisungen und vorangestellten Befehlen ohne eigene Optionen. -1 = kein Befehl.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowEmptyCollection()][object[]]$Words)

    $wrapper = ''
    for ($i = 0; $i -lt $Words.Count; $i++) {
        $value = $Words[$i].Value
        if ($value -cmatch $script:KeywordPattern) { continue }
        if ($value -match '^[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=') { continue }
        if ($value -cin $script:WrapperCommands) { $wrapper = $value; continue }
        if ($wrapper -eq 'timeout' -and $value -match '^[\d.]+[smhd]?$') { continue }
        return $i
    }
    -1
}

function Get-CommandKind {
    <#
    .SYNOPSIS
        Ordnet einen Befehl ein: 'data' (fuehrt Text nachweislich nicht aus), 'executor' (fuehrt Text aus: Shell, eval,
        ssh, xargs, Interpreter, Skriptdatei, dynamischer Name) oder 'unknown' (jedes andere Programm).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Name, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    if (-not $Name -or $Name -match '\$') { return 'executor' }
    $leaf = $Name -replace '^/(?:usr/)?(?:local/)?bin/', ''
    if ($leaf -match '[\\/]') {
        # Ein Pfad zu einer .exe ist ein Programm, jeder andere eine Skriptdatei
        if ($leaf -notmatch '\.exe$') { return 'executor' }
        $leaf = ($leaf -split '[\\/]')[-1]
    }
    $leaf = $leaf -replace '\.exe$', ''
    if ($leaf -in $script:ShellCommands -or $leaf -in $script:ExecutorCommands -or $leaf -match '\.(?:sh|ps1|cmd|bat|py)$') { return 'executor' }
    if ($leaf -match $script:InterpreterPattern) {
        # Ein Modul (python -m pytest) oder die Versionsabfrage ist ein Programm, alles andere fuehrt Text aus
        if ($Arguments.Count -gt 0 -and $Arguments[0] -cmatch '^(?:-m|-V|-v|--version)$') { return 'unknown' }
        if ($leaf -match '^py' -and $Arguments.Count -eq 2 -and $Arguments[0] -ceq '-c' -and $Arguments[1] -cmatch $script:PrintOnlyPattern) { return 'data' }
        return 'executor'
    }
    if ($leaf -cin $script:DataCommands) { return 'data' }
    $isData = switch -CaseSensitive ($leaf) {
        'sed' { -not ($Arguments -cmatch '^(?:-[a-zA-Z]*f|--file)|^\d*e\s|[/|#,][gpimMI\d]*e[gpimMI\d]*\s*(?:;|$)') }
        'awk' { -not ($Arguments -cmatch '^-[a-z]*f|system|getline|\|') }
        'find' { -not ($Arguments -match '^-(?:exec|ok)') }
        'gh' { $Arguments.Count -gt 0 -and $Arguments[0] -cin $script:GitHubDataCommands }
        'git' {
            $safe = -not ($Arguments -match $script:GitExecutePattern)
            for ($i = 0; $i -lt $Arguments.Count; $i++) {
                if ($Arguments[$i] -ceq '-c' -and ($i + 1 -ge $Arguments.Count -or $Arguments[$i + 1] -notmatch $script:GitSafeConfigPattern)) { $safe = $false }
            }
            $safe
        }
        default { $false }
    }
    if ($isData) { return 'data' }
    # sudo -u x bash, docker exec box sh: die Shell steht hinter eigenen Optionen
    foreach ($argument in $Arguments) { if (($argument -replace '^.*[\\/]', '' -replace '\.exe$', '') -cin $script:ShellCommands) { return 'executor' } }
    'unknown'
}

function Get-PlainTextIndex {
    <#
    .SYNOPSIS
        Liefert die Stelle eines Arguments, das ein Programm nur als Text liest, sonst -1 (#315).
    .DESCRIPTION
        dotnet test --filter "..." ist ein Suchausdruck, claude -p "Was ...?" ohne weitere Optionen eine Frage. Eine Aufforderung
        an claude und jede weitere Option (--dangerously-skip-permissions) zaehlen nicht dazu: der Assistent koennte den
        Befehl aus dem Text ausfuehren.
    .PARAMETER Words
        Name und Argumente mit Value und Dynamic.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowEmptyCollection()][object[]]$Words)

    $index = -1
    if ($Words.Count -eq 3 -and $Words[0].Value -ceq 'claude' -and $Words[1].Value -cin '-p', '--print' -and $Words[2].Value -match $script:QuestionPattern) { $index = 2 }
    elseif ($Words.Count -gt 3 -and $Words[0].Value -ceq 'dotnet' -and $Words[1].Value -ceq 'test') {
        for ($i = 2; $i + 1 -lt $Words.Count -and $Words[$i].Value -cne '--'; $i++) { if ($Words[$i].Value -ceq '--filter') { $index = $i + 1; break } }
    }
    if ($index -ge 0 -and ($Words[$index].Dynamic -or $Words[$index].Value -match '[$`]')) { return -1 }
    $index
}

function Get-BashSegmentInfo {
    <#
    .SYNOPSIS
        Ordnet ein Segment ein und stellt fest, ob es Text weitergibt.
    .OUTPUTS
        PSCustomObject mit Kind (data, executor, unknown), Name, Assigns (Text landet in einer Variable),
        WritesFile (Ausgabe geht in eine Datei, die ein Programm ausfuehren koennte), Closes (Ende einer Gruppe),
        Opens (Anfang einer Gruppe).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)]$Segment, [Parameter(Mandatory)][string]$Text)

    $words = @(foreach ($word in $Segment.Words) { if (-not $word.Redirect) { $word } })
    $files = @(foreach ($word in $Segment.Words) { if ($word.Redirect -like '*>*') { $word.Value } })
    $index = if ($words.Count -gt 0 -and $words[0].Value -cmatch $script:PlainCommandPattern) { 0 } else { Get-BashCommandIndex -Words $words }
    $name = if ($index -ge 0) { $words[$index].Value } else { '' }
    $arguments = [string[]]@(if ($index -ge 0) { for ($i = $index + 1; $i -lt $words.Count; $i++) { $words[$i].Value } })
    $kind = if ($index -lt 0 -or $script:DataCommandTable[$name]) { 'data' } else { Get-CommandKind -Name $name -Arguments $arguments }

    if ($kind -eq 'executor' -and $name -match $script:InterpreterPattern -and $Segment.Heredocs.Count -gt 0 -and
        (($arguments -join ' ') -cmatch '^(?:(?:-[uBIEsSq]+|-\d[\d.]*|-[XW] ?[\w:=.]+|--input-type[= ]\w+)(?: |$))*(?:-(?: |$)|$)')) {
        # Skript per Heredoc, das selbst keine Befehle ausfuehrt: python - <<'EOF'
        $kind = 'data'
        foreach ($doc in $Segment.Heredocs) {
            if ($Text.Substring($doc.Start, $doc.End - $doc.Start) -match $script:ScriptExecutePattern) { $kind = 'executor' }
        }
    }
    if ($kind -eq 'data') {
        for ($i = 0; $i -lt $words.Count; $i++) {
            if (-not $words[$i].Quoted -or $words[$i].Value -notmatch '\s') { continue }
            # GIT_EDITOR='...' git commit oder export GIT_EDITOR='...': ein Befehl koennte den Wert ausfuehren
            if ($i -lt $index -or $words[$i].Value -match '^(?:GIT_\w+|\w*(?:EDITOR|PAGER|COMMAND))=') { $kind = 'unknown' }
        }
    }
    if ($name -ceq 'tee') { foreach ($argument in $arguments) { if (-not $argument.StartsWith('-')) { $files += $argument } } }
    if ($name -ceq 'sed' -and ($arguments -cmatch '^(?:-[a-zA-Z]*i|--in-place)')) {
        # sed -i schreibt in seine Dateien. Ohne -e ist das erste Argument das Skript.
        $hasScript = [bool]($arguments -cmatch '^(?:-[a-zA-Z]*e$|--expression)')
        for ($i = 0; $i -lt $arguments.Count; $i++) {
            if ($arguments[$i] -cmatch '^(?:-[a-zA-Z]*e|--expression)$') { $i++; continue }
            if (-not $arguments[$i] -or $arguments[$i].StartsWith('-')) { continue }
            if ($hasScript) { $files += $arguments[$i] } else { $hasScript = $true }
        }
    }
    $writes = $false
    foreach ($file in $files) { if ($file -notmatch $script:HarmlessFilePattern) { $writes = $true } }
    $firstWord = if ($words.Count -gt 0) { $words[0].Value } else { '' }
    [pscustomobject]@{
        Kind = $kind; Name = $name; WritesFile = $writes
        Assigns = ($index -lt 0 -and $words.Count -gt 0) -or $name -cin $script:AssigningCommands
        Exports = $name -cin 'export', 'declare'
        Closes = $words.Count -eq 0 -or $firstWord -cin '}', 'done', 'fi', 'esac'
        Opens = $firstWord -cin '{', 'while', 'until', 'if', 'for', 'case'
    }
}

function Set-BashDataFlag {
    <#
    .SYNOPSIS
        Setzt je Segment Info und Exempt: Text eines Daten-Segments wird von der Textpruefung ausgenommen.
    .DESCRIPTION
        Ein Daten-Segment (git commit, gh, grep, echo ...) ist fuer sich ausgenommen. Ausnahmen:
        - Ein bekannter Textausfuehrer irgendwo im Befehl hebt alles auf.
        - Die Ausgabe geht per Pipe, Datei, Variable oder $(...) an ein Programm, das sie ausfuehren koennte.
        Ein unbekanntes Programm an anderer Stelle hebt nichts auf.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Aendert nur Objekte im Speicher')]
    param([Parameter(Mandatory)][pscustomobject]$Parsed, [Parameter(Mandatory)][string]$Text)

    $segments = $Parsed.Segments
    $hasExecutor = $false; $hasUnknown = $false; $usesVariable = $false; $groupFlow = $Parsed.GroupPipe
    foreach ($segment in $segments) {
        if (-not $segment.Info) { $segment.Info = Get-BashSegmentInfo -Segment $segment -Text $Text }
        $info = $segment.Info
        if ($info.Kind -eq 'executor') { $hasExecutor = $true }
        if ($info.Kind -eq 'unknown') {
            $hasUnknown = $true
            foreach ($word in $segment.Words) { if ($word.Value.Contains('$')) { $usesVariable = $true } }
            if ($segment.Heredocs.Count -gt 0) { $usesVariable = $true }
        }
    }
    if ($hasExecutor) { return }
    foreach ($segment in $segments) {
        $next = $segment.PipeTo
        if ($segment.Info.Closes -and ($next -or $segment.Info.WritesFile)) { $groupFlow = $true }
        if ($next -and $next.Info -and $next.Info.Opens) { $groupFlow = $true }
    }
    if ($groupFlow -and $hasUnknown) { return }

    # Empfaenger einer Pipe stehen hinter ihrer Quelle: rueckwaerts ist der Empfaenger schon bewertet
    for ($i = $segments.Count - 1; $i -ge 0; $i--) {
        $segment = $segments[$i]
        $next = $segment.PipeTo
        $segment.Safe = $segment.Info.Kind -eq 'data' -and
            (-not $next -or $next.Safe) -and
            -not ($segment.Info.WritesFile -and $hasUnknown) -and
            -not ($segment.Info.Assigns -and $usesVariable) -and
            -not ($segment.Info.Exports -and $hasUnknown)
    }
    foreach ($segment in $segments) {
        # $(...) gibt seine Ausgabe an den umgebenden Befehl weiter (hoechstens 30 Ebenen)
        $exempt = $segment.Safe
        for ($owner = $segment.Owner; $exempt -and $owner; $owner = $owner.Owner) { $exempt = $owner.Safe }
        $segment.Exempt = $exempt
    }
}

function Hide-TextRange {
    <#
    .SYNOPSIS
        Ersetzt einen Bereich ausser den Teilbereichen Keep durch ein Fuellzeichen, Zeilenumbrueche bleiben.
    #>
    [CmdletBinding()]
    param([char[]]$Chars, [int]$Start, [int]$End, [AllowEmptyCollection()][System.Collections.Generic.List[int[]]]$Keep, [char]$Fill)

    $position = $Start
    $bounds = [System.Collections.Generic.List[int[]]]::new()
    if ($Keep) { $bounds.AddRange($Keep) }
    $bounds.Add(@($End, $End))
    foreach ($range in $bounds) {
        for (; $position -lt $range[0]; $position++) { if ($Chars[$position] -ne "`n") { $Chars[$position] = $Fill } }
        $position = $range[1]
    }
}

# --- Commit-Nummern (#278) ---------------------------------------------------------

function Test-RevisionCommand {
    <#
    .SYNOPSIS
        Prueft, ob eine lange Hexfolge in diesem Befehl eine Commit-Nummer ist: git und gh, ausser den Unterbefehlen,
        die Geheimnisse oder freie Werte entgegennehmen (git config, git credential, gh secret, gh auth ...).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Name, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    $tool = ($Name -split '[\\/]')[-1] -replace '\.exe$', ''
    if ($tool -notin 'git', 'gh') { return $false }
    $withValue = if ($tool -eq 'git') { '-C', '-c', '--git-dir', '--work-tree', '--namespace' } else { '-R', '--repo' }
    $denied = if ($tool -eq 'git') { 'config', 'credential' } else { 'secret', 'variable', 'auth', 'ssh-key', 'gpg-key', 'codespace', 'cs' }
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        if ($Arguments[$i] -cin $withValue) { $i++; continue }
        if ($Arguments[$i].StartsWith('-')) { continue }
        if ($Arguments[$i] -in $denied -or $Arguments[$i] -notmatch '^[\w-]+$') { return $false }
        # gh api repos/o/r/actions/secrets/X ist dasselbe wie gh secret
        return -not ($tool -eq 'gh' -and $Arguments[$i] -eq 'api' -and ($Arguments -match '/(?:secrets|variables)(?:[/?#]|$)'))
    }
    $false
}

function Get-RevisionVariableName {
    <#
    .SYNOPSIS
        Liefert die Variablen, deren Wert als Commit-Nummer gilt: git bekommt sie als Argument, der Name enthaelt kein
        Schluesselwort, und kein Argument setzt sie in eine Adresse oder Kopfzeile ein (https://$X@host).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    $keyword = (Get-HexRule).Keyword
    $used = [System.Collections.Generic.HashSet[string]]::new()
    $refused = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($argument in $Arguments) {
        $isAddress = $argument -match '://|header'
        foreach ($match in [regex]::Matches($argument, '\$\{?(\w+)')) { $null = if ($isAddress) { $refused.Add($match.Groups[1].Value) } else { $used.Add($match.Groups[1].Value) } }
    }
    foreach ($name in $used) { if (-not $refused.Contains($name) -and $name -notmatch $keyword) { $name } }
}

function Get-RevisionCommandRange {
    <#
    .SYNOPSIS
        Liefert die Bereiche eines Befehls, die zu den Argumenten von git oder gh gehoeren (Test-RevisionCommand).
        Wirft eine Ausnahme, wenn der Befehl nicht sicher zerlegbar ist.
    .DESCRIPTION
        Dazu zaehlen Nachrichten und Heredocs, auch als "$(cat <<'EOF' ...)". Ein anderer Befehl in $(...) gehoert
        nicht dazu, ebenso wenig Zuweisungen davor, Umleitungsziele und Kommentare.
        Zusaetzlich: der Wert einer einfachen Zuweisung oder Schleifenliste, wenn git die Variable bekommt
        (OLD=<sha>; git diff $OLD). Der Wert muss allein aus der Commit-Nummer oder einem Bereich bestehen.
    .OUTPUTS
        PSCustomObject mit Start und End, ueberschneidungsfrei.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell)

    $revision = '^[a-fA-F0-9]{40,64}(?:\.{2,3}[a-fA-F0-9]{40,64})?$'
    $gitArguments = [System.Collections.Generic.List[string]]::new()
    if ($PowerShell) {
        # Sehr viele Klammern: Schutz vor Stapelueberlauf im Parser
        if (($Command -replace '[^({\[]', '').Length -gt 2000) { throw [System.FormatException]::new('Zu viele Klammern') }
        $tokens = $null; $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -gt 0) { throw [System.FormatException]::new('Nicht zerlegbar') }
        foreach ($call in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $values = [string[]]@(foreach ($el in $call.CommandElements) { if ($el.PSObject.Properties['Value']) { "$($el.Value)" } else { $el.Extent.Text } })
            if (-not (Test-RevisionCommand -Name "$($call.GetCommandName())" -Arguments @($values | Select-Object -Skip 1))) { continue }
            $isGit = $call.GetCommandName() -match '(?:^|[\\/])git(?:\.exe)?$'
            foreach ($el in ($call.CommandElements | Select-Object -Skip 1)) {
                if ($isGit) { $gitArguments.Add($el.Extent.Text) }
                $inner = [System.Collections.Generic.List[int[]]]::new()
                $last = -1
                foreach ($nested in $el.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    if ($nested.Extent.StartOffset -lt $last) { continue }
                    $last = $nested.Extent.EndOffset
                    $inner.Add(@($nested.Extent.StartOffset, $last))
                }
                Get-RemainingRange -Start $el.Extent.StartOffset -End $el.Extent.EndOffset -Without $inner
            }
        }
        $names = @(Get-RevisionVariableName -Arguments $gitArguments)
        if ($names.Count -eq 0) { return }
        foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -or $n -is [System.Management.Automation.Language.ForEachStatementAst] }, $true)) {
            $isLoop = $node -is [System.Management.Automation.Language.ForEachStatementAst]
            $variable = if ($isLoop) { $node.Variable } else { $node.Left -as [System.Management.Automation.Language.VariableExpressionAst] }
            if (-not $variable -or $variable.VariablePath.UserPath -notin $names) { continue }
            $source = if ($isLoop) { $node.Condition } else { $node.Right }
            if ($source.Find({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -or $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) { continue }
            foreach ($text in $source.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) {
                if ($text.Value -match $revision) { [pscustomobject]@{ Start = $text.Extent.StartOffset; End = $text.Extent.EndOffset } }
            }
        }
        return
    }

    $belongs = [System.Collections.Generic.Dictionary[object, int]]::new()
    $segments = (Get-ParsedBashCommand -Command $Command).Segments
    $parts = foreach ($segment in $segments) {
        $words = @(foreach ($word in $segment.Words) { if (-not $word.Redirect) { $word } })
        $index = Get-BashCommandIndex -Words $words
        $name = if ($index -ge 0) { $words[$index].Value } else { '' }
        $first = if ($index -ge 0) { $words[$index].Start } else { 0 }
        if ($index -ge 0 -and (Test-RevisionCommand -Name $name -Arguments @($words | Select-Object -Skip ($index + 1) | ForEach-Object { $_.Value }))) { $belongs[$segment] = $first }
        [pscustomobject]@{ Segment = $segment; Words = $words; Index = $index; Name = $name; First = $first }
    }
    foreach ($part in $parts) {
        $segment = $part.Segment
        if (-not $belongs.ContainsKey($segment)) {
            # git commit -m "$(cat <<'EOF' ...)": der Text gehoert zum umgebenden Befehl
            $owner = $segment.Owner
            if ($part.Name -cnotin 'cat', 'echo', 'printf' -or $segment.PipeTo -or -not $owner) { continue }
            if (-not $belongs.ContainsKey($owner) -or $part.First -lt $belongs[$owner]) { continue }
        }
        $isGit = $part.Name -match '(?:^|[\\/])git(?:\.exe)?$'
        for ($i = $part.Index; $i -lt $part.Words.Count; $i++) {
            if ($isGit) { $gitArguments.Add($part.Words[$i].Value) }
            Get-RemainingRange -Start $part.Words[$i].Start -End $part.Words[$i].End -Without $part.Words[$i].Subs
        }
        foreach ($doc in $segment.Heredocs) { Get-RemainingRange -Start $doc.Start -End $doc.End -Without $doc.Subs }
    }
    $names = @(Get-RevisionVariableName -Arguments $gitArguments)
    if ($names.Count -eq 0) { return }
    foreach ($part in $parts) {
        $words = $part.Words
        if ($part.Index -lt 0) {
            # Nur Zuweisungen: OLD=<sha> NEW=<sha>
            foreach ($word in $words) {
                if ($word.Value -match '^(\w+)=(.*)$' -and $Matches[1] -cin $names -and $Matches[2] -match $revision) { [pscustomobject]@{ Start = $word.Start; End = $word.End } }
            }
        } elseif ($part.Name -ceq 'for' -and $words.Count -gt $part.Index + 3 -and $words[$part.Index + 1].Value -cin $names -and $words[$part.Index + 2].Value -ceq 'in') {
            foreach ($word in ($words | Select-Object -Skip ($part.Index + 3))) { if ($word.Value -match $revision) { [pscustomobject]@{ Start = $word.Start; End = $word.End } } }
        }
    }
}

function Get-RemainingRange {
    <#
    .SYNOPSIS
        Liefert einen Bereich ohne die enthaltenen Teilbereiche (aufsteigend sortiert).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([int]$Start, [int]$End, [AllowNull()][AllowEmptyCollection()][System.Collections.Generic.List[int[]]]$Without)

    foreach ($range in $Without) {
        if ($range[0] -gt $Start) { [pscustomobject]@{ Start = $Start; End = $range[0] } }
        $Start = [math]::Max($Start, $range[1])
    }
    if ($End -gt $Start) { [pscustomobject]@{ Start = $Start; End = $End } }
}

# --- Einstieg --------------------------------------------------------------------

function Find-ExecutedRootDelete {
    <#
    .SYNOPSIS
        Prueft Text, den eine Shell ausfuehrt (bash -c "...", eval, ssh, Heredoc), wie einen eigenen Befehl.
        Nicht zerlegbar: bisherige Textpruefung.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text, [int]$Depth)

    if ($Depth -gt 3 -or -not $Text.Contains('rm')) { return '' }
    try { $parsed = Split-BashCommand -Command $Text } catch { return (Find-DestructiveText -Text $Text) }
    Find-SegmentRootDelete -Segments $parsed.Segments -Text $Text -Depth $Depth
}

function Find-SegmentRootDelete {
    <#
    .SYNOPSIS
        Prueft alle Ziele von rm in echten Segmenten, auch in Text, den ein Segment an eine Shell gibt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][object[]]$Segments, [AllowEmptyString()][string]$Text, [int]$Depth = 0)

    foreach ($segment in $Segments) {
        $hasRemove = $false
        foreach ($word in $segment.Words) { if ($word.Value.Length -lt 2) { continue }; if ($word.Value -match 'rm(?:\.exe)?$') { $hasRemove = $true; break } }
        if ($hasRemove) {
            $name = Find-RootDelete -Words @(foreach ($word in $segment.Words) { if (-not $word.Redirect) { $word.Value } })
            if ($name) { return $name }
        }
        if (-not $segment.Info) { $segment.Info = Get-BashSegmentInfo -Segment $segment -Text $Text }
    }
    foreach ($segment in $Segments) {
        $runs = $segment.Info.Kind -eq 'executor' -and $segment.Info.Name -notmatch $script:InterpreterPattern
        $feeds = $segment.PipeTo -and $segment.PipeTo.Info -and $segment.PipeTo.Info.Kind -eq 'executor'
        if (-not $runs -and -not $feeds) { continue }
        foreach ($word in $segment.Words) {
            if ($word.Quoted -and $word.Value -match '\s') { $name = Find-ExecutedRootDelete -Text $word.Value -Depth ($Depth + 1); if ($name) { return $name } }
        }
        foreach ($doc in $segment.Heredocs) {
            $name = Find-ExecutedRootDelete -Text $Text.Substring($doc.Start, $doc.End - $doc.Start) -Depth ($Depth + 1)
            if ($name) { return $name }
        }
    }
    ''
}

function Get-PowerShellScan {
    <#
    .SYNOPSIS
        Dasselbe fuer das PowerShell-Werkzeug, zerlegt mit dessen Parser (ParseInput fuehrt nichts aus).
    .DESCRIPTION
        Ausgeblendet werden Kommentare und konstante Zeichenketten von git commit, gh, Select-String, Write-Output und
        aehnlichen Befehlen, mit denselben Ausnahmen wie in Set-BashDataFlag. Bei Parsefehlern nichts.
    .OUTPUTS
        PSCustomObject mit Name (Musternamen oder '') und Text (fuer die Textpruefung).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Command)

    $result = [pscustomobject]@{ Name = ''; Text = $Command }
    # Sehr viele Klammern: Schutz vor Stapelueberlauf im Parser
    if (($Command -replace '[^({\[]', '').Length -gt 2000) { return $result }
    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { return $result }

    $chars = $Command.ToCharArray()
    foreach ($token in $tokens) {
        if ($token.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment) { Hide-TextRange $chars $token.Extent.StartOffset $token.Extent.EndOffset $null ' ' }
    }
    $calls = [System.Collections.Generic.Dictionary[object, object]]::new()
    $order = [System.Collections.Generic.List[object]]::new()
    $hasExecutor = $false; $hasUnknown = $false
    foreach ($call in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $values = [string[]]@(foreach ($el in $call.CommandElements) { if ($el.PSObject.Properties['Value']) { "$($el.Value)" } else { $el.Extent.Text } })
        $name = Find-RootDelete -Words $values
        if ($name) { $result.Name = $name; return $result }
        $commandName = "$($call.GetCommandName())"
        $arguments = [string[]]@($values | Select-Object -Skip 1)
        $kind = if ($commandName -in $script:PowerShellDataCommands) { 'data' }
        elseif (Test-ExecutesTextName -Name $commandName) { 'executor' }
        else { Get-CommandKind -Name $commandName.ToLowerInvariant() -Arguments $arguments }
        if ($kind -eq 'executor') {
            $hasExecutor = $true
            foreach ($value in $values) {
                if ($value -match '\s') { $name = Find-ExecutedRootDelete -Text $value -Depth 1; if ($name) { $result.Name = $name; return $result } }
            }
        } elseif ($kind -eq 'unknown') { $hasUnknown = $true }
        $calls[$call] = $kind
        $order.Add($call)
    }
    if (-not $hasExecutor) {
        foreach ($call in $order) {
            if ($calls[$call] -ne 'data') { continue }
            $safe = $true
            $pipeline = $call.Parent -as [System.Management.Automation.Language.PipelineAst]
            # Nur die direkt folgende Stufe ansehen und bei mehr als 20 Stufen nichts ausblenden (linear)
            if ($pipeline -and $pipeline.PipelineElements.Count -gt 1) {
                if ($pipeline.PipelineElements.Count -gt 20) { $safe = $false }
                else { foreach ($stage in $pipeline.PipelineElements) { if (-not $calls.ContainsKey($stage) -or $calls[$stage] -ne 'data') { $safe = $false } } }
            }
            foreach ($redirection in $call.Redirections) {
                if ($redirection -is [System.Management.Automation.Language.FileRedirectionAst] -and $hasUnknown -and
                    $redirection.Location.Extent.Text -ne '$null' -and $redirection.Location.Extent.Text.Trim('"', "'") -notmatch $script:HarmlessFilePattern) { $safe = $false }
            }
            # Ausgabe in einer Variable oder als Argument eines anderen Befehls
            for ($parent = $call.Parent; $safe -and $parent; $parent = $parent.Parent) {
                # (echo '...') | x: die Klammer gibt die Ausgabe an die naechste Stufe weiter (#315)
                if ($parent -ne $pipeline -and $parent -is [System.Management.Automation.Language.PipelineAst] -and $parent.PipelineElements.Count -gt 1 -and
                    @($parent.PipelineElements | Select-Object -Skip 1 | Where-Object { -not $calls.ContainsKey($_) -or $calls[$_] -ne 'data' }).Count -gt 0) { $safe = $false }
                if ($parent -is [System.Management.Automation.Language.AssignmentStatementAst] -or
                    $parent -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -or
                    ($calls.ContainsKey($parent) -and $calls[$parent] -ne 'data')) { $safe = $false }
            }
            if (-not $safe) { continue }
            foreach ($el in $call.CommandElements) {
                if (Test-QuotedConstantString -Ast $el) { Hide-TextRange $chars $el.Extent.StartOffset $el.Extent.EndOffset $null '_' }
            }
        }
        $unknown = @(foreach ($call in $order) { if ($calls[$call] -eq 'unknown') { $call } })
        # Nur, wenn der Aufruf fuer sich steht: keine Pipe, Umleitung, Zuweisung oder Klammer
        if ($unknown.Count -eq 1 -and "$($unknown[0].GetCommandName())" -cin 'dotnet', 'claude' -and $unknown[0].Redirections.Count -eq 0 -and
            $unknown[0].Parent.PipelineElements.Count -eq 1 -and $unknown[0].Parent.Parent -is [System.Management.Automation.Language.NamedBlockAst]) {
            $elements = $unknown[0].CommandElements
            $index = Get-PlainTextIndex -Words @(foreach ($el in $elements) {
                    $isConstant = $el -is [System.Management.Automation.Language.StringConstantExpressionAst] -or (Test-QuotedConstantString -Ast $el)
                    [pscustomobject]@{ Value = if ($isConstant) { $el.Value } else { $el.Extent.Text }; Dynamic = -not $isConstant }
                })
            if ($index -ge 0) { Hide-TextRange $chars $elements[$index].Extent.StartOffset $elements[$index].Extent.EndOffset $null '_' }
        }
    }
    $result.Text = [string]::new($chars)
    $result
}

function Get-BashScan {
    <#
    .SYNOPSIS
        Zerlegt einen Bash-Befehl, prueft die echten Segmente und blendet Daten fuer die Textpruefung aus.
    .OUTPUTS
        PSCustomObject mit Name (Musternamen oder '') und Text (fuer die Textpruefung).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    if ($script:ScannedBash -and $script:ScannedBash.Text -ceq $Command) { return $script:ScannedBash.Result }
    $parsed = Get-ParsedBashCommand -Command $Command
    Set-BashDataFlag -Parsed $parsed -Text $Command
    $name = Find-SegmentRootDelete -Segments $parsed.Segments -Text $Command
    if ($name) { return [pscustomobject]@{ Name = $name; Text = $Command } }

    $chars = $Command.ToCharArray()
    $lineFeed = [char]10
    $fill = [char]'_'
    foreach ($comment in $parsed.Comments) { Hide-TextRange $chars $comment[0] $comment[1] $null ' ' }
    foreach ($segment in $parsed.Segments) {
        if ($segment.Info.Kind -eq 'unknown' -and $segment.Info.Name -cin 'dotnet', 'claude') {
            $words = @(foreach ($word in $segment.Words) { if (-not $word.Redirect) { $word } })
            $index = Get-PlainTextIndex -Words $words
            # Nur neben Datenbefehlen und nur, wenn die Ausgabe nicht in eine Datei, Gruppe oder Ersetzung geht
            if ($index -ge 0 -and -not $parsed.GroupPipe -and -not $segment.Owner -and -not $segment.Info.WritesFile -and
                @($parsed.Segments | Where-Object { $_.Info.Kind -ne 'data' }).Count -eq 1) {
                Hide-TextRange $chars $words[$index].Start $words[$index].End $null '_'
            }
        }
        # Ziele von rm mit Leerraum sind oben als Wort geprueft. Im Text zerfielen sie in falsche Ziele.
        $isRemove = $segment.Info.Name -ceq 'rm'
        if (-not $segment.Exempt -and -not $isRemove) { continue }
        foreach ($word in $segment.Words) {
            if (-not $word.Quoted -or -not ($segment.Exempt -or $word.Value -match '\s')) { continue }
            if ($word.Subs.Count -gt 0) { Hide-TextRange $chars $word.Start $word.End $word.Subs '_'; continue }
            # Wie Hide-TextRange, ohne Aufruf je Wort
            $stop = $word.End
            for ($i = $word.Start; $i -lt $stop; $i++) { if ($chars[$i] -ne $lineFeed) { $chars[$i] = $fill } }
        }
        if ($segment.Exempt) { foreach ($doc in $segment.Heredocs) { Hide-TextRange $chars $doc.Start $doc.End $doc.Subs '_' } }
    }
    $script:ScannedBash = @{ Text = $Command; Result = [pscustomobject]@{ Name = ''; Text = [string]::new($chars) } }
    $script:ScannedBash.Result
}

function Find-DestructiveShellCommand {
    <#
    .SYNOPSIS
        Sucht ein destruktives Kommando in einem Shell-Befehl und liefert den Musternamen oder ''.
        Wurzelziele fuer Remove-Item prueft Test-PowerShellRootDelete.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell)

    $text = $Command.Replace("`r`n", "`n")
    try {
        $scan = if ($PowerShell) { Get-PowerShellScan -Command $text } else { Get-BashScan -Command $text }
        if ($scan.Name) { return $scan.Name }
        $text = $scan.Text
    } catch {
        # Nicht sicher zerlegbar: bisherige Pruefung auf dem unveraenderten Text
        $name = Find-DestructiveText -Text $text
        if ($name) { return $name }
    }
    if (-not $PowerShell) { $text = $text.Replace("\`n", '  ') }

    # Netz: Textpruefung ueber den ganzen Befehl
    $name = Find-RootDeleteText -Text $text
    if ($name) { return $name }
    Find-DestructiveText -Text $text -WithoutRemove
}
