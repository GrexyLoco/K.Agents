#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

<#
.SYNOPSIS
    Pester-Tests fuer Get-ReleaseTrain.ps1 — prueft die Get-PhaseFromTag Hilfsfunktion
    sowie Invoke-GetReleaseTrain mit gemockten gh-Aufrufen.
.DESCRIPTION
    Get-ReleaseTrain.ps1 wird dot-sourced, sodass interne Funktionen im Test-Scope
    verfuegbar werden. Durch die InvocationName-Pruefung in Get-ReleaseTrain.ps1
    werden dabei keine gh-Aufrufe ausgefuehrt.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..' '..' 'PluginPath.ps1')
    # Dot-source: laedt Funktionen ohne gh-Aufrufe auszuloesen
    . (Join-Path $script:KAgentsPlugin 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1')

    function script:Initialize-GhFake {
        # Szenariogesteuerte gh-Attrappe: $script:Fake mit Milestones, Drafts, Branches, Tags, Schreibrecht, Fehlerart
        $script:Fake = $null
        $script:GhCalls = [System.Collections.Generic.List[string]]::new()
        Mock gh {
            $joined = $args -join ' '
            $GhCalls.Add($joined)
            # Ohne "$script:": beim Aufruf des Skripts mit "&" zeigte das auf dessen Scope
            $f = $Fake
            if ($joined -match '^release list') {
                if ($f.Fail -eq 'releaselist') { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $script:LASTEXITCODE = 0
                return '[{"tagName":"v1.8.0","isDraft":false,"isPrerelease":false}]'
            }
            if ($joined -match '^pr list') { $script:LASTEXITCODE = 0; return '[]' }
            if ($joined -match '^issue list .*--milestone (\S+)') {
                $script:LASTEXITCODE = 0
                return (ConvertTo-Json -InputObject @($f.Issues[$Matches[1]] | Where-Object { $_ } |
                            ForEach-Object { @{ number = $_; title = "Vorgang $_"; url = "https://example.test/$_"; labels = @() } }) -Depth 4 -Compress)
            }
            if ($joined -match 'api .*/milestones') {
                if ($f.Fail -eq 'milestones') { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $script:LASTEXITCODE = 0
                return (ConvertTo-Json -InputObject @($f.Milestones) -Compress)
            }
            if ($joined -match 'api .*/releases') {
                if ($f.Fail -eq 'releases') { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $script:LASTEXITCODE = 0
                return (ConvertTo-Json -InputObject @($f.Drafts | ForEach-Object { @{ tag_name = $_; draft = $true } }) -Compress)
            }
            if ($joined -match 'api .*/branches/(.+)$') {
                $name = $Matches[1]
                if ($f.BranchError -eq $name) { $script:LASTEXITCODE = 1; return 'gh: Bad Gateway (HTTP 502)' }
                if ($f.Branches -contains $name) { $script:LASTEXITCODE = 0; return '{"name":"x"}' }
                $script:LASTEXITCODE = 1
                return 'gh: Not Found (HTTP 404)'
            }
            if ($joined -match 'api .*/git/matching-refs/tags/(.+)-$') {
                $version = $Matches[1]
                if ($f.TagError -eq $version) { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $suffix = if ($f.Tags.ContainsKey($version)) { $f.Tags[$version] } else { 'alpha1' }
                $script:LASTEXITCODE = 0
                return "[{""ref"":""refs/tags/${version}-${suffix}""}]"
            }
            if ($joined -match 'jq .permissions\.push') {
                if ($f.Fail -eq 'permission') { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $script:LASTEXITCODE = 0
                return "$($f.Push)".ToLowerInvariant()
            }
            $script:LASTEXITCODE = 1
            return 'unerwartet'
        }
    }

    function script:New-Fake {
        param($Milestones, $Drafts, $Branches, [bool]$Push = $true, $Fail = '', $BranchError = '',
            [hashtable]$Tags = @{}, $TagError = '', [hashtable]$Issues = @{})

        $script:GhCalls.Clear()
        $script:Fake = @{
            Milestones  = @($Milestones | ForEach-Object { @{ title = $_; html_url = "https://example.test/$_" } })
            Drafts      = @($Drafts)
            Branches    = @($Branches)
            Push        = $Push
            Fail        = $Fail
            BranchError = $BranchError
            Tags        = $Tags
            TagError    = $TagError
            Issues      = $Issues
        }
    }

    function script:New-TwoTrainFake {
        # Zwei versetzte Trains: v1.9.0 eingefroren, v1.10.0 in Alpha
        param([bool]$Push = $true, $Fail = '', $BranchError = '', $TagError = '', [hashtable]$Issues = @{})

        $drafts = if ($Push) { @('v1.9.0', 'v1.10.0') } else { @() }
        New-Fake @('v1.9.0', 'v1.10.0') $drafts @('dev/v1.9.0', 'release/v1.9.0', 'dev/v1.10.0', 'release/v1.10.0') `
            -Push $Push -Fail $Fail -BranchError $BranchError -TagError $TagError -Issues $Issues `
            -Tags @{ 'v1.9.0' = 'freeze'; 'v1.10.0' = 'alpha1' }
    }
}

Describe 'Get-PhaseFromTag' {

    It 'v1.15.0-alpha1 → Alpha' {
        Get-PhaseFromTag 'v1.15.0-alpha1' | Should -Be 'Alpha'
    }

    It 'v1.15.0-alpha12 → Alpha' {
        Get-PhaseFromTag 'v1.15.0-alpha12' | Should -Be 'Alpha'
    }

    It 'v1.15.0-freeze → Freeze' {
        Get-PhaseFromTag 'v1.15.0-freeze' | Should -Be 'Freeze'
    }

    It 'v1.15.0-beta.1 → Beta' {
        Get-PhaseFromTag 'v1.15.0-beta.1' | Should -Be 'Beta'
    }

    It 'v1.15.0-beta1 → Beta' {
        Get-PhaseFromTag 'v1.15.0-beta1' | Should -Be 'Beta'
    }

    It 'v1.15.0 → Stable' {
        Get-PhaseFromTag 'v1.15.0' | Should -Be 'Stable'
    }

    It 'v2.0.0 → Stable' {
        Get-PhaseFromTag 'v2.0.0' | Should -Be 'Stable'
    }

    It 'empty → None' {
        Get-PhaseFromTag '' | Should -Be 'None'
    }

    It 'null → None' {
        Get-PhaseFromTag $null | Should -Be 'None'
    }
}

Describe 'Invoke-GetReleaseTrain' {

    Context 'Frisch geplanter Train: Milestone + dev/- + release/-Branch vorhanden, KEIN Pre-Release-Tag' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '

                # release list: nur der letzte Stable-Release, KEIN Pre-Release fuer v1.19.0
                if ($joined -match 'release list') {
                    $script:LASTEXITCODE = 0
                    return '[{"tagName":"v1.18.1","isDraft":false,"isPrerelease":false}]'
                }

                # Draft-Release (Intent) des Trains: Pflicht fuer einen aktiven Train (#285)
                if ($joined -match 'api .*/releases') {
                    $script:LASTEXITCODE = 0
                    return '[{"tag_name":"v1.19.0","draft":true,"prerelease":false}]'
                }

                # offene Milestones: v1.19.0 ist offen
                if ($joined -match 'milestones.*state=open') {
                    $script:LASTEXITCODE = 0
                    return '[{"title":"v1.19.0","html_url":"https://github.com/Owner/Repo/milestone/17","number":17}]'
                }

                # dev/v1.19.0 Branch existiert
                if ($joined -match 'branches/dev/v1\.19\.0') {
                    $script:LASTEXITCODE = 0
                    return '{"name":"dev/v1.19.0"}'
                }

                # release/v1.19.0 Branch existiert
                if ($joined -match 'branches/release/v1\.19\.0') {
                    $script:LASTEXITCODE = 0
                    return '{"name":"release/v1.19.0"}'
                }

                # milestones (ohne ?state=open) fuer Milestone-Objekt-Aufbau
                if ($joined -match 'milestones' -and $joined -notmatch 'state=open') {
                    $script:LASTEXITCODE = 0
                    return '[{"title":"v1.19.0","html_url":"https://github.com/Owner/Repo/milestone/17","number":17}]'
                }

                # issue list: keine blockierenden Issues
                if ($joined -match 'issue list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # pr list: keine offenen PRs
                if ($joined -match 'pr list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # Fallback
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'Phase ist Alpha' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Phase | Should -Be 'Alpha'
        }

        It 'Version ist 1.19.0' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Version | Should -Be '1.19.0'
        }

        It 'PushAllowed ist YES' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.PushAllowed | Should -Be 'YES'
        }

        It 'AllowedTarget ist dev/v1.19.0' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.AllowedTarget | Should -Be 'dev/v1.19.0'
        }

        It 'Milestone ist befuellt' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Milestone | Should -Not -BeNullOrEmpty
            $result.Milestone.Title | Should -Be 'v1.19.0'
        }
    }

    Context 'Aktiver Train mit MEHREREN Pre-Release-Tags: fortgeschrittenste Phase gewinnt (#253)' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '

                # Der Freeze ist nur ein Tag und steht nicht in der Release-Liste
                if ($joined -match 'release list') {
                    $script:LASTEXITCODE = 0
                    return '[{"tagName":"v1.19.0-beta1","isDraft":false,"isPrerelease":true}]'
                }

                # Tags des Trains, nach Namen sortiert: der erste ergaebe Alpha, der letzte Freeze; richtig ist Beta
                if ($joined -match 'matching-refs/tags/v1\.19\.0-') {
                    $script:LASTEXITCODE = 0
                    return '[{"ref":"refs/tags/v1.19.0-alpha1"},{"ref":"refs/tags/v1.19.0-beta1"},{"ref":"refs/tags/v1.19.0-freeze"}]'
                }

                # Draft-Release (Intent) des Trains: Pflicht fuer einen aktiven Train (#285)
                if ($joined -match 'api .*/releases') {
                    $script:LASTEXITCODE = 0
                    return '[{"tag_name":"v1.19.0","draft":true,"prerelease":false}]'
                }

                # offene Milestones: v1.19.0 ist offen
                if ($joined -match 'milestones.*state=open') {
                    $script:LASTEXITCODE = 0
                    return '[{"title":"v1.19.0","html_url":"https://github.com/Owner/Repo/milestone/17","number":17}]'
                }

                # dev/v1.19.0 Branch existiert
                if ($joined -match 'branches/dev/v1\.19\.0') {
                    $script:LASTEXITCODE = 0
                    return '{"name":"dev/v1.19.0"}'
                }

                # release/v1.19.0 Branch existiert
                if ($joined -match 'branches/release/v1\.19\.0') {
                    $script:LASTEXITCODE = 0
                    return '{"name":"release/v1.19.0"}'
                }

                # milestones (ohne ?state=open) fuer Milestone-Objekt-Aufbau
                if ($joined -match 'milestones' -and $joined -notmatch 'state=open') {
                    $script:LASTEXITCODE = 0
                    return '[{"title":"v1.19.0","html_url":"https://github.com/Owner/Repo/milestone/17","number":17}]'
                }

                # issue list: keine blockierenden Issues
                if ($joined -match 'issue list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # pr list: keine offenen PRs
                if ($joined -match 'pr list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # Fallback
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'Phase ist Beta (fortgeschrittenste Phase, nicht der letzte Tag)' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Phase | Should -Be 'Beta'
        }

        It 'PushAllowed ist YES (Beta erlaubt Push)' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.PushAllowed | Should -Be 'YES'
        }

        It 'Version ist 1.19.0' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Version | Should -Be '1.19.0'
        }
    }

    Context 'Reiner Stable-Zustand: nur Release-Tag, KEIN offener Train-Milestone (Regression)' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '

                # release list: letzter Stable-Release v1.18.1
                if ($joined -match 'release list') {
                    $script:LASTEXITCODE = 0
                    return '[{"tagName":"v1.18.1","isDraft":false,"isPrerelease":false}]'
                }

                # offene Milestones: keine
                if ($joined -match 'milestones.*state=open') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # release/v1.18.1 Branch existiert NICHT mehr (bereits gemergt)
                if ($joined -match 'branches/release/v1\.18\.1') {
                    $script:LASTEXITCODE = 1
                    return 'Not Found'
                }

                # milestones (ohne ?state=open): keine
                if ($joined -match 'milestones' -and $joined -notmatch 'state=open') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # pr list: keine offenen PRs
                if ($joined -match 'pr list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # Fallback
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'Phase ist Stable' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Phase | Should -Be 'Stable'
        }

        It 'PushAllowed ist NO' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.PushAllowed | Should -Be 'NO'
        }

        It 'Version ist 1.18.1' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Version | Should -Be '1.18.1'
        }
    }

    Context 'Offener Milestone ohne zugehoerige Branches — kein aktiver Train (Fallback auf Tag)' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '

                # release list: letzter Stable-Release v1.18.1
                if ($joined -match 'release list') {
                    $script:LASTEXITCODE = 0
                    return '[{"tagName":"v1.18.1","isDraft":false,"isPrerelease":false}]'
                }

                # offene Milestones: v1.19.0 ist offen (stale/abgebrochen)
                if ($joined -match 'milestones.*state=open') {
                    $script:LASTEXITCODE = 0
                    return '[{"title":"v1.19.0","html_url":"https://github.com/Owner/Repo/milestone/17","number":17}]'
                }

                # dev/v1.19.0 Branch existiert NICHT (404 — Exit 1)
                if ($joined -match 'branches/dev/v1\.19\.0') {
                    $script:LASTEXITCODE = 1
                    return '{"message":"Branch not found","status":"404"}'
                }

                # release/v1.19.0 Branch existiert NICHT (404 — Exit 1)
                if ($joined -match 'branches/release/v1\.19\.0') {
                    $script:LASTEXITCODE = 1
                    return '{"message":"Branch not found","status":"404"}'
                }

                # milestones (ohne ?state=open): keine (kein Milestone fuer v1.18.1 offen)
                if ($joined -match 'milestones' -and $joined -notmatch 'state=open') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # release/v1.18.1 existiert NICHT mehr (bereits gemergt)
                if ($joined -match 'branches/release/v1\.18\.1') {
                    $script:LASTEXITCODE = 1
                    return '{"message":"Branch not found","status":"404"}'
                }

                # pr list: keine offenen PRs
                if ($joined -match 'pr list') {
                    $script:LASTEXITCODE = 0
                    return '[]'
                }

                # Schreibrecht des Nutzers (kein Draft sichtbar: wird dann abgefragt)
                if ($joined -match '^api repos/Owner/Repo( --jq .*)?$') {
                    $script:LASTEXITCODE = 0
                    return 'true'
                }

                # Fallback
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'Falscher offener Milestone ohne Branches fuehrt nicht zu Alpha (kein aktiver Train erkannt)' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Phase | Should -Not -Be 'Alpha'
        }

        It 'Fallback auf letzten Release-Tag → Phase Stable' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Phase | Should -Be 'Stable'
        }

        It 'Fallback auf letzten Release-Tag → Version 1.18.1' {
            $result = Invoke-GetReleaseTrain -Repo 'Owner/Repo'
            $result.Version | Should -Be '1.18.1'
        }
    }
}

Describe 'Get-ActiveReleaseTrain (#285)' {

    BeforeAll {
        Initialize-GhFake
    }

    It 'meldet bei mehreren Kandidaten die hoechste vollstaendige Version (v1.10.0 vor v1.9.0)' {
        New-Fake @('v1.9.0', 'v1.10.0') @('v1.9.0', 'v1.10.0') @('dev/v1.9.0', 'release/v1.9.0', 'dev/v1.10.0', 'release/v1.10.0')
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo'
        $r.State | Should -Be 'Active'
        $r.Version | Should -Be '1.10.0'
        $r.DevBranch | Should -Be 'dev/v1.10.0'
        $r.ReleaseBranch | Should -Be 'release/v1.10.0'
        $r.DraftVisible | Should -BeTrue
    }

    It 'faellt auf die naechste Version zurueck, wenn der hoechste Kandidat keine Branches hat' {
        New-Fake @('v1.9.0', 'v1.10.0') @('v1.9.0', 'v1.10.0') @('dev/v1.9.0', 'release/v1.9.0')
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').Version | Should -Be '1.9.0'
    }

    It 'meldet None bei Draft ohne Milestone' {
        New-Fake @() @('v1.22.0') @('dev/v1.22.0', 'release/v1.22.0')
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').State | Should -Be 'None'
    }

    It 'meldet None bei Milestone ohne Draft, wenn der Nutzer Schreibrecht hat' {
        New-Fake @('v1.22.0') @() @('dev/v1.22.0', 'release/v1.22.0') $true
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo'
        $r.State | Should -Be 'None'
        $r.DraftVisible | Should -BeTrue
    }

    It 'entscheidet ohne Schreibrecht nach Milestone und Branches und setzt DraftVisible = false' {
        New-Fake @('v1.22.0') @() @('dev/v1.22.0', 'release/v1.22.0') $false
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo'
        $r.State | Should -Be 'Active'
        $r.DraftVisible | Should -BeFalse
        $r.Reason | Should -Match 'nicht sichtbar'
    }

    It 'wertet einen fehlenden Branch (HTTP 404) als nicht vorhanden' {
        New-Fake @('v1.22.0') @('v1.22.0') @('dev/v1.22.0')
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').State | Should -Be 'None'
    }

    It 'wertet einen anderen Branch-Fehler (HTTP 502) als unbekannt' {
        New-Fake @('v1.22.0') @('v1.22.0') @('dev/v1.22.0', 'release/v1.22.0') -BranchError 'release/v1.22.0'
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').State | Should -Be 'Unknown'
    }

    It 'wertet einen API-Fehler als unbekannt' {
        New-Fake @('v1.22.0') @('v1.22.0') @() -Fail 'milestones'
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').State | Should -Be 'Unknown'
    }

    It 'wertet ein fehlendes Repo als unbekannt' {
        (Get-ActiveReleaseTrain -Repo '').State | Should -Be 'Unknown'
    }

    It 'fragt Milestones und Releases mit per_page=100 ab und braucht bei aktivem Train 5 Aufrufe' {
        New-Fake @('v1.22.0') @('v1.22.0') @('dev/v1.22.0', 'release/v1.22.0')
        Get-ActiveReleaseTrain -Repo 'Owner/Repo' | Out-Null
        $script:GhCalls.Count | Should -Be 5
        @($script:GhCalls | Where-Object { $_ -match 'per_page=100' }).Count | Should -Be 2
    }

    It 'gibt nur das Ergebnisobjekt aus (keine weitere Ausgabe)' {
        New-Fake @('v1.22.0') @('v1.22.0') @('dev/v1.22.0', 'release/v1.22.0')
        @(Get-ActiveReleaseTrain -Repo 'Owner/Repo').Count | Should -Be 1
    }
}

Describe 'Invoke-GetReleaseTrain ohne -Repo (#276)' {

    Context 'gh repo view scheitert wegen Netzwerk oder Anmeldung' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '
                if ($joined -match '^repo view') {
                    $script:LASTEXITCODE = 1
                    return 'error connecting to api.github.com'
                }
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'liefert das Objekt mit TrainState Unknown und PushAllowed UNKNOWN statt eines Fehlers' {
            $result = Invoke-GetReleaseTrain -WarningVariable w -WarningAction SilentlyContinue
            $result.TrainState  | Should -Be 'Unknown'
            $result.PushAllowed | Should -Be 'UNKNOWN'
            $result.Phase       | Should -Be 'Unknown'
        }

        It 'gibt eine Warnung aus' {
            $null = Invoke-GetReleaseTrain -WarningVariable w -WarningAction SilentlyContinue
            @($w).Count | Should -BeGreaterThan 0
        }
    }

    Context 'aktueller Ordner ist offensichtlich kein GitHub-Repository' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '
                if ($joined -match '^repo view') {
                    $script:LASTEXITCODE = 1
                    return 'no git remotes found'
                }
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'bleibt bei einem klaren Fehler' {
            { Invoke-GetReleaseTrain -ErrorAction Stop } | Should -Throw -ExpectedMessage '*kein GitHub-Repository*'
        }
    }

    Context 'Ordner ist kein Git-Repository' {
        BeforeAll {
            Mock gh {
                $joined = $args -join ' '
                if ($joined -match '^repo view') {
                    $script:LASTEXITCODE = 1
                    return 'fatal: not a git repository (or any of the parent directories): .git'
                }
                $script:LASTEXITCODE = 0
                return '[]'
            }
        }

        It 'bleibt bei einem klaren Fehler' {
            { Invoke-GetReleaseTrain -ErrorAction Stop } | Should -Throw -ExpectedMessage '*kein GitHub-Repository*'
        }
    }
}

Describe 'Get-ActiveReleaseTrain -Version (#387)' {

    BeforeAll { Initialize-GhFake }

    It 'liefert den älteren Train, obwohl ein neuerer aktiv ist' {
        New-TwoTrainFake
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $r.State | Should -Be 'Active'
        $r.Version | Should -Be '1.9.0'
        $r.Phase | Should -Be 'Freeze'
        $r.ReleaseBranch | Should -Be 'release/v1.9.0'
    }

    It 'nimmt die Version mit und ohne v an' {
        New-TwoTrainFake
        $with = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version 'v1.9.0' | ConvertTo-Json
        $without = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0' | ConvertTo-Json
        $with | Should -Be $without
    }

    It 'meldet None mit Grund ohne offenen Milestone und weicht nicht aus' {
        New-TwoTrainFake
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.8.0'
        $r.State | Should -Be 'None'
        $r.Version | Should -BeNullOrEmpty
        $r.DevBranch | Should -BeNullOrEmpty
        $r.MilestoneTitle | Should -BeNullOrEmpty
        $r.Reason | Should -Be 'Kein offener Milestone v1.8.0.'
    }

    It 'meldet None, wenn nur der andere Train einen Draft hat' {
        New-Fake @('v1.9.0', 'v1.10.0') @('v1.10.0') @('dev/v1.9.0', 'release/v1.9.0', 'dev/v1.10.0', 'release/v1.10.0')
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $r.State | Should -Be 'None'
        $r.Reason | Should -Be 'Kein Draft-Release v1.9.0 zu einem offenen Milestone.'
    }

    It 'meldet None, wenn ein Branch fehlt' {
        New-Fake @('v1.9.0', 'v1.10.0') @('v1.9.0', 'v1.10.0') @('release/v1.9.0', 'dev/v1.10.0', 'release/v1.10.0')
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $r.State | Should -Be 'None'
        $r.Reason | Should -Be 'Branch dev/v1.9.0 fehlt.'
    }

    It 'meldet Unknown bei <Fall>' -ForEach @(
        @{ Fall = 'Milestones HTTP 500'; Splat = @{ Fail = 'milestones' }; Named = $false }
        @{ Fall = 'Branch HTTP 502'; Splat = @{ BranchError = 'release/v1.9.0' }; Named = $true }
        @{ Fall = 'Tags nicht abfragbar'; Splat = @{ TagError = 'v1.9.0' }; Named = $true }
    ) {
        New-TwoTrainFake @Splat
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $r.State | Should -Be 'Unknown'
        $r.Version | Should -BeNullOrEmpty
        if ($Named) { $r.Reason | Should -Match 'v1\.9\.0' }
    }

    It 'entscheidet ohne Schreibrecht aus Milestone und Branches' {
        New-TwoTrainFake -Push $false
        $r = Get-ActiveReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $r.State | Should -Be 'Active'
        $r.Version | Should -Be '1.9.0'
        $r.DraftVisible | Should -BeFalse
    }
}

Describe 'Get-ActiveReleaseTrain -All (#387)' {

    BeforeAll { Initialize-GhFake }

    It 'liefert alle aktiven Trains aufsteigend nach Version' {
        New-TwoTrainFake
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' -All)
        ($r.Version -join ',') | Should -Be '1.9.0,1.10.0'
        ($r.Phase -join ',') | Should -Be 'Freeze,Alpha'
    }

    It 'entscheidet ohne Schreibrecht je Train aus Milestone und Branches' {
        New-TwoTrainFake -Push $false
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' -All)
        ($r.Version -join ',') | Should -Be '1.9.0,1.10.0'
        @($r | Where-Object DraftVisible).Count | Should -Be 0
    }

    It 'liefert ohne aktiven Train genau ein Objekt None' {
        New-Fake @('v1.9.0', 'v1.10.0') @('v1.9.0', 'v1.10.0') @()
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' -All)
        $r.Count | Should -Be 1
        $r[0].State | Should -Be 'None'
        $r[0].Reason | Should -Be 'Branch dev/v1.10.0 fehlt.'
    }

    It 'liefert bei einem API-Fehler genau ein Objekt Unknown' {
        New-TwoTrainFake -Fail 'milestones'
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' -All)
        $r.Count | Should -Be 1
        $r[0].State | Should -Be 'Unknown'
    }

    It 'liefert mit <Modus> genau ein Unknown, wenn <Fall> scheitert' -ForEach @(
        @{ Modus = '-Version'; Query = @{ Version = '1.9.0' }; Fall = 'die Release-Abfrage'; Fail = 'releases' }
        @{ Modus = '-All'; Query = @{ All = $true }; Fall = 'die Release-Abfrage'; Fail = 'releases' }
        @{ Modus = '-Version'; Query = @{ Version = '1.9.0' }; Fall = 'die Rechte-Abfrage'; Fail = 'permission' }
        @{ Modus = '-All'; Query = @{ All = $true }; Fall = 'die Rechte-Abfrage'; Fail = 'permission' }
    ) {
        # Ohne Drafts, damit die Rechte-Abfrage überhaupt gestellt wird
        New-Fake @('v1.9.0', 'v1.10.0') @() @('dev/v1.9.0', 'release/v1.9.0', 'dev/v1.10.0', 'release/v1.10.0') -Fail $Fail
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' @Query)
        $r.Count | Should -Be 1
        $r[0].State | Should -Be 'Unknown'
    }

    It 'zeigt einen nicht abfragbaren Train als Unknown und behält die übrigen' {
        New-TwoTrainFake -TagError 'v1.9.0'
        $r = @(Get-ActiveReleaseTrain -Repo 'Owner/Repo' -All)
        ($r.State -join ',') | Should -Be 'Unknown,Active'
        $r[0].Reason | Should -Match 'v1\.9\.0'
        $r[1].Version | Should -Be '1.10.0'
    }
}

Describe 'Get-ActiveReleaseTrain ohne neue Parameter (#387)' {

    BeforeAll { Initialize-GhFake }

    It 'braucht auch bei zwei Trains nur 5 Aufrufe' {
        New-TwoTrainFake
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').Version | Should -Be '1.10.0'
        $script:GhCalls.Count | Should -Be 5
    }

    It 'behält den bisherigen Text, wenn die Tags nicht abfragbar sind' {
        New-TwoTrainFake -TagError 'v1.10.0'
        (Get-ActiveReleaseTrain -Repo 'Owner/Repo').Reason | Should -Be 'Antwort nicht auswertbar: Tags nicht abfragbar.'
        (Invoke-GetReleaseTrain -Repo 'Owner/Repo' -WarningAction SilentlyContinue).TrainReason |
            Should -Be 'Antwort nicht auswertbar: Tags nicht abfragbar.'
    }
}

Describe 'Invoke-GetReleaseTrain mit mehreren Trains (#387)' {

    BeforeAll { Initialize-GhFake }

    It 'nennt für den eingefrorenen Train release/vA und für den neuen dev/vB' {
        New-TwoTrainFake
        $old = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0'
        $new = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -Version '1.10.0'
        $old.AllowedTarget | Should -Be 'release/v1.9.0'
        $old.AllowedBranches | Should -Be 'fix/* only'
        $new.AllowedTarget | Should -Be 'dev/v1.10.0'
        $new.AllowedBranches | Should -Be 'feature/*, fix/*'
    }

    It 'liefert ohne Parameter den neueren und warnt vor dem älteren' {
        New-TwoTrainFake
        $r = @(Invoke-GetReleaseTrain -Repo 'Owner/Repo' -WarningVariable w -WarningAction SilentlyContinue)
        $r.Count | Should -Be 1
        $r[0].Version | Should -Be '1.10.0'
        @($w).Count | Should -Be 1
        "$($w[0])" | Should -Be ('Weitere aktive Trains: v1.9.0 (Freeze). Einen davon mit -Version 1.9.0 abfragen, ' +
            'alle mit -All. Maßgeblich ist der Milestone des Vorgangs, nicht die höchste Version.')
    }

    It 'bleibt Active, wenn nur der ältere nicht abfragbar ist' {
        New-TwoTrainFake -BranchError 'dev/v1.9.0'
        $r = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -WarningVariable w -WarningAction SilentlyContinue
        $r.TrainState | Should -Be 'Active'
        $r.Version | Should -Be '1.10.0'
        @($w).Count | Should -Be 1
        "$($w[0])" | Should -Match ([regex]::Escape('v1.9.0 (nicht abfragbar)'))
    }

    It 'bleibt Unknown, wenn der höchste nicht abfragbar ist, und nennt den älteren' {
        New-TwoTrainFake -BranchError 'dev/v1.10.0'
        $r = @(Invoke-GetReleaseTrain -Repo 'Owner/Repo' -WarningVariable w -WarningAction SilentlyContinue)
        $r.Count | Should -Be 1
        $r[0].TrainState | Should -Be 'Unknown'
        $r[0].Version | Should -BeNullOrEmpty
        $others = @($w | Where-Object { "$_" -match 'Weitere aktive Trains' })
        $others.Count | Should -Be 1
        "$($others[0])" | Should -Match ([regex]::Escape('v1.9.0 (Freeze)'))
    }

    It 'nennt bei <Modus> die Blocker-Überschriften <Expected>' -ForEach @(
        @{ Modus = '-All'; Query = @{ All = $true }; Expected = 'Blocking Issues v1.9.0 (1):|Blocking Issues v1.10.0 (2):' }
        @{ Modus = '-Version'; Query = @{ Version = '1.9.0' }; Expected = 'Blocking Issues (1):' }
        @{ Modus = 'ohne Parameter'; Query = @{}; Expected = 'Blocking Issues (2):' }
    ) {
        New-TwoTrainFake -Issues @{ 'v1.9.0' = @(7); 'v1.10.0' = @(8, 9) }
        $null = Invoke-GetReleaseTrain -Repo 'Owner/Repo' @Query -WarningVariable w -WarningAction SilentlyContinue
        (@($w | ForEach-Object { "$_" } | Where-Object { $_ -match '^Blocking Issues' }) -join '|') | Should -BeExactly $Expected
    }

    It 'liefert bei einem Train mit und ohne -Version dasselbe und warnt nicht' {
        New-Fake @('v1.9.0') @('v1.9.0') @('dev/v1.9.0', 'release/v1.9.0') -Issues @{ 'v1.9.0' = @(7) }
        $plain = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -WarningVariable w1 -WarningAction SilentlyContinue
        $plainCalls = $script:GhCalls.Count
        $byVersion = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -Version '1.9.0' -WarningVariable w2 -WarningAction SilentlyContinue
        ($byVersion | ConvertTo-Json -Depth 5) | Should -Be ($plain | ConvertTo-Json -Depth 5)
        @(@($w1) + @($w2) | Where-Object { "$_" -match 'Weitere aktive Trains' }).Count | Should -Be 0
        # Wie vor den neuen Parametern: 5 für den Train, dann release list, issue list, pr list
        $plainCalls | Should -Be 8
    }

    It 'fällt mit -Version nicht auf den letzten Stable zurück' {
        New-TwoTrainFake
        $r = Invoke-GetReleaseTrain -Repo 'Owner/Repo' -Version '1.8.0'
        $r.TrainState | Should -Be 'None'
        $r.Version | Should -BeNullOrEmpty
        $r.Phase | Should -Be 'None'
        $r.PushAllowed | Should -Be 'NO'
        $r.DevBranch | Should -BeNullOrEmpty
        $r.ReleaseBranch | Should -BeNullOrEmpty
        $r.AllowedTarget | Should -BeNullOrEmpty
        $r.Milestone | Should -BeNullOrEmpty
        $r.TrainReason | Should -Be 'Kein offener Milestone v1.8.0.'
    }

    It 'liefert mit -All je Train ein vollständiges Objekt' {
        New-TwoTrainFake -Issues @{ 'v1.9.0' = @(7); 'v1.10.0' = @(8, 9) }
        $r = @(Invoke-GetReleaseTrain -Repo 'Owner/Repo' -All -WarningAction SilentlyContinue)
        $r.Count | Should -Be 2
        ($r.Version -join ',') | Should -Be '1.9.0,1.10.0'
        ($r[0].BlockingIssues.Number -join ',') | Should -Be '7'
        ($r[1].BlockingIssues.Number -join ',') | Should -Be '8,9'
        ($r.AllowedTarget -join ',') | Should -Be 'release/v1.9.0,dev/v1.10.0'
        @($script:GhCalls | Where-Object { $_ -match '^release list' }).Count | Should -Be 1
        @($script:GhCalls | Where-Object { $_ -match '^pr list' }).Count | Should -Be 1
    }

    It 'liefert ohne offene PRs eine leere Liste, nicht eine mit null' {
        New-TwoTrainFake
        foreach ($r in @(Invoke-GetReleaseTrain -Repo 'Owner/Repo' -All -WarningAction SilentlyContinue)) {
            ($r | ConvertTo-Json -Depth 5 -Compress) | Should -Match ([regex]::Escape('"OpenPRs":[]'))
        }
    }

    It 'liefert mit -All ein Objekt Unknown, wenn die Release-Liste nicht abfragbar ist' {
        New-TwoTrainFake -Fail 'releaselist'
        $r = @(Invoke-GetReleaseTrain -Repo 'Owner/Repo' -All -WarningAction SilentlyContinue)
        $r.Count | Should -Be 1
        $r[0].TrainState | Should -Be 'Unknown'
    }
}

Describe 'Get-ReleaseTrain.ps1: Parameter (#387)' {

    BeforeAll {
        Initialize-GhFake
        $script:ScriptPath = Join-Path $script:KAgentsPlugin 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1'
    }

    It 'lehnt -Version zusammen mit -All ab' {
        New-TwoTrainFake
        { & $script:ScriptPath -Repo 'Owner/Repo' -Version '1.9.0' -All } | Should -Throw -ErrorId 'AmbiguousParameterSet*'
        $script:GhCalls.Count | Should -Be 0
    }

    It 'lehnt eine Version im falschen Format mit deutscher Meldung ab' -ForEach @(
        @{ Value = '1.9' }
        @{ Value = 'abc' }
    ) {
        New-TwoTrainFake
        { & $script:ScriptPath -Repo 'Owner/Repo' -Version $Value } |
            Should -Throw -ExpectedMessage "*'$Value' hat nicht das Format X.Y.Z*"
        $script:GhCalls.Count | Should -Be 0
    }

    It 'reicht -Version und -All an -ActiveOnly weiter' {
        New-TwoTrainFake
        $one = @(& $script:ScriptPath -Repo 'Owner/Repo' -Version 'v1.9.0' -ActiveOnly)
        $one.Count | Should -Be 1
        $one[0].Version | Should -Be '1.9.0'
        $one[0].PSObject.Properties.Name | Should -Contain 'State'
        $all = @(& $script:ScriptPath -Repo 'Owner/Repo' -All -ActiveOnly)
        $all.Count | Should -Be 2
        ($all.State -join ',') | Should -Be 'Active,Active'
    }
}
