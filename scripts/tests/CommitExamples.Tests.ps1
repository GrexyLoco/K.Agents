#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# Commit-Beispiele in Skills und Agents muessen den eigenen Hook bestehen (#318).
# Ein Beispiel ist ein Code-Block direkt nach der Markierung
#   <!-- commit-msg-example -->
# Jeder Code-Block, der wie eine echte Commit-Nachricht beginnt, braucht die
# Markierung; Kopfzeilen in Inline-Code (`feat(x): ...`) muessen die
# Kopfzeilen-Regeln des Hooks erfuellen. Der Parser liegt in
# CommitExampleParser.ps1, damit Discovery- und Laufphase denselben nutzen.

BeforeDiscovery {
    . (Join-Path $PSScriptRoot 'CommitExampleParser.ps1')
    $plugin = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'plugins' 'kagents'
    $scan = Get-PluginCommitExample -PluginRoot $plugin
    $script:Examples = @($scan | ForEach-Object { $f = $_.File; $_.Examples | ForEach-Object { @{ File = $f; Line = $_.Line; Text = $_.Text } } })
    $script:Inline   = @($scan | ForEach-Object { $f = $_.File; $_.Inline | ForEach-Object { @{ File = $f; Line = $_.Line; Header = $_.Header } } })
    # Referenzantworten der commit-messenger-Evals: der Agent schreibt
    # vollstaendige Nachrichten, also muessen auch sie den Hook bestehen.
    $evalDir = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'evals' 'kagents' 'commit-messenger'
    $script:Baselines = @(Get-ChildItem -LiteralPath $evalDir -File -Filter '*-claude-baseline.md' | Sort-Object Name |
        ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'CommitExampleParser.ps1')
    $script:Root   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Plugin = Join-Path $script:Root 'plugins' 'kagents'
    $script:Hook   = Join-Path $script:Plugin 'hooks' 'commit-msg.ps1'
    $script:Marker = '<!-- commit-msg-example -->'

    # Fuehrt den Hook in einem eigenen Prozess aus (er beendet sich mit exit).
    # Der Notausgang KAGENTS_COMMIT_BYPASS darf das Ergebnis nicht verfaelschen.
    function script:Invoke-CommitHook {
        param([Parameter(Mandatory)][string]$Message)
        $file = Join-Path $TestDrive "msg-$(New-Guid).txt"
        Set-Content -LiteralPath $file -Value $Message -NoNewline -Encoding utf8NoBOM
        $saved = $env:KAGENTS_COMMIT_BYPASS
        try {
            $env:KAGENTS_COMMIT_BYPASS = $null
            $out = & pwsh -NoProfile -File $script:Hook $file 2>&1 | ForEach-Object { "$_" }
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($out -join "`n") }
        } finally {
            $env:KAGENTS_COMMIT_BYPASS = $saved
        }
    }
}

Describe 'Parser fuer Commit-Beispiele' {

    BeforeAll {
        # Fixture-Text: '|' steht fuer einen Zeilenumbruch (Backticks bleiben in
        # einfachen Anfuehrungszeichen woertlich).
        function script:ConvertFrom-Fixture {
            param([Parameter(Mandatory)][string]$Text)
            $Text -replace '\|', "`n"
        }
    }

    It 'zaehlt jede Markierung, auch ohne folgenden Block' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture '<!-- commit-msg-example -->|Text|')
        $r.Markers | Should -Be 1
        @($r.Examples).Count | Should -Be 0
    }

    It 'nimmt den Block nach Markierung und Leerzeile' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture '<!-- commit-msg-example -->||```|fix(a): b||- c|```|')
        @($r.Examples).Count | Should -Be 1
        $r.Examples[0].Text | Should -Be "fix(a): b`n`n- c"
    }

    It 'schliesst einen Vier-Backtick-Block nicht mit drei Backticks' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture '````markdown|```bash|feat(x): Gross|```|Text `fix(a): B`|````|')
        @($r.Unmarked).Count | Should -Be 0
        @($r.Inline).Count | Should -Be 0
    }

    It 'meldet einen unmarkierten Commit-Block' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture '```|feat(x): y||- z|```|')
        @($r.Unmarked).Count | Should -Be 1
    }

    It 'akzeptiert Tilde-Zaeune und schliesst nur mit gleichem Zeichen' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture '~~~|```|Text `fix(a): B`|~~~|Text `fix(c): d`|')
        @($r.Inline).Count | Should -Be 1
        $r.Inline[0].Header | Should -Be 'fix(c): d'
    }

    It 'erfasst Breaking-Change-Kopfzeilen mit ! (#325)' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture 'Text `feat(api)!: x` und `fix!: y`|```|feat(api)!: z||- w|```|')
        @($r.Inline).Count | Should -Be 2
        $r.Inline[0].Header | Should -Be 'feat(api)!: x'
        $r.Inline[1].Header | Should -Be 'fix!: y'
        @($r.Unmarked).Count | Should -Be 1
    }

    It 'findet Inline-Kopfzeilen nur ausserhalb von Bloecken' {
        $r = Get-CommitExampleScan -Text (ConvertFrom-Fixture 'Text `fix(a): b`|')
        @($r.Inline).Count | Should -Be 1
        $r.Inline[0].Header | Should -Be 'fix(a): b'
    }
}

Describe 'Commit-Beispiele bestehen hooks/commit-msg.ps1 (#318)' {

    BeforeAll {
        $script:Scan = @(Get-PluginCommitExample -PluginRoot $script:Plugin)
    }

    It 'erkennt eine ungueltige Nachricht (Selbsttest der Hook-Anbindung)' {
        (Invoke-CommitHook -Message "feat(api): Grossbuchstabe`n`n- punkt`n").ExitCode | Should -Be 1
        (Invoke-CommitHook -Message "feat(api): klein`n`n- punkt`n`nRef #1`n").ExitCode | Should -Be 0
    }

    It '<File> enthaelt mindestens ein markiertes Beispiel' -ForEach @(
        @{ File = 'skills/conventional-commits/SKILL.md' }
        @{ File = 'skills/git-forensics/SKILL.md' }
        @{ File = 'agents/commit-messenger.agent.md' }
        @{ File = 'skills/release-notes-patterns/references/changelog.md' }
    ) {
        $entry = $script:Scan | Where-Object File -eq $File
        $entry | Should -Not -BeNullOrEmpty
        @($entry.Examples).Count | Should -BeGreaterOrEqual 1
    }

    It 'jede Markierung hat genau einen Beispielblock (keine Datei verliert Beispiele still)' {
        $bad = foreach ($e in $script:Scan) {
            if ($e.Markers -ne @($e.Examples).Count) { "$($e.File): $($e.Markers) Markierungen, $(@($e.Examples).Count) Bloecke" }
        }
        @($bad) | Should -BeNullOrEmpty
    }

    It 'findet insgesamt mindestens 5 Beispiele' {
        ($script:Scan | ForEach-Object { @($_.Examples).Count } | Measure-Object -Sum).Sum | Should -BeGreaterOrEqual 5
    }

    It 'kein Code-Block, der wie eine Commit-Nachricht beginnt, ist unmarkiert' {
        $bad = foreach ($e in $script:Scan) { foreach ($u in $e.Unmarked) { "$($e.File):$($u.Line) $($u.First)" } }
        @($bad) | Should -BeNullOrEmpty
    }

    It '<File>:<Line> besteht den Hook' -ForEach $script:Examples {
        $r = Invoke-CommitHook -Message ($Text + "`n")
        $r.Output | Should -Not -Match 'COMMIT ABGELEHNT'
        $r.ExitCode | Should -Be 0
    }

    It '<File>:<Line> Kopfzeile <Header> erfuellt die Hook-Regeln' -ForEach $script:Inline {
        $r = Invoke-CommitHook -Message "$Header`n`n- beispiel`n"
        $r.Output | Should -Not -Match 'COMMIT ABGELEHNT'
        $r.ExitCode | Should -Be 0
    }
}

Describe 'Referenzantworten der commit-messenger-Evals (#318)' {

    It 'findet mindestens 5 Referenzantworten' {
        $dir = Join-Path $script:Root 'evals' 'kagents' 'commit-messenger'
        @(Get-ChildItem -LiteralPath $dir -File -Filter '*-claude-baseline.md').Count | Should -BeGreaterOrEqual 5
    }

    It '<Name> enthaelt genau eine Nachricht, die den Hook besteht' -ForEach $script:Baselines {
        $raw = (Get-Content -LiteralPath $Path -Raw -Encoding utf8) -replace "`r`n", "`n"
        $blocks = [regex]::Matches($raw, '(?ms)^```text\n(.*?)\n```$')
        $blocks.Count | Should -Be 1
        $r = Invoke-CommitHook -Message ($blocks[0].Groups[1].Value + "`n")
        $r.Output | Should -Not -Match 'COMMIT ABGELEHNT'
        $r.ExitCode | Should -Be 0
    }
}
