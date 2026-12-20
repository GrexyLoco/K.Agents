#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Unit-Tests für tools/github/Set-GhRelation.ps1 über die Invoker-Naht (kein gh, kein Netz).
# Eigene Datei, weil die Skript-Parameter ($Number, $Repository) sonst die von Set-GhText überschrieben.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:Tool = Join-Path $script:KAgentsPlugin 'tools' 'github' 'Set-GhRelation.ps1'
    . $script:Tool

    # Gefälschtes GitHub mit Zustand: Blocker und Labels eines Vorgangs, Labels des Repositories,
    # interne Kennungen der Vorgänge. Stick = Schreibaufrufe haben keine Wirkung (Rücklesen weicht ab).
    function script:New-FakeGitHub {
        param($Blockers = @(), $Labels = @(), $RepoLabels = @('bug', 'Automation', 'phase:in-alpha', 'phase:in-beta'), $Ids = @{ 3 = 4924684966; 5 = 55 }, [switch]$Stick, [hashtable]$Canonical = @{})
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:S = @{ Blockers = [System.Collections.Generic.List[object]]::new(); Labels = [System.Collections.Generic.List[string]]::new(); RepoLabels = $RepoLabels; Ids = $Ids; Stick = [bool]$Stick; Canonical = $Canonical }
        foreach ($b in $Blockers) { $script:S.Blockers.Add($b) }
        foreach ($l in $Labels) { $script:S.Labels.Add($l) }
        {
            param($Method, $Endpoint, $Payload)
            $script:Calls.Add([pscustomobject]@{ Method = $Method; Endpoint = $Endpoint; Payload = $Payload })
            $ok = { param($d) [pscustomobject]@{ Success = $true; Data = $d; HttpStatus = $null; Message = 'OK' } }
            $nf = [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = 404; Message = 'Not Found' }
            $page = 1
            if ($Endpoint -match '[?&]page=(\d+)') { $page = [int]$Matches[1] }
            $path = ($Endpoint -split '\?')[0]
            switch -Regex ("$Method $path") {
                '^GET .*/dependencies/blocked_by$' { return & $ok @($script:S.Blockers | Select-Object -Skip (($page - 1) * 100) -First 100) }
                '^POST .*/dependencies/blocked_by$' {
                    if (-not $script:S.Stick) {
                        $id = ($Payload | ConvertFrom-Json).issue_id
                        $script:S.Blockers.Add([pscustomobject]@{ number = [int]($script:S.Ids.Keys | Where-Object { $script:S.Ids[$_] -eq $id } | Select-Object -First 1); id = $id })
                    }
                    return & $ok ([pscustomobject]@{})
                }
                '^DELETE .*/dependencies/blocked_by/(\d+)$' {
                    if (-not $script:S.Stick) { $gone = $Matches[1]; $null = $script:S.Blockers.RemoveAll([Predicate[object]] { param($b) "$($b.id)" -eq $gone }) }
                    return & $ok $null
                }
                '^GET .*/issues/(\d+)/labels$' { return & $ok @($script:S.Labels | ForEach-Object { [pscustomobject]@{ name = $_ } }) }
                '^POST .*/issues/\d+/labels$' {
                    if (-not $script:S.Stick) { foreach ($n in ($Payload | ConvertFrom-Json).labels) { $script:S.Labels.Add($n) } }
                    return & $ok @()
                }
                '^DELETE .*/issues/\d+/labels/(.+)$' {
                    if (-not $script:S.Stick) { $gone = [uri]::UnescapeDataString($Matches[1]); $null = $script:S.Labels.RemoveAll([Predicate[string]] { param($n) $n -ceq $gone }) }
                    return & $ok @()
                }
                '^GET .*/labels/(.+)$' {
                    $want = [uri]::UnescapeDataString($Matches[1])
                    if ($script:S.Canonical.ContainsKey($want)) { return & $ok ([pscustomobject]@{ name = $script:S.Canonical[$want] }) }
                    $hit = $script:S.RepoLabels | Where-Object { $_ -eq $want } | Select-Object -First 1
                    if ($hit) { return & $ok ([pscustomobject]@{ name = $hit }) }
                    return $nf
                }
                '^GET .*/issues/(\d+)$' {
                    $n = [int]$Matches[1]
                    if ($script:S.Ids.ContainsKey($n)) { return & $ok ([pscustomobject]@{ id = $script:S.Ids[$n]; number = $n }) }
                    return $nf
                }
            }
            throw "Unerwarteter Aufruf: $Method $Endpoint"
        }
    }
    function script:Get-Writes { @($script:Calls | Where-Object Method -ne 'GET') }
}

Describe 'Parameter' {
    It 'jeder Parameter hat den deutschen Alias der Vorlage' -ForEach @(
        @{ Name = 'AddBlocker'; Alias = 'BlockerSetzen' }, @{ Name = 'RemoveBlocker'; Alias = 'BlockerEntfernen' }
        @{ Name = 'AddLabel'; Alias = 'LabelSetzen' }, @{ Name = 'RemoveLabel'; Alias = 'LabelEntfernen' }
        @{ Name = 'Number'; Alias = 'Nummer' }
    ) {
        (Get-Command $script:Tool).Parameters[$Name].Aliases | Should -Contain $Alias
    }

    It 'sperrt standardmäßig phase:in-alpha und phase:in-beta, ohne Standard-Repository' {
        $params = (Get-Command $script:Tool).ScriptBlock.Ast.ParamBlock.Parameters
        ($params | Where-Object { $_.Name.VariablePath.UserPath -eq 'ProtectedLabels' }).DefaultValue.Extent.Text | Should -Match 'phase:in-alpha.*phase:in-beta'
        ($params | Where-Object { $_.Name.VariablePath.UserPath -eq 'Repository' }).DefaultValue | Should -BeNullOrEmpty
    }
}

Describe 'Test-GhProtectedLabel' {
    It '<Label> mit Liste <List> → <Expected>' -ForEach @(
        @{ Label = 'phase:in-alpha'; List = @('phase:in-alpha'); Expected = $true }
        @{ Label = ' Phase:In-Beta '; List = @('phase:in-beta'); Expected = $true }
        @{ Label = 'bug'; List = @('phase:in-alpha'); Expected = $false }
        @{ Label = 'phase:in-alpha'; List = @(); Expected = $false }
    ) {
        Test-GhProtectedLabel -Label $Label -Protected $List | Should -Be $Expected
    }
}

Describe 'Get-GhList' {
    It 'liest seitenweise, bis eine Seite nicht voll ist' {
        $blockers = 1..103 | ForEach-Object { [pscustomobject]@{ number = $_; id = $_ } }
        $inv = New-FakeGitHub -Blockers $blockers
        $r = Get-GhList -Endpoint 'repos/o/r/issues/1/dependencies/blocked_by' -Invoker $inv
        $r.Items | Should -HaveCount 103
        @($script:Calls).Endpoint | Should -Contain 'repos/o/r/issues/1/dependencies/blocked_by?per_page=100&page=2'
    }

    It 'meldet mehr als zehn volle Seiten als Fehler statt als vollständige Liste' {
        $inv = { param($m, $e, $p) [pscustomobject]@{ Success = $true; Data = @(1..100 | ForEach-Object { [pscustomobject]@{ id = $_ } }); HttpStatus = $null; Message = 'OK' } }
        $r = Get-GhList -Endpoint 'x' -Invoker $inv
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'unvollständig'
    }

    It 'gibt den HTTP-Status eines Fehlers weiter' {
        $r = Get-GhList -Endpoint 'x' -Invoker { [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = 404; Message = 'weg' } }
        $r.HttpStatus | Should -Be 404
    }
}

Describe 'Get-GhIssueId' {
    It 'liefert die interne Kennung als long (größer als Int32)' {
        $r = Get-GhIssueId -Repository 'o/r' -Number 3 -Invoker (New-FakeGitHub)
        $r.Id | Should -BeOfType [long]
        $r.Id | Should -Be 4924684966
    }

    It 'nennt bei 404, dass es den Vorgang nicht gibt' {
        $r = Get-GhIssueId -Repository 'o/r' -Number 99 -Invoker (New-FakeGitHub)
        $r.Success | Should -BeFalse
        $r.Message | Should -Match '#99 wurde nicht gefunden'
    }
}

Describe 'Add-GhBlocker (-AddBlocker)' {
    It 'trägt ein: Liste lesen, Kennung holen, POST mit issue_id als Zahl, Liste zurücklesen' {
        $inv = New-FakeGitHub
        $r = Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $r.Url | Should -Be 'https://github.com/o/r/issues/5'
        $w = Get-Writes
        $w | Should -HaveCount 1
        $w[0].Endpoint | Should -Be 'repos/o/r/issues/5/dependencies/blocked_by'
        $w[0].Payload | Should -Match '"issue_id":4924684966\}'
        $script:Calls[-1].Method | Should -Be 'GET'
    }

    It 'ist idempotent: bereits eingetragen → Ok ohne Schreibaufruf und ohne Nachschlagen des Blockers' {
        $inv = New-FakeGitHub -Blockers @([pscustomobject]@{ number = 3; id = 4924684966 })
        $r = Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $r.Message | Should -Match 'bereits vorhanden'
        Get-Writes | Should -BeNullOrEmpty
        @($script:Calls).Endpoint | Should -Not -Contain 'repos/o/r/issues/3'
    }

    It 'bricht bei Selbstblockade ab, ohne gh aufzurufen' {
        $inv = New-FakeGitHub
        (Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 5 -Invoker $inv).Status | Should -Be 'Aborted'
        $script:Calls | Should -HaveCount 0
    }

    It 'meldet Mismatch, wenn der Blocker nach dem Schreiben nicht in der Liste steht' {
        $r = Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker (New-FakeGitHub -Stick)
        $r.Status | Should -Be 'Mismatch'
        $r.Message | Should -Match 'ABWEICHUNG'
    }

    It 'meldet Failed ohne Schreiben, wenn der Blocker-Vorgang nicht existiert' {
        $inv = New-FakeGitHub
        $r = Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 99 -Invoker $inv
        $r.Status | Should -Be 'Failed'
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'nennt bei 404 der Liste, dass der Vorgang nicht gefunden wurde' {
        $r = Add-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker { [pscustomobject]@{ Success = $false; Data = $null; HttpStatus = 404; Message = 'Not Found' } }
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match '#5 wurde nicht gefunden \(HTTP 404\)'
    }
}

Describe 'Remove-GhBlocker (-RemoveBlocker)' {
    It 'löscht über die interne Kennung aus dem Listeneintrag, nicht über die Nummer' {
        $inv = New-FakeGitHub -Blockers @([pscustomobject]@{ number = 3; id = 4924684966 })
        $r = Remove-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $w = Get-Writes
        $w[0].Method | Should -Be 'DELETE'
        $w[0].Endpoint | Should -Be 'repos/o/r/issues/5/dependencies/blocked_by/4924684966'
    }

    It 'ist idempotent: nicht vorhanden → Ok ohne Schreibaufruf' {
        $r = Remove-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker (New-FakeGitHub)
        $r.Status | Should -Be 'Ok'
        $r.Message | Should -Match 'nicht vorhanden'
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'meldet Mismatch, wenn der Blocker danach weiter in der Liste steht' {
        $inv = New-FakeGitHub -Blockers @([pscustomobject]@{ number = 3; id = 4924684966 }) -Stick
        (Remove-GhBlocker -Repository 'o/r' -Number 5 -Blocker 3 -Invoker $inv).Status | Should -Be 'Mismatch'
    }

    It 'bricht bei Selbstblockade ab' {
        (Remove-GhBlocker -Repository 'o/r' -Number 5 -Blocker 5 -Invoker (New-FakeGitHub)).Status | Should -Be 'Aborted'
    }
}

Describe 'Add-GhLabel (-AddLabel)' {
    It 'prüft das Label im Repository, setzt es in der Schreibweise des Repositories und liest zurück' {
        $inv = New-FakeGitHub
        $r = Add-GhLabel -Repository 'o/r' -Number 5 -Label 'Automation' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        $w = Get-Writes
        $w | Should -HaveCount 1
        $w[0].Payload | Should -Be '{"labels":["Automation"]}'
        @($script:Calls).Endpoint | Should -Contain 'repos/o/r/labels/Automation'
    }

    It 'sperrt <Label> standardmäßig vor jedem gh-Aufruf mit dem Hinweis auf ReleaseFlow' -ForEach @(
        @{ Label = 'phase:in-alpha' }, @{ Label = 'phase:in-beta' }, @{ Label = ' PHASE:IN-ALPHA ' }
    ) {
        $inv = New-FakeGitHub
        $r = Add-GhLabel -Repository 'o/r' -Number 5 -Label $Label -Invoker $inv
        $r.Status | Should -Be 'Aborted'
        $r.Message | Should -Match 'Phasen-Labels setzt nur ReleaseFlow'
        $script:Calls | Should -HaveCount 0
    }

    It 'erlaubt das Label mit -Protected @() (leeres Array = keine Sperre)' {
        $inv = New-FakeGitHub
        (Add-GhLabel -Repository 'o/r' -Number 5 -Label 'phase:in-alpha' -Protected @() -Invoker $inv).Status | Should -Be 'Ok'
    }

    It 'sperrt eine eigene Liste und lässt die Standard-Labels dann zu' {
        $inv = New-FakeGitHub
        (Add-GhLabel -Repository 'o/r' -Number 5 -Label 'bug' -Protected @('bug') -Invoker $inv).Status | Should -Be 'Aborted'
        (Add-GhLabel -Repository 'o/r' -Number 5 -Label 'phase:in-beta' -Protected @('bug') -Invoker (New-FakeGitHub)).Status | Should -Be 'Ok'
    }

    It 'prüft die Sperre ein zweites Mal gegen den Namen, den das Repository zurückliefert' {
        $inv = New-FakeGitHub -Canonical @{ harmlos = 'phase:in-alpha' }
        $r = Add-GhLabel -Repository 'o/r' -Number 5 -Label 'harmlos' -Invoker $inv
        $r.Status | Should -Be 'Aborted'
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'bricht ab, wenn es das Label im Repository nicht gibt (sonst entstünde ein neues)' {
        $r = Add-GhLabel -Repository 'o/r' -Number 5 -Label 'tippfehler' -Invoker (New-FakeGitHub)
        $r.Status | Should -Be 'Aborted'
        $r.Message | Should -Match 'gibt es im Repository o/r nicht'
    }

    It 'bricht bei leerem Labelnamen ab' {
        (Add-GhLabel -Repository 'o/r' -Number 5 -Label '  ' -Invoker (New-FakeGitHub)).Status | Should -Be 'Aborted'
    }

    It 'ist idempotent: Label schon gesetzt → Ok ohne Schreibaufruf' {
        $inv = New-FakeGitHub -Labels @('automation')
        $r = Add-GhLabel -Repository 'o/r' -Number 5 -Label 'Automation' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'meldet Mismatch, wenn das Label danach fehlt' {
        (Add-GhLabel -Repository 'o/r' -Number 5 -Label 'bug' -Invoker (New-FakeGitHub -Stick)).Status | Should -Be 'Mismatch'
    }
}

Describe 'Remove-GhLabel (-RemoveLabel)' {
    It 'entfernt auch ein Phasen-Label (Heilung einer Fehlzuweisung) und kodiert den Namen im Pfad' {
        $inv = New-FakeGitHub -Labels @('phase:in-beta', 'bug')
        $r = Remove-GhLabel -Repository 'o/r' -Number 5 -Label 'phase:in-beta' -Invoker $inv
        $r.Status | Should -Be 'Ok'
        (Get-Writes)[0].Endpoint | Should -Be 'repos/o/r/issues/5/labels/phase%3Ain-beta'
    }

    It 'ist idempotent: Label nicht gesetzt → Ok ohne Schreibaufruf' {
        $r = Remove-GhLabel -Repository 'o/r' -Number 5 -Label 'bug' -Invoker (New-FakeGitHub)
        $r.Status | Should -Be 'Ok'
        $r.Message | Should -Match 'nicht vorhanden'
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'meldet Mismatch, wenn das Label danach weiter gesetzt ist' {
        (Remove-GhLabel -Repository 'o/r' -Number 5 -Label 'bug' -Invoker (New-FakeGitHub -Labels @('bug') -Stick)).Status | Should -Be 'Mismatch'
    }

    It 'bricht bei leerem Labelnamen ab' {
        (Remove-GhLabel -Repository 'o/r' -Number 5 -Label '' -Invoker (New-FakeGitHub)).Status | Should -Be 'Aborted'
    }
}
