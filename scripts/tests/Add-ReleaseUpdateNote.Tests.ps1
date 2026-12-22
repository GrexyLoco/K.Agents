#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# #381: Update-Hinweis wird an jeden Stable-Release-Text angehaengt (idempotent ueber die Marke).
# gh ist durch eine Funktion ersetzt; die Funktion Add-ReleaseUpdateNote wird per AST geladen,
# ohne den Skriptteil auszufuehren.

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Add-ReleaseUpdateNote.ps1'
    $script:NotePath = Join-Path $PSScriptRoot '..' 'release-update-note.md'
    $script:WorkflowPath = Join-Path $PSScriptRoot '..' '..' '.github' 'workflows' 'consumer-hooks.yml'
    $script:Marker = '<!-- kagents-update-hint -->'

    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$null, [ref]$null)
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Add-ReleaseUpdateNote' }, $true)
    . ([scriptblock]::Create($fn.Extent.Text))

    # Auf LF normalisiert, wie das Skript es tut (Checkout mit autocrlf liefert CRLF)
    $script:Note = ((Get-Content -LiteralPath $script:NotePath -Raw -Encoding utf8) -replace "`r`n", "`n").TrimEnd() + "`n"
    $script:Pwsh = (Get-Process -Id $PID).Path
}

Describe 'Add-ReleaseUpdateNote (Funktion)' {
    It 'haengt den Hinweis an vorhandenen Text an, Marke einmal, Ursprung als Praefix' {
        $body = "## Aenderungen`n`n- eins`n- zwei`n`n"
        $result = Add-ReleaseUpdateNote -Body $body -Note $script:Note
        $result.StartsWith("## Aenderungen`n`n- eins`n- zwei") | Should -BeTrue
        ([regex]::Matches($result, [regex]::Escape($script:Marker))).Count | Should -Be 1
        $result | Should -BeLike "*- zwei`n`n---`n`n$($script:Marker)*"
        $result.EndsWith("`n") | Should -BeTrue
    }

    It 'laesst Text mit Marke unveraendert, auch beim zweiten Lauf' {
        $once = Add-ReleaseUpdateNote -Body "text`n" -Note $script:Note
        $twice = Add-ReleaseUpdateNote -Body $once -Note $script:Note
        $twice | Should -BeExactly $once
        ([regex]::Matches($twice, [regex]::Escape($script:Marker))).Count | Should -Be 1
    }

    It 'gibt bei leerem oder Leerzeichen-Text nur den Hinweis zurueck' {
        Add-ReleaseUpdateNote -Body '' -Note $script:Note | Should -BeExactly $script:Note
        Add-ReleaseUpdateNote -Body "  `n " -Note $script:Note | Should -BeExactly $script:Note
    }

    It 'schreibt CRLF im Body nicht um' {
        $result = Add-ReleaseUpdateNote -Body "a`r`nb`r`n" -Note $script:Note
        $result.StartsWith("a`r`nb`n`n---") | Should -BeTrue
    }
}

Describe 'Add-ReleaseUpdateNote.ps1 (Skriptteil mit gemocktem gh)' {
    BeforeEach {
        # Zustand der Attrappe: ueber die dynamische Bereichskette sichtbar (kein script:/global:)
        $ghState = @{ Calls = [System.Collections.Generic.List[string]]::new(); EditedText = $null; GhBody = ''; GhRaw = $null; GhFailOn = '' }
        function gh {
            $a = $args -join ' '
            $ghState.Calls.Add($a)
            $global:LASTEXITCODE = 0
            if ($ghState.GhFailOn -and $a -like "*$($ghState.GhFailOn)*") { $global:LASTEXITCODE = 1; return }
            if ($a -like 'release view*') { if ($ghState.GhRaw) { return $ghState.GhRaw }; return @((@{ body = $ghState.GhBody } | ConvertTo-Json) -split "`r?`n") }
            if ($a -like 'release edit*') {
                $file = $args[($args.IndexOf('--notes-file') + 1)]
                $ghState.EditedText = [IO.File]::ReadAllText($file)
            }
        }
    }
    AfterEach { Remove-Item function:gh -ErrorAction SilentlyContinue }

    It 'ruft gh release edit, wenn sich der Text aendert' {
        $ghState.GhBody = "## Aenderungen`n- eins"
        & $script:ScriptPath -Tag 'v1.2.3' -Repository 'o/r' -NotePath $script:NotePath
        @($ghState.Calls | Where-Object { $_ -like 'release edit v1.2.3 --repo o/r --notes-file *' }).Count | Should -Be 1
        $ghState.EditedText | Should -BeLike "*$($script:Marker)*"
        $ghState.EditedText.StartsWith("## Aenderungen`n- eins") | Should -BeTrue
    }

    It 'behaelt CRLF im Body Byte fuer Byte (Skriptpfad)' {
        $ghState.GhBody = "## A`r`n- eins`r`n"
        & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $script:NotePath
        $ghState.EditedText.StartsWith("## A`r`n- eins`n`n---`n`n") | Should -BeTrue
    }

    It 'schreibt bei leerem oder fehlendem Body nur den Hinweis' -ForEach @(
        @{ Json = '{ "body": "" }' }
        @{ Json = '{ "body": null }' }
    ) {
        $ghState.GhRaw = $Json -split "`n"
        & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $script:NotePath
        @($ghState.Calls | Where-Object { $_ -like 'release edit*' }).Count | Should -Be 1
        $ghState.EditedText | Should -BeExactly $script:Note
    }

    It 'liefert mit CRLF- und LF-Hinweisdatei denselben Release-Text' {
        $ghState.GhBody = "## A`n- eins"
        $lf = Join-Path ([IO.Path]::GetTempPath()) "note-lf-$([guid]::NewGuid().ToString('N')).md"
        $crlf = Join-Path ([IO.Path]::GetTempPath()) "note-crlf-$([guid]::NewGuid().ToString('N')).md"
        try {
            $enc = [Text.UTF8Encoding]::new($false)
            [IO.File]::WriteAllText($lf, $script:Note, $enc)
            [IO.File]::WriteAllText($crlf, ($script:Note -replace "`n", "`r`n"), $enc)
            & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $lf
            $fromLf = $ghState.EditedText
            & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $crlf
            $ghState.EditedText | Should -BeExactly $fromLf
            $fromLf | Should -Not -Match "`r"
        }
        finally { Remove-Item -LiteralPath $lf, $crlf -Force -ErrorAction SilentlyContinue }
    }

    It 'ruft nie gh release edit, wenn der Hinweis schon da ist' {
        $ghState.GhBody = "text`n`n---`n`n$($script:Marker)`nrest"
        & $script:ScriptPath -Tag 'v1.2.3' -Repository 'o/r' -NotePath $script:NotePath
        @($ghState.Calls | Where-Object { $_ -like 'release edit*' }).Count | Should -Be 0
    }

    It 'bricht ab, wenn gh release view fehlschlaegt' {
        $ghState.GhFailOn = 'release view'
        { & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $script:NotePath } | Should -Throw '*fehlgeschlagen*'
        @($ghState.Calls | Where-Object { $_ -like 'release edit*' }).Count | Should -Be 0
    }

    It 'bricht ab, wenn gh release edit fehlschlaegt' {
        $ghState.GhBody = 'text'
        $ghState.GhFailOn = 'release edit'
        { & $script:ScriptPath -Tag 'v1' -Repository 'o/r' -NotePath $script:NotePath } | Should -Throw '*fehlgeschlagen*'
    }
}

Describe 'release-update-note.md' {
    It 'beginnt mit der Marke, ist UTF-8 ohne BOM und enthaelt beide Befehle' {
        $bytes = [IO.File]::ReadAllBytes($script:NotePath)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should -BeFalse
        $script:Note | Should -BeLike "$($script:Marker)*"
        $script:Note | Should -BeLike '*/plugin marketplace update kagents*'
        $script:Note | Should -BeLike '*/plugin update kagents@kagents*'
    }
}

Describe 'consumer-hooks.yml' {
    It 'update-plugin-metadata ruft Add-ReleaseUpdateNote.ps1 mit dem Tag aus dem Payload' {
        $yaml = Get-Content -LiteralPath $script:WorkflowPath -Raw
        $job = ($yaml -split '(?m)^  update-plugin-metadata:')[1]
        $job | Should -Not -BeNullOrEmpty
        $job | Should -Match 'TAG: \$\{\{ github\.event\.client_payload\.tag \}\}'
        $job | Should -Match '\./scripts/Add-ReleaseUpdateNote\.ps1 -Tag \$env:TAG -Repository'
        $job.IndexOf('Add-ReleaseUpdateNote.ps1') | Should -BeGreaterThan $job.IndexOf('Commit + Push [skip ci]')
        $job.IndexOf('Add-ReleaseUpdateNote.ps1') | Should -BeLessThan $job.IndexOf('name: Summary')
    }
}
