# MAUI Performance

Basiert auf: [davidortinau/maui-skills](https://github.com/davidortinau/maui-skills) (MIT, David Ortinau, Microsoft)

## 1. Profiling

```bash
# dotnet-trace für CPU-Profiling
dotnet trace collect --process-id <PID> --providers Microsoft-DotNETCore-SampleProfiler

# dotnet-counters für Live-Metriken
dotnet counters monitor --process-id <PID> --counters System.Runtime
```

## 2. Compiled Bindings (Pflicht)

Eine Binding wird nur kompiliert, wenn `x:DataType` den Typ des `BindingContext` nennt. Ohne `x:DataType` ist sie eine Reflection-Binding, auch mit `Mode=OneWay`.

```xml
<ContentPage x:DataType="vm:UserViewModel">
    <Label Text="{Binding UserName}" />
    <CollectionView ItemsSource="{Binding Users}">
        <CollectionView.ItemTemplate>
            <DataTemplate x:DataType="models:User">
                <Label Text="{Binding DisplayName}" />
            </DataTemplate>
        </CollectionView.ItemTemplate>
    </CollectionView>
</ContentPage>
```

```xml
<!-- In .csproj: Binding-Warnungen zu Fehlern machen -->
<PropertyGroup>
  <MauiStrictXamlCompilation>true</MauiStrictXamlCompilation>
  <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
  <!-- oder gezielt: -->
  <WarningsAsErrors>$(WarningsAsErrors);XC0022;XC0023;XC0025</WarningsAsErrors>
</PropertyGroup>
```

- `MauiStrictXamlCompilation` ist standardmäßig `false`, außer beim Publish mit Full Trimming oder NativeAOT
- XC0022: Binding ohne passendes `x:DataType`; XC0025: Binding mit `Source` nicht kompiliert (`MauiEnableXamlCBindingWithSourceCompilation` aktivieren)
- Kein `x:DataType="x:Object"`, um Warnungen zu umgehen: schaltet Compiled Bindings still ab

## 3. Layout-Optimierung

- `CollectionView` statt `ListView` (immer)
- Flache Visual Trees: max. 3–4 Verschachtelungsebenen
- `Grid` statt verschachtelter `StackLayout`
- `AbsoluteLayout` / `FlexLayout` für komplexe Layouts
- `BindableLayout` nur für kleine Listen (< 20 Items)

## 4. Image-Optimierung

- Bilder auf Display-Auflösung skalieren (nicht 4000x3000 für 200x200)
- `Aspect="AspectFill"` oder `AspectFit` mit expliziten Dimensionen
- `CachingEnabled="True"` auf `UriImageSource`
- WebP (Android), HEIF/PNG (iOS) für plattformoptimale Formate
- SVG/Font Icons statt Bitmaps für Icons

## 5. Startup-Zeit

Bis .NET 10 (Mono): Android und iOS laufen im Debug mit JIT bzw. Interpreter, im Release mit Mono AOT; Windows im Release mit ReadyToRun. Nur abweichen, wenn gemessen:

```xml
<!-- Nur .NET 10 und älter (Mono) -->
<PropertyGroup Condition="'$(Configuration)' == 'Release'">
  <!-- Android: AOT ist im Release Standard; LLVM optimiert zusätzlich (längerer Build) -->
  <RunAOTCompilation>true</RunAOTCompilation>
  <EnableLLVM>true</EnableLLVM>
</PropertyGroup>
```

Ab .NET 11 läuft MAUI auf Android, iOS und Mac Catalyst mit CoreCLR und ReadyToRun; `RunAOTCompilation`, `EnableLLVM` und `UseInterpreter` sind Mono-Properties und entfallen (`RunAOTCompilation`/`EnableLLVM` brechen den Android-Build mit XA1044). ReadyToRun abschalten: `PublishReadyToRun=false`.

- Lazy Initialization für teure Services
- `CreateMauiApp()` schlank halten
- Splash Screen nutzen für wahrgenommene Performance

## 6. Trimming & NativeAOT

```xml
<PropertyGroup Condition="'$(Configuration)' == 'Release'">
  <PublishTrimmed>true</PublishTrimmed>
  <TrimMode>full</TrimMode>
</PropertyGroup>
```

- NativeAOT (iOS, Mac Catalyst): `<PublishAot>true</PublishAot>`, wirkt nur beim Publish
- Trim-/AOT-Warnungen (IL2026, IL3050 …) löst der Skill dotnet-aot-compat
- Trimming im Debug-Profil verhindert Hot Reload
