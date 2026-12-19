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
        Quelle ist die Stufe davor, sort und head dazwischen aendern nichts: find mit denselben Regeln wie bei -delete (ein
        Namensfilter laesst den Aufruf zu) und feste Ziele aus echo oder printf. Ein Filter dazwischen (grep) laesst ihn zu, wie
        Where-Object vor Remove-Item.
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
    $open = ''
    foreach ($clause in $Mode.Split(',')) {
        if ($clause -cnotmatch '^(?<who>[ugoa]*)[+=](?<rights>[rwxXst]*)$') { return $false }
        $who = $Matches['who']; $rights = $Matches['rights']
        if ($rights.Contains('r') -and $rights.Contains('w') -and $rights.Contains('x')) { $open += if ($who) { $who } else { 'a' } }
    }
    $open.Contains('a') -or ($open.Contains('u') -and $open.Contains('g') -and $open.Contains('o'))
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
    $Text = $Text -replace "(?:\|\s*(?:$($script:PassThroughCommands -join '|'))\b[^;|&\r\n]*)*\|\s*(?:sudo\s+)?xargs\b[^;|&\r\n]*\brm\b", ' -delete '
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
# Regel Variablen lesen zu lassen, entstehen die betroffenen Befehle noch einmal mit eingesetzten Werten und gehen durch dieselben
# Regeln. Ein Wert ist hier ein Objekt mit Items (Zeichenketten), IsList und Table (Parameter beim Splatting einer Hashtable).

# Grenzen gegen lange Laufzeit: Nach dem Zeitlimit aus hooks.json (180 s) blockiert Claude Code ab 2.1.295 den Aufruf,
# aeltere Versionen und Copilot lassen ihn ungeprueft durch (#317). Work zaehlt jeden ausgewerteten
# Ausdruck, jeden erzeugten Wert und je zwei Zeichen des Textes, den die Regeln danach lesen. Text, der ausgefuehrt wird, lesen sie
# mehrfach: dort zaehlt jedes Zeichen (#326). Das gilt auch fuer Texte aus Variablen und Summen, sobald sie zusammen laenger sind als
# der Befehl selbst. Fester Text, der schon im Befehl steht, zaehlt nicht zur Grenze; seine Pruefzeit waechst mit der Laenge
# des Befehls. Denselben Text liest danach auch der Befehl mit
# eingesetzten Werten (iex "...$e..."): je Pipeline zaehlt nur das Groessere von beiden. Bleibt ein Wert deshalb offen, gilt sein
# Befehl als gefaehrlich.
$script:ConstantLimit = @{ Work = 50000; Values = 2500; Depth = 100; Definitions = 50; Variants = 8; ItemLength = 1000; TextLength = 10000 }
# Pipelines mit diesen Woertern fuehren Text aus. Bestimmt nur, wie viel ihr Text zaehlt, nicht ob er geprueft wird.
$script:ExecutedTextPattern = '\biex\b|invoke-expression|pwsh|powershell|scriptblock\s*\]\s*::'
$script:ConstantLimitName = 'feste Werte nicht aufloesbar, Grenze erreicht'
# Variablen mit bekannter Bedeutung bleiben als Text stehen, Get-RootDeleteTarget kennt sie
$script:KnownVariablePattern = '^(?:HOME|PWD|env:.+|true|false|null|PSScriptRoot)$'
# Nur Variablen in diesen Befehlen zaehlen: gepruefte Befehle, Befehle aus einer Variable und Text, der ausgefuehrt wird
$script:ConstantTargetPattern = '\b(?:remove-item|rm|ri|del|rd|rmdir|erase|chmod|find|format-volume|iex|invoke-expression|icm|invoke-command|pwsh|powershell|cmd|bash|sh|zsh|ssh|wsl)\b|' +
    'scriptblock\s*\]\s*::\s*create|directory\]::\s*["'']?delete|\bgit\b(?!(?:\.exe)?\s+(?:-C\s+\S+\s+)?commit\b)|(?:^|\|)\s*[&.]\s*"?[$(]'

function New-ConstantValue {
    <#
    .SYNOPSIS
        Baut einen moeglichen Wert fuer Get-ConstantValue.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Baut nur ein Objekt im Speicher')]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Items, [bool]$IsList, [string]$Table = '')

    [pscustomobject]@{ Items = $Items; IsList = $IsList; Table = $Table }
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
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][System.Collections.Generic.List[string[]]]$Parts, [string]$Separator = '')

    $texts = $null
    foreach ($part in $Parts) {
        if ($null -eq $texts) { $texts = $part; continue }
        $count = $texts.Count * $part.Count
        $State.Work += $count
        if ($count -gt $script:ConstantLimit.Values -or $State.Work -gt $script:ConstantLimit.Work) { $State.IsCapped = $true; return }
        # Laenger als jeder geschuetzte Ordner: der Text ist kein Ziel mehr
        $texts = [string[]]@(foreach ($text in $texts) { if ($text.Length -le $script:ConstantLimit.ItemLength) { foreach ($value in $part) { $text + $Separator + $value } } })
        if ($texts.Count -eq 0) { return }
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
        Liefert die moeglichen festen Werte eines Ausdrucks, nichts bei einem unbekannten Wert. Wertet jeden Teil nur einmal aus.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$State, [AllowNull()][System.Management.Automation.Language.Ast]$Ast, [int]$Depth = 0)

    $State.Work++
    if ($State.Work -gt $script:ConstantLimit.Work -or $Depth -gt $script:ConstantLimit.Depth) { $State.IsCapped = $true }
    if ($null -eq $Ast -or $State.IsCapped) { return }
    $next = $Depth + 1
    # Huellen ohne eigenen Wert: (...), $using:x, [string]..., $a = $b = 'x'
    while ($true) {
        $inner = switch ($Ast) {
            { $_ -is [System.Management.Automation.Language.ParenExpressionAst] } { $_.Pipeline }
            { $_ -is [System.Management.Automation.Language.PipelineAst] -and $_.PipelineElements.Count -eq 1 } { $_.PipelineElements[0] }
            { $_ -is [System.Management.Automation.Language.CommandExpressionAst] } { $_.Expression }
            { $_ -is [System.Management.Automation.Language.UsingExpressionAst] } { $_.SubExpression }
            { $_ -is [System.Management.Automation.Language.ConvertExpressionAst] } { $_.Child }
            { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] } { $_.Right }
        }
        if ($null -eq $inner) { break }
        $Ast = $inner
    }
    # Alle Werte mehrerer Ausdruecke als eine Liste. Unbekannte fehlen darin.
    $list = {
        param($Nodes, [bool]$IsList)
        $items = [string[]]@(foreach ($node in $Nodes) { foreach ($value in (Get-ConstantValue -State $State -Ast $node -Depth $next)) { $value.Items } })
        $State.Work += $items.Count
        if ($items.Count -gt 0) { New-ConstantValue -Items $items -IsList ($IsList -or $items.Count -gt 1) }
    }
    # Moegliche Texte eines Teils, ersatzweise ein fester Text
    $textOf = {
        param($Node, [string]$Default)
        $texts = [string[]]@(foreach ($value in (Get-ConstantValue -State $State -Ast $Node -Depth $next)) { $value.Items -join ' ' })
        if ($texts.Count -gt 0) { , $texts } else { , [string[]]@($Default) }
    }
    $parts = [System.Collections.Generic.List[string[]]]::new()
    switch ($Ast) {
        { $_ -is [System.Management.Automation.Language.ConstantExpressionAst] } { return (New-ConstantValue -Items "$($_.Value)") }
        { $_ -is [System.Management.Automation.Language.ExpandableStringExpressionAst] } {
            $text = $_.Value
            $from = 0
            foreach ($nested in $_.NestedExpressions) {
                $source = $nested.Extent.Text
                $at = $text.IndexOf($source, $from, [System.StringComparison]::Ordinal)
                if ($at -lt 0) { continue }
                $parts.Add([string[]]@($text.Substring($from, $at - $from)))
                $parts.Add((& $textOf $nested $source))
                $from = $at + $source.Length
            }
            $parts.Add([string[]]@($text.Substring($from)))
            foreach ($value in (Join-ConstantText -State $State -Parts $parts)) { New-ConstantValue -Items $value }
            return
        }
        { $_ -is [System.Management.Automation.Language.VariableExpressionAst] } {
            if ($_.VariablePath.UserPath -match $script:KnownVariablePattern) { return (New-ConstantValue -Items ('$' + $_.VariablePath.UserPath)) }
            return (Get-VariableConstant -State $State -Variable $_ -Depth $next)
        }
        { $_ -is [System.Management.Automation.Language.IndexExpressionAst] } {
            # Ein unbekannter Index kann jeden Eintrag meinen
            $number = 0
            $isNumber = [int]::TryParse($_.Index.Extent.Text, [ref]$number)
            foreach ($value in (Get-ConstantValue -State $State -Ast $_.Target -Depth $next)) {
                $at = if ($number -lt 0) { $value.Items.Count + $number } else { $number }
                if (-not $isNumber) { foreach ($item in $value.Items) { New-ConstantValue -Items $item } }
                elseif ($at -ge 0 -and $at -lt $value.Items.Count) { New-ConstantValue -Items $value.Items[$at] }
            }
            return
        }
        { $_ -is [System.Management.Automation.Language.ArrayLiteralAst] } { return (& $list $_.Elements $true) }
        { $_ -is [System.Management.Automation.Language.ArrayExpressionAst] } { return (& $list $_.SubExpression.Statements $true) }
        { $_ -is [System.Management.Automation.Language.SubExpressionAst] } { return (& $list $_.SubExpression.Statements $false) }
        { $_ -is [System.Management.Automation.Language.BinaryExpressionAst] -and $_.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus } {
            # a + b + c steht im Syntaxbaum als ((a + b) + c): erst die Glieder sammeln, dann jedes einmal auswerten
            $terms = [System.Collections.Generic.Stack[object]]::new()
            $node = $_
            while ($node -is [System.Management.Automation.Language.BinaryExpressionAst] -and $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) { $terms.Push($node.Right); $node = $node.Left }
            $first = @(Get-ConstantValue -State $State -Ast $node -Depth $next)
            if ($first.Count -eq 0) { return }
            if ($first[0].IsList) {
                $rest = @(& $list $terms.ToArray() $true)
                foreach ($value in $first) { New-ConstantValue -Items ([string[]]@($value.Items; if ($rest.Count) { $rest[0].Items })) -IsList $true }
                return
            }
            $parts.Add([string[]]@(foreach ($value in $first) { $value.Items }))
            foreach ($term in $terms) { $parts.Add((& $textOf $term '$()')) }
            foreach ($value in (Join-ConstantText -State $State -Parts $parts)) { New-ConstantValue -Items $value }
            return
        }
        { $_ -is [System.Management.Automation.Language.HashtableAst] } {
            # Parameter fuer Splatting: -Path 'x' -Recurse:$true
            $words = foreach ($pair in $_.KeyValuePairs) {
                $name = $pair.Item1.Extent.Text.Trim('"', "'")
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
            if ($name -in 'Write-Output', 'echo') { return (& $list $elements $false) }
            if ($name -ne 'Join-Path' -or $elements.Count -eq 0) { return }
            foreach ($element in $elements) { $parts.Add((& $textOf $element '$()')) }
            foreach ($value in (Join-ConstantText -State $State -Parts $parts -Separator '/')) { New-ConstantValue -Items $value }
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
    $default = $null
    if ($State.Parameters.Count -gt 0) {
        # Standardwert des innersten Blocks, der einen Parameter dieses Namens hat (#326). Er kommt an seiner Stelle in die Liste
        for ($node = $Variable.Parent; $node; $node = $node.Parent) {
            $parameters = if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $node.Parameters } elseif ($node -is [System.Management.Automation.Language.ScriptBlockAst] -and $node.ParamBlock) { $node.ParamBlock.Parameters }
            if (@($parameters | Where-Object { $_ -and $_.Name.VariablePath.UserPath -eq $name }).Count) { $default = $State.Parameters["$($node.Extent.StartOffset) $name"]; break }
        }
        # param($q = $p, $p = 'x'): ein Standardwert sieht nur die Parameter davor
        if ($default -and $default.Start -gt $start) { $default = $null }
        if ($default) {
            $definitions = [System.Collections.Generic.List[object]]::new([object[]]@(if ($definitions) { $definitions }))
            $at = 0
            while ($at -lt $definitions.Count -and $definitions[$at].Start -lt $default.Start) { $at++ }
            $definitions.Insert($at, $default)
        }
    }
    if (-not $definitions) { return }

    # Letzte Zuweisung vor der Stelle (binaere Suche, die Liste ist nach Position geordnet)
    $last = -1; $high = $definitions.Count - 1
    while ($last -lt $high) {
        $middle = [int][math]::Ceiling(($last + $high) / 2)
        if ($definitions[$middle].Start -le $start) { $last = $middle } else { $high = $middle - 1 }
    }
    # Gilt eine Zuweisung an der Stelle auf jeden Fall?
    $isSure = { param($Definition) $Definition.IsDirect -and $Definition.End -le $start -and $Definition.ScopeStart -le $start -and $start -lt $Definition.ScopeEnd }
    # Die letzte davon, an der kein Weg vorbeifuehrt. Ohne eine in der Naehe zaehlen alle Zuweisungen der Variable.
    $from = -1
    $first = [math]::Max(0, $last - $script:ConstantLimit.Definitions)
    for ($i = $last; $i -ge $first; $i--) { if (-not $definitions[$i].IsAppend -and (& $isSure $definitions[$i])) { $from = $i; break } }
    $isAll = $from -lt 0 -and $first -gt 0
    if ($isAll -and -not $default -and $State.All.ContainsKey($name)) { return $State.All[$name] }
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
    for ($i = $from; $i -lt $definitions.Count -and -not $State.IsCapped; $i++) {
        $definition = $definitions[$i]
        if ($definition.Start -gt $start -and $definition.Start -ge $loopEnd) { break }
        if ($null -eq $definition.Values) {
            # Waehrend der Auswertung leer: $p = "$p\x" in einer Schleife endet so
            $definition.Values = @()
            $found = @(Get-ConstantValue -State $State -Ast $definition.Source -Depth $Depth)
            $definition.Values = @(if ($definition.IsLoop) { foreach ($value in $found) { foreach ($item in $value.Items) { New-ConstantValue -Items $item } } } else { $found })
        }
        $State.Work += $definition.Values.Count
        if (-not $definition.IsAppend) {
            foreach ($value in $definition.Values) { $values.Add([pscustomobject]@{ Items = [System.Collections.Generic.List[string]]::new([string[]]$value.Items); IsList = $value.IsList; Table = $value.Table }) }
            continue
        }
        # $a += 'x': an eine Liste kommt ein Eintrag dazu, an einen Text weiterer Text. Bedingt bleibt auch der alte Text moeglich.
        $added = [string[]]@(foreach ($value in $definition.Values) { $value.Items })
        $old = $values.ToArray()
        foreach ($value in $old) { if ($value.IsList) { $value.Items.AddRange($added); $State.Work += $added.Count } }
        $texts = [string[]]@(foreach ($value in $old) { if (-not $value.IsList -and -not $value.Table) { $value.Items } })
        if ($texts.Count -eq 0) { continue }
        if (& $isSure $definition) { $values.Clear(); foreach ($value in $old) { if ($value.IsList) { $values.Add($value) } } }
        $parts = [System.Collections.Generic.List[string[]]]::new()
        $parts.Add($texts)
        $parts.Add($(if ($added.Count -gt 0) { , $added } else { , [string[]]@('$()') }))
        foreach ($text in (Join-ConstantText -State $State -Parts $parts)) { $values.Add([pscustomobject]@{ Items = [System.Collections.Generic.List[string]]::new([string[]]@($text)); IsList = $false; Table = '' }) }
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $result = @(foreach ($value in $values) { if ($seen.Add("$($value.Items -join "`n")`t$($value.Table)")) { New-ConstantValue -Items $value.Items.ToArray() -IsList $value.IsList -Table $value.Table } })
    if ($isAll -and -not $default) { $State.All[$name] = $result }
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

function Read-ConstantSource {
    <#
    .SYNOPSIS
        Sammelt die Zuweisungen (State.Definitions) und alle Stellen, die eine Variable lesen (State.Reads).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    $written = [System.Collections.Generic.HashSet[object]]::new()
    $define = {
        param($Target, $Source, $Node, $Scope, [bool]$IsDirect, [bool]$IsAppend, [bool]$IsLoop)
        while ($Target -is [System.Management.Automation.Language.AttributedExpressionAst]) { $Target = $Target.Child }
        if ($Target -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return }
        $null = $written.Add($Target)
        $name = Get-ConstantName -Variable $Target
        if (-not $State.Definitions.ContainsKey($name)) { $State.Definitions[$name] = [System.Collections.Generic.List[object]]::new() }
        $State.Definitions[$name].Add([pscustomobject]@{
                Start = $Node.Extent.StartOffset; End = if ($IsLoop) { $Scope.Extent.StartOffset } else { $Node.Extent.EndOffset }; Source = $Source; Values = $null
                ScopeStart = $Scope.Extent.StartOffset; ScopeEnd = $Scope.Extent.EndOffset; IsDirect = $IsDirect; IsAppend = $IsAppend; IsLoop = $IsLoop
            })
    }
    $isPlus = { param($Node) $Node -is [System.Management.Automation.Language.BinaryExpressionAst] -and $Node.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus }
    $reads = foreach ($node in $Ast.FindAll({ $true }, $true)) {
        if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            $isAppend = $node.Operator -eq [System.Management.Automation.Language.TokenKind]::PlusEquals
            $isDirect = ($isAppend -or $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Equals) -and
                ($node.Parent -is [System.Management.Automation.Language.StatementBlockAst] -or $node.Parent -is [System.Management.Automation.Language.NamedBlockAst])
            # $a, $b = ...: die Werte gelten als unbekannt
            if ($node.Left -is [System.Management.Automation.Language.ArrayLiteralAst]) { foreach ($target in $node.Left.Elements) { & $define $target $null $node $node.Parent $isDirect $false $false } }
            else { & $define $node.Left $node.Right $node $node.Parent $isDirect $isAppend $false }
        } elseif ($node -is [System.Management.Automation.Language.ForEachStatementAst]) {
            & $define $node.Variable $node.Condition $node $node.Body $true $false $true
        } elseif ($node -is [System.Management.Automation.Language.ParameterAst] -and $node.DefaultValue -and $node.Parent -is [System.Management.Automation.Language.ParamBlockAst]) {
            # & { param($p = 'x') ... } (#326): der Standardwert gilt nur sicher, wenn der Block ohne Argumente und ohne Pipeline davor
            # laeuft. Bei einer Funktion oder & $s kann ihn jeder Aufruf ersetzen, er bleibt unbekannt.
            $block = $node.Parent.Parent
            $call = if ($block.Parent) { $block.Parent.Parent -as [System.Management.Automation.Language.CommandAst] }
            if ($call -and $call.CommandElements.Count -eq 1 -and $call.Parent.PipelineElements[0] -eq $call) {
                & $define $node.Name $node.DefaultValue $node $block $false $false $false
                # Er gilt nur in diesem Block und steht deshalb nicht bei den Zuweisungen
                $name = Get-ConstantName -Variable $node.Name
                $all = $State.Definitions[$name]
                $State.Parameters["$($block.Extent.StartOffset) $name"] = $all[$all.Count - 1]
                $all.RemoveAt($all.Count - 1)
            }
        } elseif ($node -is [System.Management.Automation.Language.VariableExpressionAst] -or $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or
            $node -is [System.Management.Automation.Language.UsingExpressionAst] -or $node -is [System.Management.Automation.Language.IndexExpressionAst]) { $node }
        # Von a + b + c nur die ganze Summe
        elseif ((& $isPlus $node) -and -not ((& $isPlus $node.Parent) -and $node.Parent.Left -eq $node)) { $node }
    }
    $State.Reads = @($reads | Where-Object { -not $written.Contains($_) -and $_.Parent -isnot [System.Management.Automation.Language.ParameterAst] } |
            Sort-Object { $_.Extent.StartOffset }, { - $_.Extent.EndOffset })
}

function Expand-PowerShellConstant {
    <#
    .SYNOPSIS
        Liefert die geprueften Befehle eines PowerShell-Textes noch einmal mit eingesetzten festen Werten, nichts ohne solche Werte.
    .DESCRIPTION
        Bei mehreren moeglichen Werten kommt der Befehl einmal mit allen als Liste und je Wert einzeln (hoechstens acht):
        git $s --hard braucht den Wert einzeln. Text mit Leerraum wird nur eingesetzt, wenn er ein geschuetzter Ordner ist. Anderen hat
        die Pruefung des urspruenglichen Befehls schon bewertet, hier waere er nur ein Fehlalarm. Ausnahme: Text, den iex oder
        eine Shell ausfuehrt.
        An der Grenze der Aufloesung setzt die Funktion State.IsCapped und hoert auf.
        Text, den der Befehl ausfuehrt, steht danach in State.Scripts, auch aus einer Variable, wenn darin Werte aufzuloesen sind.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [Parameter(Mandatory)][hashtable]$State)

    # Sehr tief verschachtelt: Schutz vor Stapelueberlauf im Parser
    $nesting = 0
    foreach ($bracket in ($Command -replace '[^(){}\[\]]', '').ToCharArray()) {
        if ($bracket -in '(', '{', '[') { $nesting++; if ($nesting -gt 150) { throw [System.FormatException]::new('Zu tief verschachtelt') } } elseif ($nesting -gt 0) { $nesting-- }
    }
    $tokens = $null; $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    foreach ($text in (Get-ExecutedPowerShellText -Ast $ast)) { if (Test-ConstantHint -Command $text) { $null = $State.Scripts.Add($text) } }
    $scriptLength = 0
    # Je Pipeline die Zeichen, die als ausgefuehrter Text schon gezaehlt sind
    $paid = [System.Collections.Generic.Dictionary[object, int]]::new()
    $addWork = {
        param($Pipeline, [int]$Length)
        $covered = [math]::Min($paid[$Pipeline], $Length)
        $paid[$Pipeline] -= $covered
        $State.Work += $Length - $covered
    }
    Read-ConstantSource -State $State -Ast $ast

    # Je Befehl (aeusserste Pipeline im selben Block) die Stellen mit festen Werten
    $targets = [System.Collections.Generic.Dictionary[object, object]]::new()
    $commands = [System.Collections.Generic.HashSet[string]]::new()
    $end = 0
    foreach ($read in $State.Reads) {
        if ($read.Extent.StartOffset -lt $end) { continue }
        $isSplat = $read -is [System.Management.Automation.Language.VariableExpressionAst] -and $read.Splatted
        if ($read -is [System.Management.Automation.Language.VariableExpressionAst] -and -not $isSplat -and $read.VariablePath.UserPath -match $script:KnownVariablePattern) { continue }
        $pipeline = $null; $call = $null
        for ($node = $read.Parent; $node -and $node -isnot [System.Management.Automation.Language.NamedBlockAst]; $node = $node.Parent) {
            if ($node -is [System.Management.Automation.Language.StatementBlockAst] -and $node.Parent -isnot [System.Management.Automation.Language.SubExpressionAst] -and
                $node.Parent -isnot [System.Management.Automation.Language.ArrayExpressionAst]) { break }
            if ($node -is [System.Management.Automation.Language.PipelineAst]) { $pipeline = $node }
            elseif (-not $call -and $node -is [System.Management.Automation.Language.CommandAst]) { $call = $node }
        }
        if (-not $pipeline) { continue }
        if (-not $targets.ContainsKey($pipeline)) {
            $targets[$pipeline] = $null
            $paid[$pipeline] = 0
            if ($pipeline.Extent.Text -match $script:ConstantTargetPattern -or (Remove-QuoteCharacter -Text $pipeline.Extent.Text) -match $script:ConstantTargetPattern) { $targets[$pipeline] = [System.Collections.Generic.List[object]]::new() }
        }
        if ($null -eq $targets[$pipeline]) { continue }

        # Text, der ausgefuehrt wird: iex $b, ssh host $b, $b | iex, [scriptblock]::Create($b)
        $isScript = (Remove-QuoteCharacter -Text $pipeline.Extent.Text) -match 'scriptblock\s*\]\s*::\s*create'
        $isCode = $isScript -or ($call -and (Test-ExecutesTextName -Name "$($call.GetCommandName())")) -or
            (-not $call -and @($pipeline.PipelineElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandAst] -and (Test-ExecutesTextName -Name "$($_.GetCommandName())") }).Count -gt 0)
        $separator = if ($isSplat) { ' ' } else { ',' }
        $texts = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($value in (Get-ConstantValue -State $State -Ast $read)) {
            if ($value.Table) { if ($isSplat) { $null = $texts.Add($value.Table) }; continue }
            $State.Work += $value.Items.Count
            if ($isCode) {
                foreach ($item in $value.Items) {
                    if (-not (Test-ConstantHint -Command $item) -or -not $State.Scripts.Add($item)) { continue }
                    $scriptLength += $item.Length
                    if ($scriptLength -gt $Command.Length) { $State.Work += $item.Length; $paid[$pipeline] += $item.Length }
                    if ($State.Work -gt $script:ConstantLimit.Work) { $State.IsCapped = $true; break }
                }
                if ($State.IsCapped) { break }
            }
            $items = [string[]]@(foreach ($item in $value.Items) {
                    if ($item.Length -le $script:ConstantLimit.ItemLength -and ($isCode -or $item -notmatch '\s' -or (Test-RootPathText -Path $item))) { $item }
                })
            if ($items.Count -gt 0) { $null = $texts.Add((ConvertTo-ConstantText -Items $items -Separator $separator)) }
            # Create('a','b') fuehrt nur den ersten Text aus, die Regeln lesen auch nur ihn: jeder Wert kommt zusaetzlich fuer sich
            if ($isScript) { foreach ($item in $items) { if ($commands.Add($item)) { & $addWork $pipeline $item.Length } } }
        }
        if ($State.IsCapped) { break }
        # $d[1] ohne bekannten Eintrag: nicht die ganze Liste einsetzen
        if ($read -is [System.Management.Automation.Language.IndexExpressionAst]) { $end = $read.Extent.EndOffset }
        if ($texts.Count -eq 0) { continue }
        $end = $read.Extent.EndOffset
        $targets[$pipeline].Add([pscustomobject]@{ Start = $read.Extent.StartOffset; End = $end; Texts = [string[]]@($texts); All = @($texts) -join $separator })
    }

    foreach ($pipeline in $targets.Keys) {
        $sites = $targets[$pipeline]
        if (-not $sites -or $sites.Count -eq 0) { continue }
        $count = [math]::Min($script:ConstantLimit.Variants, ($sites | ForEach-Object { $_.Texts.Count } | Measure-Object -Maximum).Maximum)
        # Alle Werte als Liste, dann einzeln. Nur ein Unterbefehl von git zaehlt auch hinter der Grenze einzeln (#326): git $s --hard
        $variants = @(if ($count -gt 1) { -1 }; 0..($count - 1)
            foreach ($site in $sites) { foreach ($word in "'push'", "'reset'", "'clean'") { $at = [array]::IndexOf($site.Texts, $word); if ($at -ge $count) { $at } } }) | Select-Object -Unique
        $share = if ((Remove-QuoteCharacter -Text $pipeline.Extent.Text) -match $script:ExecutedTextPattern) { 1 } else { 2 }
        foreach ($variant in $variants) {
            $result = [System.Text.StringBuilder]::new()
            $position = $pipeline.Extent.StartOffset
            foreach ($site in $sites) {
                $null = $result.Append($Command.Substring($position, $site.Start - $position)).Append($(if ($variant -lt 0) { $site.All } else { $site.Texts[$variant % $site.Texts.Count] }))
                $position = $site.End
            }
            $text = $result.Append($Command.Substring($position, $pipeline.Extent.EndOffset - $position)).ToString()
            if ($commands.Add($text)) { & $addWork $pipeline ($text.Length / $share) }
            if ($State.Work -gt $script:ConstantLimit.Work) { $State.IsCapped = $true; break }
        }
        if ($State.IsCapped) { break }
    }
    # In Stuecken: ueber MaximumParseLength liefe nur noch die grobe Pruefung
    $chunk = [System.Text.StringBuilder]::new()
    foreach ($text in $commands) {
        if ($chunk.Length -gt 0 -and $chunk.Length + $text.Length -gt $script:ConstantLimit.TextLength) { $chunk.ToString(); $null = $chunk.Clear() }
        $null = $chunk.Append($text).Append("`n")
    }
    if ($chunk.Length -gt 0) { $chunk.ToString() }
}

function Find-ConstantCommand {
    <#
    .SYNOPSIS
        Prueft einen PowerShell-Befehl mit eingesetzten festen Werten. Liefert den Musternamen oder ''.
    .DESCRIPTION
        Text, den der Befehl ausfuehrt (iex, pwsh -c, [scriptblock]::Create), kommt danach genauso dran, in jeder Laenge (#326). An
        der Grenze der Aufloesung steht die Blockade fest, die bis dahin erzeugten Texte prueft dann niemand mehr.
    .PARAMETER State
        Gemeinsam fuer alle Texte eines Befehls: Zaehler Work und die schon geprueften Texte (Seen).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [hashtable]$State = @{ Work = 0 })

    if (-not $State.ContainsKey('Seen')) { $State.Seen = [System.Collections.Generic.HashSet[string]]::new() }
    if (-not $State.Seen.Add($Command)) { return '' }
    $State.IsCapped = $false
    $State.Scripts = [System.Collections.Generic.HashSet[string]]::new()
    $State.All = @{}
    $State.Parameters = @{}
    $State.Definitions = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $texts = @(Expand-PowerShellConstant -Command $Command -State $State)
    if ($State.IsCapped) { return $script:ConstantLimitName }
    foreach ($text in $texts) {
        $name = Get-DestructivePattern -Command $text -PowerShell -Expanded
        if ($name) { return $name }
    }
    foreach ($text in $State.Scripts) {
        $name = Find-ConstantCommand -Command $text -State $State
        if ($name) { return $name }
    }
    # $env:X = '...' und danach $env:X (#326): derselbe Text noch einmal mit X als gewoehnlicher Variable. Das fuegt nur Blockaden
    # hinzu, $env:USERPROFILE und andere bekannte Namen behalten oben ihre Bedeutung. Alle diese Durchlaeufe zusammen haben einen
    # eigenen Zaehler: sonst stiesse ein harmloser Befehl frueher an die Grenze.
    $names = @([regex]::Matches($Command, '(?i)\$\{?env:(?!PATH\b)(\w+)\}?\s*=') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique |
            Where-Object { $Command -match "\`$\{?env:$_\b(?!\}?\s*=)" })
    if ($names.Count -eq 0) { return '' }
    if (-not $State.ContainsKey('Second')) { $State.Second = @{ Work = 0 }; $State.Second.Second = $State.Second }
    Find-ConstantCommand -Command ($Command -replace "\`$(\{?)env:(?=(?:$($names -join '|'))\b)", '$$$1env_') -State $State.Second
}

# --- Einstieg --------------------------------------------------------------------------

function Find-DestructiveCommand {
    <#
    .SYNOPSIS
        Sucht ein destruktives Kommando in einem Shell-Befehl und liefert den Musternamen oder ''.
    .PARAMETER RootDelete
        Test-PowerShellRootDelete hat den Befehl schon erkannt. Nur nachweislich geschriebener Text hebt das auf.
    .PARAMETER Expanded
        Feste Werte sind schon eingesetzt (Find-ConstantCommand): nicht noch einmal, auch nicht in Text fuer pwsh -c.
    .PARAMETER Constants
        State fuer Find-ConstantCommand, gemeinsam mit dem Aufrufer.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Command, [switch]$PowerShell, [switch]$RootDelete, [switch]$Expanded, [hashtable]$Constants = @{ Work = 0 })

    $text = $Command.Replace("`r`n", "`n")
    $result = if ($text.Length -le $script:MaximumParseLength) { Get-ExecutedCommand -Command $text -PowerShell:$PowerShell }
    $visible = $text
    if ($PowerShell -and $result) { $visible = try { Hide-WrittenText -Command $text -Result $result } catch { $text } }
    if ($RootDelete -and ($visible -ceq $text -or (Test-PowerShellRootDelete -Command $visible))) { return $script:RootDeleteName }
    $name = Find-DestructiveShellCommand -Command $visible -PowerShell:$PowerShell
    if ($name) { return $name }

    if ($result) {
        # rm neben oder in [scriptblock]::Create, auch verschachtelt (iex in Create, Create in pwsh -c): Get-PowerShellScan sieht nur
        # die oberste Ebene (#326). Ohne das Wort spart sich der Waechter die zweite Pruefung jedes rm.
        $hasScriptBlock = $text -match 'scriptblock' -or @($result.Scripts -match 'scriptblock').Count -gt 0
        foreach ($call in $result.Commands) {
            $name = Find-DestructiveCall -Name $call.Name -Arguments ([string[]]@(foreach ($word in $call.Arguments) { $word.Value }))
            if (-not $name -and $hasScriptBlock -and $call.Name -eq 'rm') { $name = Find-RootDelete -Words ([string[]]@('rm'; foreach ($word in $call.Arguments) { $word.Value })) }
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
            if (-not $Expanded -and (Test-ConstantHint -Command $script)) { $name = Find-ConstantCommand -Command $script -State $Constants; if ($name) { return $name } }
        }
        if ($result.Complete) { return '' }
    }
    # Nicht vollstaendig lesbar: dieselben Regeln auf den ganzen Text ohne nachweisliche Daten
    $rest = try { if ($PowerShell) { (Get-PowerShellScan -Command $visible).Text } else { (Get-BashScan -Command $visible).Text } } catch { $visible }
    Find-DestructiveWord -Text $rest
}
