#Requires -Version 7.4
Set-StrictMode -Version Latest

<#
.SYNOPSIS
    Regeln des destructive-command-guard je ausgefuehrtem Befehl (#305).

.DESCRIPTION
    Wird von Get-DestructivePattern (HookHelpers.ps1) nach BashCommand.ps1 und ExecutedCommand.ps1 geladen. Fuehrt nie
    etwas aus. Einstieg: Find-DestructiveCommand.

    Die bisherige Pruefung (Find-DestructiveShellCommand, Test-PowerShellRootDelete) bleibt das Netz. Hier kommen
    Formen dazu, die sie nicht erkennt: git push --force an jeder Stelle und +branch, git -C ... reset --hard,
    git clean, chmod und find auf geschuetzte Ordner, Format-Volume. Die geschuetzten Ordner stehen in
    Get-RootDeleteTarget. Ausgeblendet wird nur Text, der nachweislich allein in eine Datei geschrieben wird.
#>

$script:RootDeleteName = 'Remove-Item -Recurse -Force (Wurzelpfad)'
$script:GuardedNamePattern = '^(?:git|chmod|find|format-volume)$'
# Nur neben diesen Befehlen gilt geschriebener Text als harmlos (Hide-WrittenText), dazu gh issue und gh pr. Bewusst
# kurz: curl, Invoke-RestMethod oder ein fremdes Get-X -Query koennten den Text an einen Server geben.
$script:WriteCommandPattern = '^(?:Set-Content|Add-Content|ac|Out-File|Tee-Object|tee)$'
$script:HarmlessBesideTextPattern = '^(?:git|echo|Write-(?:Output|Host|Information|Verbose|Warning)|Out-(?:Null|String|Host)|Format-(?:Table|List)|Get-Date|' +
    'Set-Location|cd|Push-Location|Pop-Location|Test-Path|Join-Path)$'
# Dateien, die eine Shell beim naechsten Start ausfuehrt, und Funktionen: Text darin ist ein Befehl
$script:StartupFilePattern = '\b(?:function|alias):|\$profile\b|_profile\.ps1|\bprofile\.ps1|\.(?:bash|zsh|k?sh)rc\b|\.(?:bash_|z)?profile\b|\.bash_login\b|[\\/]startup[\\/]'
# Dateien, die git ausfuehrt (#306): ein Ordner fuer Hooks oder der Name eines Hooks. Text darin ist ein Befehl.
# 'update' und 'hooks' sind Alltagswoerter und zaehlen nur als Teil eines Pfads oder als Ziel von cd.
$script:GitHookPattern = '(?<![\w.-])(?:\.git|\.husky|\.?git-?hooks)(?![\w.-])|[\\/]hooks?(?![\w.-])|(?<![\w.-])hooks[\\/]|' +
    '\b(?:cd|chdir|sl|pushd|(?:Set|Push)-Location)\s+(?:-\w+\s+)?["'']?hooks\b|hooksPath|' +
    '(?<![\w-])(?:(?:pre|post)-applypatch|applypatch-msg|pre-commit|pre-merge-commit|prepare-commit-msg|commit-msg|post-commit|pre-rebase|post-checkout|' +
    'post-merge|pre-push|pre-receive|post-receive|post-update|proc-receive|reference-transaction|push-to-checkout|pre-auto-gc|post-rewrite|' +
    'post-index-change|sendemail-validate|fsmonitor-watchman|p4-(?:changelist|prepare-changelist|post-changelist|pre-submit))(?![\w-])'
# Laengere Texte werden nur als Woerter geprueft: Get-ExecutedCommand braucht fuer sehr viele Befehle zu lange
$script:MaximumParseLength = 20000

# --- Regeln je Befehl ---------------------------------------------------------------

function Find-DestructiveGitCall {
    <#
    .SYNOPSIS
        Prueft die Argumente von git: push mit Zwang, reset --hard, clean auf geschuetzte Ordner.
    .DESCRIPTION
        --dry-run hebt nur ein +branch auf (#315). Nicht, wenn --no-dry-run folgt, ein Wort unbekannt ist oder der Text kein
        sicher gelesener Befehl ist (FreeText): dort koennte --dry-run zu einem anderen Programm gehoeren.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments, [switch]$FreeText)

    # Globale Optionen vor dem Unterbefehl. Eine Variable dort kann leer sein.
    $folders = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $word = $Arguments[$i]
        if ($word -ceq '-C') { $i++; if ($i -lt $Arguments.Count) { $folders.Add($Arguments[$i]) } }
        elseif ($word -cin '-c', '--git-dir', '--work-tree', '--namespace', '--config-env', '--super-prefix', '--attr-source') { $i++ }
        elseif ($word -and -not $word.StartsWith('-') -and -not $word.StartsWith('$')) { break }
    }
    if ($i -ge $Arguments.Count) { return '' }
    $command = $Arguments[$i]
    $rest = [string[]]@(for ($i++; $i -lt $Arguments.Count; $i++) { $Arguments[$i] })

    if ($command -ceq 'push') {
        $push = Read-GitPushArgument -Words $rest
        if ($push.Options -ccontains 'force') { return 'git push --force' }
        $dryRun = @($push.Options -cmatch '^(?:no-)?dry-run$')
        $isDryRun = -not $FreeText -and $dryRun.Count -gt 0 -and $dryRun[-1] -ceq 'dry-run' -and -not ($rest -match '^[$@({]')
        foreach ($word in $push.Arguments) {
            # Schalter hinter -- sind fuer git Branches. Sie zaehlen weiter, falls der Text anders gemeint war.
            if ($word -ceq '--force' -or $word -cmatch '^-[a-np-zA-Z0-9]*f' -or ($word -match '^\+.' -and -not $isDryRun)) { return 'git push --force' }
        }
    } elseif ($command -ceq 'reset') {
        # git nimmt auch eindeutige Abkuerzungen
        foreach ($word in $rest) { if ($word -eq '--') { break }; if ($word -cmatch '^--h(?:a|ar|ard)?$') { return 'git reset --hard' } }
    } elseif ($command -ceq 'clean') {
        $force = $false; $isDryRun = $false
        for ($i = 0; $i -lt $rest.Count; $i++) {
            $word = $rest[$i]
            if ($word -cmatch '^--no-d') { $isDryRun = $false; continue }
            # Hinter -e steht ein Muster: -en ist kein -n
            if ($word -cmatch '^-[a-df-zA-Z]*n|^--dry-run$') { $isDryRun = $true }
            if ($word -cmatch '^-[a-df-zA-Z]*e$|^--e(?:x|xc|xcl|xclu|xclud|xclude)?$') { $i++ }
            if ($word -cmatch '^-[a-zA-Z]*f|^--f(?:o|or|orc|orce)?$') { $force = $true }
            elseif (-not $word.StartsWith('-')) { $folders.Add($word) }
        }
        if (-not $force -or $isDryRun) { return '' }
        foreach ($folder in $folders) {
            # '*' und das aktuelle Verzeichnis sind der Normalfall von git clean
            if ((Get-RootDeleteTarget -Target $folder) -notin '', 'rm -rf *') { return 'git clean -f (Wurzelpfad)' }
        }
    }
    ''
}

function Read-FindExpression {
    <#
    .SYNOPSIS
        Liest eine Bedingung von find bis zum Ende oder zur schliessenden Klammer. Liefert, ob sie auf Namen einengt.
    .DESCRIPTION
        Bei -o muss jeder Zweig selbst einengen. Ein Loeschen ohne einengenden Filter davor (im selben Zweig oder vor der
        Klammer) setzt State.Unsafe.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][hashtable]$State, [bool]$Outer, [int]$Depth)

    if ($Depth -gt 50) { $State.Unsafe = $true; $State.Pos = $State.Words.Count; return $false }
    $all = $true; $branch = $false; $isNegated = $false
    while ($State.Pos -lt $State.Words.Count) {
        $word = $State.Words[$State.Pos]
        $State.Pos++
        if ($word -eq ')') { break }
        if ($word -in '-o', '-or', ',') { $all = $all -and $branch; $branch = $false; $isNegated = $false; continue }
        if ($word -in '!', '-not') { $isNegated = -not $isNegated; continue }
        $narrows = $false
        if ($word -eq '(') {
            $narrows = Read-FindExpression -State $State -Outer ($Outer -or $branch) -Depth ($Depth + 1)
        } elseif ($word -match '^-(?:i?name|i?path|i?wholename|i?regex|i?lname)$') {
            if ($State.Pos -lt $State.Words.Count) { $narrows = $State.Words[$State.Pos] -match '\w' }
            $State.Pos++
        } elseif ($word -match '^-(?:[acm](?:min|time)|size|s?newer\w*)$') {
            $narrows = $State.IsTemp
            $State.Pos++
        } elseif ($word -eq '-empty') { $narrows = $true }
        elseif ($word -eq '-delete' -or ($word -match '^-(?:exec|ok)(?:dir)?$' -and $State.Pos -lt $State.Words.Count -and $State.Words[$State.Pos] -match '(?:^|/)rm$')) {
            if (-not $Outer -and -not $branch) { $State.Unsafe = $true }
        }
        if ($narrows -and -not $isNegated) { $branch = $true }
        $isNegated = $false
    }
    $all -and $branch
}

function Find-DestructiveFindCall {
    <#
    .SYNOPSIS
        Prueft find mit -delete oder -exec rm auf einem geschuetzten Ordner.
    .DESCRIPTION
        Ein Namensfilter vor dem Loeschen (find / -name x.log -delete) laesst den Aufruf zu, wie bei Get-ChildItem mit
        -Filter, auch \( -name bin -o -name obj \). Ein verneinter Filter, '*' und ein Zweig von -o ohne eigenen Namen
        engen nicht ein. Alter und Groesse zaehlen nur unter /tmp.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    $i = 0
    while ($i -lt $Arguments.Count -and $Arguments[$i] -cmatch '^-(?:[HLP]+|O\d)$') { $i++ }
    $isRoot = $false; $isTemp = $true
    for (; $i -lt $Arguments.Count -and $Arguments[$i] -notmatch '^(?:-|[(!]$)'; $i++) {
        if (-not (Get-RootDeleteTarget -Target $Arguments[$i])) { continue }
        $isRoot = $true
        if ($Arguments[$i] -notmatch '^/(?:var/)?tmp/*$') { $isTemp = $false }
    }
    if (-not $isRoot) { return '' }
    $state = @{ Words = $Arguments; Pos = $i; IsTemp = $isTemp; Unsafe = $false }
    # Eine ueberzaehlige Klammer beendet die Bedingung zu frueh: der Rest zaehlt fuer sich
    while ($state.Pos -lt $Arguments.Count) { $null = Read-FindExpression -State $state -Outer $false -Depth 0 }
    if ($state.Unsafe) { return 'find -delete (Wurzelpfad)' }
    ''
}

function Find-DestructiveFeed {
    <#
    .SYNOPSIS
        Prueft rm hinter xargs: find ~ | xargs rm -rf loescht dasselbe wie find ~ -delete (#315).
    .DESCRIPTION
        Nur die Stufe direkt davor: find mit denselben Regeln wie bei -delete (ein Namensfilter laesst den Aufruf zu) und feste
        Ziele aus echo oder printf. Ein Filter dazwischen (grep) laesst ihn zu, wie Where-Object vor Remove-Item.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Call)

    $arguments = [string[]]@(foreach ($word in $Call.Arguments) { $word.Value })
    # xargs sh -c 'rm -rf {}'
    if ($Call.Name -ne 'rm' -and -not ($Call.Name -in $script:PosixShells -and $arguments -cmatch '\brm\b')) { return '' }
    $index = (Resolve-WrappedCommand -Words $Call.Source).Index
    if ($index -lt 0) { return '' }
    $values = [string[]]@(for ($i = $index + 1; $i -lt $Call.Source.Count; $i++) { $Call.Source[$i].Value })
    switch (Get-CommandLeaf -Value $Call.Source[$index].Value) {
        'find' { return (Find-DestructiveFindCall -Arguments ($values + '-delete')) }
        { $_ -in 'echo', 'printf' } { return (Find-RootDelete -Words (@($arguments -split '\s+' -ne '') + @($values -split '\s+' -ne '') | ForEach-Object -Begin { 'rm' } -Process { $_ })) }
    }
    ''
}

function Test-OpenMode {
    <#
    .SYNOPSIS
        Prueft, ob ein Modus von chmod allen alles erlaubt: 777, a+rwx, u=rwx,g=rwx,o=rwx (#315).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Mode)

    if ($Mode -cmatch '^[02-7]?777$') { return $true }
    $granted = @{ u = ''; g = ''; o = '' }
    foreach ($clause in $Mode.Split(',')) {
        if ($clause -cnotmatch '^(?<who>[ugoa]*)(?<changes>(?:[-+=][rwxXst]*)+)$') { return $false }
        $who = if (-not $Matches['who'] -or $Matches['who'].Contains('a')) { 'ugo' } else { $Matches['who'] }
        foreach ($change in [regex]::Matches($Matches['changes'], '(?<operator>[-+=])(?<rights>[rwxXst]*)')) {
            $rights = $change.Groups['rights'].Value
            foreach ($class in $who.ToCharArray()) {
                $key = "$class"
                switch ($change.Groups['operator'].Value) {
                    '=' { $granted[$key] = $rights }
                    '+' { $granted[$key] += $rights }
                    '-' { if ($rights) { $granted[$key] = $granted[$key] -creplace "[$rights]", '' } }
                }
            }
        }
    }
    foreach ($rights in $granted.Values) { foreach ($right in 'r', 'w', 'x') { if (-not $rights.Contains($right)) { return $false } } }
    $true
}

function Find-DestructiveCall {
    <#
    .SYNOPSIS
        Prueft einen Befehl mit Name und Argumenten. Liefert den Musternamen oder ''.
    .PARAMETER FreeText
        Name und Argumente stammen aus freiem Text (Find-DestructiveWord), nicht aus einem sicher gelesenen Befehl.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Name, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments, [switch]$FreeText)

    switch ($Name) {
        'git' { return (Find-DestructiveGitCall -Arguments $Arguments -FreeText:$FreeText) }
        'find' { return (Find-DestructiveFindCall -Arguments $Arguments) }
        'chmod' {
            foreach ($word in $Arguments) { if (Test-OpenMode -Mode $word) { return 'chmod 777' } }
            # In freiem Text ist u=rwx,g=rwx,o=rwx am Komma getrennt
            $modes = @($Arguments -cmatch '^[ugoa]+[-+=]')
            if ($modes.Count -gt 1 -and (Test-OpenMode -Mode ($modes -join ','))) { return 'chmod 777' }
        }
        'Format-Volume' {
            foreach ($word in $Arguments) { if ($word -match '^-wh\w*(?::\$?(?:true|1))?$') { return '' } }
            return 'Format-Volume'
        }
    }
    ''
}

function Find-DestructiveWord {
    <#
    .SYNOPSIS
        Wendet dieselben Regeln auf freien Text an, der nicht sicher als Befehl lesbar ist: jedes Wort mit einem
        geprueften Namen gilt als Befehl, die Woerter bis zum naechsten Trenner als seine Argumente.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)

    if ($Text -notmatch '(?i)git|chmod|find|format-volume') { return '' }
    # find ~ | xargs rm: dasselbe wie find ~ -delete (Find-DestructiveFeed)
    $Text = $Text -replace '\|\s*(?:sudo\s+)?xargs\b[^;|&\r\n]*\brm\b', ' -delete '
    foreach ($part in (($Text -replace '\\\r?\n|`\r?\n', ' ') -split '[;|&\r\n]+')) {
        # git zaehlt nur mit einem Unterbefehl aus Find-DestructiveGitCall
        if ($part -notmatch '(?i)push|reset|clean|chmod|find|format-volume') { continue }
        # Maskierte Klammern \( \) gehoeren zu find und bleiben als eigenes Wort, alle anderen trennen nur
        $plain = $part -replace '\\+\(|["'']\(["'']', "`u{1}" -replace '\\+\)|["'']\)["'']', "`u{2}" -replace '["''`(){}]|\\(?=["''])', ' '
        $words = [string[]]@($plain -replace "`u{1}", ' ( ' -replace "`u{2}", ' ) ' -split '[\s,]+' -ne '')
        for ($i = 0; $i -lt $words.Count; $i++) {
            $name = ($words[$i] -split '[\\/]')[-1] -replace '\.exe$', ''
            if ($name -notmatch $script:GuardedNamePattern) { continue }
            # Hoechstens 60 Woerter je Fund: der Aufwand bleibt linear
            $end = [math]::Min($words.Count, $i + 61)
            $found = Find-DestructiveCall -Name $name -Arguments ([string[]]@(for ($j = $i + 1; $j -lt $end; $j++) { $words[$j] })) -FreeText
            if ($found) { return $found }
        }
    }
    ''
}

# --- Text, der nur in eine Datei geschrieben wird -------------------------------------

function Test-HarmlessBesideText {
    <#
    .SYNOPSIS
        Prueft, ob ein Befehl neben geschriebenem Text stehen darf, ohne dass der Text als Befehl zaehlen muss.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][pscustomobject]$Call)

    if ($Call.Opaque) { return $false }
    if ($Call.Name -match $script:WriteCommandPattern -or $Call.Name -match $script:HarmlessBesideTextPattern) { return $true }
    if ($Call.Name -ne 'gh') { return $false }
    $i = 0
    while ($i -lt $Call.Arguments.Count -and $Call.Arguments[$i].Value.StartsWith('-')) { $i += if ($Call.Arguments[$i].Value -cin '-R', '--repo') { 2 } else { 1 } }
    $i -lt $Call.Arguments.Count -and $Call.Arguments[$i].Value -cin 'issue', 'pr'
}

function Hide-WrittenText {
    <#
    .SYNOPSIS
        Ersetzt im PowerShell-Werkzeug konstante Zeichenketten, die nur in eine Datei geschrieben werden, durch '_'.
    .DESCRIPTION
        'DROP TABLE' | Set-Content x.md, Set-Content x.md 'DROP TABLE', 'DROP TABLE' > x.md und $t = 'DROP TABLE'.
        Nur wenn im ganzen Befehl nichts laeuft, das den Text oder die Datei verwenden koennte: Get-ExecutedCommand ist
        vollstaendig, jeder Befehl steht auf der kurzen Liste in Test-HarmlessBesideText, es gibt keinen Methodenaufruf
        (.NET), kein Ziel wie $PROFILE und nichts, was nach einem git-Hook aussieht. Sonst bleibt alles stehen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [Parameter(Mandatory)][pscustomobject]$Result)

    if (-not $Result.Complete -or $Command -match $script:StartupFilePattern -or $Command -match $script:GitHookPattern) { return $Command }
    foreach ($call in $Result.Commands) { if (-not (Test-HarmlessBesideText -Call $call)) { return $Command } }
    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { return $Command }
    if ($ast.Find({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) { return $Command }

    $texts = [System.Collections.Generic.List[object]]::new()
    $addConstant = {
        param($Expression)
        $items = if ($Expression -is [System.Management.Automation.Language.ArrayLiteralAst]) { $Expression.Elements } else { , $Expression }
        foreach ($item in $items) { if (Test-QuotedConstantString -Ast $item) { $texts.Add($item.Extent) } }
    }
    foreach ($node in $ast.FindAll({ $true }, $true)) {
        if ($node -is [System.Management.Automation.Language.PipelineAst]) {
            $first = $node.PipelineElements[0]
            $isWritten = $node.PipelineElements.Count -gt 1 -or @($first.Redirections).Count -gt 0
            for ($i = 1; $i -lt $node.PipelineElements.Count; $i++) {
                $stage = $node.PipelineElements[$i]
                if ($stage -isnot [System.Management.Automation.Language.CommandAst] -or "$($stage.GetCommandName())" -notmatch $script:WriteCommandPattern) { $isWritten = $false }
            }
            if (-not $isWritten) { continue }
            if ($first -is [System.Management.Automation.Language.CommandExpressionAst]) { & $addConstant $first.Expression }
            elseif ("$($first.GetCommandName())" -in 'Write-Output', 'echo') { foreach ($element in $first.CommandElements) { & $addConstant $element } }
        } elseif ($node -is [System.Management.Automation.Language.CommandAst]) {
            if ("$($node.GetCommandName())" -match $script:WriteCommandPattern) { foreach ($element in $node.CommandElements) { & $addConstant $element } }
        } elseif ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            # Nur eine einfache Variable: $c.CommandText = '...' und $env:X = '...' wirken ausserhalb
            $variable = $node.Left -as [System.Management.Automation.Language.VariableExpressionAst]
            if ($variable -and -not $variable.VariablePath.IsDriveQualified -and $node.Right -is [System.Management.Automation.Language.CommandExpressionAst]) { & $addConstant $node.Right.Expression }
        }
    }
    if ($texts.Count -eq 0) { return $Command }
    $chars = $Command.ToCharArray()
    foreach ($extent in $texts) {
        # Die Anfuehrungszeichen bleiben stehen, bei @'...'@ zwei Zeichen je Seite
        $edge = if ($extent.Text.StartsWith('@')) { 2 } else { 1 }
        Hide-TextRange $chars ($extent.StartOffset + $edge) ($extent.EndOffset - $edge) $null '_'
    }
    [string]::new($chars)
}

# --- Feste Werte in PowerShell einsetzen (#315) ------------------------------------------------

# Eine Variable, ein foreach oder eine Pipeline mit festen Werten verdeckt das Ziel: $p = 'C:\...'; Remove-Item $p. Statt jede
# Regel Variablen lesen zu lassen, entsteht derselbe Befehl noch einmal mit eingesetzten Werten und geht durch dieselben Regeln.
# Ein Wert ist hier ein Objekt mit Items (Zeichenketten) und Table (Text der Parameter beim Splatting einer Hashtable).

# Grenzen gegen lange Laufzeit. Was darueber liegt, bleibt als Variable stehen und gilt damit wie bisher als unbekannt.
$script:ConstantLimit = @{ Values = 500; Definitions = 50; Variants = 8; ItemLength = 1000; TextLength = 40000 }
# Variablen mit bekannter Bedeutung bleiben als Text stehen, Get-RootDeleteTarget kennt sie
$script:KnownVariablePattern = '^(?:HOME|PWD|env:.+|true|false|null|PSScriptRoot)$'

function New-ConstantValue {
    <#
    .SYNOPSIS
        Baut einen moeglichen Wert fuer Get-ConstantValue.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Baut nur ein Objekt im Speicher')]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Items, [string]$Table = '')

    [pscustomobject]@{ Items = $Items; Table = $Table }
}

function Join-ConstantText {
    <#
    .SYNOPSIS
        Setzt Teile zu Texten zusammen, jeden moeglichen Wert eines Teils mit jedem der anderen.
    .PARAMETER Parts
        Je Teil die moeglichen Texte.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.Generic.List[string[]]]$Parts, [string]$Separator = '')

    $texts = [string[]]@('')
    $isFirst = $true
    foreach ($part in $Parts) {
        $next = [System.Collections.Generic.List[string]]::new()
        foreach ($text in $texts) {
            foreach ($value in $part) {
                if ($next.Count -ge $script:ConstantLimit.Values) { break }
                $joined = if ($isFirst) { $value } else { $text + $Separator + $value }
                if ($joined.Length -le $script:ConstantLimit.ItemLength) { $next.Add($joined) }
            }
        }
        $texts = $next.ToArray()
        $isFirst = $false
    }
    $texts
}

function Get-ConstantName {
    <#
    .SYNOPSIS
        Name einer Variable ohne Gueltigkeitsbereich: $script:p und $using:p sind p.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.Language.VariableExpressionAst]$Variable)

    $Variable.VariablePath.UserPath -replace '^(?:script|global|local|private|using|variable):', ''
}

function Get-ConstantValue {
    <#
    .SYNOPSIS
        Liefert die moeglichen festen Werte eines Ausdrucks, nichts bei einem unbekannten Wert.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$State, [AllowNull()][System.Management.Automation.Language.Ast]$Ast, [int]$Depth = 0)

    if ($null -eq $Ast -or $Depth -gt 20) { return }
    $next = $Depth + 1
    # Alle Werte mehrerer Ausdruecke als eine Liste. Unbekannte fehlen darin.
    $list = {
        param($Nodes)
        $items = [string[]]@(foreach ($node in $Nodes) { foreach ($value in (Get-ConstantValue -State $State -Ast $node -Depth $next)) { $value.Items } })
        if ($items.Count -gt $script:ConstantLimit.Values) { $items = $items[0..($script:ConstantLimit.Values - 1)] }
        if ($items.Count -gt 0) { New-ConstantValue -Items $items }
    }
    # Moegliche Texte eines Teils, ersatzweise ein fester Text
    $textOf = {
        param($Node, [string]$Default)
        $texts = [string[]]@(foreach ($value in (Get-ConstantValue -State $State -Ast $Node -Depth $next)) { $value.Items -join ' ' })
        if ($texts.Count -gt 0) { , $texts } else { , [string[]]@($Default) }
    }
    switch ($Ast) {
        { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] } { return (New-ConstantValue -Items $_.Value) }
        { $_ -is [System.Management.Automation.Language.ConstantExpressionAst] } { return (New-ConstantValue -Items "$($_.Value)") }
        { $_ -is [System.Management.Automation.Language.ExpandableStringExpressionAst] } {
            $parts = [System.Collections.Generic.List[string[]]]::new()
            $text = $_.Value
            foreach ($nested in $_.NestedExpressions) {
                $at = $text.IndexOf($nested.Extent.Text, [System.StringComparison]::Ordinal)
                if ($at -lt 0) { continue }
                $parts.Add([string[]]@($text.Substring(0, $at)))
                $parts.Add((& $textOf $nested $nested.Extent.Text))
                $text = $text.Substring($at + $nested.Extent.Text.Length)
            }
            $parts.Add([string[]]@($text))
            foreach ($value in (Join-ConstantText -Parts $parts)) { New-ConstantValue -Items $value }
            return
        }
        { $_ -is [System.Management.Automation.Language.VariableExpressionAst] } {
            if ($_.VariablePath.UserPath -match $script:KnownVariablePattern) { return (New-ConstantValue -Items ('$' + $_.VariablePath.UserPath)) }
            return (Get-VariableConstant -State $State -Variable $_ -Depth $next)
        }
        { $_ -is [System.Management.Automation.Language.ArrayLiteralAst] } { return (& $list $_.Elements) }
        { $_ -is [System.Management.Automation.Language.ArrayExpressionAst] -or $_ -is [System.Management.Automation.Language.SubExpressionAst] } { return (& $list $_.SubExpression.Statements) }
        { $_ -is [System.Management.Automation.Language.ParenExpressionAst] } { return (Get-ConstantValue -State $State -Ast $_.Pipeline -Depth $next) }
        { $_ -is [System.Management.Automation.Language.CommandExpressionAst] } { return (Get-ConstantValue -State $State -Ast $_.Expression -Depth $next) }
        { $_ -is [System.Management.Automation.Language.UsingExpressionAst] } { return (Get-ConstantValue -State $State -Ast $_.SubExpression -Depth $next) }
        { $_ -is [System.Management.Automation.Language.ConvertExpressionAst] } { return (Get-ConstantValue -State $State -Ast $_.Child -Depth $next) }
        # $a = $b = 'x'
        { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] } { return (Get-ConstantValue -State $State -Ast $_.Right -Depth $next) }
        { $_ -is [System.Management.Automation.Language.PipelineAst] } {
            if ($_.PipelineElements.Count -eq 1) { return (Get-ConstantValue -State $State -Ast $_.PipelineElements[0] -Depth $next) }
            return
        }
        # Bedingt: jeder Zweig ist moeglich
        { $_ -is [System.Management.Automation.Language.IfStatementAst] } {
            foreach ($body in @(foreach ($clause in $_.Clauses) { $clause.Item2 }) + $_.ElseClause) { if ($body) { & $list $body.Statements } }
            return
        }
        { $_ -is [System.Management.Automation.Language.TernaryExpressionAst] } {
            foreach ($branch in $_.IfTrue, $_.IfFalse) { Get-ConstantValue -State $State -Ast $branch -Depth $next }
            return
        }
        { $_ -is [System.Management.Automation.Language.BinaryExpressionAst] } {
            if ($_.Operator -eq [System.Management.Automation.Language.TokenKind]::QuestionQuestion) {
                foreach ($branch in $_.Left, $_.Right) { Get-ConstantValue -State $State -Ast $branch -Depth $next }
            } elseif ($_.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
                if (-not @(Get-ConstantValue -State $State -Ast $_.Left -Depth $next)) { return }
                $isList = $_.Left -is [System.Management.Automation.Language.ArrayExpressionAst] -or $_.Left.Extent.Text.Contains(',')
                if ($isList) { return (& $list @($_.Left, $_.Right)) }
                $parts = [System.Collections.Generic.List[string[]]]::new()
                $parts.Add((& $textOf $_.Left '$()'))
                $parts.Add((& $textOf $_.Right '$()'))
                foreach ($value in (Join-ConstantText -Parts $parts)) { New-ConstantValue -Items $value }
            }
            return
        }
        { $_ -is [System.Management.Automation.Language.HashtableAst] } {
            # Parameter fuer Splatting: -Path 'x' -Recurse:$true
            $words = foreach ($pair in $_.KeyValuePairs) {
                $name = if ($pair.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $pair.Item1.Value } else { '' }
                if ($name -notmatch '^\w+$') { continue }
                $items = [string[]]@(foreach ($value in (Get-ConstantValue -State $State -Ast $pair.Item2 -Depth $next)) { $value.Items })
                if ($items.Count -eq 1 -and $items[0] -in '$true', '$false') { "-${name}:$($items[0])" }
                elseif ($items.Count -gt 0) { "-$name $(ConvertTo-ConstantText -Items $items)" }
                else { "-${name}:$($pair.Item2.Extent.Text)" }
            }
            return (New-ConstantValue -Items @() -Table (@($words) -join ' '))
        }
        { $_ -is [System.Management.Automation.Language.CommandAst] } {
            $name = "$($_.GetCommandName())"
            $elements = @($_.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [System.Management.Automation.Language.CommandParameterAst] })
            if ($name -in 'Write-Output', 'echo') { return (& $list $elements) }
            if ($name -ne 'Join-Path' -or $elements.Count -eq 0) { return }
            $parts = [System.Collections.Generic.List[string[]]]::new()
            foreach ($element in $elements) { $parts.Add((& $textOf $element '$()')) }
            foreach ($value in (Join-ConstantText -Parts $parts -Separator '/')) { New-ConstantValue -Items $value }
            return
        }
    }
}

function Get-VariableConstant {
    <#
    .SYNOPSIS
        Liefert die festen Werte, die eine Variable an dieser Stelle haben kann.
    .DESCRIPTION
        Alle Zuweisungen zaehlen, auch bedingte. Nicht mehr gueltig ist ein Wert nur, wenn ihn eine spaetere Zuweisung im selben
        Block oder einem aeusseren auf jeden Fall ersetzt hat. Eine Zuweisung hinter der Stelle zaehlt in derselben Schleife und
        in Funktionen, die erst spaeter laufen.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][System.Management.Automation.Language.VariableExpressionAst]$Variable, [int]$Depth)

    $name = Get-ConstantName -Variable $Variable
    $start = $Variable.Extent.StartOffset
    if ($name -in '_', 'PSItem') {
        # 'x' | ForEach-Object { ... $_ ... }: nur der innerste Block und nur die Stufe direkt davor
        for ($node = $Variable.Parent; $node; $node = $node.Parent) {
            if ($node -is [System.Management.Automation.Language.SwitchStatementAst] -or $node -is [System.Management.Automation.Language.CatchClauseAst]) { return }
            if ($node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { break }
        }
        $call = if ($node) { $node.Parent -as [System.Management.Automation.Language.CommandAst] }
        $pipeline = if ($call) { $call.Parent -as [System.Management.Automation.Language.PipelineAst] }
        if (-not $pipeline -or $pipeline.PipelineElements.Count -lt 2 -or $pipeline.PipelineElements[1] -ne $call -or
            "$($call.GetCommandName())" -notin 'ForEach-Object', 'foreach', '%') { return }
        foreach ($value in (Get-ConstantValue -State $State -Ast $pipeline.PipelineElements[0] -Depth $Depth)) { foreach ($item in $value.Items) { New-ConstantValue -Items $item } }
        return
    }
    $definitions = $State.Definitions[$name]
    if (-not $definitions) { return }

    # Letzte Zuweisung vor der Stelle (binaere Suche, die Liste ist nach Position geordnet)
    $last = -1; $high = $definitions.Count - 1
    while ($last -lt $high) {
        $middle = [int][math]::Ceiling(($last + $high) / 2)
        if ($definitions[$middle].Start -le $start) { $last = $middle } else { $high = $middle - 1 }
    }
    # Die letzte davon, an der kein Weg vorbeifuehrt. Ohne eine in der Naehe zaehlen alle Zuweisungen der Variable.
    $from = -1
    $first = [math]::Max(0, $last - $script:ConstantLimit.Definitions)
    for ($i = $last; $i -ge $first; $i--) {
        $definition = $definitions[$i]
        if ($definition.End -le $start -and $definition.IsPlain -and $definition.ScopeStart -le $start -and $start -lt $definition.ScopeEnd) { $from = $i; break }
    }
    $isAll = $from -lt 0 -and $first -gt 0
    if ($isAll -and $State.All.ContainsKey($name)) { return $State.All[$name] }
    $killStart = if ($from -ge 0) { $definitions[$from].ScopeStart } else { -1 }
    $from = [math]::Max($from, 0)
    # Aeusserster Bereich um die Stelle, der mehrfach oder spaeter laeuft und die gueltige Zuweisung nicht enthaelt
    $loopEnd = if ($isAll) { [int]::MaxValue } else { -1 }
    for ($node = $Variable.Parent; $node -and -not $isAll; $node = $node.Parent) {
        if ($killStart -ge 0 -and $node.Extent.StartOffset -le $killStart) { break }
        if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
            ($node -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $node.Parent -isnot [System.Management.Automation.Language.CommandAst])) { $loopEnd = [int]::MaxValue }
        elseif ($node -is [System.Management.Automation.Language.LoopStatementAst] -or $node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { $loopEnd = [math]::Max($loopEnd, $node.Extent.EndOffset) }
    }
    $values = [System.Collections.Generic.List[object]]::new()
    for ($i = $from; $i -lt $definitions.Count; $i++) {
        $definition = $definitions[$i]
        if ($definition.Start -gt $start -and $definition.Start -ge $loopEnd) { break }
        if ($null -eq $definition.Values) {
            # Waehrend der Auswertung leer: $p = "$p\x" in einer Schleife endet so
            $definition.Values = @()
            $found = @(Get-ConstantValue -State $State -Ast $definition.Source -Depth $Depth)
            $definition.Values = @(if ($definition.IsLoop) { foreach ($value in $found) { foreach ($item in $value.Items) { New-ConstantValue -Items $item } } } else { $found })
        }
        if (-not $definition.IsAppend -or $values.Count -eq 0) { foreach ($value in $definition.Values) { $values.Add((New-ConstantValue -Items $value.Items -Table $value.Table)) }; continue }
        # $a += 'x' haengt an eine Liste einen Eintrag an, an einen Text weiteren Text. Beides ist moeglich.
        $added = [string[]]@(foreach ($value in $definition.Values) { $value.Items })
        foreach ($value in $values.ToArray()) {
            if ($values.Count -ge $script:ConstantLimit.Values) { break }
            if ($value.Items.Count -eq 1) { $values.Add((New-ConstantValue -Items ($value.Items[0] + $(if ($added.Count -gt 0) { $added -join ' ' } else { '$()' })))) }
            if ($added.Count -gt 0) { $value.Items = [string[]]@($value.Items; $added) }
        }
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $result = @(foreach ($value in $values) { if ($seen.Count -lt $script:ConstantLimit.Values -and $seen.Add("$($value.Items -join "`n")`t$($value.Table)")) { $value } })
    if ($isAll) { $State.All[$name] = $result }
    $result
}

function ConvertTo-ConstantText {
    <#
    .SYNOPSIS
        Schreibt Werte als PowerShell-Zeichenketten: 'a','b'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Items, [string]$Separator = ',')

    @(foreach ($item in $Items) { "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($item) + "'" }) -join $Separator
}

function Expand-PowerShellConstant {
    <#
    .SYNOPSIS
        Liefert einen PowerShell-Befehl noch einmal mit eingesetzten festen Werten, nichts ohne solche Werte.
    .DESCRIPTION
        Bei mehreren moeglichen Werten kommt zuerst ein Text mit allen als Liste, danach je Wert ein eigener Text (hoechstens
        acht): git $s --hard braucht den Wert einzeln. Text mit Leerraum wird nur eingesetzt, wenn er ein geschuetzter Ordner ist.
        Anderen hat die Pruefung des urspruenglichen Befehls schon bewertet, hier waere er nur ein Fehlalarm. Ausnahme: Text, den
        iex oder eine Shell ausfuehrt. Sehr lange Befehle (MaximumParseLength) bleiben wegen der Laufzeit, wie sie sind.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    if ($Command.Length -gt $script:MaximumParseLength) { return }
    # Sehr viele Klammern: Schutz vor Stapelueberlauf im Parser
    if (($Command -replace '[^({\[]', '').Length -gt 2000) { throw [System.FormatException]::new('Zu viele Klammern') }
    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    $state = @{ All = @{}; Definitions = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase) }
    $written = [System.Collections.Generic.HashSet[object]]::new()
    $reads = [System.Collections.Generic.List[object]]::new()
    $define = {
        param($Target, $Source, $Node, $Scope, [bool]$IsPlain, [bool]$IsAppend, [bool]$IsLoop)
        while ($Target -is [System.Management.Automation.Language.AttributedExpressionAst]) { $Target = $Target.Child }
        if ($Target -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return }
        $null = $written.Add($Target)
        $name = Get-ConstantName -Variable $Target
        if (-not $state.Definitions.ContainsKey($name)) { $state.Definitions[$name] = [System.Collections.Generic.List[object]]::new() }
        $state.Definitions[$name].Add([pscustomobject]@{
                Start = $Node.Extent.StartOffset; End = if ($IsLoop) { $Scope.Extent.StartOffset } else { $Node.Extent.EndOffset }; Source = $Source; Values = $null
                ScopeStart = $Scope.Extent.StartOffset; ScopeEnd = $Scope.Extent.EndOffset; IsPlain = $IsPlain; IsAppend = $IsAppend; IsLoop = $IsLoop
            })
    }
    foreach ($node in $ast.FindAll({ $true }, $true)) {
        if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            $isBlock = $node.Parent -is [System.Management.Automation.Language.StatementBlockAst] -or $node.Parent -is [System.Management.Automation.Language.NamedBlockAst]
            $isPlain = $isBlock -and $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Equals
            $isAppend = $node.Operator -eq [System.Management.Automation.Language.TokenKind]::PlusEquals
            if ($node.Left -isnot [System.Management.Automation.Language.ArrayLiteralAst]) { & $define $node.Left $node.Right $node $node.Parent $isPlain $isAppend $false; continue }
            # $a, $b = 'x', 'y'
            $sources = if ($node.Right -is [System.Management.Automation.Language.CommandExpressionAst]) { $node.Right.Expression -as [System.Management.Automation.Language.ArrayLiteralAst] }
            for ($i = 0; $i -lt $node.Left.Elements.Count; $i++) {
                $source = if ($sources -and $sources.Elements.Count -eq $node.Left.Elements.Count) { $sources.Elements[$i] } else { $node.Right }
                & $define $node.Left.Elements[$i] $source $node $node.Parent $isPlain $false $false
            }
        } elseif ($node -is [System.Management.Automation.Language.ForEachStatementAst]) {
            & $define $node.Variable $node.Condition $node $node.Body $true $false $true
        } elseif ($node -is [System.Management.Automation.Language.VariableExpressionAst] -or $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or
            $node -is [System.Management.Automation.Language.UsingExpressionAst] -or
            ($node -is [System.Management.Automation.Language.BinaryExpressionAst] -and $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus)) { $reads.Add($node) }
    }

    $sites = [System.Collections.Generic.List[object]]::new()
    $end = 0
    $length = 0
    foreach ($read in ($reads | Sort-Object { $_.Extent.StartOffset }, { - $_.Extent.EndOffset })) {
        if ($read.Extent.StartOffset -lt $end -or $written.Contains($read) -or $read.Parent -is [System.Management.Automation.Language.ParameterAst]) { continue }
        $isSplat = $read -is [System.Management.Automation.Language.VariableExpressionAst] -and $read.Splatted
        if ($read -is [System.Management.Automation.Language.VariableExpressionAst] -and -not $isSplat -and $read.VariablePath.UserPath -match $script:KnownVariablePattern) { continue }
        $texts = [System.Collections.Generic.List[string]]::new()
        $isCode = $false
        for ($node = $read.Parent; $node; $node = $node.Parent) {
            if ($node -is [System.Management.Automation.Language.CommandAst]) { $isCode = Test-ExecutesTextName -Name "$($node.GetCommandName())"; break }
            if ($node -is [System.Management.Automation.Language.StatementBlockAst]) { break }
        }
        foreach ($value in (Get-ConstantValue -State $state -Ast $read)) {
            if ($value.Table) { if ($isSplat) { $texts.Add($value.Table) }; continue }
            $items = [string[]]@(foreach ($item in $value.Items) {
                    if ($item.Length -le $script:ConstantLimit.ItemLength -and ($isCode -or $item -notmatch '\s' -or (Test-RootPathText -Path $item))) { $item }
                })
            if ($items.Count -gt 0) { $texts.Add((ConvertTo-ConstantText -Items $items -Separator $(if ($isSplat) { ' ' } else { ',' }))) }
        }
        if ($texts.Count -eq 0) { continue }
        $all = [string[]]@($texts | Select-Object -Unique)
        $site = [pscustomobject]@{ Start = $read.Extent.StartOffset; End = $read.Extent.EndOffset; Texts = $all; All = $all -join $(if ($isSplat) { ' ' } else { ',' }) }
        $length += $site.All.Length
        if ($length -gt $script:ConstantLimit.TextLength) { break }
        $sites.Add($site)
        $end = $site.End
    }
    if ($sites.Count -eq 0) { return }

    $count = [math]::Min($script:ConstantLimit.Variants, ($sites | ForEach-Object { $_.Texts.Count } | Measure-Object -Maximum).Maximum)
    # Sehr lange Befehle nur einmal pruefen: dort reicht die Liste aller Werte
    if ($count -gt 1 -and $Command.Length + $length -gt $script:MaximumParseLength) { $count = 0 }
    for ($variant = if ($count -eq 1) { 0 } else { -1 }; $variant -lt $count; $variant++) {
        $result = [System.Text.StringBuilder]::new()
        $position = 0
        foreach ($site in $sites) {
            $null = $result.Append($Command.Substring($position, $site.Start - $position)).Append($(if ($variant -lt 0) { $site.All } else { $site.Texts[$variant % $site.Texts.Count] }))
            $position = $site.End
        }
        $result.Append($Command.Substring($position)).ToString()
    }
}

function Find-ConstantCommand {
    <#
    .SYNOPSIS
        Prueft einen PowerShell-Befehl mit eingesetzten festen Werten. Liefert den Musternamen oder ''.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command)

    foreach ($text in (Expand-PowerShellConstant -Command $Command)) {
        $name = Get-DestructivePattern -Command $text -PowerShell -Expanded
        if ($name) { return $name }
    }
    ''
}

# --- Einstieg --------------------------------------------------------------------------

function Find-DestructiveCommand {
    <#
    .SYNOPSIS
        Sucht ein destruktives Kommando in einem Shell-Befehl und liefert den Musternamen oder ''.
    .PARAMETER RootDelete
        Test-PowerShellRootDelete hat den Befehl schon erkannt. Nur nachweislich geschriebener Text hebt das auf.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell, [switch]$RootDelete)

    $text = $Command.Replace("`r`n", "`n")
    $result = if ($text.Length -le $script:MaximumParseLength) { Get-ExecutedCommand -Command $text -PowerShell:$PowerShell }
    $visible = $text
    if ($PowerShell -and $result) { $visible = try { Hide-WrittenText -Command $text -Result $result } catch { $text } }
    if ($RootDelete -and ($visible -ceq $text -or (Test-PowerShellRootDelete -Command $visible))) { return $script:RootDeleteName }
    $name = Find-DestructiveShellCommand -Command $visible -PowerShell:$PowerShell
    if ($name) { return $name }

    if ($result) {
        foreach ($call in $result.Commands) {
            $name = Find-DestructiveCall -Name $call.Name -Arguments ([string[]]@(foreach ($word in $call.Arguments) { $word.Value }))
            if (-not $name -and $call.Source) { $name = Find-DestructiveFeed -Call $call }
            if (-not $name -and $call.Opaque) { $name = Find-DestructiveWord -Text $call.Text }
            if ($name) { return $name }
            if ($PowerShell) { continue }
            # Remove-Item in pwsh -c "..." aus dem Bash-Werkzeug: der ganze Text wegen Pipelines, sonst der Befehl selbst
            $scripts = @(if ($call.Name -in 'pwsh', 'powershell') { foreach ($word in $call.Arguments) { if ($word.Value -match '\s') { $word.Value } } }
                elseif ($call.PowerShell -and $call.Name -match '^(?:remove-item|rm|ri|del|rd|rmdir|erase)$') { $call.Text })
            foreach ($script in $scripts) { if (Test-PowerShellRootDelete -Command $script) { return $script:RootDeleteName } }
        }
        # Text in pwsh -c, iex oder einem Heredoc: auch dort stehen Ziele in Variablen (#315)
        foreach ($script in $result.Scripts) {
            if (Test-PowerShellRootDelete -Command $script) { return $script:RootDeleteName }
            if (Test-ConstantHint -Command $script) { $name = Find-ConstantCommand -Command $script; if ($name) { return $name } }
        }
        if ($result.Complete) { return '' }
    }
    # Nicht vollstaendig lesbar: dieselben Regeln auf den ganzen Text ohne nachweisliche Daten
    $rest = try { if ($PowerShell) { (Get-PowerShellScan -Command $visible).Text } else { (Get-BashScan -Command $visible).Text } } catch { $visible }
    Find-DestructiveWord -Text $rest
}
