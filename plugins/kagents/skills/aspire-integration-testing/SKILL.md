---
name: aspire-integration-testing
description: ".NET Aspire integration testing — DistributedApplicationTestingBuilder, AppHost test fixtures, service mocking, health check validation, TUnit with ClassDataSource. USE FOR: writing and debugging integration tests against Aspire-orchestrated services. DO NOT USE FOR: Aspire app configuration (use aspire-architecture) or unit tests without Aspire (use tunit-patterns)."
---

# 1. Aspire Integration Testing (TUnit-Adaption)

Adaptiert von: [Aaronontheweb/dotnet-skills](https://github.com/Aaronontheweb/dotnet-skills) (MIT)
**Angepasst für TUnit** (nicht xUnit wie im Original).

## 1.1 Setup
```xml
<PackageReference Include="Aspire.Hosting.Testing" Version="*" />
<PackageReference Include="TUnit" Version="*" />
```

## 1.2 AppHost als Test-Fixture
Konstruktoren können nicht `await`en: Start in `InitializeAsync` (TUnit `IAsyncInitializer`).
```csharp
public class AspireAppFixture : IAsyncInitializer, IAsyncDisposable
{
    public DistributedApplication App { get; private set; } = null!;
    public HttpClient ApiClient { get; private set; } = null!;

    public async Task InitializeAsync()
    {
        var builder = await DistributedApplicationTestingBuilder
            .CreateAsync<Projects.MyApp_AppHost>();
        builder.Services.ConfigureHttpClientDefaults(http =>
            http.AddStandardResilienceHandler());
        App = await builder.BuildAsync();
        await App.StartAsync();
        await App.ResourceNotifications.WaitForResourceHealthyAsync("api")
            .WaitAsync(TimeSpan.FromSeconds(30));
        ApiClient = App.CreateHttpClient("api");
    }

    public async ValueTask DisposeAsync()
    {
        ApiClient.Dispose();
        await App.DisposeAsync();
    }
}
```

## 1.3 Tests mit TUnit
```csharp
[Test]
[ClassDataSource<AspireAppFixture>(Shared = SharedType.PerTestSession)]
public async Task Api_HealthCheck_ReturnsHealthy(AspireAppFixture app)
{
    var response = await app.ApiClient.GetAsync("/health");
    await Assert.That((int)response.StatusCode).IsEqualTo(200);
}

[Test]
[ClassDataSource<AspireAppFixture>(Shared = SharedType.PerTestSession)]
public async Task Api_GetUsers_ReturnsData(AspireAppFixture app)
{
    var response = await app.ApiClient.GetAsync("/api/users");
    response.EnsureSuccessStatusCode();
    var users = await response.Content.ReadFromJsonAsync<List<UserResponse>>();
    await Assert.That(users).IsNotNull();
}
```

## 1.4 Regeln
- `PerTestSession` Shared Scope, um den AppHost nur einmal zu starten
- Health Checks als erstes testen (Smoke Test)
- `CreateHttpClient("service-name")` nutzt Service Discovery
- Dashboard ist im Testing Builder aus (`DisableDashboard = false` aktiviert es)
