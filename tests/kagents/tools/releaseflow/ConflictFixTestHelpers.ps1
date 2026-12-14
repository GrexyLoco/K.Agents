#Requires -Version 7.4
Set-StrictMode -Version Latest
# Gemeinsame Helfer fuer die Tests von Invoke-ReleaseConflictFix.ps1 (dot-sourced aus BeforeAll)

$script:Root = Join-Path ([IO.Path]::GetTempPath()) ("rcf-tests-" + [guid]::NewGuid().ToString('N').Substring(0, 12))
New-Item -ItemType Directory -Path $script:Root | Out-Null
$script:Counter = 0
$script:Pwsh = (Get-Process -Id $PID).Path

function global:gh {
    $global:GhCalls += , @($args)
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'pr' -and $args[1] -eq 'list') {
        if ($global:GhPrListQueue.Count -gt 0) {
            $next = $global:GhPrListQueue[0]
            $global:GhPrListQueue = @($global:GhPrListQueue | Select-Object -Skip 1)
            return $next
        }
        return $global:GhPrListJson
    }
    if ($args[0] -eq 'pr' -and $args[1] -eq 'create') {
        if ($global:GhCreateFails) { $global:LASTEXITCODE = 1; return 'already exists' }
        return 'https://example.test/pull/42'
    }
    return ''
}

function script:Invoke-RepoGit {
    param([string]$Dir, [string[]]$GitArgs)
    $out = git -C $Dir @GitArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') fehlgeschlagen: $out" }
    return $out
}

# Baut origin (bare) + Arbeitsklon mit Konflikt zwischen release/v1.0.0 und master.
function script:New-ConflictRepo {
    param([string]$FileName = 'f.txt', [switch]$Clean, [switch]$ModifyDelete, [switch]$Binary, [switch]$SecondConflict)
    $script:Counter++
    $base   = Join-Path $script:Root "r$($script:Counter)"
    $origin = Join-Path $base 'origin.git'
    $work   = Join-Path $base 'work'
    New-Item -ItemType Directory -Path $base | Out-Null
    git init --bare -b master $origin 2>&1 | Out-Null
    git init -b master $work 2>&1 | Out-Null
    $hooks = Join-Path $base 'nohooks'
    New-Item -ItemType Directory -Path $hooks | Out-Null
    Invoke-RepoGit $work @('config', 'user.email', 'test@example.test') | Out-Null
    Invoke-RepoGit $work @('config', 'user.name', 'Test') | Out-Null
    Invoke-RepoGit $work @('config', 'core.autocrlf', 'false') | Out-Null
    Invoke-RepoGit $work @('config', 'commit.gpgsign', 'false') | Out-Null
    Invoke-RepoGit $work @('config', 'core.hooksPath', $hooks) | Out-Null
    Invoke-RepoGit $work @('remote', 'add', 'origin', $origin) | Out-Null
    $put = { param($name, $text) Set-Content -LiteralPath (Join-Path $work $name) -Value $text -NoNewline }
    & $put $FileName 'basis'
    & $put 'doc.md' "titel`n<<<<<<< legit-beispiel-grün`nende"
    if ($ModifyDelete) { & $put 'del.txt' 'del-basis' }
    if ($SecondConflict) { & $put 'g.txt' 'g-basis' }
    if ($Binary) { [IO.File]::WriteAllBytes((Join-Path $work 'bin.dat'), [byte[]](0, 1, 2, 3)) }
    Invoke-RepoGit $work @('add', '-A') | Out-Null
    Invoke-RepoGit $work @('commit', '-m', 'base') | Out-Null
    Invoke-RepoGit $work @('push', '-u', 'origin', 'master') | Out-Null
    Invoke-RepoGit $work @('checkout', '-b', 'release/v1.0.0') | Out-Null
    if ($Clean) { & $put 'r.txt' 'r' } else { & $put $FileName 'release-seite' }
    if ($ModifyDelete) { & $put 'del.txt' 'del-release' }
    if ($SecondConflict) { & $put 'g.txt' 'g-release' }
    if ($Binary) { [IO.File]::WriteAllBytes((Join-Path $work 'bin.dat'), [byte[]](0, 1, 2, 4)) }
    Invoke-RepoGit $work @('add', '-A') | Out-Null
    Invoke-RepoGit $work @('commit', '-m', 'release change') | Out-Null
    Invoke-RepoGit $work @('push', 'origin', 'release/v1.0.0') | Out-Null
    Invoke-RepoGit $work @('checkout', 'master') | Out-Null
    if ($Clean) { & $put 'm.txt' 'm' } else { & $put $FileName 'master-seite' }
    & $put 'doc.md' "titel`n<<<<<<< legit-beispiel-grün`nende`nmaster-notiz"
    if ($SecondConflict) { & $put 'g.txt' 'g-master' }
    if ($Binary) { [IO.File]::WriteAllBytes((Join-Path $work 'bin.dat'), [byte[]](0, 1, 2, 5)) }
    if ($ModifyDelete) { Invoke-RepoGit $work @('rm', '-q', 'del.txt') | Out-Null }
    Invoke-RepoGit $work @('add', '-A') | Out-Null
    Invoke-RepoGit $work @('commit', '-m', 'master change') | Out-Null
    Invoke-RepoGit $work @('push', 'origin', 'master') | Out-Null
    return [pscustomobject]@{ Origin = $origin; Work = $work }
}

function script:Get-GhCalls {
    param([string]$Verb)
    $found = @($global:GhCalls | Where-Object { "$($_[0]) $($_[1])" -eq $Verb })
    Write-Output -NoEnumerate $found
}

function script:Enter-Repo {
    param([string]$FileName = 'f.txt', [switch]$Clean, [switch]$ModifyDelete, [switch]$Binary, [switch]$SecondConflict)
    $script:Repo = New-ConflictRepo -FileName $FileName -Clean:$Clean -ModifyDelete:$ModifyDelete -Binary:$Binary -SecondConflict:$SecondConflict
    Push-Location $script:Repo.Work
}
function script:Get-Head { (Invoke-RepoGit $script:Repo.Work @('rev-parse', 'HEAD')) | Select-Object -First 1 }
function script:Test-OriginBranch {
    param([string]$Branch)
    git -C $script:Repo.Origin rev-parse --verify -q "refs/heads/$Branch" 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}
function script:Get-FixBranch { (Invoke-RepoGit $script:Repo.Work @('rev-parse', '--abbrev-ref', 'HEAD')) | Select-Object -First 1 }
