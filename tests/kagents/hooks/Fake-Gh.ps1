#Requires -Version 7.4
Set-StrictMode -Version Latest
# Test-Attrappe fuer die GitHub-CLI (gh). Die Pester-Tests legen sie als 'gh.ps1' (Windows)
# bzw. ueber einen sh-Aufrufer namens 'gh' (Linux) in einen Temp-Ordner am Anfang von PATH.
# Das echte GitHub wird dadurch nie angesprochen.
#
# Szenario: JSON-Datei, Pfad in der Umgebungsvariable KAGENTS_FAKE_GH_DATA.
#   milestones : Liste offener Milestones (title, html_url, number)
#   releases   : Liste (tag_name, draft, prerelease)
#   tags       : Tags ohne Release, z. B. v1.22.0-freeze (ReleaseFlow legt dafuer kein Release an). Jedes veroeffentlichte
#                Release hat ausserdem seinen Tag, ein Draft keinen
#   push       : Schreibrecht des Nutzers; ohne Schreibrecht blendet gh Drafts aus
#   branches   : vorhandene Branchnamen
#   prBases    : Ziel-Branch je PR (Nummer, URL, Branch, 'current' ohne Angabe) fuer 'pr view'; sonst scheitert der Aufruf.
#                In einem anderen Repo 'owner/repo#nummer'. Wie bei gh gilt --repo vor GH_REPO, 'repo' ist das eigene (Owner/Repo)
#                Wert: Ziel-Branch oder @{ base = ...; head = ...; cross = ... }. Ohne head ist der Head 'feature/fake',
#                ohne cross ist isCrossRepository false, cross = $null laesst das Feld weg (#348)
#   fail       : Abfrage, die mit HTTP 500 scheitert (milestones|releases|permission|branches|tags)
#   malformed  : Abfrage, die kein auswertbares JSON liefert (auch prview: pr view mit headRefName)
#   calls      : Pfad der Aufrufprotokoll-Datei
$ErrorActionPreference = 'Stop'
$data = Get-Content -LiteralPath $env:KAGENTS_FAKE_GH_DATA -Raw | ConvertFrom-Json -AsHashtable
if ($data.ContainsKey('calls')) { Add-Content -LiteralPath $data['calls'] -Value ($args -join ' ') }

function Get-Val($Name, $Default) { if ($data.ContainsKey($Name)) { $data[$Name] } else { $Default } }
$fail      = Get-Val 'fail' ''
$malformed = Get-Val 'malformed' ''
$push      = [bool](Get-Val 'push' $true)

function Write-Fail {
    Write-Output '{"message":"Server Error","status":"500"}'
    exit 1
}

function Write-Json($Value) {
    # Leere Liste muss als [] ausgegeben werden
    Write-Output (ConvertTo-Json -InputObject @($Value) -Depth 10 -Compress)
}

function Get-VisibleRelease {
    @(Get-Val 'releases' @()) | Where-Object { $push -or -not $_['draft'] }
}

$a = @($args)
if ($a.Count -ge 2 -and $a[0] -eq 'release' -and $a[1] -eq 'list') {
    Write-Json @(Get-VisibleRelease | ForEach-Object {
        @{ tagName = $_['tag_name']; isDraft = [bool]$_['draft']; isPrerelease = [bool]$_['prerelease'] }
    })
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'issue' -and $a[1] -eq 'list') { Write-Json @(Get-Val 'issues' @()); exit 0 }
if ($a.Count -ge 2 -and $a[0] -eq 'pr' -and $a[1] -eq 'list')    { Write-Json @(Get-Val 'prs' @());    exit 0 }

if ($a.Count -ge 3 -and $a[0] -eq 'pr' -and $a[1] -eq 'view') {
    $bases = Get-Val 'prBases' @{}
    # Ohne Ziel fragt gh nach dem PR des aktuellen Branches: Schluessel 'current'
    $key = if ("$($a[2])".StartsWith('--')) { 'current' } else { "$($a[2])" }
    $at = [array]::IndexOf($a, '--repo')
    $repo = if ($at -ge 0) { $a[$at + 1] } elseif ($env:GH_REPO) { $env:GH_REPO } else { 'Owner/Repo' }
    if ($bases.ContainsKey("$repo#$key") -or $repo -ne 'Owner/Repo' -and @($bases.Keys -like '*#*').Count) { $key = "$repo#$key" }
    if (-not $bases.ContainsKey($key)) { exit 1 }
    $entry = $bases[$key]
    $isMap = $entry -is [System.Collections.IDictionary]
    $base = if ($isMap) { $entry['base'] } else { "$entry" }
    # --json baseRefName,headRefName ohne --jq (#348): JSON mit beiden Feldern. Sonst nur das Ziel wie mit --jq '.baseRefName'
    $jsonAt = [array]::IndexOf($a, '--json')
    if ($jsonAt -ge 0 -and "$($a[$jsonAt + 1])" -match 'headRefName') {
        if ($malformed -eq 'prview') { Write-Output 'kein json'; exit 0 }
        $head = if ($isMap) { $entry['head'] } else { 'feature/fake' }
        $answer = [ordered]@{ baseRefName = $base; headRefName = $head }
        # isCrossRepository: Standard false. cross = $null laesst das Feld weg
        if ("$($a[$jsonAt + 1])" -match 'isCrossRepository') {
            if (-not $isMap -or -not $entry.ContainsKey('cross')) { $answer['isCrossRepository'] = $false }
            elseif ($null -ne $entry['cross']) { $answer['isCrossRepository'] = $entry['cross'] }
        }
        Write-Output (ConvertTo-Json -InputObject $answer -Compress)
    } else { Write-Output $base }
    exit 0
}

if ($a.Count -ge 1 -and $a[0] -eq 'api') {
    $endpoint = ''
    for ($i = 1; $i -lt $a.Count; $i++) {
        if ($a[$i] -in @('-X', '-f', '-F', '--jq', '--method', '-q')) { $i++; continue }
        if ($a[$i].StartsWith('-')) { continue }
        $endpoint = $a[$i]; break
    }
    if ($endpoint -match '/git/matching-refs/tags/(.+)$') {
        $prefix = $Matches[1]
        if ($fail -eq 'tags') { Write-Fail }
        if ($malformed -eq 'tags') { Write-Output 'kein json'; exit 0 }
        # Wie GitHub: nach Namen sortiert, leere Liste ohne Treffer
        $names = @(Get-Val 'tags' @()) + @(Get-Val 'releases' @() | Where-Object { -not $_['draft'] } | ForEach-Object { $_['tag_name'] })
        Write-Json @($names | Where-Object { $_.StartsWith($prefix) } | Sort-Object -Unique | ForEach-Object { @{ ref = "refs/tags/$_" } })
        exit 0
    }
    if ($endpoint -match '/milestones') {
        if ($fail -eq 'milestones') { Write-Fail }
        if ($malformed -eq 'milestones') { Write-Output 'kein json'; exit 0 }
        Write-Json @(Get-Val 'milestones' @())
        exit 0
    }
    if ($endpoint -match '/releases') {
        if ($fail -eq 'releases') { Write-Fail }
        if ($malformed -eq 'releases') { Write-Output '{"message":"kein array"}'; exit 0 }
        Write-Json @(Get-VisibleRelease)
        exit 0
    }
    if ($endpoint -match '/branches/(.+)$') {
        $name = $Matches[1]
        if ($fail -eq 'branches') { Write-Fail }
        if (@(Get-Val 'branches' @()) -contains $name) { Write-Output ('{"name":"' + $name + '"}'); exit 0 }
        Write-Output '{"message":"Branch not found","status":"404"}'
        exit 1
    }
    if ($endpoint -match '^repos/[^/]+/[^/]+$') {
        if ($fail -eq 'permission') { Write-Fail }
        if ($malformed -eq 'permission') { Write-Output 'null'; exit 0 }
        Write-Output ($push.ToString().ToLowerInvariant())
        exit 0
    }
}
if ($a.Count -ge 2 -and $a[0] -eq 'repo' -and $a[1] -eq 'view') { Write-Output 'Owner/Repo'; exit 0 }

Write-Output '{"message":"unerwarteter Aufruf der Attrappe","status":"400"}'
exit 1
