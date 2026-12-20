#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Ende-zu-Ende: Set-GhText.ps1 und Set-GhRelation.ps1 laufen als eigener Prozess (echte Exitcodes,
# echter Aufruf von gh) gegen die Attrappe Fake-GhApi.ps1 am Anfang von PATH. Geprüft werden vor
# allem die Bytes der Nutzlast-Datei, die gh bekommt.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:Text = Join-Path $script:KAgentsPlugin 'tools' 'github' 'Set-GhText.ps1'
    $script:Relation = Join-Path $script:KAgentsPlugin 'tools' 'github' 'Set-GhRelation.ps1'

    # gh-Attrappe: unter Windows als gh.ps1, sonst über einen sh-Aufrufer namens gh
    $script:FakeBin = Join-Path $TestDrive 'bin'
    New-Item -ItemType Directory -Path $script:FakeBin | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'Fake-GhApi.ps1') (Join-Path $script:FakeBin 'Fake-GhApi.ps1')
    if ($IsWindows) {
        Copy-Item (Join-Path $PSScriptRoot 'Fake-GhApi.ps1') (Join-Path $script:FakeBin 'gh.ps1')
    } else {
        $shim = Join-Path $script:FakeBin 'gh'
        Set-Content -LiteralPath $shim -Encoding utf8NoBOM -Value @('#!/bin/sh', 'exec pwsh -NoProfile -NonInteractive -File "$(dirname "$0")/Fake-GhApi.ps1" "$@"')
        chmod +x $shim
    }
    $script:SavedPath = $env:PATH
    $env:PATH = $script:FakeBin + [System.IO.Path]::PathSeparator + $env:PATH
    $script:StateFile = Join-Path $TestDrive 'state.json'
    $env:KAGENTS_FAKE_GHAPI_STATE = $script:StateFile

    function script:New-TextFile {
        param([string]$Name, [string]$Text)
        $path = Join-Path $TestDrive $Name
        [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($false))
        $path
    }

    # Startet das Werkzeug als Prozess; liefert Exitcode, Ausgabe und den Zustand der Attrappe
    function script:Invoke-Tool {
        param([string]$Tool, [string[]]$Arguments, [hashtable]$State = @{})
        Set-Content -LiteralPath $script:StateFile -Value (ConvertTo-Json -InputObject $State -Depth 12) -Encoding utf8NoBOM
        $output = & pwsh -NoProfile -NonInteractive -File $Tool @Arguments 2>&1
        $code = $LASTEXITCODE
        $after = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json -AsHashtable
        [pscustomobject]@{ Exit = $code; Output = ($output -join "`n"); Calls = @($after['calls'] | Where-Object { $_ }); State = $after }
    }
    function script:Get-Write($Run) { @($Run.Calls | Where-Object { $_['method'] -ne 'GET' }) }
}

AfterAll {
    $env:PATH = $script:SavedPath
    Remove-Item Env:KAGENTS_FAKE_GHAPI_STATE -ErrorAction SilentlyContinue
}

Describe 'Set-GhText (Prozess, gefälschtes gh)' {
    It '-New: legt an, liest zurück, Exitcode 0; Repository kommt von gh' {
        $file = New-TextFile 'a.md' "Zeile 1`nZeile 2"
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'Titel', '-TextFile', $file, '-Labels', 'bug')
        $run.Exit | Should -Be 0
        $run.Output | Should -Match '#1 https://example.test/issues/1'
        $run.Calls[0]['endpoint'] | Should -Be 'repos/{owner}/{repo}'
        $write = @(Get-Write $run)[0]
        $write['method'] | Should -Be 'POST'
        $write['endpoint'] | Should -Be 'repos/fake/repo/issues'
        ($write['payload'] | ConvertFrom-Json).labels | Should -Be @('bug')
        $run.Calls[-1]['endpoint'] | Should -Be 'repos/fake/repo/issues/1'
    }

    It '-New -Labels phase:in-alpha: Exitcode 2, kein einziger Schreibaufruf (Sperre gilt auch hier)' {
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'T', '-TextFile', (New-TextFile 'p.md' 'Text'), '-Labels', 'phase:in-alpha', '-Repository', 'fake/repo')
        $run.Exit | Should -Be 2
        Get-Write $run | Should -HaveCount 0
    }

    It '-New -Labels: Exitcode 1, wenn GitHub das Label verwirft' {
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'T', '-TextFile', (New-TextFile 'p.md' 'Text'), '-Labels', 'bug', '-Repository', 'fake/repo') @{ dropLabels = $true }
        $run.Exit | Should -Be 1
    }

    It 'schickt die Nutzlast als UTF-8 ohne BOM, Umlaute und Emoji kommen unverfälscht an' {
        $text = "Größe äöüß – ›Zitat‹ $([char]::ConvertFromUtf32(0x1F680)) $([char]::ConvertFromUtf32(0x1F468))$([char]0x200D)$([char]::ConvertFromUtf32(0x1F469))`r`nZeile 2 mit CRLF"
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'Übergrößenträger 🚀', '-TextFile', (New-TextFile 'u.md' $text), '-Repository', 'fake/repo') @{ lf = $true }
        $run.Exit | Should -Be 0
        $bytes = [Convert]::FromBase64String(@(Get-Write $run)[0]['payloadB64'])
        $bytes[0] | Should -Be ([byte][char]'{')
        $payload = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes) | ConvertFrom-Json
        $payload.body | Should -BeExactly $text
        $payload.title | Should -BeExactly 'Übergrößenträger 🚀'
        $run.State['issues']['1']['body'] | Should -BeExactly ($text -replace "`r`n", "`n")
    }

    It 'nimmt die deutschen Aliase der Vorlage (-Neu -Titel -Text)' {
        $run = Invoke-Tool $script:Text @('-Neu', '-Titel', 'T', '-Text', (New-TextFile 'a.md' 'Text'), '-Repository', 'fake/repo')
        $run.Exit | Should -Be 0
    }

    It 'Exitcode 1, wenn das Zurücklesen vom Gesendeten abweicht' {
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'T', '-TextFile', (New-TextFile 'a.md' 'Text'), '-Repository', 'fake/repo') @{ mangle = $true }
        $run.Exit | Should -Be 1
        $run.Output | Should -Match 'ABWEICHUNG'
    }

    It 'Exitcode 3, wenn gh beim Schreiben scheitert' {
        $run = Invoke-Tool $script:Text @('-New', '-Title', 'T', '-TextFile', (New-TextFile 'a.md' 'Text'), '-Repository', 'fake/repo') @{ fail = 'POST' }
        $run.Exit | Should -Be 3
        $run.Output | Should -Match 'HTTP 500'
    }

    It 'Exitcode 2 ohne einen einzigen gh-Aufruf bei leerer Textdatei' {
        $run = Invoke-Tool $script:Text @('-Replace', '-Number', '4', '-TextFile', (New-TextFile 'leer.md' "  `n"), '-Repository', 'fake/repo')
        $run.Exit | Should -Be 2
        $run.Calls | Should -HaveCount 0
    }

    It 'Exitcode 2 bei Referenzliste ohne eigenes Schlüsselwort, ohne gh-Aufruf' {
        $run = Invoke-Tool $script:Text @('-Comment', '-Number', '4', '-TextFile', (New-TextFile 'r.md' 'Refs #1, #2'), '-Repository', 'fake/repo')
        $run.Exit | Should -Be 2
        $run.Output | Should -Match 'alpha-release\.yml'
        $run.Calls | Should -HaveCount 0
    }

    It '-InsertAfter: Anker nicht gefunden → Exitcode 2, nur gelesen, nichts geschrieben' {
        $state = @{ issues = @{ '4' = @{ number = 4; body = "a`nb"; html_url = 'https://example.test/4' } } }
        $run = Invoke-Tool $script:Text @('-InsertAfter', '-Number', '4', '-After', 'fehlt', '-Lines', (New-TextFile 'z.md' 'neu'), '-Repository', 'fake/repo') $state
        $run.Exit | Should -Be 2
        Get-Write $run | Should -BeNullOrEmpty
    }

    It '-InsertAfter: fügt ein und liest zurück' {
        $state = @{ issues = @{ '4' = @{ number = 4; body = "Kopf`nAnker`nEnde"; html_url = 'https://example.test/4' } } }
        $run = Invoke-Tool $script:Text @('-InsertAfter', '-Number', '4', '-After', 'Anker', '-Lines', (New-TextFile 'z.md' 'neu'), '-Repository', 'fake/repo') $state
        $run.Exit | Should -Be 0
        ($run.State['issues']['4']['body']) | Should -BeExactly "Kopf`nAnker`nneu`nEnde"
    }

    It 'meldet unvollständige Aufrufe mit Exitcode 2' {
        (Invoke-Tool $script:Text @('-Replace', '-Number', '4')).Exit | Should -Be 2
        (Invoke-Tool $script:Text @()).Exit | Should -Be 2
    }
}

Describe 'Set-GhRelation (Prozess, gefälschtes gh)' {
    It '-AddLabel: prüft das Label, setzt es und liest zurück (Exitcode 0)' {
        $state = @{ rules = @(
                @{ method = 'GET'; match = '/labels/bug$'; bodies = @('{"name":"bug"}') }
                @{ method = 'GET'; match = '/issues/5/labels$'; bodies = @('[]', '[{"name":"bug"}]') }
                @{ method = 'POST'; match = '/issues/5/labels$'; bodies = @('[{"name":"bug"}]') }
            )
        }
        $run = Invoke-Tool $script:Relation @('-AddLabel', '-Number', '5', '-Label', 'bug', '-Repository', 'fake/repo') $state
        $run.Exit | Should -Be 0
        @(Get-Write $run)[0]['payload'] | Should -Be '{"labels":["bug"]}'
    }

    It 'nimmt die deutschen Aliase (-LabelSetzen -Nummer)' {
        $run = Invoke-Tool $script:Relation @('-LabelSetzen', '-Nummer', '5', '-Label', 'phase:in-alpha', '-Repository', 'fake/repo')
        $run.Exit | Should -Be 2
    }

    It 'sperrt phase:in-alpha ohne gh-Aufruf, außer mit -ProtectedLabels @()' {
        $run = Invoke-Tool $script:Relation @('-AddLabel', '-Number', '5', '-Label', 'phase:in-alpha', '-Repository', 'fake/repo')
        $run.Exit | Should -Be 2
        $run.Output | Should -Match 'Phasen-Labels setzt nur ReleaseFlow'
        $run.Calls | Should -HaveCount 0
    }

    It 'hebt die Sperre auf mit -ProtectedLabels @() (PowerShell) bzw. -ProtectedLabels "" (pwsh -File)' {
        # Ohne Sperre geht der Aufruf bis zur Existenzprüfung im Repository (die Attrappe antwortet 404 → Exitcode 2)
        $viaFile = Invoke-Tool $script:Relation @('-AddLabel', '-Number', '5', '-Label', 'phase:in-alpha', '-ProtectedLabels', '', '-Repository', 'fake/repo')
        $viaFile.Output | Should -Match 'gibt es im Repository fake/repo nicht'
        $viaFile.Calls | Should -HaveCount 1
        Set-Content -LiteralPath $script:StateFile -Value '{}' -Encoding utf8NoBOM
        $out = & $script:Relation -AddLabel -Number 5 -Label 'phase:in-alpha' -ProtectedLabels @() -Repository 'fake/repo'
        ($out -join "`n") | Should -Match 'gibt es im Repository fake/repo nicht'
    }

    It '-AddBlocker: POST mit issue_id als Zahl in der Nutzlast-Datei' {
        $state = @{ rules = @(
                @{ method = 'GET'; match = '/issues/5/dependencies/blocked_by$'; bodies = @('[]', '[{"number":3,"id":4000000001}]') }
                @{ method = 'GET'; match = '/issues/3$'; bodies = @('{"id":4000000001,"number":3}') }
                @{ method = 'POST'; match = '/dependencies/blocked_by$'; bodies = @('{}') }
            )
        }
        $run = Invoke-Tool $script:Relation @('-AddBlocker', '-Number', '5', '-Blocker', '3', '-Repository', 'fake/repo') $state
        $run.Exit | Should -Be 0
        @(Get-Write $run)[0]['payload'] | Should -Match '"issue_id":4000000001\}'
    }

    It 'Exitcode 3 mit Hinweis, wenn die Nummer nicht existiert (HTTP 404)' {
        $run = Invoke-Tool $script:Relation @('-RemoveLabel', '-Number', '999', '-Label', 'bug', '-Repository', 'fake/repo')
        $run.Exit | Should -Be 3
        $run.Output | Should -Match 'HTTP 404'
    }
}
