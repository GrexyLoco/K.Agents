---
name: api-design-patterns
description: "API-Design-Muster und ASP.NET Core Minimal API für .NET 10 — Minimal APIs vs. Controller, MapGroup, endpoint routing, TypedResults, request/response records, DTOs, Validation (AddValidation, IValidator<T>), Versioning, OpenAPI generation. USE FOR: designing REST API structure, implementing request/response patterns, versioning strategies, building REST API endpoints with Minimal API syntax, structuring endpoint groups, implementing request validation. DO NOT USE FOR: Blazor components (use blazor-patterns), general C# patterns (use csharp-patterns), or auditing endpoint authorization (use security-audit)."
---

# 1. API-Design-Muster

## 1.1 Minimal APIs vs. Controller-Based

| Aspekt | Minimal API | Controller |
|---|---|---|
| Boilerplate | Minimal | Mehr Code |
| Testbarkeit | Einfach (statische Handler) | Einfach (unit testable) |
| Middleware/Filter | Endpoint-Filter je Gruppe | Global/per Controller |
| Größe (Faustregel) | <50 Endpoints | >100 Endpoints |
| OpenAPI | Automatisch (mit TypedResults) | Automatisch |

**Regel:** Minimal APIs für <50 Endpoints oder Microservices; Controller für große APIs mit vielen Cross-Cutting Concerns.

## 1.2 Endpoint-Gruppen und TypedResults

```csharp
var users = app.MapGroup("/api/users")
    .WithTags("Users")
    .RequireAuthorization();

users.MapGet("/{id:guid}", GetUserByIdAsync);
users.MapPost("/", CreateUserAsync);

static async Task<Results<Ok<UserResponse>, NotFound>> GetUserByIdAsync(
    Guid id, IUserService service)
{
    var user = await service.GetByIdAsync(id);
    return user is null
        ? TypedResults.NotFound()
        : TypedResults.Ok(user.ToResponse());
}
```

`TypedResults` statt `Results`: der Compiler prüft die Rückgabetypen, OpenAPI kennt alle Statuscodes ohne `Produces()`.

## 1.3 Regeln
- Request/Response als Records, keine Domain Models exponieren
- Endpoint-Handler als `static` Methoden oder in Endpoint-Klassen
- Validation: ab .NET 10 `builder.Services.AddValidation()` mit DataAnnotations; FluentValidation (`IValidator<T>`) für komplexe Regeln
- Filter für Cross-Cutting Concerns (Logging, Validation)
- Versioning per URL-Pfad (`/api/v1/...`) als Standard; nur eine Strategie je API

## 1.4 REST Best Practices

- **Naming:** Plural nouns (`/users`, `/orders`), keine Verben (`/getUsers`)
- **Status Codes:** 200 OK, 201 Created, 400 Bad Request, 404 Not Found, 409 Conflict, 500 Internal Server Error
- **Fehler:** ProblemDetails (RFC 9457) bzw. `ValidationProblem` für 400
- **Formate:** Minimal APIs liefern JSON; `Produces()`/`Accepts()` sind OpenAPI-Metadaten, keine Content Negotiation (XML nur mit Controllern)
- **Pagination:** `?page=1&pageSize=20` mit Link-Header (RFC 8288)
- **Filtering:** `?name=john&status=active` mit stark typisierten Query-Objekten (`[AsParameters]`)

## 1.5 Referenzen
- [references/minimal-api.md](references/minimal-api.md): lesen beim Bauen von Endpoints: Gruppen, TypedResults, Validation (eingebaut und FluentValidation), Versioning
