#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Tests für tools/github/GhCommon.ps1: Datei-Prüfung, Normalisierung, Ergebnisobjekt, gh-Aufruf.

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    . (Join-Path $script:KAgentsPlugin 'tools' 'github' 'GhCommon.ps1')

    # Schreibt Bytes in eine Datei unter TestDrive und liefert den Pfad
    function script:New-BytesFile {
        param([string]$Name, [byte[]]$Bytes)
        $path = Join-Path $TestDrive $Name
        [System.IO.File]::WriteAllBytes($path, $Bytes)
        $path
    }
    function script:New-TextFile {
        param([string]$Name, [string]$Text, [bool]$Bom = $false)
        $bytes = ([System.Text.UTF8Encoding]::new($Bom)).GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes($Text)
        New-BytesFile -Name $Name -Bytes $bytes
    }
}

Describe 'Read-GhTextFile' {
    It 'liest UTF-8 mit Umlauten und Emoji unverändert' {
        $text = "Übergrößenträger $([char]::ConvertFromUtf32(0x1F680))`nZeile 2"
        $r = Read-GhTextFile -Path (New-TextFile 'a.md' $text) -Role '-TextFile'
        $r.Success | Should -BeTrue
        $r.Text | Should -BeExactly $text
    }

    It 'überspringt ein UTF-8-BOM' {
        (Read-GhTextFile -Path (New-TextFile 'bom.md' 'Text' $true) -Role '-TextFile').Text | Should -BeExactly 'Text'
    }

    It 'bricht bei <Name> ab' -ForEach @(
        @{ Name = 'leerer Datei'; Bytes = [byte[]]@() }
        @{ Name = 'nur Leerraum'; Bytes = [byte[]][char[]]" `r`n`t " }
        @{ Name = 'nur BOM'; Bytes = [byte[]]@(0xEF, 0xBB, 0xBF) }
        @{ Name = 'zwei BOM'; Bytes = [byte[]]@(0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF) }
        @{ Name = 'nur Nullbytes'; Bytes = [byte[]]@(0, 0, 0) }
        @{ Name = 'nur Zero-Width-Space'; Bytes = [byte[]]@(0xE2, 0x80, 0x8B) }
    ) {
        $r = Read-GhTextFile -Path (New-BytesFile 'blank.md' $Bytes) -Role '-TextFile'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'leer'
        $r.Message | Should -Match 'nichts geschrieben'
    }

    It 'lehnt ANSI (ungültiges UTF-8) ab' {
        $r = Read-GhTextFile -Path (New-BytesFile 'ansi.md' ([byte[]]@(0x4B, 0xFC, 0x68, 0x6C))) -Role '-Lines'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'kein gültiges UTF-8'
        $r.Message | Should -Match '-Lines'
    }

    It 'lehnt <Name> mit Byte-Order-Mark ab, auch wenn der Inhalt darin gültig wäre' -ForEach @(
        @{ Name = 'UTF-16LE'; Bytes = [byte[]]@(0xFF, 0xFE, 0x41, 0x00) }
        @{ Name = 'UTF-16BE'; Bytes = [byte[]]@(0xFE, 0xFF, 0x00, 0x41) }
        @{ Name = 'UTF-32LE'; Bytes = [byte[]]@(0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00) }
        @{ Name = 'UTF-32BE'; Bytes = [byte[]]@(0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41) }
    ) {
        $r = Read-GhTextFile -Path (New-BytesFile 'wide.md' $Bytes) -Role '-TextFile'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match $Name
    }

    It 'wirft bei fehlender Datei (unerwarteter Fehler, kein Abbruch-Ergebnis)' {
        { Read-GhTextFile -Path (Join-Path $TestDrive 'gibt-es-nicht.md') -Role '-TextFile' } | Should -Throw '*nicht gefunden*'
    }

    It 'löst relative Pfade gegen den PowerShell-Ort auf, nicht gegen das .NET-Arbeitsverzeichnis' {
        $null = New-TextFile 'rel.md' 'relativ'
        Push-Location $TestDrive
        try { (Read-GhTextFile -Path 'rel.md' -Role '-TextFile').Text | Should -Be 'relativ' }
        finally { Pop-Location }
    }
}

Describe 'Normalisierung und Vergleich' {
    It 'wandelt CRLF und CR in LF' {
        ConvertTo-GhNormalizedText -Text "a`r`nb`rc" | Should -BeExactly "a`nb`nc"
    }

    It 'gilt CRLF und LF als gleich' {
        Test-GhTextIdentical -Expected "a`r`nb" -Actual "a`nb" | Should -BeTrue
    }

    It 'unterscheidet unsichtbare Zeichen (ordinal)' {
        Test-GhTextIdentical -Expected 'Kopf' -Actual "Kopf$([char]0x200B)" | Should -BeFalse
        Test-GhTextIdentical -Expected 'ab' -Actual "a$([char]0x200D)b" | Should -BeFalse
    }

    It 'behandelt $null wie eine leere Zeichenkette' {
        Test-GhTextIdentical -Expected $null -Actual '' | Should -BeTrue
    }
}

Describe 'Ergebnis und Exitcode' {
    It '<Status> → Exitcode <Code>' -ForEach @(
        @{ Status = 'Ok'; Code = 0 }
        @{ Status = 'Mismatch'; Code = 1 }
        @{ Status = 'Aborted'; Code = 2 }
        @{ Status = 'Failed'; Code = 3 }
        @{ Status = 'Unbekannt'; Code = 3 }
    ) {
        Get-GhExitCode -Status $Status | Should -Be $Code
    }

    It 'Write-GhResult gibt "#Nummer Url" und die Meldung aus' {
        $r = New-GhResult -Status 'Mismatch' -Number 7 -Url 'https://example.test/7' -Message 'ABWEICHUNG'
        $out = @(Write-GhResult -Result $r)
        $out[0] | Should -Be '#7 https://example.test/7'
        $out[1] | Should -Be 'ABWEICHUNG'
        $out | Should -HaveCount 2
    }

    It 'Write-GhResult nennt ohne Nummer nur die Url' {
        $r = New-GhResult -Status 'Ok' -Url 'https://example.test/c' -Message 'identisch'
        @(Write-GhResult -Result $r)[0] | Should -Be 'https://example.test/c'
    }
}

Describe 'ConvertTo-GhJsonPayload' {
    It 'hält Zahlen als Zahlen (issue_id als Zeichenkette liefert HTTP 422)' {
        $json = ConvertTo-GhJsonPayload -Fields ([ordered]@{ issue_id = [long]4924684966 })
        $json | Should -Match '"issue_id":\s*4924684966(?!")'
    }

    It 'schreibt ein einelementiges Array als Array' {
        (ConvertTo-GhJsonPayload -Fields ([ordered]@{ labels = @('a') })) | Should -Match '\[\s*"a"\s*\]'
    }
}

Describe 'ConvertFrom-GhApiOutput' {
    It 'fügt ein Zeilen-Array zusammen und parst es' {
        $r = ConvertFrom-GhApiOutput -Raw @('{"a":', '1}') -Method GET -Endpoint 'x'
        $r.Success | Should -BeTrue
        $r.Data.a | Should -Be 1
    }

    It 'meldet eine leere Antwort als Fehler, außer mit -AllowEmpty' {
        (ConvertFrom-GhApiOutput -Raw $null -Method GET -Endpoint 'x').Success | Should -BeFalse
        (ConvertFrom-GhApiOutput -Raw '  ' -Method DELETE -Endpoint 'x' -AllowEmpty).Success | Should -BeTrue
    }

    It 'meldet ungültiges JSON als Fehler statt zu werfen' {
        $r = ConvertFrom-GhApiOutput -Raw 'kein json' -Method GET -Endpoint 'x'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'kein gültiges JSON'
    }
}

Describe 'New-GhApiFailure' {
    It 'liest HTTP-Status und Meldung aus dem Fehlerkörper' {
        $r = New-GhApiFailure -Raw '{"message":"Not Found","status":"404"}' -Method GET -Endpoint 'repos/o/r/issues/9' -ExitCode 1
        $r.Success | Should -BeFalse
        $r.HttpStatus | Should -Be 404
        $r.Message | Should -Match 'HTTP 404: Not Found'
    }

    It 'kommt ohne lesbaren Körper ohne Status aus' {
        $r = New-GhApiFailure -Raw $null -Method GET -Endpoint 'x' -ExitCode 4
        $r.HttpStatus | Should -BeNullOrEmpty
        $r.Message | Should -Match 'Code 4'
    }
}

Describe 'Invoke-GhApi' {
    It 'ruft bei -Invoker nur diesen auf und gibt dessen Ergebnis zurück' {
        $r = Invoke-GhApi -Method POST -Endpoint 'e' -PayloadJson '{}' -Invoker { param($m, $e, $p) "$m|$e|$p" }
        $r | Should -Be 'POST|e|{}'
    }

    It 'lehnt unbekannte Methoden ab' {
        { Invoke-GhApi -Method PUT -Endpoint 'e' } | Should -Throw
    }

    It 'übergibt die Nutzlast als UTF-8-Datei ohne BOM per --input und löscht sie danach' {
        $script:seen = $null
        Mock Invoke-GhUtf8 {
            $at = [array]::IndexOf($Arguments, '--input')
            $script:seen = @{ Args = $Arguments; Bytes = [System.IO.File]::ReadAllBytes($Arguments[$at + 1]); File = $Arguments[$at + 1] }
            $global:LASTEXITCODE = 0
            '{"ok":true}'
        }
        $r = Invoke-GhApi -Method PATCH -Endpoint 'repos/o/r/issues/1' -PayloadJson '{"body":"Grüße"}'
        $r.Success | Should -BeTrue
        $script:seen.Args[0..3] | Should -Be @('api', 'repos/o/r/issues/1', '--method', 'PATCH')
        $script:seen.Bytes[0] | Should -Not -Be 0xEF
        [System.Text.Encoding]::UTF8.GetString($script:seen.Bytes) | Should -Be '{"body":"Grüße"}'
        Test-Path -LiteralPath $script:seen.File | Should -BeFalse
    }

    It 'liefert bei gh-Exitcode ungleich 0 ein Fehlerobjekt mit HTTP-Status' {
        Mock Invoke-GhUtf8 { $global:LASTEXITCODE = 1; '{"message":"Not Found","status":"404"}' }
        $r = Invoke-GhApi -Method GET -Endpoint 'x'
        $r.Success | Should -BeFalse
        $r.HttpStatus | Should -Be 404
    }

    It 'fängt Ausnahmen beim Aufruf von gh' {
        Mock Invoke-GhUtf8 { throw 'boom' }
        $r = Invoke-GhApi -Method GET -Endpoint 'x'
        $r.Success | Should -BeFalse
        $r.Message | Should -Match 'boom'
    }
}

Describe 'Resolve-GhRepository' {
    It 'nimmt ein angegebenes Repository unverändert' {
        (Resolve-GhRepository -Repository 'o/r' -Invoker { throw 'darf nicht laufen' }).Repository | Should -Be 'o/r'
    }

    It 'fragt sonst gh nach dem Repository des Arbeitsordners' {
        $r = Resolve-GhRepository -Invoker { param($m, $e) $script:asked = $e; [pscustomobject]@{ Success = $true; Data = [pscustomobject]@{ full_name = 'eigner/projekt' }; Message = 'OK' } }
        $script:asked | Should -Be 'repos/{owner}/{repo}'
        $r.Repository | Should -Be 'eigner/projekt'
    }

    It 'meldet, wenn gh das Repository nicht kennt' {
        $r = Resolve-GhRepository -Invoker { [pscustomobject]@{ Success = $false; Data = $null; Message = 'nope' } }
        $r.Repository | Should -BeNullOrEmpty
        $r.Message | Should -Match '-Repository'
    }
}
