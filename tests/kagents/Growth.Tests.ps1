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
    # Kuenstliche Laufzeiten ohne Warten: kleine Menge 50 ms, grosse (vierfach) 200 ms, also Verhaeltnis 4
    Context 'Nachmessen bei Ueberschreitung (#362)' {
        BeforeEach { $script:LargeCalls = 0 }
        It 'misst einmal nach und gibt das kleinere Verhaeltnis zurueck, wenn nur die erste Messung gestoert war' {
            # Repeat 3: die ersten drei grossen Laeufe gehoeren zur ersten Messung und dauern scheinbar 600 ms (Verhaeltnis 12)
            $ratio = Measure-Growth -Count 100 -Repeat 3 -Run {
                param([int]$Size)
                if ($Size -lt 400) { return 50.0 }
                $script:LargeCalls++
                if ($script:LargeCalls -le 3) { 600.0 } else { 200.0 }
            } -InformationVariable info
            $ratio | Should -BeLessThan 8
            $ratio | Should -Be 4
            ($info | Where-Object { "$_" -like 'Menge*' }).Count | Should -Be 2
        }
        It 'bleibt ueber der Schwelle, wenn auch die zweite Messung darueber liegt' {
            $ratio = Measure-Growth -Count 100 -Repeat 3 -Run {
                param([int]$Size)
                if ($Size -lt 400) { 50.0 } else { 600.0 }
            }
            $ratio | Should -BeGreaterOrEqual 8
        }
        It 'misst ohne Ueberschreitung nur einmal' {
            Measure-Growth -Count 100 -Repeat 3 -Run {
                param([int]$Size)
                if ($Size -lt 400) { return 50.0 }
                $script:LargeCalls++
                200.0
            } | Should -Be 4
            $script:LargeCalls | Should -Be 3
        }
    }
}
