#Requires -Version 7.4
Set-StrictMode -Version Latest
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Gegenprobe fuer die Laufzeittests (#308): die Messung muss quadratischen Aufwand erkennen und linearen durchlassen.

Describe 'Measure-Growth' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Growth.ps1')
        $script:Work = {
            param([long]$Steps)
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            for ($i = 0L; $i -lt $Steps; $i++) { $null = $i }
            $watch.Elapsed.TotalMilliseconds
        }
    }
    It 'erkennt quadratischen Aufwand' {
        Measure-Growth -Count 1000 -Run { param([int]$Size) & $script:Work ([long]$Size * $Size) } | Should -BeGreaterThan 8
    }
    It 'laesst linearen Aufwand durch, auch wenn einzelne Laeufe gestoert sind' {
        $script:Calls = 0
        Measure-Growth -Count 500000 -Run {
            param([int]$Size)
            $script:Calls++
            $time = & $script:Work $Size
            # Jeder dritte Lauf dauert scheinbar zehnmal so lange
            if ($script:Calls % 3 -eq 0) { $time * 10 } else { $time }
        } | Should -BeLessThan 8
    }
}
