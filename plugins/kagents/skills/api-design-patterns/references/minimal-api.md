# Minimal API (.NET 10): Endpoints, Validation, Versioning

## 1. Endpoint-Gruppen

```csharp
var users = app.MapGroup("/api/users")
    .WithTags("Users")
    .RequireAuthorization();

users.MapGet("/", GetUsersAsync);
users.MapGet("/{id:guid}", GetUserByIdAsync);
users.MapPost("/", CreateUserAsync);
users.MapPut("/{id:guid}", UpdateUserAsync);
users.MapDelete("/{id:guid}", DeleteUserAsync);
```

## 2. TypedResults

```csharp
// ❌ Schwach: Results — OpenAPI kennt den Rückgabetyp nicht
static Task<IResult> GetUser(Guid id) =>
    Task.FromResult<IResult>(Results.Ok(new UserDto { Id = id }));

// ✅ Stark: TypedResults mit Results<...>
static async Task<Results<Ok<UserResponse>, NotFound>> GetUserByIdAsync(
    Guid id, IUserService userService)
{
    var user = await userService.GetByIdAsync(id);
    return user is null
        ? TypedResults.NotFound()
        : TypedResults.Ok(user.ToResponse());
}
```

Der Compiler prüft die Rückgabetypen; OpenAPI erzeugt für jeden Typ in `Results<...>` das passende Statuscode-Schema.

## 3. Validation

### 3.1 Eingebaut (ab .NET 10)

```csharp
builder.Services.AddValidation();

public record CreateUserRequest(
    [Required, EmailAddress] string Email,
    [Required, MinLength(3)] string Name);

users.MapPost("/", (CreateUserRequest request) => TypedResults.Ok(request));
```

- Prüft Query, Header und Body vor dem Handler; bei Fehlern 400 mit ProblemDetails
- Eigene Regeln: `ValidationAttribute` oder `IValidatableObject`
- Der Source Generator findet nur Typen der Assembly, in der `AddValidation` aufgerufen wird
- Ausnahme je Endpoint: `.DisableValidation()`

### 3.2 FluentValidation für komplexe Regeln

```csharp
public class CreateUserRequestValidator : AbstractValidator<CreateUserRequest>
{
    public CreateUserRequestValidator()
    {
        RuleFor(x => x.Email).EmailAddress();
        RuleFor(x => x.Name).NotEmpty();
    }
}

static async Task<Results<Created<UserResponse>, ValidationProblem>> CreateUserAsync(
    CreateUserRequest request, IValidator<CreateUserRequest> validator, IUserService service)
{
    var result = await validator.ValidateAsync(request);
    if (!result.IsValid)
        return TypedResults.ValidationProblem(result.ToDictionary());

    var user = await service.CreateAsync(request);
    return TypedResults.Created($"/api/users/{user.Id}", user.ToResponse());
}
```

Wiederkehrende Prüfung besser als Endpoint-Filter auf der Gruppe statt in jedem Handler.

## 4. API Versioning

| Strategie | Beispiel | Hinweis |
|---|---|---|
| URL-Pfad (empfohlen) | `GET /api/v1/users` | explizit, cachebar, im Log sichtbar |
| Query-Parameter | `GET /api/users?api-version=1.0` | einfach, Standard-Leser von Asp.Versioning |
| Header | `api-version: 1.0` | URL bleibt stabil, schlechter sichtbar |

```csharp
var v1 = app.MapGroup("/api/v1").WithTags("v1");
var v2 = app.MapGroup("/api/v2").WithTags("v2");

v1.MapGet("/users", GetUsersV1);
v2.MapGet("/users", GetUsersV2);
```

Für Deprecation-Header, Version-Sets und mehrere Leser das Paket `Asp.Versioning.Http` nutzen.
