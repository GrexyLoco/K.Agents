#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Test-PluginVersion.ps1'
    $script:RepoRoot   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    # Ruft das Skript in einem eigenen pwsh-Prozess auf (Exitcode + Ausgabe).
    function script:Invoke-VersionCheck {
        param([string]$Expected, [string]$Root)
        $argList = @('-NoProfile', '-File', $script:ScriptPath, '-ExpectedVersion', $Expected)
        if ($Root) { $argList += @('-RepoRoot', $Root) }
        $out = & pwsh @argList 2>&1 | ForEach-Object { "$_" }
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($out -join "`n") }
    }

    # Legt die vier Manifeste mit einheitlicher Version an.
    function script:New-VersionFixture {
        param([Parameter(Mandatory)][string]$Root, [string]$Version = '1.2.3')
        $files = @{
            'plugins/kagents/.claude-plugin/plugin.json' = @{ name = 'k'; version = $Version }
            'plugins/kagents/.github/plugin/plugin.json' = @{ name = 'k'; version = $Version }
            '.claude-plugin/marketplace.json'            = @{ plugins = @(@{ name = 'k'; version = $Version }) }
            '.github/plugin/marketplace.json'            = @{
                metadata = @{ version = $Version }
                plugins  = @(@{ name = 'k'; version = $Version })
            }
        }
        foreach ($rel in $files.Keys) {
            $path = Join-Path $Root $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
            $files[$rel] | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
        }
    }
}

Describe 'Test-PluginVersion.ps1' {
    BeforeEach {
        $script:Root = Join-Path $TestDrive "repo-$(New-Guid)"
        New-Item -ItemType Directory -Path $script:Root -Force | Out-Null
        New-VersionFixture -Root $script:Root
    }

    It 'akzeptiert uebereinstimmende Versionen (Exitcode 0)' {
        (Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root).ExitCode | Should -Be 0
    }

    It 'meldet Abweichung in plugin.json mit Datei, Ist und Soll' {
        $p = Join-Path $script:Root 'plugins/kagents/.claude-plugin/plugin.json'
        (Get-Content $p -Raw) -replace '1\.2\.3', '1.2.2' | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '\.claude-plugin/plugin\.json'
        $r.Output | Should -Match '1\.2\.2'
        $r.Output | Should -Match '1\.2\.3'
    }

    It 'meldet Abweichung in metadata.version des GitHub-Marketplace' {
        $p = Join-Path $script:Root '.github/plugin/marketplace.json'
        $j = Get-Content $p -Raw | ConvertFrom-Json
        $j.metadata.version = '0.0.1'
        $j | ConvertTo-Json -Depth 5 | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'metadata\.version'
    }

    It 'meldet Abweichung in plugins[0].version des Claude-Marketplace' {
        $p = Join-Path $script:Root '.claude-plugin/marketplace.json'
        $j = Get-Content $p -Raw | ConvertFrom-Json
        $j.plugins[0].version = '9.9.9'
        $j | ConvertTo-Json -Depth 5 | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '9\.9\.9'
    }

    It 'meldet alle abweichenden Dateien, nicht nur die erste' {
        foreach ($rel in 'plugins/kagents/.claude-plugin/plugin.json', 'plugins/kagents/.github/plugin/plugin.json') {
            $p = Join-Path $script:Root $rel
            (Get-Content $p -Raw) -replace '1\.2\.3', '0.1.0' | Set-Content $p
        }
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '\.claude-plugin/plugin\.json'
        $r.Output | Should -Match '\.github/plugin/plugin\.json'
    }

    It 'schlaegt fehl bei fehlender Datei' {
        Remove-Item (Join-Path $script:Root '.claude-plugin/marketplace.json')
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'marketplace\.json'
    }

    It 'schlaegt fehl bei fehlendem Versionsfeld' {
        $p = Join-Path $script:Root 'plugins/kagents/.github/plugin/plugin.json'
        '{"name":"k"}' | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'fehlt'
    }

    It 'schlaegt fehl bei ungueltigem JSON' {
        $p = Join-Path $script:Root 'plugins/kagents/.github/plugin/plugin.json'
        '{ kaputt' | Set-Content $p
        (Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root).ExitCode | Should -Be 1
    }

    It 'lehnt eine erwartete Version mit v-Praefix ab' {
        $r = Invoke-VersionCheck -Expected 'v1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 2
        $r.Output | Should -Match "Format X\.Y\.Z"
    }

    It 'prueft ohne -RepoRoot das echte Repo auf Konsistenz (Selbsttest)' {
        $real = (Get-Content (Join-Path $script:RepoRoot 'plugins/kagents/.claude-plugin/plugin.json') -Raw | ConvertFrom-Json).version
        (Invoke-VersionCheck -Expected $real).ExitCode | Should -Be 0
    }

    It 'meldet Abweichung in plugins[0].version des GitHub-Marketplace' {
        $p = Join-Path $script:Root '.github/plugin/marketplace.json'
        $j = Get-Content $p -Raw | ConvertFrom-Json
        $j.plugins[0].version = '7.7.7'
        $j | ConvertTo-Json -Depth 5 | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '7\.7\.7'
        $r.Output | Should -Match 'plugins\[0\]\.version'
    }

    It 'schlaegt fehl bei fehlendem oder leerem plugins-Array (<Json>)' -ForEach @(
        @{ Json = '{"plugins":[]}' }
        @{ Json = '{"metadata":{"version":"1.2.3"}}' }
    ) {
        $p = Join-Path $script:Root '.github/plugin/marketplace.json'
        $Json | Set-Content $p
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'marketplace\.json'
    }

    It 'schlaegt fehl bei leerem JSON (<Name>) in <Rel>' -ForEach @(
        foreach ($rel in 'plugins/kagents/.claude-plugin/plugin.json', '.claude-plugin/marketplace.json') {
            @{ Name = 'leere Datei'; Content = ''; Rel = $rel }
            @{ Name = 'Leerraum'; Content = '   '; Rel = $rel }
            @{ Name = 'null'; Content = 'null'; Rel = $rel }
            @{ Name = '[]'; Content = '[]'; Rel = $rel }
        }
    ) {
        Set-Content -LiteralPath (Join-Path $script:Root $Rel) -Value $Content -NoNewline
        $r = Invoke-VersionCheck -Expected '1.2.3' -Root $script:Root
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match ([regex]::Escape($Rel))
    }
}
