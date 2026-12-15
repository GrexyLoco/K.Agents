---
name: efcore-patterns
description: "Entity Framework Core for .NET 10 — DbContext design, IEntityTypeConfiguration, Fluent API, migrations, seed data, query patterns (AsNoTracking, Include, projection); query performance (N+1 detection, compiled queries, split queries, query tags, index strategy: composite, filtered, covering; read/write DbContext separation). USE FOR: designing EF Core entities, creating migrations, writing optimized queries with Fluent API, diagnosing slow queries, optimizing EF Core performance, designing database indexes. DO NOT USE FOR: general database schema design (use database-engineer agent)."
---

# 1. EF Core Patterns

## 1.1 Entity-Konfiguration (Fluent API)
```csharp
public class UserConfiguration : IEntityTypeConfiguration<User>
{
    public void Configure(EntityTypeBuilder<User> builder)
    {
        builder.HasKey(u => u.Id);
        builder.Property(u => u.Email).IsRequired().HasMaxLength(256);
        builder.HasIndex(u => u.Email).IsUnique();
        builder.Property(u => u.CreatedAt).HasDefaultValueSql("GETUTCDATE()"); // SQL Server
        builder.OwnsOne(u => u.Address);
    }
}
```

## 1.2 Query-Patterns
```csharp
// Read-Only (immer AsNoTracking)
var users = await context.Users.AsNoTracking().TagWith("GetAllUsers").ToListAsync();

// Split Query bei mehreren Collection-Includes auf derselben Ebene
var orders = await context.Orders
    .Include(o => o.Items)
    .Include(o => o.Payments)
    .AsSplitQuery()
    .ToListAsync();

// Projection statt Full Entity
var dtos = await context.Users
    .Select(u => new UserDto(u.Id, u.Email, u.DisplayName))
    .ToListAsync();
```

## 1.3 Migration-Regeln
- Sprechende Namen: `AddUserEmailUniqueIndex`, nicht `Migration_001`
- `Down()` immer implementieren
- Seed Data über `HasData()` oder dedizierte Migration
- `dotnet ef database update` wendet nur ausstehende Migrationen an; für Deployments `dotnet ef migrations script --idempotent`
- Keine Datenverlust-Operationen ohne explizite Warnung

## 1.4 Performance-Checkliste
- [ ] `AsNoTracking()` bei allen Read-Only Queries
- [ ] Keine N+1 Queries (Include oder Projection)
- [ ] `AsSplitQuery()` bei mehreren Collection-Includes (Cartesian Explosion); Kosten: mehrere Roundtrips, keine Konsistenz ohne Transaktion
- [ ] Compiled Queries für häufig aufgerufene Abfragen
- [ ] Query Tags für Debugging
- [ ] Indexes für WHERE/ORDER BY Spalten
- [ ] `Select()` Projection statt volle Entities laden

## 1.5 Referenzen
- [references/performance.md](references/performance.md): lesen bei langsamen Queries, N+1-Verdacht, Index-Design, Compiled Queries oder getrennten Read/Write-Contexts
