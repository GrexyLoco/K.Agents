#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
    $script:PrevPluginRoot = $env:CLAUDE_PLUGIN_ROOT
    $script:PrevPluginData = $env:CLAUDE_PLUGIN_DATA
    $env:CLAUDE_PLUGIN_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-test-$(New-Guid)"
    $env:CLAUDE_PLUGIN_DATA = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-data-$(New-Guid)"
    $script:GuardPath = Join-Path $script:KAgentsPlugin 'hooks' 'releaseflow-guardrail.ps1'
    Remove-Item Env:RELEASEFLOW_BYPASS -ErrorAction SilentlyContinue

    function script:New-TempReleaseFlowRepo([string]$BranchName) {
        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-rf-$(New-Guid)"
        New-Item -ItemType Directory -Path $tmpDir | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $tmpDir '.github') | Out-Null
        Set-Content -Path (Join-Path $tmpDir '.github' 'releaseflow.json') -Value '{}' -Encoding utf8
        git -C $tmpDir init --quiet 2>$null | Out-Null
        git -C $tmpDir config user.email 'test@test.com' 2>$null | Out-Null
        git -C $tmpDir config user.name 'Test' 2>$null | Out-Null
        Set-Content -Path (Join-Path $tmpDir 'README.md') -Value '# test' -Encoding utf8
        git -C $tmpDir add . 2>$null | Out-Null
        git -C $tmpDir commit -m 'init' --quiet 2>$null | Out-Null
        if ($BranchName -ne 'master') {
            git -C $tmpDir checkout -b $BranchName --quiet 2>$null | Out-Null
        }
        return $tmpDir
    }

    $script:FeatureRepo  = New-TempReleaseFlowRepo 'feature/test-feature'
    $script:ReleaseRepo  = New-TempReleaseFlowRepo 'release/v1.0.0'
    $script:NonRFRepo    = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-norf-$(New-Guid)"
    New-Item -ItemType Directory -Path $script:NonRFRepo | Out-Null

    function script:Invoke-Guard([string]$Command, [string]$Cwd, [string]$ToolName = 'Bash') {
        @{
            tool_name  = $ToolName
            session_id = 'test'
            cwd        = $Cwd
            tool_input = @{ command = $Command }
        } | ConvertTo-Json -Compress -Depth 10 |
            pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null
    }
}

AfterAll {
    Remove-Item $env:CLAUDE_PLUGIN_ROOT, $env:CLAUDE_PLUGIN_DATA -Recurse -Force -ErrorAction SilentlyContinue
    $env:CLAUDE_PLUGIN_ROOT = $script:PrevPluginRoot
    $env:CLAUDE_PLUGIN_DATA = $script:PrevPluginData
    Remove-Item $script:FeatureRepo  -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $script:ReleaseRepo  -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $script:NonRFRepo    -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'releaseflow-guardrail' {
    Context 'Direkter master-Merge blockiert' {
        It 'blockiert gh pr create --base master von Feature-Branch' {
            $output = Invoke-Guard 'gh pr create --base master --title "Test"' $script:FeatureRepo
            $result = $output | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'ReleaseFlow-Guardrail'
        }
    }
    Context 'Release-Branch auf master erlaubt' {
        It 'laesst gh pr create --base master von release/v* durch' {
            Invoke-Guard 'gh pr create --base master --title "Stable"' $script:ReleaseRepo |
                Should -BeNullOrEmpty
        }
    }
    Context 'Feature-Branch auf dev/* erlaubt' {
        It 'laesst gh pr create --base dev/v1.0.0 durch' {
            Invoke-Guard 'gh pr create --base dev/v1.0.0 --title "Feature"' $script:FeatureRepo |
                Should -BeNullOrEmpty
        }
    }
    Context 'Kein ReleaseFlow-Repo — keine Pruefung' {
        It 'laesst gh pr create --base master in Nicht-RF-Repo durch' {
            Invoke-Guard 'gh pr create --base master --title "Test"' $script:NonRFRepo |
                Should -BeNullOrEmpty
        }
    }
    Context 'Nicht-Bash Tools werden ignoriert' {
        It 'laesst gh pr create bei Write-Tool durch' {
            @{
                tool_name  = 'Write'
                session_id = 'test'
                cwd        = $script:FeatureRepo
                tool_input = @{ command = 'gh pr create --base master' }
            } | ConvertTo-Json -Compress -Depth 10 |
                pwsh -NoProfile -NonInteractive -File $script:GuardPath 2>$null |
                Should -BeNullOrEmpty
        }
    }
    Context 'PowerShell-Werkzeug verhaelt sich wie Bash (#279)' {
        It 'blockiert gh pr create --base master von Feature-Branch' {
            $result = Invoke-Guard 'gh pr create --base master --title "Test"' $script:FeatureRepo 'PowerShell' | ConvertFrom-Json
            $result.decision | Should -Be 'block'
            $result.reason   | Should -Match 'ReleaseFlow-Guardrail'
        }
        It 'blockiert gh pr create ohne --base von Feature-Branch (wie Bash)' {
            $bash = Invoke-Guard 'gh pr create --title "Test"' $script:FeatureRepo 'Bash' | ConvertFrom-Json
            $ps   = Invoke-Guard 'gh pr create --title "Test"' $script:FeatureRepo 'PowerShell' | ConvertFrom-Json
            $bash.decision | Should -Be 'block'
            $ps.decision   | Should -Be 'block'
            $ps.reason     | Should -Be $bash.reason
        }
        It 'laesst gh pr create --base master von release/v* durch' {
            Invoke-Guard 'gh pr create --base master --title "Stable"' $script:ReleaseRepo 'PowerShell' |
                Should -BeNullOrEmpty
        }
        It 'laesst gh pr create --base dev/v1.0.0 durch' {
            Invoke-Guard 'gh pr create --base dev/v1.0.0 --title "Feature"' $script:FeatureRepo 'PowerShell' |
                Should -BeNullOrEmpty
        }
        It 'laesst gh pr create in Nicht-RF-Repo durch' {
            Invoke-Guard 'gh pr create --title "Test"' $script:NonRFRepo 'PowerShell' | Should -BeNullOrEmpty
        }
        It 'laesst git status durch' {
            Invoke-Guard 'git status' $script:FeatureRepo 'PowerShell' | Should -BeNullOrEmpty
        }
        It 'notiert den Block mit Werkzeugname PowerShell' {
            Invoke-Guard 'gh pr create --base master' $script:FeatureRepo 'PowerShell' | Out-Null
            $log = (Get-ChildItem (Join-Path $env:CLAUDE_PLUGIN_DATA 'logs') -Filter '*.jsonl' | Get-Content -Raw) -join ''
            $log | Should -Match '"event":"releaseflow_guardrail_block","tool_name":"PowerShell"'
        }
    }
    Context 'Normale Bash-Kommandos nicht betroffen' {
        It 'laesst git status durch' {
            Invoke-Guard 'git status' $script:FeatureRepo | Should -BeNullOrEmpty
        }
    }
    Context 'Check 0: git push ohne Remote — fail-open' {
        It 'laesst git push auf feature/* ohne origin-Remote durch (kein repoSlug ermittelbar)' {
            # Kein Remote konfiguriert → gh api wird nicht aufgerufen → fail-open → kein Block
            Invoke-Guard 'git push -u origin feature/test' $script:FeatureRepo |
                Should -BeNullOrEmpty
        }
        It 'laesst git push auf master durch (kein feature/fix Branch)' {
            $masterRepo = New-TempReleaseFlowRepo 'master'
            try {
                Invoke-Guard 'git push origin master' $masterRepo | Should -BeNullOrEmpty
            } finally {
                Remove-Item $masterRepo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'laesst git push in Nicht-RF-Repo durch' {
            Invoke-Guard 'git push origin feature/test' $script:NonRFRepo |
                Should -BeNullOrEmpty
        }
        It 'laesst git push auf feature/* mit RELEASEFLOW_BYPASS=1 durch' {
            $env:RELEASEFLOW_BYPASS = '1'
            try {
                Invoke-Guard 'git push origin feature/test' $script:FeatureRepo |
                    Should -BeNullOrEmpty
            } finally {
                Remove-Item Env:RELEASEFLOW_BYPASS -ErrorAction SilentlyContinue
            }
        }
    }
    Context 'Break-Glass' {
        It 'laesst blockiertes Kommando durch wenn RELEASEFLOW_BYPASS=1' {
            $env:RELEASEFLOW_BYPASS = '1'
            try {
                Invoke-Guard 'gh pr create --base master --title "Test"' $script:FeatureRepo |
                    Should -BeNullOrEmpty
            } finally {
                Remove-Item Env:RELEASEFLOW_BYPASS -ErrorAction SilentlyContinue
            }
        }
    }
}
