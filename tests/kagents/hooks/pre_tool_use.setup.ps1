#Requires -Version 7.4
Set-StrictMode -Version Latest
# Gemeinsame Vorbereitung fuer pre_tool_use.Tests.ps1 und pre_tool_use-failure.Tests.ps1 (#306): Temp-Ordner, gh-Attrappe,
# Test-Repo und Hilfsfunktionen. Wird per Dot-Sourcing in BeforeAll geladen. Danach Clear-HookTest aufrufen.
. (Join-Path $PSScriptRoot '..' 'PluginPath.ps1')
$script:HooksDir = (Resolve-Path (Join-Path $script:KAgentsPlugin 'hooks')).Path
$script:Pwsh = (Get-Process -Id $PID).Path
$script:EnvNames = 'CLAUDE_PLUGIN_ROOT', 'CLAUDE_PLUGIN_DATA', 'CLAUDE_PLUGIN_OPTION_TOOL_LOGGING', 'HOME', 'USERPROFILE', 'PATH',
    'KAGENTS_SECRET_BYPASS', 'KAGENTS_DESTRUCTIVE_BYPASS', 'KAGENTS_LINT_BYPASS', 'KAGENTS_LINT_FULL', 'RELEASEFLOW_BYPASS', 'KAGENTS_TEST_TRACE'
$script:SavedEnv = @{}
foreach ($name in $script:EnvNames) { $script:SavedEnv[$name] = [Environment]::GetEnvironmentVariable($name) }
$script:SavedEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "kagents-pre-$(New-Guid)"
foreach ($name in 'bin', 'home', 'root') { $null = New-Item -ItemType Directory -Path (Join-Path $script:TempRoot $name) -Force }
foreach ($name in $script:EnvNames) { if ($name -ne 'PATH') { [Environment]::SetEnvironmentVariable($name, $null) } }
foreach ($name in 'HOME', 'USERPROFILE') { [Environment]::SetEnvironmentVariable($name, (Join-Path $script:TempRoot 'home')) }
$env:CLAUDE_PLUGIN_ROOT = Join-Path $script:TempRoot 'root'
$env:CLAUDE_PLUGIN_DATA = Join-Path $script:TempRoot 'data'

# gh ohne Antwort. Ein zweites pwsh, das ein Hook startet, landet bei der Attrappe und hinterlaesst eine Spur.
$script:PwshTrace = Join-Path $script:TempRoot 'pwsh-starts.log'
$bin = Join-Path $script:TempRoot 'bin'
if ($IsWindows) {
    Set-Content -LiteralPath (Join-Path $bin 'gh.ps1') -Value 'exit 1'
    Set-Content -LiteralPath (Join-Path $bin 'pwsh.ps1') -Value "Add-Content -LiteralPath '$script:PwshTrace' -Value 'pwsh'"
} else {
    Set-Content -LiteralPath (Join-Path $bin 'gh') -Encoding utf8NoBOM -Value "#!/bin/sh`nexit 1"
    Set-Content -LiteralPath (Join-Path $bin 'pwsh') -Encoding utf8NoBOM -Value "#!/bin/sh`necho pwsh >> '$script:PwshTrace'"
    chmod +x (Join-Path $bin 'gh') (Join-Path $bin 'pwsh')
}
$env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH

function script:New-Repo([string]$Name) {
    $path = Join-Path $script:TempRoot $Name
    $null = New-Item -ItemType Directory -Path (Join-Path $path '.github') -Force
    Set-Content -LiteralPath (Join-Path $path '.github' 'releaseflow.json') -Value '{}'
    git -C $path init --quiet 2>$null | Out-Null
    git -C $path add . 2>$null | Out-Null
    git -C $path -c user.email=test@test.com -c user.name=Test commit -m init --quiet 2>$null | Out-Null
    git -C $path checkout -B feature/x --quiet 2>$null | Out-Null
    git -C $path remote add origin 'https://github.com/Owner/Repo.git' 2>$null | Out-Null
    $path
}
$script:Repo = New-Repo 'repo'

# Kopie der Hooks mit fester Antwort 'kein Zug'
function script:New-Plugin {
    $plugin = Join-Path $script:TempRoot "plugin-$(New-Guid)"
    $null = New-Item -ItemType Directory -Path (Join-Path $plugin 'hooks'), (Join-Path $plugin 'tools' 'releaseflow') -Force
    Copy-Item (Join-Path $script:HooksDir '*.ps1') (Join-Path $plugin 'hooks')
    Set-Content -LiteralPath (Join-Path $plugin 'tools' 'releaseflow' 'Get-ReleaseTrain.ps1') -Value @(
        'param([string]$Repo, [switch]$ActiveOnly)'
        "[pscustomobject]@{ State = 'None'; Reason = 'Test' }"
    )
    Join-Path $plugin 'hooks'
}
$script:Plugin = New-Plugin

function script:ConvertTo-HookInput([string]$Tool, [hashtable]$ToolInput, [string]$Cwd = $script:Repo) {
    @{ tool_name = $Tool; session_id = 'test'; cwd = $Cwd; tool_input = $ToolInput } | ConvertTo-Json -Compress -Depth 10
}
# Startet ein Hook-Skript als eigenen Prozess
function script:Invoke-Hook([string]$Json, [string]$Hooks = $script:Plugin, [string]$Script = 'pre_tool_use.ps1') {
    $out = $Json | & $script:Pwsh -NoProfile -NonInteractive -File (Join-Path $Hooks $Script) 2>$null
    [pscustomobject]@{ Exit = $LASTEXITCODE; Out = @($out) -join "`n"; Lines = @($out).Count }
}
# Die Begruendung der einen Antwort, '' ohne Antwort
function script:Get-Reason($Result) {
    $Result.Exit | Should -Be 0
    if (-not $Result.Out) { return '' }
    $Result.Lines | Should -Be 1
    $answer = $Result.Out | ConvertFrom-Json
    $answer.decision | Should -Be 'block'
    $answer.reason
}
function script:Invoke-Shell([string]$Command, [string]$Tool = 'Bash', [string]$Hooks = $script:Plugin) {
    Get-Reason (Invoke-Hook (ConvertTo-HookInput $Tool @{ command = $Command }) $Hooks)
}
function script:Get-Event {
    $dir = Join-Path $env:CLAUDE_PLUGIN_DATA 'logs'
    if (-not (Test-Path $dir)) { return @() }
    @(Get-ChildItem $dir -Filter '*.jsonl' | Get-Content -Encoding utf8 | ForEach-Object { $_ | ConvertFrom-Json })
}

# Zur Laufzeit zusammengesetzt, nie als Literal im Quellcode
$script:Token = 'ghp_' + ('A' * 36)
$script:Wmi = 'Get-' + 'WmiObject'
# Je Waechter ein Aufruf, den nur er blockiert
$script:OneBlock = @{
    'secret-scanner'            = ConvertTo-HookInput 'Bash' @{ command = "echo $script:Token" }
    'destructive-command-guard' = ConvertTo-HookInput 'Bash' @{ command = 'git -C x reset --hard' }
    'releaseflow-guardrail'     = ConvertTo-HookInput 'Bash' @{ command = 'gh pr create --base master' }
    'crossplatform-lint-guard'  = ConvertTo-HookInput 'Write' @{ file_path = 'x.ps1'; content = "$script:Wmi x" }
}
$script:Mark = @{
    'secret-scanner'            = 'Secret Scanner'
    'destructive-command-guard' = 'Destructive Command Guard'
    'releaseflow-guardrail'     = 'ReleaseFlow-Guardrail'
    'crossplatform-lint-guard'  = 'CrossPlatform Lint Guard'
}
$script:ThreeBlocks = "gh pr create --base master && git reset --hard && echo $script:Token"

function script:Clear-HookTest {
    foreach ($name in $script:EnvNames) { [Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name]) }
    [Console]::OutputEncoding = $script:SavedEncoding
    Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
}
