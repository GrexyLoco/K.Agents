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
        # Szenariogesteuerte gh-Attrappe: $script:Fake mit Milestones, Drafts, Branches, Schreibrecht, Fehlerart
        $script:Fake = $null
        $script:GhCalls = [System.Collections.Generic.List[string]]::new()
        Mock gh {
            $joined = $args -join ' '
            $script:GhCalls.Add($joined)
            $f = $script:Fake
            if ($joined -match 'api .*/milestones') {
                if ($f.Fail -eq 'milestones') { $script:LASTEXITCODE = 1; return 'gh: HTTP 500' }
                $script:LASTEXITCODE = 0
                return (ConvertTo-Json -InputObject @($f.Milestones) -Compress)
            }
            if ($joined -match 'api .*/releases') {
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
            if ($joined -match 'api .*/git/matching-refs/tags/(.+)$') { $script:LASTEXITCODE = 0; return "[{""ref"":""refs/tags/$($Matches[1])alpha1""}]" }
            if ($joined -match 'jq .permissions\.push') { $script:LASTEXITCODE = 0; return "$($f.Push)".ToLowerInvariant() }
            $script:LASTEXITCODE = 1
            return 'unerwartet'
        }
        function script:New-Fake($Milestones, $Drafts, $Branches, [bool]$Push = $true, $Fail = '', $BranchError = '') {
            $script:GhCalls.Clear()
            $script:Fake = @{
                Milestones  = @($Milestones | ForEach-Object { @{ title = $_; html_url = "https://example.test/$_" } })
                Drafts      = @($Drafts)
                Branches    = @($Branches)
                Push        = $Push
                Fail        = $Fail
                BranchError = $BranchError
            }
        }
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
