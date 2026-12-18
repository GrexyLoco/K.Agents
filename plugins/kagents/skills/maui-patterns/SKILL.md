---
name: maui-patterns
description: ".NET-MAUI-Apps: MVVM (CommunityToolkit.Mvvm), Shell-Navigation, CollectionView, Performance und Start, Hot Reload, Barrierefreiheit (TalkBack, VoiceOver). Laden beim Bauen, Profilieren oder Reparieren von MAUI-Apps. Blazor in MAUI: maui-blazor-hybrid verwenden."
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
