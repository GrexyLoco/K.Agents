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
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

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
        for ($i = 0; $i -lt $rest.Count; $i++) {
            $word = $rest[$i]
            # Bis zur ersten Option mit Wert (-o) sind es einzelne Schalter: -uf
            if ($word -ceq '--force' -or $word -cmatch '^-[a-np-zA-Z0-9]*f' -or $word -match '^\+.') { return 'git push --force' }
            if ($word -cmatch '^-[a-np-zA-Z0-9]*o$' -or $word -cin '--push-option', '--repo', '--receive-pack', '--exec') { $i++ }
        }
    } elseif ($command -ceq 'reset') {
        # git nimmt auch eindeutige Abkuerzungen
        foreach ($word in $rest) { if ($word -eq '--') { break }; if ($word -cmatch '^--ha(?:r|rd)?$') { return 'git reset --hard' } }
    } elseif ($command -ceq 'clean') {
        $force = $false
        for ($i = 0; $i -lt $rest.Count; $i++) {
            $word = $rest[$i]
            if ($word -cmatch '^-[a-zA-Z]*n|^--dry-run$') { return '' }
            if ($word -cin '-e', '--exclude') { $i++; continue }
            if ($word -cmatch '^-[a-zA-Z]*f|^--force$') { $force = $true }
            elseif (-not $word.StartsWith('-')) { $folders.Add($word) }
        }
        if (-not $force) { return '' }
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

function Find-DestructiveCall {
    <#
    .SYNOPSIS
        Prueft einen Befehl mit Name und Argumenten. Liefert den Musternamen oder ''.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Name, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    switch ($Name) {
        'git' { return (Find-DestructiveGitCall -Arguments $Arguments) }
        'find' { return (Find-DestructiveFindCall -Arguments $Arguments) }
        'chmod' {
            foreach ($word in $Arguments) { if ($word -cmatch '^[02-7]?777$|^(?:a|ugo)?[+=]rwx$') { return 'chmod 777' } }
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
            $found = Find-DestructiveCall -Name $name -Arguments ([string[]]@(for ($j = $i + 1; $j -lt $end; $j++) { $words[$j] }))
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
            if (-not $name -and $call.Opaque) { $name = Find-DestructiveWord -Text $call.Text }
            if ($name) { return $name }
            if ($PowerShell) { continue }
            # Remove-Item in pwsh -c "..." aus dem Bash-Werkzeug: der ganze Text wegen Pipelines, sonst der Befehl selbst
            $scripts = @(if ($call.Name -in 'pwsh', 'powershell') { foreach ($word in $call.Arguments) { if ($word.Value -match '\s') { $word.Value } } }
                elseif ($call.PowerShell -and $call.Name -match '^(?:remove-item|rm|ri|del|rd|rmdir|erase)$') { $call.Text })
            foreach ($script in $scripts) { if (Test-PowerShellRootDelete -Command $script) { return $script:RootDeleteName } }
        }
        if ($result.Complete) { return '' }
    }
    # Nicht vollstaendig lesbar: dieselben Regeln auf den ganzen Text ohne nachweisliche Daten
    $rest = try { if ($PowerShell) { (Get-PowerShellScan -Command $visible).Text } else { (Get-BashScan -Command $visible).Text } } catch { $visible }
    Find-DestructiveWord -Text $rest
}
