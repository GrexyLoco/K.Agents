---
name: maui-patterns
description: ".NET MAUI cross-platform patterns — MVVM (CommunityToolkit.Mvvm, ObservableProperty, RelayCommand), Shell navigation, ContentPage, CollectionView, platform-specific partial classes, state management; performance (dotnet trace, dotnet counters, compiled bindings, layout, startup, AOT, PublishTrimmed, images), Hot Reload (XAML, C#, Blazor Hybrid, dotnet watch, MetadataUpdateHandler), accessibility (SemanticProperties, AutomationProperties, TalkBack, VoiceOver, Narrator, heading levels, focus, WCAG 2.1). USE FOR: building MAUI views, implementing MVVM, configuring Shell navigation, profiling slow MAUI apps, optimizing layout rendering, reducing startup time, enabling trimming, troubleshooting hot reload failures, configuring dotnet watch for MAUI, understanding C# Hot Reload limitations, making MAUI apps accessible, adding screen reader support, validating WCAG compliance. DO NOT USE FOR: Blazor in MAUI (use maui-blazor-hybrid), .NET-wide AOT warnings (use dotnet-aot-compat), build errors (use dotnet-build-diagnosis), or Blazor accessibility (use blazor-patterns)."
---

# 1. .NET MAUI Patterns

## 1.1 MVVM mit CommunityToolkit.Mvvm

```csharp
public partial class UserViewModel(IUserService userService) : ObservableObject
{
    [ObservableProperty]
    private string _searchText = string.Empty;

    [ObservableProperty]
    private ObservableCollection<User> _users = [];

    [RelayCommand]
    private async Task SearchAsync()
    {
        var results = await userService.SearchAsync(SearchText);
        Users = new ObservableCollection<User>(results);
    }
}
```

## 1.2 Shell-Navigation
```csharp
Routing.RegisterRoute(nameof(UserDetailPage), typeof(UserDetailPage));
await Shell.Current.GoToAsync($"{nameof(UserDetailPage)}?userId={user.Id}");

[QueryProperty(nameof(UserId), "userId")]
public partial class UserDetailViewModel : ObservableObject
{
    [ObservableProperty] private string _userId = string.Empty;
}
```

## 1.3 Platform-spezifischer Code
```csharp
public partial class DeviceService
{
    public partial string GetDeviceInfo();
}

// Platforms/Android/DeviceService.cs
public partial class DeviceService
{
    public partial string GetDeviceInfo() => Android.OS.Build.Model ?? "Unknown";
}
```

## 1.4 Regeln
- UI-Updates immer auf dem Main Thread (`MainThread.BeginInvokeOnMainThread`)
- `OnAppearing`/`OnDisappearing` für Subscriptions
- Keine Business-Logik in Code-Behind, alles im ViewModel
- Blazor Hybrid: Shared Components zwischen MAUI und Blazor Web nutzen
- Compiled Bindings: `x:DataType` überall, wo sich der `BindingContext` ändert (auch je `DataTemplate`)
- `CollectionView` statt `ListView`, flache Layouts (`Grid` statt verschachtelter `StackLayout`)
- Bilder und Bedienelemente ohne Text: `SemanticProperties.Description`

## 1.5 Referenzen
- [references/performance.md](references/performance.md): lesen beim Profiling, bei langsamen Listen oder Layouts, Startzeit, AOT und Trimming
- [references/hot-reload.md](references/hot-reload.md): lesen, wenn XAML- oder C#-Hot-Reload nicht greift oder `dotnet watch` eingerichtet wird
- [references/accessibility.md](references/accessibility.md): lesen beim Barrierefreiheits-Check (Screen Reader, Heading Levels, Fokus, WCAG-Checkliste)
