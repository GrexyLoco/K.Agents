# GitHub Packages als NuGet-Feed

## 1. Struktur und Namen

- Feed je Konto oder Organisation: `https://nuget.pkg.github.com/OWNER/index.json` (kein Feed je Repository)
- Pakete: `OWNER/PackageName/Version`
- Paket-IDs nach .NET-Namespace-Konvention mit Punkten (`Firma.Produkt.Teil`), nicht mit Bindestrichen; eindeutig auf nuget.org bzw. im Feed (Microsoft Learn, "Create a NuGet package")

## 2. Versionen

- Stable: `1.0.0`
- Pre-Releases folgen den ReleaseFlow-Tags `vX.Y.Z-alphaN`, `-betaN` (ohne Punkt). Wird daraus eine Paketversion, sortiert SemVer 2 `alpha10` vor `alpha2` (Bezeichner aus Buchstaben und Ziffern werden lexikalisch verglichen); das bei mehr als neun Pre-Releases eines Trains beachten
- Smart Tags (`vX`, `vX.Y`, `latest`) setzt ReleaseFlow nach dem Stable-Release (K.PSGallery.Smartagr), nicht die eigene Pipeline

## 3. Veröffentlichen aus CI

- Auslöser ist der Consumer-Hook von ReleaseFlow (`repository_dispatch`, Typ `releaseflow-stable`; für Vorab-Pakete `releaseflow-alpha` oder `-beta`); die Version steht in `client_payload.version`
- Interne Pakete nach GitHub Packages, öffentliche nach nuget.org bzw. PowerShell Gallery; welches Ziel bei welcher Phase, legt die Pipeline-Architektur fest
- PowerShell-Module: powershell-module-design, references/publishing.md

## 4. Feed-Authentifizierung

Quelle: docs.github.com, "Working with the NuGet registry".

```yaml
permissions:
  contents: read
  packages: write

steps:
  - name: Feed registrieren
    env:
      NUGET_TOKEN: ${{ secrets.GITHUB_TOKEN }}
    run: >
      dotnet nuget add source
      --username ${{ github.actor }}
      --password "$NUGET_TOKEN"
      --store-password-in-clear-text
      --name github
      "https://nuget.pkg.github.com/${{ github.repository_owner }}/index.json"
  - name: Paket veröffentlichen
    env:
      NUGET_TOKEN: ${{ secrets.GITHUB_TOKEN }}
    run: dotnet nuget push "bin/Release/*.nupkg" --api-key "$NUGET_TOKEN" --source github
```

Das Doku-Beispiel setzt das Token direkt in `run:` ein; hier wie überall in diesem Skill über `env:` ([security.md](security.md)).

- `GITHUB_TOKEN` darf Pakete veröffentlichen, die zum Repository des Workflows gehören; für andere Repositories braucht es ein Token mit Paketrechten
- `--store-password-in-clear-text` ist auf Linux-Runnern nötig, weil dort keine Passwort-Verschlüsselung für NuGet-Quellen existiert
