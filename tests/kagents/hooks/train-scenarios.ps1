#Requires -Version 7.4
Set-StrictMode -Version Latest
# Szenarien fuer die Zug-Erkennung (#285). Wird von den Pester-Tests per Dot-Sourcing geladen
# (Discovery und Run). Expect: Active | None | Unknown. Alle Daten sind erfunden.
$ms     = @{ title = 'v1.22.0'; html_url = 'https://github.com/Owner/Repo/milestone/9'; number = 9 }
$draft  = @{ tag_name = 'v1.22.0'; draft = $true; prerelease = $false }
$old    = @{ tag_name = 'v1.21.0'; draft = $false; prerelease = $false }
$both   = @('dev/v1.22.0', 'release/v1.22.0')
$alpha  = @{ tag_name = 'v1.22.0-alpha3'; draft = $false; prerelease = $true }
# Der Freeze ist nur ein Tag, ReleaseFlow legt dazu kein Release an
$freeze = @('v1.22.0-freeze')
$stable = @{ tag_name = 'v1.22.0'; draft = $false; prerelease = $false }
$beta   = @{ tag_name = 'v1.22.0-beta1'; draft = $false; prerelease = $true }
$betaDot = @{ tag_name = 'v1.22.0-beta.1'; draft = $false; prerelease = $true }

@(
    @{ Name = 'frisch geplant (kein Alpha-Tag)'; Expect = 'Active'; Data = @{ milestones = @($ms); releases = @($draft, $old); branches = $both } }
    @{ Name = 'Alpha'; Expect = 'Active'; Data = @{ milestones = @($ms); releases = @($draft, $alpha, $old); branches = $both } }
    @{ Name = 'Freeze'; Expect = 'Active'; Data = @{ milestones = @($ms); releases = @($draft, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'Stable ohne Milestone'; Expect = 'None'; Data = @{ milestones = @(); releases = @($stable, $old); branches = @() } }
    @{ Name = 'Milestone ohne Draft'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($old); branches = $both } }
    @{ Name = 'Draft ohne Milestone'; Expect = 'None'; Data = @{ milestones = @(); releases = @($draft, $old); branches = $both } }
    @{ Name = 'Draft und Milestone ohne Branches'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($draft, $old); branches = @() } }
    @{ Name = 'ohne Schreibrecht, Draft unsichtbar'; Expect = 'Active'; Data = @{ push = $false; milestones = @($ms); releases = @($old); branches = $both } }
    @{ Name = 'API-Fehler bei Milestones'; Expect = 'Unknown'; Data = @{ fail = 'milestones'; milestones = @(); releases = @(); branches = @() } }
    @{ Name = 'API-Fehler bei Releases'; Expect = 'Unknown'; Data = @{ fail = 'releases'; milestones = @($ms); releases = @(); branches = @() } }
    @{ Name = 'API-Fehler bei Branches (kein 404)'; Expect = 'Unknown'; Data = @{ fail = 'branches'; milestones = @($ms); releases = @($draft); branches = @() } }
    @{ Name = 'Milestone-Antwort nicht auswertbar'; Expect = 'Unknown'; Data = @{ malformed = 'milestones'; milestones = @(); releases = @(); branches = @() } }
    @{ Name = 'Release-Antwort nicht auswertbar'; Expect = 'Unknown'; Data = @{ malformed = 'releases'; milestones = @($ms); releases = @(); branches = @() } }
    @{ Name = 'verlassen: Alpha-Tag, Milestone geschlossen'; Expect = 'None'; Data = @{ milestones = @(); releases = @($draft, $alpha, $old); branches = $both } }
    @{ Name = 'verlassen: Alpha-Tag, Draft fehlt'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($alpha, $old); branches = $both } }
    @{ Name = 'verlassen: Alpha-Tag, Branches fehlen'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($draft, $alpha, $old); branches = @() } }
    @{ Name = 'nur dev/ vorhanden'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($draft, $alpha, $old); branches = @('dev/v1.22.0') } }
    @{ Name = 'nur release/ vorhanden'; Expect = 'None'; Data = @{ milestones = @($ms); releases = @($draft, $alpha, $old); branches = @('release/v1.22.0') } }
    @{ Name = 'Beta (Freeze- und Beta-Tag)'; Expect = 'Active'; Data = @{ milestones = @($ms); releases = @($draft, $beta, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'Beta mit Punkt im Tag'; Expect = 'Active'; Data = @{ milestones = @($ms); releases = @($draft, $betaDot, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'Freeze ohne Schreibrecht'; Expect = 'Active'; Data = @{ push = $false; milestones = @($ms); releases = @($draft, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'API-Fehler bei Tags'; Expect = 'Unknown'; Data = @{ fail = 'tags'; milestones = @($ms); releases = @($draft, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'Tag-Antwort nicht auswertbar'; Expect = 'Unknown'; Data = @{ malformed = 'tags'; milestones = @($ms); releases = @($draft, $alpha, $old); tags = $freeze; branches = $both } }
    @{ Name = 'Milestone-Fehler bei vorhandenem Stable-Release'; Expect = 'Unknown'; Data = @{ fail = 'milestones'; milestones = @(); releases = @($stable, $old); branches = @() } }
)
