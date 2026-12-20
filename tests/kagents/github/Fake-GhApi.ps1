#Requires -Version 7.4
Set-StrictMode -Version Latest
# Test-Attrappe für `gh api` und `gh repo view` der GitHub-Werkzeuge. Die Tests legen sie als 'gh.ps1'
# (Windows) bzw. über einen sh-Aufrufer namens 'gh' (Linux) an den Anfang von PATH. Das echte
# GitHub wird nie angesprochen. Eigene Datei, damit die Wächter-Tests mit Fake-Gh.ps1 unberührt bleiben.
#
# Zustand: JSON-Datei, Pfad in KAGENTS_FAKE_GHAPI_STATE (jeder Aufruf ist ein eigener Prozess).
#   rules    : [{ method, match (Regex auf den Pfad ohne Query), bodies[] (der n-te Aufruf liefert bodies[n], dann der letzte),
#                 exit (Standard 0) }], haben Vorrang
#   issues, comments : Speicher für Texte (POST legt an, PATCH ändert, GET liest); milestones: Antwort auf GET milestones
#   mangle   : GET liefert den Text mit angehängtem "X" (Rücklesen weicht ab)
#   lf       : gespeicherter Text bekommt LF statt CRLF (wie GitHub)
#   dropLabels : $true → POST übernimmt labels nicht (wie GitHub ohne Push-Recht)
#   fail     : Methode (POST|PATCH|...), die mit HTTP 500 scheitert
#   calls    : Aufrufprotokoll { method, endpoint, payload, payloadB64 }; payloadB64 sind die rohen Bytes der --input-Datei
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) }
$statePath = $env:KAGENTS_FAKE_GHAPI_STATE
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
foreach ($key in 'calls', 'rules') { if (-not $state.ContainsKey($key)) { $state[$key] = @() } }
foreach ($key in 'issues', 'comments') { if (-not $state.ContainsKey($key)) { $state[$key] = @{} } }

function Save-State { Set-Content -LiteralPath $statePath -Value (ConvertTo-Json -InputObject $state -Depth 12) -Encoding utf8NoBOM }
function Send([string]$Body, [int]$Code = 0) { Save-State; Write-Output $Body; exit $Code }

$a = @($args)
if ($a.Count -ge 2 -and $a[0] -eq 'repo' -and $a[1] -eq 'view') { Send 'fake/repo' }
if ($a.Count -lt 2 -or $a[0] -ne 'api') { Send '{"message":"unerwarteter Aufruf der Attrappe","status":"400"}' 1 }

$endpoint = $a[1]
$path = ($endpoint -split '\?')[0]
$at = [array]::IndexOf($a, '--method')
$method = if ($at -ge 0) { $a[$at + 1] } else { 'GET' }
$at = [array]::IndexOf($a, '--input')
$bytes = if ($at -ge 0) { [System.IO.File]::ReadAllBytes($a[$at + 1]) } else { $null }
$payload = if ($bytes) { [System.Text.UTF8Encoding]::new($false).GetString($bytes) } else { $null }
$state['calls'] += @{ method = $method; endpoint = $endpoint; payload = $payload; payloadB64 = $(if ($bytes) { [Convert]::ToBase64String($bytes) }) }

foreach ($rule in $state['rules']) {
    if ($rule['method'] -ne $method -or $path -notmatch $rule['match']) { continue }
    $n = if ($rule.ContainsKey('used')) { $rule['used'] } else { 0 }
    $rule['used'] = $n + 1
    Send $rule['bodies'][[Math]::Min($n, $rule['bodies'].Count - 1)] $(if ($rule.ContainsKey('exit')) { $rule['exit'] } else { 0 })
}
if ($method -ne 'GET' -and ($state['fail'] -eq $method)) { Send '{"message":"Server Error","status":"500"}' 1 }

function Merge-Field($Target) {
    $p = $payload | ConvertFrom-Json -AsHashtable
    foreach ($k in $p.Keys) {
        $v = $p[$k]
        if ($v -is [string] -and $state['lf']) { $v = $v -replace "`r`n", "`n" }
        if ($k -eq 'labels') { if ($state['dropLabels']) { continue }; $v = @($v | ForEach-Object { @{ name = $_ } }) }
        $Target[$k] = $v
    }
}
function Show($Item) {
    $out = @{} + $Item
    if ($state['mangle'] -and $out['body']) { $out['body'] += 'X' }
    Send (ConvertTo-Json -InputObject $out -Depth 6 -Compress)
}

if ($path -eq 'repos/{owner}/{repo}') { Send '{"full_name":"fake/repo"}' }
if ($path -match '/milestones$' -and $method -eq 'GET') { Send (ConvertTo-Json -InputObject @($state['milestones']) -Depth 5 -Compress) }
if ($path -match '/issues$' -and $method -eq 'POST') {
    $number = 1 + $state['issues'].Count
    $item = @{ number = $number; html_url = "https://example.test/issues/$number" }
    Merge-Field $item
    $state['issues']["$number"] = $item
    Show $item
}
if ($path -match '/issues/(\d+)$' -and $state['issues'].ContainsKey($Matches[1])) {
    $item = $state['issues'][$Matches[1]]
    if ($method -eq 'PATCH') { Merge-Field $item }
    Show $item
}
if ($path -match '/issues/\d+/comments$' -and $method -eq 'POST') {
    $id = 100 + $state['comments'].Count
    $item = @{ id = $id; html_url = "https://example.test/comments/$id" }
    Merge-Field $item
    $state['comments']["$id"] = $item
    Show $item
}
if ($path -match '/issues/comments/(\d+)$' -and $state['comments'].ContainsKey($Matches[1])) {
    $item = $state['comments'][$Matches[1]]
    if ($method -eq 'PATCH') { Merge-Field $item }
    Show $item
}
Send '{"message":"Not Found","status":"404"}' 1
