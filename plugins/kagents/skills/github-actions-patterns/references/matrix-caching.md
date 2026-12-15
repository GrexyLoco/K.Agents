# Matrix-Builds und Caching

## 1. Matrix für mehrere Plattformen

```yaml
strategy:
  matrix:
    os: [ubuntu-latest, windows-latest, macos-latest]
    dotnet-version: ['8.0', '10.0']
  fail-fast: false
runs-on: ${{ matrix.os }}

steps:
  - uses: actions/setup-dotnet@v6
    with:
      dotnet-version: ${{ matrix.dotnet-version }}
  - run: dotnet test --configuration Release
```

- Dimensionen: Betriebssystem (ubuntu, windows, macos), .NET-Versionen, Architektur (x64, arm64)
- Ziel: plattformspezifische Fehler früh finden
- `fail-fast: false`, damit ein Fehler auf einer Plattform die anderen Ergebnisse nicht verdeckt
- Unpassende Kombinationen mit `exclude:` entfernen oder Schritte mit `if: runner.os == 'Linux'` begrenzen
- Ein Matrix-Job kann auch einen Reusable Workflow aufrufen

## 2. Caching

```yaml
- name: Cache NuGet packages
  uses: actions/cache@v6
  with:
    path: ~/.nuget/packages
    key: ${{ runner.os }}-nuget-${{ hashFiles('**/*.csproj', '**/Directory.Packages.props', 'global.json') }}
    restore-keys: |
      ${{ runner.os }}-nuget-
```

- **Key:** Hash über die Dateien, die Abhängigkeiten festlegen (`*.csproj`, `Directory.Packages.props`, `global.json`, `package-lock.json`)
- **Restore-Keys:** Fallback auf den jüngsten passenden Cache, wenn der exakte Key fehlt
- **Build-Artefakte:** zwischen abhängigen Jobs über `actions/upload-artifact`/`download-artifact`, nicht über den Cache
- **Docker-Layer:** für Container-Builds eigenen Layer-Cache nutzen
- `actions/setup-dotnet` kann NuGet selbst cachen (`cache: true`, braucht `packages.lock.json`, sonst bricht der Schritt ab)

## 3. Grenzen (docs.github.com, "Dependency caching")

- Standard 10 GB je Repository; Administratoren können mehr einstellen, das kostet extra
- Einträge ohne Zugriff seit 7 Tagen werden gelöscht
- Ist die Grenze erreicht, fallen die am längsten nicht genutzten Einträge zuerst weg
