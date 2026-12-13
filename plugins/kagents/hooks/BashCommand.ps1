#Requires -Version 7.4
Set-StrictMode -Version Latest

<#
.SYNOPSIS
    Zerlegt Bash-Befehle und sucht darin destruktive Kommandos (#277).

.DESCRIPTION
    Wird nur vom destructive-command-guard geladen (nach HookHelpers.ps1). Fuehrt nie etwas aus.

    Vertrag des Zerlegers (Split-BashCommand):
    - Er liefert Segmente (einfache Befehle) mit Woertern ohne Anfuehrungszeichen, Heredocs und Kommentaren,
      jeweils mit Position im Text. Befehle in $(...), Backticks, <(...), (...) sind eigene Segmente.
    - Was er nicht sicher versteht, beendet er mit einer Ausnahme. Er raet nie.

    Regeln der Pruefung (Find-DestructiveShellCommand):
    - Die Textpruefung ueber den ganzen Befehl bleibt das Netz. Die Zerlegung prueft zusaetzlich die Woerter
      je Segment und blendet nur aus, was nachweislich Daten sind.
    - Daten (Text in Anfuehrungszeichen, Heredocs) werden nur ausgeblendet, wenn JEDER Befehl im ganzen Text auf der Liste
      der Befehle steht, die Text nicht ausfuehren. Ein unbekannter Befehl zaehlt als ausfuehrend.
    - Ausnahme oder nicht zerlegbar: die bisherige Textpruefung auf dem unveraenderten Text.
    - Schutz gegen Versehen, keine Sandbox gegen absichtliche Verschleierung.
#>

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
        $Subs.Add(@($start, $Context.Pos))
        return '$()'
    }
    $following = if ($start + 1 -lt $text.Length) { $text[$start + 1] } else { [char]' ' }
    if ($following -eq '(') {
        $arithmetic = $Context.Arithmetic.Match((Get-TextWindow $text $start 1000))
        if ($arithmetic.Success) { $Context.Pos += $arithmetic.Length; return '$()' }
        $Context.Pos += 2
        Read-BashList $Context ')' ($Depth + 1)
        $Subs.Add(@($start, $Context.Pos))
        return '$()'
    }
    if ($following -eq '{') { return (Read-BashBrace $Context $Subs $Depth $InQuote) }
    if (-not $InQuote -and $following -eq "'") {
        $end = $start + 2
        while ($true) {
            $end = $text.IndexOfAny([char[]]'\''', [math]::Min($end, $text.Length))
            if ($end -lt 0) { throw [System.FormatException]::new('Offenes Anfuehrungszeichen') }
            if ($text[$end] -eq "'") { break }
            $end += 2
        }
        $Context.Pos = $end + 1
        return $text.Substring($start + 2, $end - $start - 2)
    }
    $Context.Pos++
    if (-not $InQuote -and $following -eq '"') { return '' }
    '$'
}

function Read-BashWord {
    <#
    .SYNOPSIS
        Liest ein Wort bis zum naechsten Trennzeichen ausserhalb von Anfuehrungszeichen.
    .OUTPUTS
        PSCustomObject mit Value, Start, End, Quoted, Subs (Bereiche mit ausgefuehrten Befehlen), Redirect.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([hashtable]$Context, [string]$Closer, [int]$Depth, [string]$Redirect = '')

    $text = $Context.Text
    $start = $Context.Pos
    $value = [System.Text.StringBuilder]::new()
    $subs = [System.Collections.Generic.List[int[]]]::new()
    $quoted = $false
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
    [pscustomobject]@{ Value = $value.ToString(); Start = $start; End = $Context.Pos; Quoted = $quoted; Subs = $subs; Redirect = $Redirect }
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
        if (-not $doc.Literal) {
            while ($true) {
                $next = $text.IndexOfAny([char[]]'\$`', $Context.Pos)
                if ($next -lt 0 -or $next -ge $bodyEnd) { break }
                $Context.Pos = $next
                if ($text[$next] -eq '\') { $Context.Pos += 2 } else { $null = Read-BashExpansion $Context $subs $Depth $true }
                if ($Context.Pos -gt $bodyEnd) { throw [System.FormatException]::new('Ersetzung endet nicht im Heredoc') }
            }
        }
        $doc.Segment.Heredocs.Add([pscustomobject]@{ Start = $bodyStart; End = $bodyEnd; Subs = $subs })
        $Context.Pos = $after
    }
    $Pending.Clear()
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
    $newSegment = { [pscustomobject]@{ Words = [System.Collections.Generic.List[pscustomobject]]::new(); Heredocs = [System.Collections.Generic.List[pscustomobject]]::new() } }
    $segment = & $newSegment
    while ($true) {
        while ($Context.Pos -lt $text.Length -and $text[$Context.Pos] -in ' ', "`t") { $Context.Pos++ }
        $start = $Context.Pos
        $end = $start -ge $text.Length
        $c = if ($end) { [char]0 } else { $text[$start] }
        $closes = -not $end -and $Closer -and "$c" -eq $Closer

        # Ende eines Segments
        if ($end -or $closes -or $c -in "`n", ';', ')') {
            if ($segment.Words.Count -gt 0) { $Context.Segments.Add($segment); $segment = & $newSegment }
            if ($end -or $closes) {
                if ($end -and $Closer) { throw [System.FormatException]::new('Offene Ersetzung oder Untershell') }
                if ($pending.Count -gt 0) { throw [System.FormatException]::new('Heredoc ohne Text') }
                if ($closes) { $Context.Pos++ }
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
                Read-BashList $Context ')' ($Depth + 1)
                $segment.Words.Add([pscustomobject]@{ Value = '$()'; Start = $start; End = $start; Quoted = $false; Subs = [System.Collections.Generic.List[int[]]]::new(); Redirect = '' })
            } elseif ($operator -in '<<', '<<-') {
                $delimiter = $Context.Delimiter.Match((Get-TextWindow $text $Context.Pos 200))
                if (-not $delimiter.Success) { throw [System.FormatException]::new('Heredoc ohne Kennung') }
                $Context.Pos += $delimiter.Length
                $raw = $delimiter.Groups['word'].Value
                $name = $raw -replace '[''"\\]', ''
                $pending.Add([pscustomobject]@{ Delimiter = $name; Literal = $name -cne $raw; StripTabs = $operator -eq '<<-'; Segment = $segment })
                # Ein Segment nur aus einem Heredoc soll trotzdem zaehlen
                $segment.Words.Add([pscustomobject]@{ Value = $name; Start = $start; End = $start; Quoted = $false; Subs = [System.Collections.Generic.List[int[]]]::new(); Redirect = $operator })
                continue
            } else {
                while ($Context.Pos -lt $text.Length -and $text[$Context.Pos] -in ' ', "`t") { $Context.Pos++ }
                # <<< liefert Eingabetext wie ein Argument, alle anderen nennen eine Datei
                $word = Read-BashWord $Context $Closer $Depth $(if ($operator -eq '<<<') { '' } else { $operator })
                if ($word.End -eq $word.Start) { throw [System.FormatException]::new('Umleitung ohne Ziel') }
                $segment.Words.Add($word)
            }
        } elseif ($c -in '&', '|') {
            if ($segment.Words.Count -gt 0) { $Context.Segments.Add($segment); $segment = & $newSegment }
            $Context.Pos++
            continue
        } elseif ($c -eq '(') {
            if ($segment.Words.Count -gt 0) { $Context.Segments.Add($segment); $segment = & $newSegment }
            $Context.Pos++
            Read-BashList $Context ')' ($Depth + 1)
        } else {
            $word = Read-BashWord $Context $Closer $Depth
            if ($word.End -eq $word.Start) { throw [System.FormatException]::new('Unerwartetes Zeichen') }
            # case ... in a) ...: die Klammer wuerde die Ersetzung zu frueh beenden
            if ($Closer -and $word.Value -ceq 'case') { throw [System.FormatException]::new('case in einer Ersetzung') }
            $segment.Words.Add($word)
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
        PSCustomObject mit Segments (Words, Heredocs) und Comments (Bereiche als Start/Ende).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    $context = @{
        Text       = $Command
        Pos        = 0
        InBacktick = $false
        Segments   = [System.Collections.Generic.List[pscustomobject]]::new()
        Comments   = [System.Collections.Generic.List[int[]]]::new()
        WordStops  = [char[]]" `t`n;&|<>()'`"\`$``"
        Redirect   = [regex]'\G(?:\d+|\{\w+\})?(?<op>&>>?|<<<|<<-?|<&|<>|>>|>&|>\||[<>]\(|[<>])'
        Delimiter  = [regex]'\G[ \t]*(?<word>(?:[^\s;&|<>()''"\\`$]|\\.|''[^''\n]*''|"[^"\n]*")+)'
        Arithmetic = [regex]'\G\$\(\([^()''"`;\n]*\)\)'
    }
    Read-BashList $context '' 0
    [pscustomobject]@{ Segments = $context.Segments; Comments = $context.Comments }
}

# --- Loeschziele --------------------------------------------------------------

function Get-RootDeleteTarget {
    <#
    .SYNOPSIS
        Ordnet ein Ziel von rm einem Mustername zu, wenn es eine Wurzel oder ein Systemordner ist, sonst ''.
    .DESCRIPTION
        Blockiert: /, Laufwerkswurzel (/c, /mnt/c, C:/), das Heimatverzeichnis, jeder Ordner der ersten Ebene
        unter / (/etc, /usr, /home, /tmp ...), Benutzerordner (/home/x, /Users/x, /c/Users/x), die zweite Ebene
        der Systemordner (/etc/ssh, /usr/lib, /c/Windows/System32) sowie *, ./* und .*.
        Alles darunter ist erlaubt, z. B. /c/Temp/x, /tmp/x, ~/.cache/x. Auch '.', '..' und ein Suchmuster
        am Ende werden aufgeloest. Ein unbekannter Name direkt unter der Wurzel, dem
        Laufwerk oder dem Heimatverzeichnis (/$X, /c/$X, ~/$X) zaehlt als Wurzel, weil er leer sein kann.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Target, [bool]$IsFirst)

    if ($Target -match '^(?:\./+)*(?:\*|\.\*|\*\.\*|\*\*)/*$') { return 'rm -rf *' }
    if ($IsFirst -and $Target.StartsWith('*')) { return 'rm -rf *' }

    $path = $Target -replace '^\$\{(\w+)[^}]*\}', '$$$1'
    if ($path -match '^(?:[A-Za-z]:|[~$])') { $path = $path.Replace('\', '/') }
    $name = 'rm -rf /'
    $kind = 'root'
    $rest = $path
    if ($path -match '^~[\w.-]*(?=/|$)') { $name = 'rm -rf ~'; $kind = 'home' }
    elseif ($path -match '^\$(?:HOME|USERPROFILE|HOMEPATH)(?=/|$)') { $name = 'rm -rf $HOME'; $kind = 'home' }
    elseif ($path -match '^(?:[A-Za-z]:|\$(?:SYSTEMDRIVE|HOMEDRIVE)(?=/|$)|/+(?:(?:mnt|cygdrive)/+)?[A-Za-z](?=/|$))') { $kind = 'drive' }
    elseif ($path -match '^\$(?:SYSTEMROOT|WINDIR|PROGRAMFILES)(?=/|$)') { $kind = 'drive'; $rest = 'x/Windows' + $path.Substring($Matches[0].Length); $Matches[0] = 'x' }
    elseif (-not $path.StartsWith('/')) { return '' }
    if ($kind -ne 'root') { $rest = $rest.Substring($Matches[0].Length) }

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($part in $rest.Split('/')) {
        if ($part -eq '' -or $part -eq '.') { continue }
        if ($part -ne '..') { $parts.Add($part); continue }
        if ($parts.Count -eq 0) { return $name }
        $parts.RemoveAt($parts.Count - 1)
    }
    # Suchmuster am Ende meint den Inhalt des Ordners. {} ist der Platzhalter von find und xargs.
    while ($parts.Count -gt 0 -and $parts[$parts.Count - 1] -match '^(?:[*.?\[\]!^]+|\{[*.,]+\})$') { $parts.RemoveAt($parts.Count - 1) }
    if ($parts.Count -eq 0) { return $name }

    $first = $parts[0]
    $unknown = $first -match '^(?:\$\w+|\$\{[^}]*\}|\$\(\))+$'
    if ($kind -eq 'home') { return $(if ($parts.Count -eq 1 -and $unknown) { $name } else { '' }) }
    # Leer wird aus /$X/y der Ordner /y
    if ($unknown -and $parts.Count -le 2) { return $name }
    if ($kind -eq 'drive') {
        if ($parts.Count -eq 1 -and $first -match '[*?\[{]') { return $name }
        if ($parts.Count -le 2 -and $first -match '^(?:users|windows|program(?: ?files.*)?|programdata|progra~\d)$') { return $name }
        return ''
    }
    if ($parts.Count -eq 1) { return $name }
    if ($parts.Count -eq 2 -and $first -match '^(?:home|users|etc|usr|bin|sbin|lib|lib32|lib64|boot|dev|proc|sys|var|system|library|private)$') { return $name }
    ''
}

function Find-RootDelete {
    <#
    .SYNOPSIS
        Sucht in einer Wortfolge rm mit rekursiv und erzwungen (in jeder Schreibweise) auf ein Wurzelziel.
        Liefert den Musternamen oder ''. Jedes Wort wird nur einmal gelesen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Words, [switch]$FromText)

    for ($i = 0; $i -lt $Words.Count; $i++) {
        # Im Text haengen Klammern, Anfuehrungszeichen oder ein \n vor dem Namen
        $isRemove = if ($FromText) { $Words[$i] -match '(?:^|[^\w.-]|\\[nrt])rm(?:\.exe)?["'']*$' } else { $Words[$i] -match '(?:^|[\\/])rm(?:\.exe)?$' }
        if (-not $isRemove) { continue }
        $recursive = $false; $force = $false; $optionsDone = $false
        $targets = [System.Collections.Generic.List[string]]::new()
        for ($i++; $i -lt $Words.Count; $i++) {
            $word = $Words[$i]
            if ($FromText) {
                $word = $word -replace '\\?["'']', ''
                if ($word -match '^(?:\d*)[<>]') { if ($word -match '[<>]$') { $i++ }; continue }
                $cut = $word.IndexOfAny([char[]]'<>')
                if ($cut -ge 0) { if ($cut -eq $word.Length - 1) { $i++ }; $word = $word.Substring(0, $cut) }
                $word = $word.TrimEnd(')', '`', ',', ']')
                if (-not $word.Contains('{')) { $word = $word.TrimEnd('}') }
            }
            if (-not $optionsDone -and $word.StartsWith('-')) {
                if ($word -eq '--') { $optionsDone = $true }
                elseif ($word -match '^--(?<name>[a-z-]+)') {
                    if ('recursive'.StartsWith($Matches['name'])) { $recursive = $true }
                    elseif ('force'.StartsWith($Matches['name'])) { $force = $true }
                } elseif ($word -cmatch '^-[rRfivdI]+$') {
                    # Nur echte Kurzoptionen: -Force und -Recurse aus PowerShell prueft Test-PowerShellRootDelete
                    if ($word -match 'r') { $recursive = $true }
                    if ($word -cmatch 'f') { $force = $true }
                }
                continue
            }
            if ($word) { $targets.Add($word) }
        }
        if (-not $recursive -or -not $force) { continue }
        for ($t = 0; $t -lt $targets.Count; $t++) {
            $name = Get-RootDeleteTarget -Target $targets[$t] -IsFirst ($t -eq 0)
            # Text aus printf oder $'...': \n hinter dem Ziel gehoert nicht zum Pfad
            if (-not $name -and $FromText -and $targets[$t] -match '^(?<path>[/~$].*?)\\[nrt]') { $name = Get-RootDeleteTarget -Target $Matches['path'] -IsFirst ($t -eq 0) }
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
        if ($value -cmatch '^(?:!|\{|\}|if|then|else|elif|fi|do|done|while|until|esac)$') { continue }
        if ($value -match '^[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=') { continue }
        if ($value -cmatch '^(?:sudo|nohup|time|command|builtin|exec|env|nice|setsid|timeout)$') { $wrapper = $value; continue }
        if ($wrapper -eq 'timeout' -and $value -match '^[\d.]+[smhd]?$') { continue }
        return $i
    }
    -1
}

function Test-BashDataSegment {
    <#
    .SYNOPSIS
        Prueft, ob ein Segment Text nachweislich nicht ausfuehrt. Unbekannte Befehle liefern $false.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][pscustomobject]$Segment, [Parameter(Mandatory)][string]$Text)

    $words = @($Segment.Words | Where-Object { -not $_.Redirect })
    $index = Get-BashCommandIndex -Words $words
    if ($index -lt 0) { return $true }
    # GIT_EDITOR='...' git commit: der Befehl koennte den Wert ausfuehren
    for ($i = 0; $i -lt $index; $i++) { if ($words[$i].Quoted -and $words[$i].Value -match '\s') { return $false } }

    # export GIT_EDITOR='...': ein spaeterer Befehl koennte den Wert ausfuehren
    foreach ($word in $words) { if ($word.Quoted -and $word.Value -match '^(?:GIT_\w+|\w*(?:EDITOR|PAGER|COMMAND))=.*\s') { return $false } }

    $name = $words[$index].Value -replace '^/(?:usr/)?(?:local/)?bin/', '' -replace '\.exe$', ''
    $rest = @(for ($i = $index + 1; $i -lt $words.Count; $i++) { $words[$i].Value })
    $plain = 'echo', 'printf', 'grep', 'egrep', 'fgrep', 'rg', 'jq', 'cat', 'head', 'tail', 'wc', 'sort', 'uniq', 'cut', 'tr', 'tee',
        'column', 'nl', 'fold', 'fmt', 'tac', 'rev', 'paste', 'comm', 'diff', 'cmp', 'ls', 'cd', 'pwd', 'pushd', 'popd', 'mkdir', 'mktemp',
        'touch', 'cp', 'mv', 'rm', 'rmdir', 'ln', 'chmod', 'true', 'false', ':', 'test', '[', '[[', 'read', 'sleep', 'date', 'basename',
        'dirname', 'realpath', 'cygpath', 'stat', 'file', 'du', 'df', 'which', 'type', 'export', 'local', 'declare', 'unset', 'set',
        'shift', 'return', 'exit', 'break', 'continue', 'wait', 'sha256sum', 'md5sum', 'base64', 'od', 'xxd', 'for', 'case', 'whoami', 'uname'
    if ($name -cin $plain) { return $true }
    switch -CaseSensitive -Regex ($name) {
        '^sed$' { return -not ($rest -cmatch '^(?:-[a-zA-Z]*f|--file)|^\d*e\s|[/|#,][gpimMI\d]*e[gpimMI\d]*\s*(?:;|$)') }
        '^awk$' { return -not ($rest -cmatch '^-[a-z]*f|system|getline|\|') }
        '^find$' { return -not ($rest -match '^-(?:exec|ok)') }
        '^gh$' { return $rest.Count -gt 0 -and $rest[0] -cin 'issue', 'pr', 'release', 'api', 'run', 'search', 'label', 'status', 'auth' }
        '^git$' {
            for ($i = 0; $i -lt $rest.Count; $i++) {
                if ($rest[$i] -ceq '-c' -and ($i + 1 -ge $rest.Count -or $rest[$i + 1] -notmatch '^(?:user|commit|color|advice|i18n|core\.(?:quotepath|autocrlf|longpaths|safecrlf))\b')) { return $false }
                if ($rest[$i] -match '^(?:-x|--exec.*|-O.+|--open-files.*|--extcmd.*|--upload-pack.*|--receive-pack.*|foreach|run|config|filter-branch|difftool|mergetool|daemon)$') { return $false }
            }
            return $true
        }
        '^(?:python[\d.]*|py|node)$' {
            # Nur ein Skript per Heredoc, das selbst keine Befehle ausfuehrt: python - <<'EOF'
            if ($Segment.Heredocs.Count -eq 0) { return $false }
            foreach ($value in $rest) {
                if ($value -ceq '-') { break }
                if ($value -cnotmatch '^(?:-[uBIEsSq]+|-X.+)$') { return $false }
            }
            foreach ($doc in $Segment.Heredocs) {
                if ($Text.Substring($doc.Start, $doc.End - $doc.Start) -match '\bsystem\b|popen|spawn|subprocess|child_process|exec|\beval\b|\bpty\b') { return $false }
            }
            return $true
        }
    }
    $false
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

# --- Einstieg --------------------------------------------------------------------

function Find-DestructiveShellCommand {
    <#
    .SYNOPSIS
        Sucht ein destruktives Kommando in einem Shell-Befehl und liefert den Musternamen oder ''.
    .DESCRIPTION
        Im PowerShell-Werkzeug gelten andere Regeln fuer Anfuehrungszeichen: dort laeuft nur die Textpruefung,
        ohne etwas auszublenden. Wurzelziele fuer Remove-Item prueft Test-PowerShellRootDelete.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell)

    $text = $Command.Replace("`r`n", "`n")
    if (-not $PowerShell) {
        try {
            $parsed = Split-BashCommand -Command $text
            $chars = $text.ToCharArray()
            foreach ($comment in $parsed.Comments) { Hide-TextRange $chars $comment[0] $comment[1] $null ' ' }

            $onlyData = $true
            foreach ($segment in $parsed.Segments) {
                $name = Find-RootDelete -Words @(foreach ($word in $segment.Words) { if (-not $word.Redirect) { $word.Value } })
                if ($name) { return $name }
                if ($onlyData -and -not (Test-BashDataSegment -Segment $segment -Text $text)) { $onlyData = $false }
            }
            foreach ($segment in $parsed.Segments) {
                if ($onlyData) {
                    foreach ($word in $segment.Words) { if ($word.Quoted) { Hide-TextRange $chars $word.Start $word.End $word.Subs '_' } }
                    foreach ($doc in $segment.Heredocs) { Hide-TextRange $chars $doc.Start $doc.End $doc.Subs '_' }
                    continue
                }
                # Ziele von rm mit Leerraum sind oben als Wort geprueft. Im Text zerfielen sie in falsche Ziele.
                $words = @($segment.Words | Where-Object { -not $_.Redirect })
                $index = Get-BashCommandIndex -Words $words
                if ($index -lt 0 -or $words[$index].Value -cne 'rm') { continue }
                for ($i = $index + 1; $i -lt $words.Count; $i++) {
                    if ($words[$i].Quoted -and $words[$i].Value -match '\s') { Hide-TextRange $chars $words[$i].Start $words[$i].End $words[$i].Subs '_' }
                }
            }
            $text = [string]::new($chars)
        } catch {
            # Nicht sicher zerlegbar: bisherige Pruefung auf dem unveraenderten Text
            $text = $Command.Replace("`r`n", "`n")
            $name = Find-DestructiveText -Text $text
            if ($name) { return $name }
        }
        $text = $text.Replace("\`n", '  ')
    }

    # Netz: Textpruefung ueber den ganzen Befehl. 2>&1 und &> sind keine Trenner.
    foreach ($call in (($text -replace '([<>])&', '$1' -replace '&>', '>') -split '[;|&\r\n]+')) {
        if (-not $call.Contains('rm')) { continue }
        $name = Find-RootDelete -Words @($call -split '\s+' | Where-Object { $_ }) -FromText
        if ($name) { return $name }
    }
    Find-DestructiveText -Text $text -WithoutRemove
}
