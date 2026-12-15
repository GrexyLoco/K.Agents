# EF Core Query-Performance

Adaptiert von: [Aaronontheweb/dotnet-skills](https://github.com/Aaronontheweb/dotnet-skills) (MIT)

## 1. N+1 Query Erkennung

```csharp
// ❌ N+1 Problem (mit Lazy-Loading-Proxies: 1 Query pro User;
//    ohne Lazy Loading bleibt user.Orders leer)
var users = await context.Users.ToListAsync();
foreach (var user in users)
{
    var orders = user.Orders;
}

// ✅ Eager Loading
var users = await context.Users
    .Include(u => u.Orders)
    .AsNoTracking()
    .ToListAsync();

// ✅ Projection (noch besser)
var dtos = await context.Users
    .Select(u => new UserWithOrderCountDto(u.Id, u.Email, u.Orders.Count))
    .ToListAsync();
```

## 2. Split Queries

Cartesian Explosion entsteht bei mehreren Collection-Includes auf **derselben** Ebene (10 Posts × 10 Contributors = 100 Zeilen je Blog). Eine Kette `Include(...).ThenInclude(...)` erzeugt keine Kreuzprodukte; dort hilft Split Query nur gegen doppelte große Spalten.

```csharp
var blogs = await context.Blogs
    .Include(b => b.Posts)
    .Include(b => b.Contributors)
    .AsSplitQuery()  // eine SQL-Abfrage je Collection statt JOIN-Kreuzprodukt
    .ToListAsync();
```

Nachteile: ein Roundtrip je Abfrage, keine Konsistenz zwischen den Abfragen (ggf. Snapshot-/Serializable-Transaktion), Ergebnisse werden gepuffert. Bei `Skip`/`Take` vor EF Core 10 eindeutig sortieren.

## 3. Compiled Queries (Hot Paths)

```csharp
private static readonly Func<AppDbContext, Guid, Task<User?>> GetUserById =
    EF.CompileAsyncQuery((AppDbContext ctx, Guid id) =>
        ctx.Users.AsNoTracking().FirstOrDefault(u => u.Id == id));

// Nutzung
var user = await GetUserById(context, userId);
```

## 4. Query Tags (Debugging)

```csharp
var users = await context.Users
    .TagWith("GetActiveUsers - UserService.cs:42")
    .Where(u => u.IsActive)
    .ToListAsync();
// Tag erscheint im SQL-Log → einfache Zuordnung
```

## 5. Index-Strategie

```csharp
// Häufige WHERE-Klausel → Index
builder.HasIndex(u => u.Email).IsUnique();

// Composite Index für Multi-Column-Queries
builder.HasIndex(o => new { o.UserId, o.CreatedAt });

// Filtered Index für Soft-Delete (Filter-SQL ist providerspezifisch, hier SQL Server)
builder.HasIndex(u => u.Email)
    .HasFilter("[IsDeleted] = 0");

// Covering Index (Include, SQL Server-Provider)
builder.HasIndex(u => u.LastName)
    .IncludeProperties(u => new { u.FirstName, u.Email });
```

## 6. Read/Write Separation

```csharp
// Separate DbContexte für Read und Write
services.AddDbContext<ReadDbContext>(o => o
    .UseSqlServer(config["ReadReplica"])
    .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));

services.AddDbContext<WriteDbContext>(o => o
    .UseSqlServer(config["Primary"]));
```
