# Module veröffentlichen

## 1. Ziel wählen

| Aspekt | GitHub Packages | PowerShell Gallery |
|--------|-----------------|--------------------|
| Zugriff | Organisation, privat oder öffentlich | Öffentlich |
| Authentifizierung | Zugangsdaten bei jedem Zugriff (Token) | API-Key |
| Kosten | Im GitHub-Plan enthalten | Kostenlos |
| Auffindbarkeit | Gering (nur Organisation) | Hoch (öffentliches Verzeichnis) |
| Einsatz | Interne Werkzeuge, private Module | Community- und OSS-Module |

GitHub Packages bietet NuGet-Feeds nur je Konto oder Organisation, nicht je Repository. Ein neues Paket ist zunächst privat; Verknüpfung mit dem Repository und Sichtbarkeit stellt man danach in GitHub ein.

## 2. Werkzeug: PSResourceGet

`Microsoft.PowerShell.PSResourceGet` ist ab PowerShell 7.4 enthalten und ersetzt `Register-PSRepository`/`Publish-Module` aus PowerShellGet v2.

```powershell
# GitHub Packages registrieren (NuGet v3)
Register-PSResourceRepository -Name 'GitHubModules' -Uri 'https://nuget.pkg.github.com/OWNER/index.json'
Publish-PSResource -Path ./MyModule -Repository 'GitHubModules' -ApiKey $env:PACKAGES_TOKEN

# PowerShell Gallery (bereits als PSGallery registriert)
Publish-PSResource -Path ./MyModule -Repository PSGallery -ApiKey $env:PS_GALLERY_KEY
```

Für GitHub Packages verlangt Microsoft Learn ein Token mit Paketrechten (PAT) als `-ApiKey` oder in einem `PSCredential` für `-Credential`. `dotnet nuget push` geht dagegen auch mit `GITHUB_TOKEN` (github-actions-patterns, references/packages.md); für `Publish-PSResource` dokumentiert Learn nur PATs. Zugangsdaten nie im Skript, sondern aus CI-Secrets oder SecretManagement.

## 3. Authentifizierung in CI

```yaml
- name: Modul veröffentlichen
  shell: pwsh
  env:
    PACKAGES_TOKEN: ${{ secrets.PACKAGES_TOKEN }}
    PS_GALLERY_KEY: ${{ secrets.PS_GALLERY_API_KEY }}
  run: |
    $feed = 'https://nuget.pkg.github.com/${{ github.repository_owner }}/index.json'
    Register-PSResourceRepository -Name 'GitHub' -Uri $feed
    Publish-PSResource -Path ./MyModule -Repository 'GitHub' -ApiKey $env:PACKAGES_TOKEN
```

- Secrets nur über `env:` an den Schritt geben, nie direkt in den Skripttext
- Gallery-Key als Repository- oder Environment-Secret, regelmäßig rotieren

## 4. Ablauf

1. Pester-Tests lokal und in CI grün
2. Version festlegen: in ReleaseFlow-Repos bestimmt der Train die Version; der Consumer-Hook liefert sie in `client_payload.version` und das Skript schreibt sie vor dem Packen nach `ModuleVersion`
3. Veröffentlichen im Consumer-Workflow auf `repository_dispatch` mit Typ `releaseflow-stable` (Muster: releaseflow-domain, references/consumer-setup.md, Consumer-Hook-Pattern)
4. Keine Tags und keine GitHub Releases von Hand: die setzt ReleaseFlow
