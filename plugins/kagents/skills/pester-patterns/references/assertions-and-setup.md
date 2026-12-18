# Pester: Assertions, Tags, TestDrive, Umgebung, CI

## Inhalt
1. Assertions
2. Tag-basierte selektive Ausführung
3. TestDrive: — temporäres Dateisystem
4. Environment Variables in Tests
5. CI-Konfiguration

## 1. Assertions
```powershell
$result | Should -Be 'value'
$result | Should -BeExactly 'Value'       # Case-sensitive
$result | Should -BeNullOrEmpty
$result | Should -Not -BeNullOrEmpty
$result | Should -Contain 'item'
$result | Should -HaveCount 3
$result | Should -BeOfType [string]
$result | Should -Match 'regex'
$result.Passed | Should -BeTrue
$result.Passed | Should -BeFalse
$result.Message | Should -Match 'How to fix'
$path | Should -Exist
{ code } | Should -Throw
{ code } | Should -Throw -ExceptionType ([System.IO.FileNotFoundException])
```

## 2. Tag-basierte selektive Ausführung
Tags an `It`-Blöcken vergeben und bei `Invoke-Pester` filtern:

```powershell
It 'Integrationstest mit echter DB' -Tag 'Integration' {
    # ...
}

It 'Schneller Unit-Test' -Tag 'Unit', 'Fast' {
    # ...
}
```

```powershell
# Nur Integration-Tests
Invoke-Pester -Tag 'Integration'

# Alles außer langsame Tests
Invoke-Pester -ExcludeTag 'Slow', 'Integration'

# Kombination
Invoke-Pester -Tag 'Unit' -ExcludeTag 'WIP'
```

## 3. TestDrive: — temporäres Dateisystem
`TestDrive:` ist ein pro-Test-Session bereinigtes virtuelles Laufwerk für Datei-System-Tests:

```powershell
It 'liest Konfigurationsdatei korrekt' {
    # TestDrive: wird nach dem Test automatisch bereinigt
    $configPath = Join-Path TestDrive: 'config.json'
    Set-Content -Path $configPath -Value '{"key":"value"}' -Encoding utf8

    $result = Read-Config -Path $configPath
    $result.key | Should -Be 'value'
}

It 'legt Verzeichnisstruktur an' {
    New-Item -ItemType Directory -Path (Join-Path TestDrive: 'sub') | Out-Null
    Join-Path TestDrive: 'sub' | Should -Exist
}
```

> `TestDrive:` wird nur innerhalb von Pester-Contexts aufgelöst.
> Verwende `$TestDrive` (Variable) wenn du den absoluten Pfad brauchst.

## 4. Environment Variables in Tests
```powershell
BeforeEach {
    $env:ISFEATUREFREEZE_OVERRIDE = $null
}

AfterAll {
    $env:ISFEATUREFREEZE_OVERRIDE = $null
}

It 'Respects override' {
    $env:ISFEATUREFREEZE_OVERRIDE = 'true'
    # ... test ...
}
```

## 5. CI-Konfiguration
```powershell
$config = New-PesterConfiguration
$config.Run.Path = './Tests'
$config.Run.PassThru = $true
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.OutputFormat = 'JaCoCo'
$config.CodeCoverage.OutputPath = './coverage.xml'
$config.TestResult.Enabled = $true
$config.TestResult.OutputFormat = 'JUnitXml'
$config.TestResult.OutputPath = './TestResults.xml'
Invoke-Pester -Configuration $config
```
