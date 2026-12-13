#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'Test-BotCommitMessage.ps1'

    # Exitcode 0 = Bot-Commit (Pruefung ueberspringen), 1 = normal pruefen.
    function script:Test-Skip {
        param([Parameter(Mandatory)][AllowEmptyString()][string]$Message)
        $file = Join-Path $TestDrive "msg-$(New-Guid).txt"
        [System.IO.File]::WriteAllText($file, $Message, [System.Text.UTF8Encoding]::new($false))
        & pwsh -NoProfile -File $script:ScriptPath $file *> $null
        $LASTEXITCODE
    }
}

Describe 'Test-BotCommitMessage.ps1' {
    It 'ueberspringt <Msg>' -ForEach @(
        @{ Msg = 'chore(version): update to 1.22.0-alpha1' }
        @{ Msg = 'chore(version): update to 1.22.0-beta12' }
        @{ Msg = 'chore(version): update to 1.22.0' }
        @{ Msg = "chore(version): update to 1.22.0-alpha1`n" }
        @{ Msg = "chore(version): update to 1.22.0-alpha1`r`n" }
        @{ Msg = 'chore(plugin): Version auf 1.22.0 gesetzt' }
    ) {
        Test-Skip -Message $Msg | Should -Be 0
    }

    It 'prueft weiter: <Msg>' -ForEach @(
        @{ Msg = 'chore(version): update to v1.22.0' }
        @{ Msg = 'chore(version): update to 1.22' }
        @{ Msg = 'chore(version): update to 1.22.0-rc1' }
        @{ Msg = 'chore(version): update to 1.22.0-alpha' }
        @{ Msg = 'chore(version): update to 1.22.0 und mehr' }
        @{ Msg = 'fix(x): chore(version): update to 1.22.0' }
        @{ Msg = 'chore(plugin): Version auf 1.22.0 aktualisiert' }
        @{ Msg = 'chore(plugin): Version auf 1.22.0 gesetzt extra' }
        @{ Msg = 'feat(x): etwas anderes' }
        @{ Msg = '' }
    ) {
        Test-Skip -Message $Msg | Should -Be 1
    }

    It 'prueft weiter, wenn der Bot-Kopf einen weiteren Text im Body hat' {
        Test-Skip -Message "chore(version): update to 1.22.0`n`n- schmuggel" | Should -Be 1
    }

    It 'prueft weiter bei Mehrzeilern mit Bot-Kopf in Zeile 2' {
        Test-Skip -Message "feat(x): a`nchore(version): update to 1.22.0" | Should -Be 1
    }
}
