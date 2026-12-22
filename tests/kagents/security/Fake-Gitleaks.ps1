#Requires -Version 7.4
Set-StrictMode -Version Latest
# Gemeinsame Test-Attrappe für die gitleaks-CLI (Invoke-SecretScan.Tests.ps1 und scripts/tests/Invoke-GitleaksScan.Tests.ps1).
# Das echte gitleaks wird nie gestartet.
# Invoke-SecretScan.Tests legt sie über ein Shim namens 'gitleaks' an den Anfang von PATH; Invoke-GitleaksScan.Tests
# übergibt sie direkt als -GitleaksPath.
# Zustand: JSON-Datei, Pfad in KAGENTS_FAKE_GITLEAKS_STATE (jeder Aufruf ist ein eigener Prozess).
#   exit      : Exitcode der Attrappe (Standard 0)
#   report    : Liste der Funde, wird als JSON nach --report-path geschrieben (Standard: leere Liste)
#   noReport  : $true -> keine Berichtsdatei schreiben
#   reportRaw : Text, der unverändert als Berichtsdatei geschrieben wird (leer, kaputtes JSON, '{}')
#   stderr    : Text, der auf den Fehlerkanal geht (Fehlerfall)
#   calls     : Aufrufprotokoll, je Aufruf die Argumentliste
$ErrorActionPreference = 'Stop'
$statePath = $env:KAGENTS_FAKE_GITLEAKS_STATE
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
if (-not $state.ContainsKey('calls')) { $state['calls'] = @() }
$state['calls'] += , @($args | ForEach-Object { "$_" })
# Arbeitsordner und GITLEAKS_CONFIG des Aufrufs (Prüfung der Prozessumgebung)
$state['cwd'] = (Get-Location).ProviderPath
$state['envConfig'] = "$env:GITLEAKS_CONFIG"
Set-Content -LiteralPath $statePath -Value (ConvertTo-Json -InputObject $state -Depth 12) -Encoding utf8NoBOM

$at = [array]::IndexOf(@($args), '--report-path')
if ($at -ge 0 -and -not $state['noReport']) {
    if ($state.ContainsKey('reportRaw')) {
        Set-Content -LiteralPath $args[$at + 1] -Value $state['reportRaw'] -NoNewline -Encoding utf8NoBOM
    } else {
        $findings = @(if ($state.ContainsKey('report')) { $state['report'] })
        $json = if ($findings.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $findings -Depth 6 }
        Set-Content -LiteralPath $args[$at + 1] -Value $json -Encoding utf8NoBOM
    }
}
if ($state['stderr']) { [Console]::Error.WriteLine($state['stderr']) }
exit $(if ($state.ContainsKey('exit')) { [int]$state['exit'] } else { 0 })
