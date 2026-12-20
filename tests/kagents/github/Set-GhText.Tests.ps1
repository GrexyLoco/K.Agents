#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Unit-Tests für tools/github/Set-GhText.ps1 über die Invoker-Naht (kein gh, kein Netz).
# Ende-zu-Ende-Läufe mit gefälschtem gh: Set-GhText.EndToEnd.Tests.ps1.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:Tool = Join-Path $script:KAgentsPlugin 'tools' 'github' 'Set-GhText.ps1'
    . $script:Tool

    function script:New-TextFile {
        param([string]$Name, [string]$Text)
        $path = Join-Path $TestDrive $Name
        [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($false))
        $path
    }

    # Gefälschtes GitHub: speichert Titel/Text/Milestone, antwortet auf GET mit dem Gespeicherten.
    # Mangle ändert den zurückgelesenen Text, Fail lässt Schreibaufrufe scheitern.
    function script:New-FakeGitHub {
        param([string]$Body = "Kopf`nAnker`nSchluss", [string]$Title = 'T', [switch]$Mangle, [switch]$Fail, [switch]$FailRead, [switch]$DropLabels, $Milestones = @())
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Store = @{ title = $Title; body = $Body; milestone = $null; labels = @() }
        $script:DropLabels = [bool]$DropLabels
        $script:Mangle = [bool]$Mangle; $script:FailWrites = [bool]$Fail; $script:FailReads = [bool]$FailRead; $script:Milestones = $Milestones
        {
            param($Method, $Endpoint, $Payload)
            $script:Calls.Add([pscustomobject]@{ Method = $Method; Endpoint = $Endpoint; Payload = $Payload })
            $ok = { param($d) [pscustomobject]@{ Success = $true; Data = $d; HttpStatus = $null; Message = 'OK' } }
            $bad = [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = 500; Message = 'kaputt' }
            if ($Endpoint -like '*/milestones*') { return & $ok $script:Milestones }
            if ($Method -ne 'GET') {
                if ($script:FailWrites) { return $bad }
                $p = $Payload | ConvertFrom-Json
                foreach ($k in 'title', 'body') { if ($p.PSObject.Properties[$k]) { $script:Store[$k] = $p.$k } }
                if ($p.PSObject.Properties['labels'] -and -not $script:DropLabels) { $script:Store.labels = @($p.labels) }
                if ($p.PSObject.Properties['milestone']) { $script:Store.milestone = $p.milestone }
                return & $ok ([pscustomobject]@{ number = 7; id = 99; html_url = 'https://example.test/x' })
            }
            if ($script:FailReads) { return $bad }
            $body = if ($script:Mangle) { $script:Store.body + 'X' } else { $script:Store.body }
            $ms = if ($script:Store.milestone) { [pscustomobject]@{ number = $script:Store.milestone } }
            $labels = @($script:Store.labels | ForEach-Object { [pscustomobject]@{ name = $_ } })
            return & $ok ([pscustomobject]@{ title = $script:Store.title; body = $body; milestone = $ms; labels = $labels; html_url = 'https://example.test/x' })
        }
    }
    function script:Get-Write { @($script:Calls | Where-Object Method -ne 'GET') }
}

Describe 'Parameter' {
    It 'jede Betriebsart und jeder Parameter hat den deutschen Alias der Vorlage' -ForEach @(
        @{ Name = 'New'; Alias = 'Neu' }, @{ Name = 'Comment'; Alias = 'Kommentar' }, @{ Name = 'Replace'; Alias = 'Ersetzen' }
        @{ Name = 'InsertAfter'; Alias = 'ZeileEinfuegen' }, @{ Name = 'ReplaceComment'; Alias = 'KommentarErsetzen' }
        @{ Name = 'Title'; Alias = 'Titel' }, @{ Name = 'TextFile'; Alias = 'Text' }, @{ Name = 'Number'; Alias = 'Nummer' }
        @{ Name = 'CommentId'; Alias = 'KommentarId' }, @{ Name = 'After'; Alias = 'Nach' }, @{ Name = 'Lines'; Alias = 'Zeilen' }
    ) {
        (Get-Command $script:Tool).Parameters[$Name].Aliases | Should -Contain $Alias
    }

    It 'sperrt standardmäßig phase:in-alpha und phase:in-beta (-ProtectedLabels)' {
        $params = (Get-Command $script:Tool).ScriptBlock.Ast.ParamBlock.Parameters
        ($params | Where-Object { $_.Name.VariablePath.UserPath -eq 'ProtectedLabels' }).DefaultValue.Extent.Text | Should -Match 'phase:in-alpha.*phase:in-beta'
    }

    It 'hat keinen Standardwert für -Repository (gh entscheidet)' {
        (Get-Command $script:Tool).ScriptBlock.Ast.ParamBlock.Parameters |
            Where-Object { $_.Name.VariablePath.UserPath -eq 'Repository' } | ForEach-Object { $_.DefaultValue } | Should -BeNullOrEmpty
    }
}

Describe 'Test-GhReferenceKeyword (ReleaseFlow: beta-release.yml labelt bei einer Aufzählung nur die erste Nummer)' {
    It '"<Text>" → <Naked>' -ForEach @(
        @{ Text = 'Refs #1, #2'; Naked = '2' }
        @{ Text = 'Closes #1, #2, #3'; Naked = '2 3' }
        @{ Text = 'refs: #4,#5'; Naked = '5' }
        @{ Text = 'Closes #1, and #2'; Naked = '2' }
        @{ Text = 'Closes #1, #2, and #3'; Naked = '2 3' }
        @{ Text = 'Closes #1, and Closes #2'; Naked = '' }
        @{ Text = 'Refs #1, Refs #2'; Naked = '' }
        @{ Text = 'Refs #1, Closes #2'; Naked = '' }
        @{ Text = 'Refs #1'; Naked = '' }
        @{ Text = 'siehe PR #123 und Vorgang #124'; Naked = '' }
        @{ Text = 'Refs #1 (siehe auch #2)'; Naked = '' }
        @{ Text = 'Falsch: `Refs #1, #2` im Codespan'; Naked = '' }
        @{ Text = ('```' + "`nRefs #1, #2`n" + '```' + "`nEnde"); Naked = '' }
        @{ Text = "> Refs #1, #2`nText"; Naked = '' }
    ) {
        $r = Test-GhReferenceKeyword -Text $Text
        ($r.NakedNumbers -join ' ') | Should -Be $Naked
        $r.Status | Should -Be $(if ($Naked) { 'Finding' } else { 'Ok' })
    }

    It 'nennt ReleaseFlow, beide Workflows, die richtige Begründung und dass nichts geschrieben wurde' {
        $m = (Test-GhReferenceKeyword -Text 'Refs #1, #2').Message
        $m | Should -Match '#2'
        $m | Should -Match 'ReleaseFlow'
        $m | Should -Match 'alpha-release\.yml'
        $m | Should -Match 'beta-release\.yml'
        $m | Should -Match 'nur die erste Nummer'
        $m | Should -Not -Match 'alpha-release\.yml (von ReleaseFlow )?labelt'
        $m | Should -Match 'nichts geschrieben'
    }
}

Describe 'Resolve-GhTitleValue' {
    It 'nimmt den Inhalt einer Titel-Datei, getrimmt auf eine Zeile' {
        $r = Resolve-GhTitleValue -Value (New-TextFile 't.txt' "Größe Änderung`r`n")
        $r.Success | Should -BeTrue
        $r.Title | Should -BeExactly 'Größe Änderung'
    }

    It 'nimmt sonst den wörtlichen Text, auch mit Schrägstrich' {
        (Resolve-GhTitleValue -Value 'Web/Windows').Title | Should -Be 'Web/Windows'
        (Resolve-GhTitleValue -Value 'fix(ps): Punkt … (#12)').Success | Should -BeTrue
    }

    It 'bricht ab, wenn der Wert wie ein Dateipfad aussieht, die Datei aber fehlt' -ForEach @('tippfehler.md', 'x.TXT', 'y.markdown') {
        $r = Resolve-GhTitleValue -Value (Join-Path $TestDrive $_)
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'Dateipfad'
    }

    It 'bricht bei leerer Titel-Datei ab' {
        (Resolve-GhTitleValue -Value (New-TextFile 'leer.txt' "  `n")).Success | Should -BeFalse
    }
}

Describe 'Merge-GhTextLine' {
    It 'fügt nach der einmal vorkommenden Ankerzeile ein und lässt den Rest unverändert' {
        $r = Merge-GhTextLine -Text "Kopf`nAnker`nSchluss" -After 'Anker' -NewLines 'neu 1'
        $r.Success | Should -BeTrue
        $r.NewText | Should -BeExactly "Kopf`nAnker`nneu 1`nSchluss"
    }

    It 'vergleicht getrimmt und mit CRLF im Text' {
        (Merge-GhTextLine -Text "a`r`nAnker  `r`nb" -After '  Anker' -NewLines 'x').NewText | Should -BeExactly "a`nAnker  `nx`nb"
    }

    It 'fügt mit und ohne abschließenden Zeilenumbruch der Zeilen dasselbe ein (keine zusätzliche Leerzeile)' -ForEach @("neu 1`nneu 2", "neu 1`nneu 2`n", "neu 1`r`nneu 2`r`n") {
        (Merge-GhTextLine -Text "- a`nAnker`n- b" -After 'Anker' -NewLines $_).NewText | Should -BeExactly "- a`nAnker`nneu 1`nneu 2`n- b"
    }
    It 'fügt auch nach der letzten Zeile ein' {
        (Merge-GhTextLine -Text "a`nEnde" -After 'Ende' -NewLines 'x').NewText | Should -BeExactly "a`nEnde`nx"
    }

    It 'verarbeitet Texte mit Leerzeilen (Absätze) ohne Datenverlust' {
        $text = "Titel`n`nAbsatz 1`n`nAnker`n`nAbsatz 2"
        (Merge-GhTextLine -Text $text -After 'Anker' -NewLines 'neu').NewText | Should -BeExactly "Titel`n`nAbsatz 1`n`nAnker`nneu`n`nAbsatz 2"
    }

    It 'bricht ab, wenn der Anker nicht vorkommt' {
        $r = Merge-GhTextLine -Text "a`nb" -After 'fehlt' -NewLines 'x'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'kommt nicht vor'
        $r.Message | Should -Match 'nichts geschrieben'
    }

    It 'bricht ab, wenn der Anker mehrfach vorkommt' {
        $r = Merge-GhTextLine -Text "a`na" -After 'a' -NewLines 'x'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match '2-mal'
    }

    It 'trennt Anker mit unsichtbarem Zeichen vom sichtbar gleichen (ordinal)' {
        (Merge-GhTextLine -Text "Anker$([char]0x200B)`nb" -After 'Anker' -NewLines 'x').Success | Should -BeFalse
    }

    It 'bricht bei leerem bestehendem Text ab' {
        (Merge-GhTextLine -Text '  ' -After 'a' -NewLines 'x').Success | Should -BeFalse
    }
}

Describe 'Resolve-GhMilestoneNumber' {
    It 'liefert die Nummer zum Titel' {
        $inv = New-FakeGitHub -Milestones @([pscustomobject]@{ title = 'v1.0.0'; number = 3 }, [pscustomobject]@{ title = 'v2.0.0'; number = 4 })
        (Resolve-GhMilestoneNumber -Repository 'o/r' -Title 'v2.0.0' -Invoker $inv).Number | Should -Be 4
    }

    It 'bricht ab bei <Name>' -ForEach @(
        @{ Name = 'keinem Treffer'; Items = @([pscustomobject]@{ title = 'v1.0.0'; number = 3 }) }
        @{ Name = 'zwei Treffern'; Items = @([pscustomobject]@{ title = 'v1'; number = 3 }, [pscustomobject]@{ title = 'v1'; number = 4 }) }
    ) {
        $inv = New-FakeGitHub -Milestones $Items
        (Resolve-GhMilestoneNumber -Repository 'o/r' -Title 'v2' -Invoker $inv).Success | Should -BeFalse
    }
}

Describe 'New-GhIssue (-New)' {
    It 'legt an, liest zurück und meldet Ok' {
        $inv = New-FakeGitHub
        $r = New-GhIssue -Repository 'o/r' -Title 'Größe 🚀' -TextFile (New-TextFile 'b.md' "Text mit Umlauten äöü`nZeile 2") -Labels 'a', 'b' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $r.Number | Should -Be 7
        $w = Get-Write
        $w | Should -HaveCount 1
        $w[0].Method | Should -Be 'POST'
        $w[0].Endpoint | Should -Be 'repos/o/r/issues'
        $p = $w[0].Payload | ConvertFrom-Json
        $p.title | Should -BeExactly 'Größe 🚀'
        $p.labels | Should -Be @('a', 'b')
        $script:Calls[-1].Endpoint | Should -Be 'repos/o/r/issues/7'
    }

    It 'bricht ab, ohne gh-Aufruf, wenn -Labels ein geschütztes Phasen-Label enthält (<Label>)' -ForEach @(
        @{ Label = 'phase:in-alpha' }, @{ Label = ' Phase:In-Beta ' }
    ) {
        $inv = New-FakeGitHub
        $r = New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Labels 'bug', $Label -Invoker $inv
        $r.Status | Should -Be 'Aborted'
        $r.Message | Should -Match 'ReleaseFlow'
        $r.Message | Should -Match 'nichts geschrieben'
        $script:Calls | Should -HaveCount 0
    }

    It 'hebt die Sperre mit leerer -ProtectedLabels-Liste auf' {
        $inv = New-FakeGitHub
        (New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Labels 'phase:in-alpha' -ProtectedLabels @() -Invoker $inv).Status | Should -Be 'Ok'
    }

    It 'meldet Mismatch, wenn GitHub ein Label verwirft (kein Push-Recht, unbekannter Name)' {
        $inv = New-FakeGitHub -DropLabels
        $r = New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Labels 'bug' -Invoker $inv
        $r.Status | Should -Be 'Mismatch'
        $r.Message | Should -Match 'bug'
    }

    It 'meldet Mismatch, wenn GitHub den Text anders zurückgibt' {
        $inv = New-FakeGitHub -Mangle
        (New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Invoker $inv).Status | Should -Be 'Mismatch'
    }

    It 'löst -Milestone zur Nummer auf, sendet sie und prüft sie beim Zurücklesen' {
        $inv = New-FakeGitHub -Milestones @([pscustomobject]@{ title = 'v1.2.3'; number = 5 })
        $r = New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Milestone 'v1.2.3' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        ((Get-Write)[0].Payload | ConvertFrom-Json).milestone | Should -Be 5
    }

    It 'bricht bei unbekanntem Milestone ab, bevor etwas angelegt wird' {
        $inv = New-FakeGitHub
        (New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Milestone 'v9' -Invoker $inv).Status | Should -Be 'Aborted'
        Get-Write | Should -BeNullOrEmpty
    }

    It 'bricht vor jedem gh-Aufruf ab bei <Name>' -ForEach @(
        @{ Name = 'leerer Textdatei'; Text = "`n"; Title = 'T' }
        @{ Name = 'Refs-Liste ohne Schlüsselwort'; Text = 'Refs #1, #2'; Title = 'T' }
        @{ Name = 'fehlender Titel-Datei'; Text = 'ok'; Title = 'weg.md' }
    ) {
        $inv = New-FakeGitHub
        $r = New-GhIssue -Repository 'o/r' -Title $Title -TextFile (New-TextFile 'b.md' $Text) -Invoker $inv
        $r.Status | Should -Be 'Aborted'
        $script:Calls | Should -HaveCount 0
    }

    It 'meldet Failed, wenn das Anlegen scheitert' {
        $inv = New-FakeGitHub -Fail
        (New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Invoker $inv).Status | Should -Be 'Failed'
    }

    It 'meldet Failed mit Nummer, wenn das Zurücklesen scheitert' {
        $inv = New-FakeGitHub -FailRead
        $r = New-GhIssue -Repository 'o/r' -Title 'T' -TextFile (New-TextFile 'b.md' 'Text') -Invoker $inv
        $r.Status | Should -Be 'Failed'
        $r.Number | Should -Be 7
    }
}

Describe 'Add-GhIssueComment (-Comment)' {
    It 'schreibt per POST, liest den Kommentar zurück und meldet Ok' {
        $inv = New-FakeGitHub
        $r = Add-GhIssueComment -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'k.md' 'Kommentar äöü') -Invoker $inv
        $r.Status | Should -Be 'Ok'
        (Get-Write)[0].Endpoint | Should -Be 'repos/o/r/issues/5/comments'
        $script:Calls[-1].Endpoint | Should -Be 'repos/o/r/issues/comments/99'
    }

    It 'meldet Mismatch bei abweichendem Rücklesetext' {
        (Add-GhIssueComment -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'k.md' 'x') -Invoker (New-FakeGitHub -Mangle)).Status | Should -Be 'Mismatch'
    }

    It 'prüft die Refs-Regel vor dem Schreiben' {
        $inv = New-FakeGitHub
        (Add-GhIssueComment -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'k.md' 'Refs #1, #2') -Invoker $inv).Status | Should -Be 'Aborted'
        $script:Calls | Should -HaveCount 0
    }
}

Describe 'Set-GhIssueBody (-Replace)' {
    It 'ersetzt nur den Text, wenn kein Titel angegeben ist' {
        $inv = New-FakeGitHub
        $r = Set-GhIssueBody -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'b.md' 'Neu') -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $w = Get-Write
        $w[0].Method | Should -Be 'PATCH'
        $w[0].Endpoint | Should -Be 'repos/o/r/issues/5'
        ($w[0].Payload | ConvertFrom-Json).PSObject.Properties.Name | Should -Be @('body')
    }

    It 'ersetzt mit -Title auch den Titel und prüft ihn beim Zurücklesen' {
        $inv = New-FakeGitHub
        $r = Set-GhIssueBody -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'b.md' 'Neu') -Title 'Neuer Titel' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        ((Get-Write)[0].Payload | ConvertFrom-Json).title | Should -Be 'Neuer Titel'
    }

    It 'bricht bei leerer Datei ab, ohne gh aufzurufen (sonst wäre der Text gelöscht)' {
        $inv = New-FakeGitHub
        (Set-GhIssueBody -Repository 'o/r' -Number 5 -TextFile (New-TextFile 'b.md' '') -Invoker $inv).Status | Should -Be 'Aborted'
        $script:Calls | Should -HaveCount 0
    }
}

Describe 'Add-GhIssueLine (-InsertAfter)' {
    It 'liest den Text, fügt ein, schreibt und liest zurück' {
        $inv = New-FakeGitHub -Body "Kopf`nAnker`nSchluss"
        $r = Add-GhIssueLine -Repository 'o/r' -Number 5 -After 'Anker' -LinesFile (New-TextFile 'z.md' 'neu äöü') -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $script:Calls[0].Method | Should -Be 'GET'
        (Get-Write) | Should -HaveCount 1
        ((Get-Write)[0].Payload | ConvertFrom-Json).body | Should -BeExactly "Kopf`nAnker`nneu äöü`nSchluss"
    }

    It 'schreibt nichts, wenn der Anker <Name>' -ForEach @(
        @{ Name = 'fehlt'; Body = "a`nb" }
        @{ Name = 'doppelt vorkommt'; Body = "Anker`nx`nAnker" }
    ) {
        $inv = New-FakeGitHub -Body $Body
        $r = Add-GhIssueLine -Repository 'o/r' -Number 5 -After 'Anker' -LinesFile (New-TextFile 'z.md' 'neu') -Invoker $inv
        $r.Status | Should -Be 'Aborted'
        Get-Write | Should -BeNullOrEmpty
    }

    It 'meldet Mismatch, wenn der zurückgelesene Text abweicht' {
        $inv = New-FakeGitHub -Mangle
        (Add-GhIssueLine -Repository 'o/r' -Number 5 -After 'Anker' -LinesFile (New-TextFile 'z.md' 'neu') -Invoker $inv).Status | Should -Be 'Mismatch'
    }

    It 'meldet Failed, wenn der aktuelle Text nicht lesbar ist' {
        $inv = New-FakeGitHub -FailRead
        (Add-GhIssueLine -Repository 'o/r' -Number 5 -After 'Anker' -LinesFile (New-TextFile 'z.md' 'neu') -Invoker $inv).Status | Should -Be 'Failed'
        Get-Write | Should -BeNullOrEmpty
    }
}

Describe 'Set-GhCommentBody (-ReplaceComment)' {
    It 'patcht den Kommentar über seine Id (größer als Int32) und liest ihn zurück' {
        $inv = New-FakeGitHub
        $r = Set-GhCommentBody -Repository 'o/r' -CommentId 6000000001 -TextFile (New-TextFile 'k.md' 'Neu') -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $r.Number | Should -BeNullOrEmpty
        (Get-Write)[0].Endpoint | Should -Be 'repos/o/r/issues/comments/6000000001'
        $script:Calls[-1].Endpoint | Should -Be 'repos/o/r/issues/comments/6000000001'
    }
}
