# Solution-Layer-Design

## 1. Vier-Schichten-Architektur

**Domain Layer** (Business Logic)
- Entities, Value Objects, Aggregates
- Domain Services (keine Infrastructure-Abhängigkeiten)
- Exceptions und Specifications
- Regel-Engine, Validierungsregeln

**Application Layer** (Use Cases)
- Application Services (Orchestrierung der Domain)
- DTOs für externe Contracts; Domain Models bleiben intern
- Validation Pipelines (FluentValidation, DataAnnotations)
- Event Publishing

**Infrastructure Layer** (Data & External)
- Repository-Implementierungen
- EF Core DbContext, Migrations
- Integrationen externer Services (Azure, APIs)
- Background Jobs, Caching, Logging

**Presentation Layer** (API/UI)
- Controllers / Minimal API Endpoints
- Request/Response Records
- Authorization Policies
- OpenAPI-Generierung

## 2. Aspire AppHost: Schichten als Ressourcen

```csharp
var builder = DistributedApplication.CreateBuilder(args);

// Data Services
var postgres = builder.AddPostgres("postgres")
    .AddDatabase("maindb");
var redis = builder.AddRedis("cache");

// API Service
var api = builder.AddProject<Projects.MyApp_Api>("api")
    .WithReference(postgres)
    .WithReference(redis)
    .WithExternalHttpEndpoints();

// Background Worker
builder.AddProject<Projects.MyApp_Worker>("worker")
    .WithReference(postgres)
    .WaitFor(api);

// Presentation Layer
builder.AddProject<Projects.MyApp_Web>("web")
    .WithReference(api)
    .WaitFor(api);

builder.Build().Run();
```

**Pattern:** Services referenzieren abhängige Infrastruktur; Abhängigkeiten top-down (Web → API → DB/Cache).

## 3. Monolith vs. Microservices

| Entscheidung | Monolith | Services |
|---|---|---|
| Komplexität | Domain relativ unabhängig | Mehrere Bounded Contexts |
| Deployment | Ein Artefakt | Getrennte Releases |
| Daten | Gemeinsame DB oder logisch getrennt | DB je Service (optional) |
| Kommunikation | In-Process | HTTP/gRPC/Messaging |
| Team-Skalierung | ab 3–4 Teams schwierig | Mehrere autonome Teams |

**Modular Monolith:** Physisch ein Deployment, aber logisch getrennte Module mit schmalen Schnittstellen.

## 4. Abhängigkeits-Regeln prüfen

- Domain hat **keine** Abhängigkeiten zu anderen Layern
- Application kennt Infrastructure über Interfaces (Dependency Inversion)
- Presentation konsumiert Application Services
- Circular Dependencies: **verboten**

Prüfen mit Architecture Tests, in .NET z. B. NetArchTest oder ArchUnitNET.
