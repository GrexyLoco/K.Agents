#Requires -Version 7.4
Set-StrictMode -Version Latest

<#
.SYNOPSIS
    Liefert die Befehle, die ein Shell-Text wirklich ausfuehren wuerde (#304).

.DESCRIPTION
    Setzt auf der Zerlegung aus BashCommand.ps1 und dem PowerShell-Parser auf. Fuehrt nie etwas aus.
    Vorher laden: HookHelpers.ps1 und BashCommand.ps1. Das Laden kostet Zeit: ein Waechter prueft zuerst mit einer
    billigen Wortsuche, ob er die Zerlegung ueberhaupt braucht (siehe Test-DestructiveHint, Test-ReleaseFlowHint).

    Einstieg und Vertrag: Get-ExecutedCommand. Diese Datei kennt keine Regeln einzelner Waechter.
#>

# Zuletzt gelesener Befehl: destructive-command-guard und releaseflow-guardrail brauchen dasselbe Ergebnis (#306)
$script:ExecutedCommandCache = $null

# Vorangestellte Befehle und ihre Optionen, deren Wert ein eigenes Wort ist
$script:CommandWrappers = @{
    sudo    = '-u', '-g', '-h', '-p', '-C', '-T', '-r', '-t', '-U', '-D', '-R', '--user', '--group', '--host', '--prompt', '--chdir', '--chroot'
    doas    = '-u', '-C'
    env     = '-u', '-C', '--unset', '--chdir'
    nice    = '-n', '--adjustment'
    ionice  = '-c', '-n', '-p', '--class', '--classdata'
    timeout = '-k', '-s', '--kill-after', '--signal'
    time    = '-f', '-o', '--format', '--output'
    exec    = , '-a'
    stdbuf  = '-i', '-o', '-e', '--input', '--output', '--error'
    xargs   = '-I', '-n', '-P', '-L', '-d', '-s', '-a', '-E', '--max-args', '--max-procs', '--max-lines', '--delimiter', '--arg-file', '--max-chars'
    nohup   = @(); setsid = @(); command = @(); builtin = @(); winpty = @()
}
$script:PosixShells = 'bash', 'sh', 'zsh', 'dash', 'ksh'
$script:PowerShellValueSwitches = 'executionpolicy', 'ep', 'workingdirectory', 'wd', 'inputformat', 'outputformat', 'windowstyle', 'settingsfile',
    'configurationname', 'custompipename'

# Weitere Programme, die ihre Argumente nicht ausfuehren. Eigene Liste, damit der destructive-command-guard gleich bleibt.
$script:MoreDataCommands = 'ag', 'ack', 'fd', 'fdfind', 'findstr', 'less', 'more', 'yq', 'curl', 'wget', 'clip', 'pbcopy', 'xclip', 'kill', 'ps', 'seq', 'clear'
$script:GitHubTextCommands = 'issue', 'pr', 'release', 'api', 'run', 'search', 'label', 'status', 'auth', 'repo', 'workflow', 'gist', 'project', 'ruleset',
    'secret', 'variable', 'cache', 'browse', 'org', 'ssh-key', 'gpg-key', 'attestation', 'completion', 'help', 'version'

# Optionen, mit denen ein Datenbefehl doch ein Programm startet. find -exec und fd -x liest Add-ExecutedCall,
# Skripte von sed Test-SedExecute. Werte von git-Optionen sind vorher ausgeblendet (Hide-GitOptionValue).
$script:RunOptionPatterns = @{
    rg     = '^--(?:pre|hostname-bin)(?:=|$)'
    ag     = '^--pager'
    ack    = '^--pager'
    sort   = '^--co'
    less   = '^\+.*[!|#]|^--lesskey'
    more   = '^\+.*!'
    wget   = '^--(?:use-ask|exec)|^-[a-zA-Z]*e'
    yq     = '\bsystem\(|enable-system'
    awk    = '^-[Eil]|^--(?:file|exec|include|load)'
    fd     = '^--exec|^-[HILFaglpqsu0-9]*[xX]'
    fdfind = '^--exec|^-[HILFaglpqsu0-9]*[xX]'
    gh     = '^--$'
    git    = '^--exe|^--config|^ext::|^--(?:to|cc|header|sendmail)-cmd|^--(?:smtp-server|browser|httpd)(?:=|$)|^filter-repo$'
}
# Optionen von git-Unterbefehlen, deren Wert nur Text ist. Kurz: Buchstaben, die ein eigenes Wort nehmen.
$script:GitTextOptions = @{
    commit = @{ Short = 'mFCct'; Long = 'message', 'file', 'author', 'date', 'reuse-message', 'reedit-message', 'fixup', 'squash', 'trailer', 'template', 'cleanup' }
    tag    = @{ Short = 'mFu'; Long = 'message', 'file', 'local-user', 'cleanup' }
    merge  = @{ Short = 'mFsX'; Long = 'message', 'file', 'strategy', 'strategy-option', 'cleanup' }
    stash  = @{ Short = 'm'; Long = , 'message' }
    notes  = @{ Short = 'mFCc'; Long = 'message', 'file' }
    grep   = @{ Short = 'ef'; Long = @() }
}
foreach ($name in 'log', 'show', 'diff', 'shortlog', 'reflog', 'rev-list', 'whatchanged') {
    $script:GitTextOptions[$name] = @{ Short = 'SGLn'; Long = 'grep', 'author', 'committer', 'since', 'until', 'after', 'before' }
}
# Nur diese Unterbefehle braucht Hide-GitOptionValue
$script:GitTextCommandPattern = '^(?:' + ($script:GitTextOptions.Keys -join '|') + ')$'
# Cmdlets, die eine Datei laden und ausfuehren. Ihre Argumente selbst sind Daten.
$script:PowerShellLoadPattern = '^(?:Import-Module|ipmo|Invoke-Pester|Invoke-ScriptAnalyzer)$'
$script:PowerShellDataPattern = '^(?:(?:Write|Out|Format|Select|Sort|Measure|Get|Test|Join|Split|Resolve|ConvertTo|ConvertFrom|Convert|Compare|Group|Tee|Where|ForEach|' +
    'Import|Export)-\w+|Set-(?:Content|Location|Variable|Item|ItemProperty|StrictMode|Clipboard)|Add-(?:Content|Member)|New-(?:Item|Object|Guid|TemporaryFile|Variable)|' +
    'Copy-Item|Move-Item|Remove-(?:Item|Variable)|Push-Location|Pop-Location|Start-Sleep|Invoke-(?:Pester|ScriptAnalyzer|RestMethod|WebRequest)|' +
    'sls|sc|ac|si|ipmo|gc|gci|gi|select|where|foreach|\?|%|iwr|irm|measure|group|ft|fl)$'
$script:PowerShellWritePattern = '^(?:Set-Content|Add-Content|Out-File|Tee-Object|New-Item|Set-Item|Export-\w+|sc|ac|si|tee|ni)$'

# Variablen, deren Wert ein Programm ausfuehren kann, Dateien, die git ausfuehrt, und Befehle, die andere umbenennen
$script:CommandVariablePattern = '^(?:\$?\{?env:[\\/]?)?(?:\w*(?:EDITOR|PAGER|COMMAND|ASKPASS|SSH|BROWSER|LESSOPEN|LESSCLOSE)|GIT_EXTERNAL_DIFF|BASH_ENV|ENV)(?:=|\}?$)'
$script:HookFilePattern = '(?:^|[\\/])(?:\.git|\.husky|hooks)[\\/]'
# Auch gebuendelt hinter Schaltern ohne Wert: fd -0x
$script:FdRunPattern = '^(?:-[HILFaglpqsu0-9]*[xX]|--exec|--exec-batch)$'
# Cmdlets und Aliase bekommen eine Liste a,b als einzelne Werte, Programme als ein Wort
$script:CmdletPattern = '^(?:[A-Za-z][\w.]*\\)?(?:[A-Za-z]+-[A-Za-z]+|rm|ri|del|rd|rmdir|erase|iex|icm|saps|start|echo|write|cp|copy|cpi|mv|move|mi|cat|type|ls|dir|gci|gc|gi|ni|si|ac|sc|' +
    'sls|select|where|foreach|\?|%|measure|group|sort|tee|ft|fl|iwr|irm|ipmo|sal|nal|cd|sl|pushd|popd)$'
$script:AliasCommands = 'alias', 'set-alias', 'new-alias', 'sal', 'nal'
# Umgebungsvariablen, deren Wert je Befehl feststehen soll (Environment in Get-ExecutedCommand, #315)
$script:TrackedVariables = , 'GH_REPO'
# Dasselbe in PowerShell ohne $env:X = ...: Remove-Item Env:X, Set-Item Env:X wert, SetEnvironmentVariable('X', 'wert') (#326).
# Nur feste Werte, die Optionen entfallen vorher. Diese Formen zaehlen nur, wenn der Wert sicher feststeht (Test-KnownEnvironment).
$script:EnvironmentOptionPattern = '\s+(?:-(?:Force|(?:ErrorAction|ea)[\s:]+\w+|(?:Literal)?Path|Value)(?=\s|$)|2>\s*\$null)'
$script:EnvironmentCommandPattern = '^(?:(?:Remove-Item|ri|del|rd|erase)\s+["'']?Env:[\\/]?(?<name>\w+)["'']?|' +
    '(?:Set-Item|si)\s+["'']?Env:[\\/]?(?<name>\w+)["'']?\s+(?<value>["''][^"''$`]*["'']|\$null|\w[\w./:-]*)|' +
    '\[(?:System\.)?Environment\]::SetEnvironmentVariable\(\s*["''](?<name>\w+)["'']\s*,\s*(?<value>["''][^"''$`]*["'']|\$null)\s*(?:,[^,]*\bProcess["'']?\s*)?\))$'
# Jede Stelle, die den Wert betreffen kann: der Name, ein berechneter Name, alle Variablen (Env:), ein Skript im selben Prozess
# (. ./x.ps1), ein umbenannter oder nur simulierter Befehl und ein Ordnerwechsel: ohne GH_REPO entscheidet der Ordner, den der
# Waechter nicht verfolgt
$script:EnvironmentMentionPattern = '(?i)' + ($script:TrackedVariables -join '|') + '|SetEnvironmentVariable|\benv:[\\/]?(?:\w*[$`*?(\[]|(?!\w))|(?:^|[\n;{}(&|=])\s*\.\s|' +
    '\b(?:cd|chdir|sl|pushd|popd|Set-Location|Push-Location|Pop-Location)\b|\b(?:set-alias|new-alias|sal|nal)\b|\b(?:alias|function):|' +
    '\bfunction\s+(?:Remove-Item|Set-Item|ri|si|del|rd|erase)\b|WhatIfPreference|ConfirmPreference|PSDefaultParameterValues'
# Filter, hinter denen xargs noch dieselben Pfade bekommt. grep und awk waehlen aus und gehoeren nicht dazu.
$script:PassThroughCommands = 'sort', 'uniq', 'head', 'tail', 'tac', 'cat', 'tee', 'shuf'
# Lange Optionen von git push (es gibt sie auch mit no- davor) und die davon, deren Wert ein eigenes Wort ist
$script:GitPushOptions = 'verbose', 'quiet', 'repo', 'all', 'branches', 'mirror', 'delete', 'tags', 'dry-run', 'porcelain', 'force', 'force-with-lease',
    'force-if-includes', 'recurse-submodules', 'thin', 'receive-pack', 'exec', 'set-upstream', 'progress', 'prune', 'verify', 'follow-tags', 'signed',
    'atomic', 'push-option', 'ipv4', 'ipv6'
$script:GitPushValueOptions = 'repo', 'recurse-submodules', 'receive-pack', 'exec', 'push-option'

function Get-CommandLeaf {
    <#
    .SYNOPSIS
        Liefert den Programmnamen ohne Pfad und ohne .exe.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Value)

    $Value -replace '^[\s\S]*[\\/]' -replace '\.exe$'
}

function Resolve-WrappedCommand {
    <#
    .SYNOPSIS
        Sucht das Wort mit dem eigentlichen Befehl hinter Schluesselwoertern, Zuweisungen und vorangestellten
        Befehlen samt deren Optionen (sudo -u x, env -u A B=1, timeout -k 5 60, xargs -n1 ...).
    .OUTPUTS
        PSCustomObject mit Index (-1 = kein Befehl) und Appended (xargs haengt unbekannte Woerter an).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Words, [switch]$PowerShell)

    $appended = $false
    $i = 0
    while ($i -lt $Words.Count) {
        $value = $Words[$i].Value
        if (-not $PowerShell -and $value -cmatch $script:KeywordPattern) { $i++; continue }
        if ($value -match '^[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=') { $i++; continue }
        $leaf = $value -replace '^[\s\S]*[\\/]' -replace '\.exe$'
        if ($null -eq $script:CommandWrappers[$leaf]) { break }
        $next = $i + 1
        # command -v gh sucht nur nach dem Programm
        if ($leaf -eq 'command' -and $next -lt $Words.Count -and $Words[$next].Value -match '^-\w*v') { break }
        while ($next -lt $Words.Count -and $Words[$next].Value -match '^-.') {
            $option = $Words[$next].Value
            $next++
            if ($option -eq '--') { break }
            if ($option -cin $script:CommandWrappers[$leaf]) { $next++ }
        }
        if ($leaf -eq 'timeout') { $next++ }
        if ($next -ge $Words.Count) { break }
        if ($leaf -eq 'xargs') { $appended = $true }
        $i = $next
    }
    [pscustomobject]@{ Index = if ($i -lt $Words.Count) { $i } else { -1 }; Appended = $appended }
}

function Get-ChangedEnvironment {
    <#
    .SYNOPSIS
        Liefert State.Environment nach den Zuweisungen eines Bash-Befehls, geaendert wird nur eine Kopie.
    .DESCRIPTION
        Mit -Prefix die Woerter vor einem Befehl (X=1, env -u X). Sonst ein ganzer Befehl: export, declare -x, unset oder nur
        Zuweisungen. Eine Zuweisung ohne export gilt fuer andere Programme nur, wenn die Variable schon exportiert ist.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][hashtable]$State, [AllowEmptyCollection()][object[]]$Words, [switch]$Prefix)

    $environment = $State.Environment.Clone()
    $index = if ($Prefix) { -1 } else { (Resolve-WrappedCommand -Words $Words).Index }
    $command = if ($index -ge 0) { $Words[$index].Value } else { '' }
    if ($command -cnotin '', 'export', 'declare', 'typeset', 'unset') { return $environment }
    if ($command -cin 'declare', 'typeset' -and -not @($Words | Where-Object { $_.Value -cmatch '^-\w*x' }).Count) { return $environment }
    for ($i = $index + 1; $i -lt $Words.Count; $i++) {
        if ($Words[$i].Value -cnotmatch '^(?:-u|--unset=)?(?<name>[A-Za-z_]\w*)(?<assign>=(?<value>[\s\S]*))?$' -or $Matches['name'] -cnotin $script:TrackedVariables) { continue }
        $name = $Matches['name']
        $word = if ($Matches.ContainsKey('assign')) { New-ExecutedWord -Value $Matches['value'] -Dynamic $Words[$i].Dynamic }
        if ($command -ceq 'unset' -or ($Prefix -and -not $word)) { $environment[$name] = New-ExecutedWord; $State.Variables.Remove($name) }
        elseif ($command) { if (-not $word) { $word = $State.Variables[$name] }; if ($word) { $environment[$name] = $word } }
        elseif ($Prefix) { $environment[$name] = $word }
        elseif ($word) {
            $State.Variables[$name] = $word
            $isExported = if ($environment.ContainsKey($name)) { $environment[$name].Value } else { [Environment]::GetEnvironmentVariable($name) }
            if ($isExported) { $environment[$name] = $word }
        }
    }
    $environment
}

function Read-GitPushArgument {
    <#
    .SYNOPSIS
        Trennt die Woerter hinter git push in Optionen und Argumente (#315).
    .DESCRIPTION
        Lange Optionen duerfen wie bei git eindeutig abgekuerzt sein (--dry, --del). --for und --forc lehnt ein heutiges git als
        mehrdeutig ab (--force-with-lease), hier zaehlen sie trotzdem als --force.
    .PARAMETER Words
        Zeichenketten oder Woerter aus Get-ExecutedCommand.
    .OUTPUTS
        PSCustomObject mit Options (ganze Namen in Reihenfolge, auch fuer -f, -n und -d) und Arguments (die Woerter ohne Optionen
        und deren Werte: zuerst das Ziel-Repo, dann die Branches).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][AllowEmptyString()][object[]]$Words)

    $options = [System.Collections.Generic.List[string]]::new()
    $arguments = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Words.Count; $i++) {
        $word = if ($Words[$i] -is [string]) { $Words[$i] } else { $Words[$i].Value }
        if ($word -ceq '--') { for ($i++; $i -lt $Words.Count; $i++) { $arguments.Add($Words[$i]) } }
        elseif ($word -cmatch '^--(?<no>no-)?(?<name>[a-z0-9-]+)(?<value>=)?') {
            $isNegated = $Matches.ContainsKey('no'); $name = $Matches['name']; $hasValue = $Matches.ContainsKey('value')
            if ($name -cin 'for', 'forc') { $name = 'force' }
            elseif ($name -cnotin $script:GitPushOptions) {
                $full = @($script:GitPushOptions -clike "$name*")
                if ($full.Count -eq 1) { $name = $full[0] }
            }
            $options.Add($(if ($isNegated) { "no-$name" } else { $name }))
            if (-not $isNegated -and -not $hasValue -and $name -cin $script:GitPushValueOptions) { $i++ }
        } elseif ($word -cmatch '^-(?<flags>[a-np-zA-Z0-9]*)(?<value>o$)?' -and $word -ne '-') {
            # Bis zur ersten Option mit Wert (-o) sind es einzelne Schalter: -uf
            $takesNext = $Matches.ContainsKey('value')
            foreach ($flag in $Matches['flags'].ToCharArray()) {
                if ($flag -ceq 'f') { $options.Add('force') } elseif ($flag -ceq 'n') { $options.Add('dry-run') } elseif ($flag -ceq 'd') { $options.Add('delete') }
            }
            if ($takesNext) { $i++ }
        } else { $arguments.Add($Words[$i]) }
    }
    [pscustomobject]@{ Options = $options.ToArray(); Arguments = $arguments.ToArray() }
}

function New-ExecutedWord {
    <#
    .SYNOPSIS
        Baut ein Wort in der Form, die Get-ExecutedCommand liefert. Redirect bleibt leer (fuer Get-BashSegmentInfo).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Baut nur ein Objekt im Speicher')]
    param([AllowEmptyString()][string]$Value, [bool]$Dynamic, [bool]$Quoted, [bool]$Block, [bool]$Computed)

    [pscustomobject]@{ Value = $Value; Dynamic = $Dynamic; Quoted = $Quoted; Block = $Block; Computed = $Computed; Redirect = '' }
}

function Join-ExecutedWord {
    <#
    .SYNOPSIS
        Setzt Woerter ab einer Stelle zu einem Text zusammen. Bloecke entfallen, sie stehen schon im Syntaxbaum.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Words, [int]$From = 0)

    $rest = @(for ($i = $From; $i -lt $Words.Count; $i++) { if (-not $Words[$i].Block) { $Words[$i] } })
    [pscustomobject]@{
        Value   = @(foreach ($word in $rest) { $word.Value }) -join ' '
        Dynamic = [bool]@($rest | Where-Object { $_.Dynamic }).Count
        # Value ist ein Ausdruck wie ('a' + $b), nicht der Text, den die Shell bekommt
        Computed = [bool]@($rest | Where-Object { $_.Computed }).Count
        Count   = $rest.Count
    }
}

# --- Text, den eine Shell ausfuehrt -----------------------------------------------

function Read-NestedText {
    <#
    .SYNOPSIS
        Wertet Text aus, den ein Befehl an eine Shell gibt. Was nicht sicher lesbar ist, macht das Ergebnis unvollstaendig.
    #>
    [CmdletBinding()]
    param([hashtable]$State, [AllowEmptyString()][string]$Text, [bool]$PowerShell, [int]$Depth, [bool]$Dynamic, [bool]$Computed)

    if ($Depth -gt 4) { $State.Incomplete = $true; return }
    if ($Computed) { $State.Incomplete = $true }
    if ($Dynamic) {
        # $'...\n' oder eine Variable an der Stelle eines Befehls: der Text steht nicht fest
        if (-not $Text.Contains('$') -or $Text.Contains('\')) { $State.Incomplete = $true }
        if ($PowerShell -and $Text -match '(?:^|[;|&{(\n]|\s=)\s*[$@]') { $State.Incomplete = $true }
    }
    try {
        if ($PowerShell) { Read-PowerShellText -State $State -Text $Text -Depth $Depth }
        else { Read-BashText -State $State -Text $Text -Depth $Depth }
    } catch { $State.Incomplete = $true }
}

function Read-ShellFeed {
    <#
    .SYNOPSIS
        Wertet die Standardeingabe einer Shell aus: Heredoc, Here-String oder fester Text aus einer Pipe.
        Keine oder unbekannte Eingabe macht das Ergebnis unvollstaendig.
    #>
    [CmdletBinding()]
    param([hashtable]$State, $Feed, [bool]$PowerShell, [int]$Depth)

    if ($Feed.Unknown -or $Feed.Texts.Count -eq 0) { $State.Incomplete = $true }
    foreach ($text in $Feed.Texts) { Read-NestedText -State $State -Text $text.Value -PowerShell $PowerShell -Depth ($Depth + 1) -Dynamic $text.Dynamic }
}

function Read-PowerShellCall {
    <#
    .SYNOPSIS
        Wertet einen Aufruf von pwsh oder powershell aus. Get-NestedPowerShellText (HookHelpers.ps1) braucht einen
        Syntaxbaum und passt deshalb nicht fuer pwsh in einem Bash-Befehl.
    .OUTPUTS
        System.String wie Read-ShellCall.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$State, [AllowEmptyCollection()][object[]]$Arguments, $Feed, [int]$Depth)

    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $word = $Arguments[$i].Value
        if ($word -notmatch '^--?(?<name>[A-Za-z]+)') {
            if ($word -match '^\S+\.ps1$') { return 'script' }
            break
        }
        $name = $Matches['name'].ToLowerInvariant()
        if ('file'.StartsWith($name)) { return 'script' }
        if ($name -in 'version', 'v', 'help', 'h') { return '' }
        if ($name -in 'c', 'commandwithargs', 'cwa' -or ($name.Length -ge 3 -and 'command'.StartsWith($name))) { $i++; break }
        if ($name -eq 'ec' -or 'encodedcommand'.StartsWith($name)) {
            $encoded = if ($i + 1 -lt $Arguments.Count) { $Arguments[$i + 1].Value } else { '' }
            try { $decoded = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded)) } catch { $State.Incomplete = $true; return 'opaque' }
            Read-NestedText -State $State -Text $decoded -PowerShell $true -Depth ($Depth + 1) -Dynamic $false
            return ''
        }
        foreach ($option in $script:PowerShellValueSwitches) {
            if ($option -eq $name -or ($name.Length -ge 2 -and $option.StartsWith($name))) { $i++; break }
        }
    }
    if ($i -ge $Arguments.Count -or $Arguments[$i].Value -eq '-') {
        Read-ShellFeed -State $State -Feed $Feed -PowerShell $true -Depth $Depth
        return ''
    }
    $text = Join-ExecutedWord -Words $Arguments -From $i
    # pwsh -Command { ... }: die Befehle im Block stehen schon im Syntaxbaum
    $State.IsProcess = -not $text.Dynamic
    if ($text.Count -gt 0) { Read-NestedText -State $State -Text $text.Value -PowerShell $true -Depth ($Depth + 1) -Dynamic $text.Dynamic -Computed $text.Computed }
    $State.IsProcess = $false
    ''
}

function Read-ShellCall {
    <#
    .SYNOPSIS
        Wertet den Aufruf einer Shell aus (bash -c, pwsh -Command, cmd /c, eval, iex) und liest den ausgefuehrten Text.
    .OUTPUTS
        System.String: 'script' (fuehrt eine Datei aus), 'opaque' (Argumente koennten Befehle sein) oder '' (gelesen).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$State, [string]$Name, [AllowEmptyCollection()][object[]]$Arguments, $Feed, [int]$Depth)

    if ($Name -in 'pwsh', 'powershell') { return (Read-PowerShellCall -State $State -Arguments $Arguments -Feed $Feed -Depth $Depth) }
    if ($Name -eq 'eval') {
        $text = Join-ExecutedWord -Words $Arguments
        Read-NestedText -State $State -Text $text.Value -PowerShell $false -Depth ($Depth + 1) -Dynamic $text.Dynamic -Computed $text.Computed
        return ''
    }
    if ($Name -in 'iex', 'invoke-expression') {
        $from = 0
        while ($from -lt $Arguments.Count -and -not $Arguments[$from].Quoted -and $Arguments[$from].Value -match '^-\w') { $from++ }
        if ($from -ge $Arguments.Count) { Read-ShellFeed -State $State -Feed $Feed -PowerShell $true -Depth $Depth; return '' }
        $text = Join-ExecutedWord -Words $Arguments -From $from
        Read-NestedText -State $State -Text $text.Value -PowerShell $true -Depth ($Depth + 1) -Dynamic $text.Dynamic -Computed $text.Computed
        return ''
    }
    if ($Name -eq 'cmd') {
        for ($i = 0; $i -lt $Arguments.Count; $i++) {
            if ($Arguments[$i].Value -notmatch '^/{1,2}[ckr]$') { continue }
            $text = Join-ExecutedWord -Words $Arguments -From ($i + 1)
            Read-NestedText -State $State -Text $text.Value.Replace('\', '/') -PowerShell $false -Depth ($Depth + 1) -Dynamic $text.Dynamic -Computed $text.Computed
            # cmd liest %X% und ^ anders als Bash: der Text bleibt zusaetzlich verdaechtig
            return 'opaque'
        }
        $State.Incomplete = $true
        return 'opaque'
    }

    # bash, sh ...: Optionen bis zum ersten anderen Wort, auch gebuendelt (-lc, -euo pipefail)
    $hasCommand = $false; $hasStdin = $false
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $word = $Arguments[$i].Value
        if ($word -in '--', '-') { $i++; break }
        if ($word -notmatch '^[-+]\w|^--\w') { break }
        if ($word.StartsWith('--')) { if ($word -in '--rcfile', '--init-file') { $i++ }; continue }
        if ($word -cmatch '^-\w*c') { $hasCommand = $true }
        if ($word -cmatch '^-\w*s') { $hasStdin = $true }
        if ($word -cmatch '^[-+]\w*[oO]$') { $i++ }
    }
    if ($hasCommand) {
        if ($i -ge $Arguments.Count) { $State.Incomplete = $true; return 'opaque' }
        Read-NestedText -State $State -Text $Arguments[$i].Value -PowerShell $false -Depth ($Depth + 1) -Dynamic $Arguments[$i].Dynamic -Computed $Arguments[$i].Computed
        return ''
    }
    if ($i -lt $Arguments.Count -and -not $hasStdin) { return 'script' }
    Read-ShellFeed -State $State -Feed $Feed -PowerShell $false -Depth $Depth
    ''
}

# --- Ein Befehl -------------------------------------------------------------------

function Test-SedExecute {
    <#
    .SYNOPSIS
        Prueft, ob ein sed-Skript ein Programm startet: Befehl e oder Schalter e hinter s///. Text in s///, y///, Adressen
        und hinter a, i, c, r, w zaehlt nicht. Ein nicht lesbares Skript liefert $true.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Script)

    # Schutz vor langer Laufzeit: ein sehr langes Skript gilt als nicht lesbar
    if ($Script.Length -gt 2000) { return $true }
    # Teil bis zum naechsten unmaskierten Trennzeichen, [...] darf es in Suchmustern enthalten
    $pattern = { param([string]$Delimiter) $d = [regex]::Escape($Delimiter); "(?>(?:\\[\s\S]|\[\^?\]?[^\]\n]*\]|(?!$d)[^\\\n])*)$d" }
    $text = { param([string]$Delimiter) $d = [regex]::Escape($Delimiter); "(?>(?:\\[\s\S]|(?!$d)[^\\])*)$d" }
    $slash = '/' + (& $pattern '/')
    $address = "(?:\d+(?:~\d+)?|\$|$slash[IM]*)"
    $head = [regex]"\G[\s;}]*(?:$address(?:\s*,\s*(?:[+~]\d+|$address))?)?\s*(?:!\s*)*"
    $position = 0
    while ($true) {
        $position += $head.Match($Script, $position).Length
        if ($position -ge $Script.Length) { return $false }
        $command = "$($Script[$position])"
        $position++
        if ($command -ceq 'e') { return $true }
        if ($command -cin 's', 'y') {
            if ($position -ge $Script.Length) { return $true }
            $delimiter = "$($Script[$position])"
            if ($delimiter -match '[\\\n\w]') { return $true }
            $match = ([regex]"\G$(& $(if ($command -ceq 's') { $pattern } else { $text }) $delimiter)$(& $text $delimiter)(?<flags>[gpiIemM\d]*)").Match($Script, $position + 1)
            if (-not $match.Success -or ($command -ceq 's' -and $match.Groups['flags'].Value.Contains('e'))) { return $true }
            $position += 1 + $match.Length
            # s/a/b/w datei
            if ($position -lt $Script.Length -and $Script[$position] -ceq 'w') { $position += ([regex]'\G[^\n]*').Match($Script, $position).Length }
        } elseif ($command -cmatch '[aicrRwW#:]') {
            # Text oder Dateiname bis zum Zeilenende, \ am Ende setzt fort
            $position += ([regex]'\G(?:\\[\s\S]|[^\\\n])*').Match($Script, $position).Length
        } elseif ($command -cmatch '[btT]') { $position += ([regex]'\G[^;}\n]*').Match($Script, $position).Length }
        elseif ($command -cmatch '[qQlL]') { $position += ([regex]'\G\s*\d*').Match($Script, $position).Length }
        elseif ($command -cnotmatch '[{dDgGhHnNpPxz=F]') { return $true }
        if ($position -lt $Script.Length -and $command -cne '{' -and $Script[$position] -notmatch '[\s;}#]') { return $true }
    }
}

function Get-SedScript {
    <#
    .SYNOPSIS
        Liefert die Skripte aus den Argumenten von sed: hinter -e und --expression, sonst das erste Wort ohne Option.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    $free = [System.Collections.Generic.List[string]]::new()
    $hasOption = $false
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $word = $Arguments[$i]
        if ($word -cmatch '^--expression(?:=(?<script>[\s\S]*))?$' -or $word -cmatch '^-[nErsuz]*e(?<script>[\s\S]+)?$') {
            $hasOption = $true
            if ($Matches.ContainsKey('script')) { $Matches['script'] } elseif ($i + 1 -lt $Arguments.Count) { $i++; $Arguments[$i] }
        } elseif ($word -cin '-l', '--line-length') { $i++ }
        # -i '' (macOS): ein leeres Wort ist kein Skript
        elseif ($word -and -not $word.StartsWith('-')) { $free.Add($word) }
    }
    if (-not $hasOption -and $free.Count -gt 0) { $free[0] }
}

function Hide-GitOptionValue {
    <#
    .SYNOPSIS
        Ersetzt Werte, die fuer git nur Text sind (git commit -m "--config ..."), durch '_'. Sie sind keine Optionen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    $options = $null
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $word = $Arguments[$i]
        $word
        if ($null -eq $options) {
            if ($word -cin '-C', '-c', '--git-dir', '--work-tree', '--namespace') { $i++; if ($i -lt $Arguments.Count) { $Arguments[$i] } }
            elseif ($word -notlike '-*') {
                $options = $script:GitTextOptions[$word]
                # Andere Unterbefehle haben keine Optionen mit Text: der Rest bleibt, wie er ist
                if ($null -eq $options) { for ($i++; $i -lt $Arguments.Count; $i++) { $Arguments[$i] } }
            }
            continue
        }
        $takesNext = if ($word -like '--*') { $word.Substring(2) -cin $options.Long }
        elseif ($options.Short) { $word -cmatch "^-[^$($options.Short)]*[$($options.Short)]$" }
        if ($takesNext -and $i + 1 -lt $Arguments.Count) { $i++; '_' }
    }
}

function Get-ExecutedKind {
    <#
    .SYNOPSIS
        Ordnet einen Befehl ein: 'data' (fuehrt seine Argumente nicht aus) oder etwas anderes (koennte sie ausfuehren).
    .PARAMETER IsPlain
        Das Segment besteht nur aus diesem Befehl: nichts davor, Name wie im Text, keine Here-Strings.
    .OUTPUTS
        PSCustomObject mit Kind, Writes (schreibt eine Datei, die ein Programm lesen koennte), WritesAny (irgendeine Datei),
        Exports (gibt einen Text mit Leerraum an die Umgebung weiter), Hook (schreibt eine Datei, die git ausfuehrt, oder
        eine Variable wie EDITOR), Loads (laedt eine PowerShell-Datei).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Name, [AllowEmptyCollection()][object[]]$Arguments, [AllowNull()]$Segment, [AllowEmptyString()][string]$Text, [switch]$IsPlain)

    $values = [string[]]@(foreach ($argument in $Arguments) { $argument.Value })
    $isHidden = $false
    if ($Name -eq 'git' -and $values -match $script:GitTextCommandPattern) {
        $hidden = [string[]]@(Hide-GitOptionValue -Arguments $values)
        for ($i = 0; $i -lt $hidden.Count; $i++) { if ($hidden[$i] -cne $values[$i]) { $isHidden = $true; break } }
        if ($isHidden) {
            $values = $hidden
            $Arguments = [object[]]@(for ($i = 0; $i -lt $values.Count; $i++) {
                    if ($values[$i] -ceq $Arguments[$i].Value) { $Arguments[$i] } else { New-ExecutedWord -Value $values[$i] }
                })
        }
    }
    $result = [pscustomobject]@{ Kind = 'unknown'; Writes = $false; WritesAny = $false; Exports = $false; Hook = $false; Loads = $false }
    if ($Segment) {
        if ($IsPlain -and -not $isHidden) {
            # Das Segment ist genau dieser Befehl: die Einordnung gilt auch fuer Set-BashDataFlag
            if (-not $Segment.Info) { $Segment.Info = Get-BashSegmentInfo -Segment $Segment -Text $Text }
            $info = $Segment.Info
        } else {
            $words = @(
                New-ExecutedWord -Value $Name
                $Arguments
                foreach ($word in $Segment.Words) { if ($word.Redirect) { $word } }
            )
            $info = Get-BashSegmentInfo -Segment ([pscustomobject]@{ Words = $words; Heredocs = $Segment.Heredocs }) -Text $Text
        }
        $result.Kind = $info.Kind
        $result.Writes = $info.WritesFile
        $result.WritesAny = $info.WritesFile -or $Name -eq 'tee'
        $result.Hook = $Name -eq 'tee' -and [bool]($values -match $script:HookFilePattern)
        # Ein Skript aus einem Heredoc kann selbst Dateien schreiben
        if ($info.Kind -eq 'data' -and $Name -match $script:InterpreterPattern) { $result.Writes = $true; $result.WritesAny = $true }
        if ($info.Exports) {
            foreach ($argument in $Arguments) {
                if ($argument.Value -match '\s' -or -not $argument.Value.Contains('=') -or ($argument.Dynamic -and -not $argument.Value.StartsWith('PATH='))) { $result.Exports = $true }
            }
        }
    } else {
        $result.Loads = $Name -match $script:PowerShellLoadPattern
        $result.Kind = if ($Name -match $script:PowerShellDataPattern) { 'data' } else { Get-CommandKind -Name $Name -Arguments $values }
        if ($Name -match $script:PowerShellWritePattern) {
            # Ziel: -Path, -LiteralPath, -FilePath, sonst das erste Wort
            $target = if ($values.Count -gt 0) { $values[0] } else { '' }
            for ($i = 0; $i + 1 -lt $values.Count; $i++) { if ($values[$i] -match '^-(?:Path|LiteralPath|FilePath)$') { $target = $values[$i + 1]; break } }
            $result.WritesAny = $true
            $result.Writes = $target -notmatch $script:HarmlessFilePattern
            $result.Hook = $target -match $script:HookFilePattern -or ($target -match '^env:' -and $target -match $script:CommandVariablePattern)
        }
    }
    if ($Name -eq 'gh') {
        # Globale Optionen vor dem Unterbefehl ueberspringen
        $i = 0
        while ($i -lt $values.Count -and $values[$i] -like '-*') { $i += if ($values[$i] -cin '-R', '--repo') { 2 } else { 1 } }
        $result.Kind = if ($i -ge $values.Count -or $values[$i] -in $script:GitHubTextCommands) { 'data' } else { 'unknown' }
    } elseif ($Name -in $script:MoreDataCommands) { $result.Kind = 'data' }
    if ($null -ne $script:RunOptionPatterns[$Name] -and $values -cmatch $script:RunOptionPatterns[$Name]) { $result.Kind = 'unknown' }
    # git clone -u <programm>, aber git push -u origin. git rebase -x <programm>, aber git clean -fdx.
    if ($Name -eq 'git' -and (($values -ccontains 'clone' -and $values -cmatch '^-u') -or
            ($values -ccontains 'rebase' -and $values -cmatch '^-[a-zA-Z]*x'))) { $result.Kind = 'unknown' }
    if ($Name -eq 'sed') { foreach ($script in (Get-SedScript -Arguments $values)) { if (Test-SedExecute -Script $script) { $result.Kind = 'unknown' } } }
    # `befehl` in einem Skript aus einem Heredoc: in Perl, Ruby und PHP wird er ausgefuehrt
    if ($Name -match '^(?:perl|ruby|php)$') { $result.Kind = 'unknown' }
    $result
}

function Add-ExecutedCall {
    <#
    .SYNOPSIS
        Nimmt einen Befehl auf, loest vorangestellte Befehle auf und liest Text, den er einer Shell gibt.
    #>
    [CmdletBinding()]
    param([hashtable]$State, [AllowEmptyCollection()][object[]]$Words, [string]$Raw, $Feed, [AllowNull()]$Segment,
        [AllowEmptyString()][string]$Text, [bool]$PowerShell, [int]$Depth, [bool]$HasHereString, [AllowNull()][AllowEmptyCollection()][object[]]$Source)

    if ($Depth -gt 8) { $State.Incomplete = $true; return }
    if ($Words.Count -gt 0 -and $Words[0].Value -cmatch $script:PlainCommandPattern) { $index = 0; $isAppended = $false }
    else {
        $resolved = Resolve-WrappedCommand -Words $Words -PowerShell:$PowerShell
        $index = $resolved.Index
        $isAppended = $resolved.Appended
    }
    if ($index -lt 0) {
        # EDITOR='...'; git commit
        foreach ($word in $Words) { if ($word.Value -match $script:CommandVariablePattern) { $State.Incomplete = $true } }
        return
    }
    $word = $Words[$index]
    $leaf = $word.Value -replace '^[\s\S]*[\\/]' -replace '\.exe$'
    $name = if ($leaf -cmatch '[^a-z0-9._-]') { $leaf.ToLowerInvariant() } else { $leaf }
    $arguments = @(for ($i = $index + 1; $i -lt $Words.Count; $i++) { $Words[$i] })
    if ($isAppended) { $arguments += New-ExecutedWord -Value '$()' -Dynamic $true }

    if (-not $PowerShell -and $leaf -cin 'for', 'case', 'select') { return }
    if (-not $PowerShell -and $leaf -ceq 'function') {
        # function name { befehl
        if ($arguments.Count -gt 1) {
            Add-ExecutedCall -State $State -Words $arguments[1..($arguments.Count - 1)] -Raw $Raw -Feed $Feed -Segment $Segment -Text $Text -PowerShell $false -Depth ($Depth + 1) -Source $Source
        }
        return
    }

    $call = [pscustomobject]@{
        Name = $leaf; Arguments = $arguments; PowerShell = $PowerShell; Opaque = $false; Text = $Raw
        Source = if ($isAppended) { $Source }
        Environment = if ($State.IsTracked -and $index -gt 0) { Get-ChangedEnvironment -State $State -Words $Words[0..($index - 1)] -Prefix } else { $State.Environment }
    }
    $State.Commands[$State.CommandCount++] = $call
    # "$DIR/gh" ist bekannt, "$X" und "$(...)" nicht
    if ($word.Dynamic -and $word.Value -notmatch '[\\/][\w.-]+$') {
        $call.Name = ''
        $call.Opaque = $true
        $State.Incomplete = $true
        return
    }
    $isShell = $name -in $script:PosixShells -or $name -in 'pwsh', 'powershell', 'cmd' -or
        ($PowerShell -and $name -in 'iex', 'invoke-expression') -or (-not $PowerShell -and $name -eq 'eval')
    # Ein Pfad ausserhalb der Programmordner ist eine Skriptdatei, ausser der Name ist eindeutig
    $isFile = $name -match '\.(?:sh|bash|ps1|cmd|bat|py)$' -or (-not $PowerShell -and $leaf -cin '.', 'source') -or
        ($word.Value -match '[\\/]' -and $name -notin 'git', 'gh' -and -not $isShell -and
        $word.Value -notmatch '^/(?:usr/)?(?:local/)?bin/|^Microsoft\.PowerShell\.\w+\\|\.exe$')

    for ($i = 0; $i -lt $index; $i++) { if ($Words[$i].Value -match $script:CommandVariablePattern) { $call.Opaque = $true } }
    if ($isShell) {
        if ($isAppended) { $State.Incomplete = $true }
        # Eine neue Shell erbt die Umgebung und gibt sie nicht zurueck, eval und iex laufen in derselben
        $outer = $State.Environment
        $State.Environment = $call.Environment
        $kind = Read-ShellCall -State $State -Name $name -Arguments $arguments -Feed $Feed -Depth $Depth
        if ($name -notin 'eval', 'iex', 'invoke-expression') { $State.Environment = $outer }
        if (-not $kind) { return }
    } elseif ($isFile) {
        $kind = 'script'
    } elseif (($name -eq 'find' -and @($arguments | Where-Object { $_.Value -match '^-(?:exec|ok)' }).Count -gt 0) -or
        ($name -in 'fd', 'fdfind' -and @($arguments | Where-Object { $_.Value -cmatch $script:FdRunPattern }).Count -gt 0)) {
        $isFd = $name -ne 'find'
        $runPattern = if ($isFd) { $script:FdRunPattern } else { '^-(?:exec|ok)' }
        $none = [pscustomobject]@{ Present = $false; Unknown = $false; Texts = @() }
        for ($i = 0; $i -lt $arguments.Count; $i++) {
            if ($arguments[$i].Value -cnotmatch $runPattern) { continue }
            $inner = [object[]]@(for ($i++; $i -lt $arguments.Count -and $arguments[$i].Value -ne ';' -and ($isFd -or $arguments[$i].Value -ne '+'); $i++) {
                    New-ExecutedWord -Value $arguments[$i].Value -Quoted $arguments[$i].Quoted -Dynamic ($arguments[$i].Dynamic -or $arguments[$i].Value -match '\{[./]*\}')
                })
            # fd haengt den Pfad an
            if ($isFd) { $inner += New-ExecutedWord -Value '$()' -Dynamic $true }
            Add-ExecutedCall -State $State -Words $inner -Raw $Raw -Feed $none -Segment $null -Text $Text -PowerShell $PowerShell -Depth ($Depth + 1)
        }
        return
    } else {
        if ($name -in $script:AliasCommands) { $State.Incomplete = $true }
        $isPlain = $Segment -and $index -eq 0 -and $word.Value -ceq $name -and -not $isAppended -and -not $HasHereString
        $info = Get-ExecutedKind -Name $name -Arguments $arguments -Segment $Segment -Text $Text -IsPlain:$isPlain
        if ($info.Hook) { $State.Incomplete = $true }
        $kind = $info.Kind
        if ($kind -eq 'data') {
            if ($info.Writes) { $State.Writes = $true }
            if ($info.WritesAny) { $State.WritesAny = $true }
            if ($info.Exports) { $State.Exports = $true }
            if ($info.Loads) { $State.Loads = $true }
            return
        }
    }

    # Ein Programm, das seine Argumente ausfuehren koennte
    $call.Opaque = $true
    $State.Unknown = $true
    if ($kind -eq 'script') { $State.Script = $true }
    if ($Feed.Present -or $isAppended -or @($arguments | Where-Object { $_.Dynamic }).Count -gt 0) { $State.Incomplete = $true }
}

# --- Bash -------------------------------------------------------------------------

function Get-ConstantOutput {
    <#
    .SYNOPSIS
        Liefert die Ausgabe von echo, printf oder cat mit Heredoc, wenn sie im Befehl steht, sonst $null.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)]$Segment, [AllowEmptyString()][string]$Text)

    $words = @(foreach ($word in $Segment.Words) { if (-not $word.Redirect) { $word } })
    if ($words.Count -eq 0) { return }
    if ($words[0].Value -ceq 'cat' -and $words.Count -eq 1 -and $Segment.Heredocs.Count -eq 1) {
        $doc = $Segment.Heredocs[0]
        return (New-ExecutedWord -Value $Text.Substring($doc.Start, $doc.End - $doc.Start) -Dynamic $doc.Dynamic)
    }
    if ($words[0].Value -cnotin 'echo', 'printf') { return }
    $rest = @($words | Select-Object -Skip 1 | Where-Object { $_.Quoted -or $_.Value -cnotmatch '^-[neE]+$' })
    New-ExecutedWord -Value (@(foreach ($word in $rest) { $word.Value }) -join ' ') -Dynamic ([bool]@($rest | Where-Object { $_.Dynamic }).Count)
}

function Read-BashText {
    <#
    .SYNOPSIS
        Nimmt alle Befehle eines Bash-Textes auf. Wirft eine Ausnahme, wenn er nicht sicher zerlegbar ist.
    #>
    [CmdletBinding()]
    param([hashtable]$State, [AllowEmptyString()][string]$Text, [int]$Depth)

    $parsed = if ($Depth -eq 0) { Get-ParsedBashCommand -Command $Text } else { Split-BashCommand -Command $Text }
    if ($parsed.GroupPipe) { $State.GroupFlow = $true }
    foreach ($segment in $parsed.Segments) {
        $first = ''
        $writes = $false
        foreach ($word in $segment.Words) {
            if (-not $word.Redirect) { if (-not $first) { $first = $word.Value }; continue }
            if ($word.Redirect -notlike '*>*') { continue }
            if ($word.Value -notmatch '^(?:-|\d+|/dev/.*)$') { $State.WritesAny = $true }
            if ($word.Value -notmatch $script:HarmlessFilePattern) { $writes = $true }
            if ($word.Value -match $script:HookFilePattern) { $State.Incomplete = $true }
        }
        # Ein- und Ausgabe einer Gruppe: die Befehle darin sind nicht einzeln zuzuordnen
        if (-not $first -or $first -cin '}', 'done', 'fi', 'esac') {
            if ($writes) { $State.Writes = $true }
            if ($segment.PipeTo) { $State.GroupFlow = $true }
        }
        if ($segment.PipeTo -and $segment.PipeTo.Words.Count -gt 0 -and
            $segment.PipeTo.Words[0].Value -cin '{', 'while', 'until', 'if', 'for', 'case') { $State.GroupFlow = $true }
    }
    $root = [pscustomobject]@{ Parent = $null }
    $shell = $root
    $environments = [System.Collections.Generic.Dictionary[object, hashtable]]::new()
    foreach ($segment in $parsed.Segments) {
        if ($State.IsTracked) {
            $next = $segment.Shell ?? $root
            if (-not [object]::ReferenceEquals($next, $shell)) {
                # Eine Untershell beginnt mit der Umgebung der aeusseren und gibt ihre Aenderungen nicht zurueck
                $environments[$shell] = $State.Environment
                for ($known = $next; $known -and -not $environments.ContainsKey($known); $known = $known.Parent) { $null = $known }
                $State.Environment = $environments[($known ?? $root)]
                $shell = $next
            }
            $words = @(foreach ($word in $segment.Words) { if (-not $word.Redirect) { $word } })
            if ($words.Count -gt 0) { $State.Environment = Get-ChangedEnvironment -State $State -Words $words }
        }
        if ($segment.IsPlain) {
            # Datenbefehl ohne Besonderheiten (Set-PlainSegmentInfo): fuehrt nichts aus, hoechstens schreibt er eine Datei
            $words = $segment.Words
            $index = $segment.PlainIndex
            if ($index -lt 0) { continue }
            $start = $words[0].Start
            $State.Commands[$State.CommandCount++] = [pscustomobject]@{
                Name = $words[$index].Value; Arguments = @(for ($i = $index + 1; $i -lt $words.Count; $i++) { if (-not $words[$i].Redirect) { $words[$i] } })
                PowerShell = $false; Opaque = $false; Text = $Text.Substring($start, $words[$words.Count - 1].End - $start); Source = $null; Environment = $State.Environment
            }
            if ($segment.Info.WritesFile) { $State.Writes = $true; $State.WritesAny = $true }
            continue
        }
        $unknown = $false
        $start = [int]::MaxValue; $end = 0
        $words = @(foreach ($word in $segment.Words) {
                if ($word.Start -lt $start) { $start = $word.Start }
                if ($word.End -gt $end) { $end = $word.End }
                if ($word.HereString) { continue }
                if (-not $word.Redirect) { $word } elseif ($word.Redirect -in '<', '<&', '<>') { $unknown = $true }
            })
        $texts = @(foreach ($word in $segment.Words) { if ($word.HereString) { $word } })
        $hasHereString = $texts.Count -gt 0
        $raw = $Text.Substring($start, $end - $start)
        foreach ($doc in $segment.Heredocs) {
            $body = $Text.Substring($doc.Start, $doc.End - $doc.Start)
            $raw += "`n" + $body
            $texts += New-ExecutedWord -Value $body -Dynamic $doc.Dynamic
        }
        $from = $segment.PipeFrom
        $isFed = $null -ne $from
        $feed = [pscustomobject]@{ Present = $isFed; Unknown = $unknown; Texts = $texts }
        $source = $null
        if ($isFed) {
            if (@($words | Where-Object { $_.Value -cmatch '(?:^|/)xargs$' }).Count -gt 0) {
                $origin = $from
                while ($origin.PipeFrom -and $origin.Words.Count -gt 0 -and $origin.Words[0].Value -cin $script:PassThroughCommands) { $origin = $origin.PipeFrom }
                $source = @(foreach ($word in $origin.Words) { if (-not $word.Redirect) { $word } })
            }
            $output = if ($from.PipeFrom) { $null } else { Get-ConstantOutput -Segment $from -Text $Text }
            if ($output) { $feed.Texts = @($texts) + $output }
            # printf und echo -e setzen \n und %s um
            if (-not $output -or $output.Value -match '[\\%]') { $feed.Unknown = $true }
        }
        Add-ExecutedCall -State $State -Words $words -Raw $raw -Feed $feed -Segment $segment -Text $Text -PowerShell $false -Depth $Depth -HasHereString $hasHereString -Source $source
    }
}

# --- PowerShell -------------------------------------------------------------------

function ConvertFrom-CommandElement {
    <#
    .SYNOPSIS
        Wandelt ein Element eines PowerShell-Befehls in ein Wort um.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Element)

    $isExpandable = $Element -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
    if ($isExpandable -or $Element -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        $quoted = $Element.StringConstantType -ne [System.Management.Automation.Language.StringConstantType]::BareWord
        # --base="x": die Anfuehrungszeichen gehoeren nicht zum Wert
        $value = if ($quoted) { $Element.Value } else { $Element.Value -replace '["'']', '' }
        $dynamic = $isExpandable -and $Element.NestedExpressions.Count -gt 0
        # [string]$c ohne Anfuehrungszeichen ist kein lesbarer Befehlstext
        return (New-ExecutedWord -Value $value -Quoted $quoted -Dynamic $dynamic -Computed ($dynamic -and -not $quoted))
    }
    $isBlock = $Element -is [System.Management.Automation.Language.ScriptBlockExpressionAst]
    $dynamic = if ($isBlock -or $Element -is [System.Management.Automation.Language.ConstantExpressionAst]) { $false }
    elseif ($Element -is [System.Management.Automation.Language.CommandParameterAst]) { $Element.Argument -and (ConvertFrom-CommandElement -Element $Element.Argument).Dynamic }
    elseif ($Element -is [System.Management.Automation.Language.ArrayLiteralAst]) { @($Element.Elements | Where-Object { (ConvertFrom-CommandElement -Element $_).Dynamic }).Count -gt 0 }
    else { $true }
    New-ExecutedWord -Value $Element.Extent.Text -Dynamic ([bool]$dynamic) -Block $isBlock -Computed ([bool]$dynamic)
}

function Get-CommandElementWord {
    <#
    .SYNOPSIS
        Liefert die Woerter eines Elements. Eine Liste bekommt ein Cmdlet als einzelne Werte. Ein Programm bekommt a,b als
        ein Wort und a, b als zwei. Nur aus Zeichenketten ('push','origin') bleibt sie zur Sicherheit getrennt.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Element, [bool]$IsCmdlet)

    if ($Element -isnot [System.Management.Automation.Language.ArrayLiteralAst]) { return (ConvertFrom-CommandElement -Element $Element) }
    $words = @(foreach ($item in $Element.Elements) { ConvertFrom-CommandElement -Element $item })
    if ($IsCmdlet -or @($words | Where-Object { -not $_.Quoted }).Count -eq 0) { return $words }
    $start = $Element.Extent.StartOffset
    $current = $words[0]
    for ($i = 1; $i -lt $words.Count; $i++) {
        $from = $Element.Elements[$i - 1].Extent.EndOffset - $start
        $between = $Element.Extent.Text.Substring($from, $Element.Elements[$i].Extent.StartOffset - $start - $from)
        if ($between -match '\s') { $current; $current = $words[$i]; continue }
        $next = $words[$i]
        $current = New-ExecutedWord -Value "$($current.Value),$($next.Value)" -Dynamic ($current.Dynamic -or $next.Dynamic) -Quoted ($current.Quoted -or $next.Quoted) -Computed ($current.Computed -or $next.Computed)
    }
    $current
}

function Test-KnownEnvironment {
    <#
    .SYNOPSIS
        Prueft, ob nach Remove-Item Env:X, Set-Item Env:X ... der Wert an jeder Stelle eines Textes feststeht (#326).
    .DESCRIPTION
        Nur dann, wenn jede Stelle, die X nennt, ein reines Lesen ($env:X) ist oder eine feste Aenderung an oberster Stelle: eine
        eigene Anweisung oder der Anfang einer Kette mit && und ||, nicht im Hintergrund. Was es auf andere Art nennt (if, try, iex,
        ein anderes Cmdlet, ein unbekannter Wert), muss hier niemand kennen: dann zaehlen diese Formen im ganzen Text nicht.
    .PARAMETER Assignments
        Die Aenderungen aus Read-PowerShellText.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast, [Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][object[]]$Assignments)

    $known = [System.Collections.Generic.List[object]]::new()
    $lastChange = 0
    foreach ($assignment in $Assignments) {
        $node = $assignment.Node
        if ($assignment.Value) {
            if ($node.Background) { return $false }
            while ($node.Parent -is [System.Management.Automation.Language.PipelineChainAst] -and $node.Parent.LhsPipelineChain -eq $node) { $node = $node.Parent; if ($node.Background) { return $false } }
        } elseif ($node.Operator -ne [System.Management.Automation.Language.TokenKind]::Equals -or $node.Right -isnot [System.Management.Automation.Language.CommandExpressionAst] -or
            $node.Right.Extent.Text -notmatch '^(?:"[^"$`]*"|''[^'']*''|\$null)$') { return $false }
        if ($node.Parent -isnot [System.Management.Automation.Language.NamedBlockAst] -or -not $node.Parent.Unnamed -or $node.Parent.Parent -ne $Ast) { return $false }
        $known.Add($assignment.Node.Extent)
        $lastChange = [math]::Max($lastChange, $assignment.Node.Extent.StartOffset)
    }
    foreach ($node in $Ast.FindAll({ $true }, $true)) {
        if ($node -is [System.Management.Automation.Language.VariableExpressionAst]) {
            if (-not $node.VariablePath.IsDriveQualified) { continue }
            # Reines Lesen: kein Ziel einer Zuweisung oder Schleife, kein [ref], kein ++
            for ($parent = $node.Parent; $parent; $parent = $parent.Parent) {
                if ($parent -is [System.Management.Automation.Language.ConvertExpressionAst] -or $parent -is [System.Management.Automation.Language.UnaryExpressionAst] -or
                    ($parent -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Extent.EndOffset -le $parent.Left.Extent.EndOffset) -or
                    ($parent -is [System.Management.Automation.Language.ForEachStatementAst] -and $parent.Variable -eq $node)) { break }
            }
            if (-not $parent) { $known.Add($node.Extent) }
        } elseif ((($node -is [System.Management.Automation.Language.ScriptBlockAst] -and $node -ne $Ast) -or $node -is [System.Management.Automation.Language.TrapStatementAst] -or
                (($node -is [System.Management.Automation.Language.PipelineAst] -or $node -is [System.Management.Automation.Language.PipelineChainAst]) -and $node.Background)) -and
            $node.Extent.StartOffset -lt $lastChange -and $node.Extent.Text -match '\bgh\b') {
            # Ein Block mit gh (function, & $s, Job) kann nach einer spaeteren Aenderung laufen
            return $false
        }
    }
    foreach ($mention in [regex]::Matches($Text, $script:EnvironmentMentionPattern)) {
        $isKnown = $false
        foreach ($extent in $known) { if ($extent.StartOffset -le $mention.Index -and $mention.Index -lt $extent.EndOffset) { $isKnown = $true; break } }
        if (-not $isKnown) { return $false }
    }
    $true
}

function Read-PowerShellText {
    <#
    .SYNOPSIS
        Nimmt alle Befehle eines PowerShell-Textes auf, auch in Bloecken, Schleifen, Funktionen und $( ).
        Wirft eine Ausnahme, wenn der Text nicht fehlerfrei lesbar ist.
    #>
    [CmdletBinding()]
    param([hashtable]$State, [AllowEmptyString()][string]$Text, [int]$Depth)

    if ($Depth -gt 0) { $State.Scripts.Add($Text) }
    $isProcess = $Depth -eq 0 -or $State.IsProcess
    $State.IsProcess = $false
    # Sehr viele Klammern: Schutz vor Stapelueberlauf im Parser
    if (($Text -replace '[^({\[]', '').Length -gt 2000) { throw [System.FormatException]::new('Zu viele Klammern') }
    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw [System.FormatException]::new('Nicht zerlegbar') }

    $calls = [System.Collections.Generic.List[object]]::new()
    $assignments = [System.Collections.Generic.List[object]]::new()
    $previous = [System.Collections.Generic.Dictionary[object, object]]::new()
    foreach ($node in $ast.FindAll({ $true }, $true)) {
        if ($node -is [System.Management.Automation.Language.CommandAst]) {
            $calls.Add($node)
        } elseif ($node -is [System.Management.Automation.Language.PipelineAst]) {
            for ($i = 1; $i -lt $node.PipelineElements.Count; $i++) { $previous[$node.PipelineElements[$i]] = [pscustomobject]@{ Stage = $node.PipelineElements[$i - 1]; IsFirst = $i -eq 1 } }
            if ($State.IsTracked -and ($node.Extent.Text -replace $script:EnvironmentOptionPattern, '') -match $script:EnvironmentCommandPattern -and $Matches['name'] -cin $script:TrackedVariables) {
                $assignments.Add([pscustomobject]@{ Name = $Matches['name']; Node = $node; Value = New-ExecutedWord -Value ("$($Matches['value'])" -replace '^\$null$|["'']') })
            }
        } elseif ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
            # .NET-Methoden, die Text ausfuehren oder Dateien schreiben
            $member = if ($node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $node.Member.Value } else { 'Invoke' }
            if ($member -match '^(?:Create|NewScriptBlock|InvokeScript|Invoke|Start|AddScript|AddCommand|Run|Exec|ShellExecute)$') { $State.Incomplete = $true }
            if ($member -match '^(?:Write|Append)') { $State.Writes = $true; $State.WritesAny = $true }
            if ($member -eq 'Create') { $calls.Add($node) }
        } elseif ($node -is [System.Management.Automation.Language.FileRedirectionAst]) {
            $target = $node.Location.Extent.Text.Trim('"', "'")
            if ($target -ne '$null') { $State.WritesAny = $true }
            if ($target -match $script:HookFilePattern) { $State.Incomplete = $true }
            if ($target -ne '$null' -and $target -notmatch $script:HarmlessFilePattern) { $State.Writes = $true }
        } elseif ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            if ($node.Left.Extent.Text -match '^\$\{?env:(?!PATH\b)' -and $node.Right.Extent.Text -match '[\s$]') { $State.Exports = $true }
            if ($node.Left.Extent.Text -match $script:CommandVariablePattern) { $State.Incomplete = $true }
            if ($State.IsTracked -and $node.Left.Extent.Text -match '^\$\{?env:(?<name>\w+)\}?$' -and $Matches['name'] -in $script:TrackedVariables) { $assignments.Add([pscustomobject]@{ Name = $Matches['name']; Node = $node; Value = $null }) }
        }
    }
    # Ohne sicheren Wert bleibt nur $env:X = ... wie bisher. Text in iex und Create laeuft im selben Prozess wie der Befehl darum und
    # zaehlt nie, Text in pwsh -c nur, wenn der Befehl ausserhalb davon nichts dazu sagt.
    if (@($assignments | Where-Object { $_.Value }).Count -and -not ($isProcess -and
            [regex]::Matches($Text, $script:EnvironmentMentionPattern).Count -eq [regex]::Matches($State.Text, $script:EnvironmentMentionPattern).Count -and
            (Test-KnownEnvironment -Ast $ast -Text $Text -Assignments $assignments))) {
        $assignments = @($assignments | Where-Object { -not $_.Value })
    }
    $environment = $State.Environment
    foreach ($call in $calls) {
        if ($assignments.Count -gt 0) {
            # $env:X = 'a': die letzte Zuweisung vor dem Befehl. Steht sie in einem anderen Block (if), ist der Wert unbekannt.
            $start = $call.Extent.StartOffset
            $State.Environment = $environment.Clone()
            foreach ($assignment in $assignments) {
                $node = $assignment.Node
                if ($node.Extent.EndOffset -gt $start) { break }
                if ($assignment.Value) { $State.Environment[$assignment.Name] = $assignment.Value; continue }
                $value = if ($node.Right -is [System.Management.Automation.Language.CommandExpressionAst]) { $node.Right.Expression }
                $isKnown = $value -and $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Equals -and $node.Parent.Extent.EndOffset -ge $start
                $State.Environment[$assignment.Name] = if ($isKnown -and $value.Extent.Text -eq '$null') { New-ExecutedWord }
                elseif ($isKnown) { ConvertFrom-CommandElement -Element $value } else { New-ExecutedWord -Value '$' -Dynamic $true }
            }
        }
        if ($call -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
            # [scriptblock]::Create('...') wie iex '...' (#326)
            $script = Get-ScriptBlockText -Ast $call
            if ($script) { Read-NestedText -State $State -Text $script -PowerShell $true -Depth ($Depth + 1) }
            continue
        }
        $words = [System.Collections.Generic.List[object]]::new()
        $verbatim = $false
        $isCmdlet = "$($call.GetCommandName())" -match $script:CmdletPattern
        foreach ($element in $call.CommandElements) {
            if ($verbatim) {
                # Hinter --% reicht PowerShell den Text unveraendert durch
                foreach ($part in ($element.Extent.Text -split '\s+' -ne '')) { $words.Add((New-ExecutedWord -Value $part.Trim('"') -Dynamic $part.Contains('%'))) }
                continue
            }
            foreach ($word in (Get-CommandElementWord -Element $element -IsCmdlet $isCmdlet)) {
                if ($word.Value -eq '--%') { $verbatim = $true } else { $words.Add($word) }
            }
        }
        # & { ... }: die Befehle im Block stehen selbst im Syntaxbaum
        if ($words.Count -eq 0 -or $words[0].Block) { continue }
        $feed = [pscustomobject]@{ Present = $previous.ContainsKey($call); Unknown = $false; Texts = [System.Collections.Generic.List[object]]::new() }
        $source = $null
        if ($feed.Present) {
            $before = $previous[$call]
            if (@($words | Where-Object { $_.Value -cmatch '(?:^|/)xargs$' }).Count -gt 0) {
                $stage = $before.Stage
                while ($stage -is [System.Management.Automation.Language.CommandAst] -and "$($stage.GetCommandName())" -cin $script:PassThroughCommands -and $previous.ContainsKey($stage)) { $stage = $previous[$stage].Stage }
                if ($stage -is [System.Management.Automation.Language.CommandAst]) { $source = @(foreach ($element in $stage.CommandElements) { ConvertFrom-CommandElement -Element $element }) }
            }
            $value = $null
            if ($before.IsFirst -and $before.Stage -is [System.Management.Automation.Language.CommandExpressionAst]) {
                $value = ConvertFrom-CommandElement -Element $before.Stage.Expression
            } elseif ($before.IsFirst -and $before.Stage -is [System.Management.Automation.Language.CommandAst] -and
                $before.Stage.CommandElements.Count -eq 2 -and "$($before.Stage.GetCommandName())" -in 'echo', 'Write-Output') {
                $value = ConvertFrom-CommandElement -Element $before.Stage.CommandElements[1]
            }
            if ($value -and -not $value.Dynamic) { $feed.Texts.Add($value) } else { $feed.Unknown = $true }
        }
        Add-ExecutedCall -State $State -Words $words.ToArray() -Raw $call.Extent.Text -Feed $feed -Segment $null -Text $Text -PowerShell $true -Depth $Depth -Source $source
    }
}

# --- Einstieg ---------------------------------------------------------------------

function Get-ExecutedCommand {
    <#
    .SYNOPSIS
        Liefert jeden Befehl, den ein Shell-Text ausfuehren wuerde, mit Name und Argumenten. Fuehrt nichts aus, wirft nie.

    .DESCRIPTION
        Erfasst auch Befehle in $( ), Backticks, Untershells, Schleifen, Bedingungen, Funktionen und Bloecken sowie den
        Text von bash/sh -c, pwsh -Command/-EncodedCommand, cmd /c, eval, Invoke-Expression, [scriptblock]::Create, find -exec und Text, der per
        Heredoc, Here-String oder fester Pipe in eine Shell geht. Vorangestellte Befehle (sudo, env, time, command, timeout,
        xargs ..., &) sind entfernt. fd -x (auch -0x) zaehlt wie find -exec. Text in Argumenten, Kommentaren, Heredocs und Suchmustern ist kein Befehl.

        Regeln fuer Aufrufer:
        - Complete = $false: Teile waren nicht lesbar oder der Text koennte auf einem Umweg laufen (Syntaxfehler, $X als
          Befehl, Text aus einer Variable oder Datei, alias, EDITOR=..., eine Datei in .git/hooks).
          Die Liste ist dann unvollstaendig. Ein Waechter muss zusaetzlich den ganzen Text pruefen, nie einfach durchlassen.
        - Opaque = $true an einem Befehl: ein unbekanntes Programm oder eine Skriptdatei, die ihre Argumente ausfuehren
          koennte (npx x ..., ssh host "..."). Ein Waechter muss dann den Text dieses Befehls pruefen.
        - Aufrufe von .NET-Methoden ([IO.Directory]::Delete(...), $x.Delete(), gci | ForEach-Object Delete) sind keine
          Befehle: sie fehlen in der Liste, und Complete bleibt $true. Wer sie braucht, muss sie selbst pruefen. Ausnahme:
          Methoden, die Text ausfuehren (Create, InvokeScript, Start, Run ...), machen das Ergebnis unvollstaendig.
        - Der Inhalt von Skriptdateien ist unbekannt. Das macht das Ergebnis nur dann unvollstaendig, wenn der Text selbst
          eine Datei schreibt. cd wird nicht verfolgt.
        - Im Zweifel steht ein Befehl zu viel in der Liste, etwa aus einer Funktion, die niemand aufruft.

    .PARAMETER Command
        Der Text des Shell-Werkzeugs.
    .PARAMETER PowerShell
        Der Text ist PowerShell, sonst Bash.

    .OUTPUTS
        PSCustomObject mit Complete, Scripts (PowerShell-Texte aus pwsh -c, iex, [scriptblock]::Create ...) und Commands. Je Befehl:
          Name        Programmname ohne Pfad und .exe, Schreibweise wie im Text. '' wenn er erst bei der Ausfuehrung feststeht.
          Arguments   Woerter in Reihenfolge: Value (ohne Anfuehrungszeichen), Dynamic ($true = enthaelt eine Variable, $( )
                      o. ae., Value ist dann der Quelltext oder '$()'), Quoted, Block (PowerShell-Block { }), Computed
                      (PowerShell: Value ist ein Ausdruck), Redirect (leer).
                      Eine PowerShell-Liste liefert bei Cmdlets einzelne Woerter. Programme bekommen a,b als ein Wort 'a,b'
                      und a, b (mit Leerzeichen) als zwei. Eine Liste nur aus Zeichenketten in Anfuehrungszeichen
                      ('push','origin') steht zur Sicherheit immer in einzelnen Woertern.
                      Suchmuster und ~ bleiben, wie sie dastehen, und gelten als fest. Umleitungen fehlen.
          PowerShell  $true, wenn PowerShell-Regeln galten.
          Opaque      siehe oben.
          Text        Quelltext des Befehls samt Heredoc.
          Source      Woerter des Befehls, dessen Ausgabe xargs an diesen anhaengt, sonst $null.
          Environment Werte der Umgebungsvariablen aus $TrackedVariables, die der Text gesetzt hat (Name -> Wort, leer = entfernt):
                      X=1 befehl, env -u X, export, $env:X = '...', Set-Item Env:X ..., auch fuer Befehle in bash -c. Fehlt ein Name, gilt die Umgebung.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell)

    $state = @{
        Commands   = @{}
        CommandCount = 0
        Scripts    = [System.Collections.Generic.List[string]]::new()
        Environment = @{}
        Variables  = @{}      # Bash: gesetzt, aber nicht exportiert
        Text       = ''       # der ganze Befehl
        IsProcess  = $false   # der naechste PowerShell-Text laeuft in einer eigenen Shell (pwsh -c)
        IsTracked  = $false   # eine Variable aus $TrackedVariables kommt vor
        Incomplete = $false
        Unknown    = $false   # ein Programm, das Text ausfuehren koennte
        Script     = $false   # eine Skriptdatei laeuft
        Writes     = $false   # ein Datenbefehl schreibt eine Datei, die kein Textformat ist
        WritesAny  = $false   # irgendeine Datei wird geschrieben
        Exports    = $false   # Text geht ueber die Umgebung an andere Programme
        Loads      = $false   # ein Cmdlet laedt eine PowerShell-Datei
        GroupFlow  = $false   # eine Pipe an oder aus einer Gruppe
    }
    $text = $Command.Replace("`r`n", "`n")
    $cache = $script:ExecutedCommandCache
    if ($cache -and $cache.PowerShell -eq [bool]$PowerShell -and $cache.Text -ceq $text) { return $cache.Result }
    $state.Text = $text
    $state.IsTracked = $text -match ($script:TrackedVariables -join '|')
    Read-NestedText -State $state -Text $text -PowerShell ([bool]$PowerShell) -Depth 0 -Dynamic $false
    # Text, der auf einem Umweg bei einem Programm landen kann
    if ($state.Unknown -and ($state.Writes -or $state.Exports -or $state.GroupFlow)) { $state.Incomplete = $true }
    if (($state.Script -and $state.WritesAny) -or ($state.Loads -and $state.Writes)) { $state.Incomplete = $true }
    $result = [pscustomobject]@{ Complete = -not $state.Incomplete; Scripts = $state.Scripts.ToArray(); Commands = @(for ($i = 0; $i -lt $state.CommandCount; $i++) { $state.Commands[$i] }) }
    # Mit einer Variable aus $TrackedVariables haengt das Ergebnis auch von der Umgebung ab
    if (-not $state.IsTracked) { $script:ExecutedCommandCache = @{ Text = $text; PowerShell = [bool]$PowerShell; Result = $result } }
    $result
}
