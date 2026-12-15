---
name: app-architecture
description: ".NET Applikationsarchitektur — Modular Monolith, Microservices, Clean Architecture für Blazor, MAUI, ASP.NET Core; Solution-Layer-Design (Domain/App/Infra/Presentation Schichten, Abhängigkeitsregeln, Aspire AppHost, Modular-Monolith-Entscheidungen). USE FOR: designing layered architecture, deciding when to use monolith vs. services, structuring Aspire orchestration, structuring solutions. DO NOT USE FOR: Minimal API implementation (use api-design-patterns) or Aspire integration tests (use aspire-integration-testing)."
---

# 1. App-Architecture Skill

## 1.1 Übersicht

Fundierte Architekturentscheidungen für .NET-Projekte: Modular Monolith vs. Microservices, Schichten und Abhängigkeiten, Solution-Struktur. Details zu Blazor, MAUI, APIs und Aspire stehen in deren Skills (1.6).

## 1.2 Solution-Struktur

### 1.2.1 Layer-Trennung
- **Domain:** Entities, Value Objects, Aggregates, Domain Services; keine Infrastructure-Abhängigkeiten
- **Application:** Use Cases, DTOs, Service-Interfaces, Validation Pipelines, Event Publishing
- **Infrastructure:** EF Core, Repositories, externe Integrationen, Background Jobs, Caching
- **Presentation:** Blazor Components, Controllers, API-Endpoints, Authorization Policies
- **Shared:** Cross-Cutting Concerns, Extensions, Utilities

### 1.2.2 Abhängigkeits-Regeln
```
Presentation → Application → Domain
Infrastructure → (Domain, Application)
Shared → (alle Layer)
```
- Domain hat **keine** Abhängigkeiten zu anderen Layern
- Application kennt Infrastructure nur über Interfaces (Dependency Inversion)
- Circular Dependencies: **verboten**; mit Architecture Tests prüfen (z. B. NetArchTest)

### 1.2.3 Aspire AppHost
- Orchestrierungsprojekt für Entwicklung und Deployment, ServiceDefaults für gemeinsame Konfiguration
- Services referenzieren ihre Infrastruktur; Abhängigkeiten top-down (Web → API → DB/Cache), Start-Reihenfolge mit `WaitFor`

## 1.3 Architekturmuster

### 1.3.1 Modular Monolith empfehlen, wenn:
- Team < 10 Entwickler, einzelne Deployment-Einheit
- Module haben klare Bounded Contexts
- Gemeinsame Datenbank akzeptabel (logisch je Modul getrennt)
- Priorität: Einfachheit und Velocity

Modular Monolith = physisch ein Deployment, logisch getrennte Module mit schmalen Schnittstellen.

### 1.3.2 Microservices empfehlen, wenn:
- Unabhängiges Deployment erforderlich
- Unterschiedliche Skalierungsanforderungen oder Tech-Stacks je Service
- Mehrere autonome Teams mit Service-Ownership
- High-Availability-Anforderungen

## 1.4 Frontend-Entscheidungen
- Blazor: Render Mode je Seite bewusst wählen (Static SSR, Server, WASM, Auto)
- Components zwischen Blazor und MAUI über Razor Class Libraries teilen
- Platform-spezifischer Code über Partial Classes oder `#if ANDROID` / `IOS` / `WINDOWS`, Platform-Services per DI
- MAUI: MVVM mit Shell-Navigation

## 1.5 Workflow und Regeln

1. **Codebase scannen:** Existierende Patterns, Abhängigkeiten
2. **Anforderung verstehen:** Funktionale und nicht-funktionale Anforderungen
3. **Optionen präsentieren:** 2–3 Alternativen mit Vor-/Nachteilen
4. **Empfehlung geben:** Begründet mit konkreter Struktur
5. **Implementierung delegieren:** An dotnet-developer oder Spezialisten

- Architekturentscheidungen **begründet**, nicht dogmatisch
- Ist-Zustand berücksichtigen, Refactoring-Aufwand realistisch einschätzen
- YAGNI: nicht über-engineern
- Keine Implementierung, nur Architektur-Entscheidungen

## 1.6 Referenzen
- [references/solution-layers.md](references/solution-layers.md): lesen beim Schnitt der Schichten, Monolith-vs.-Services-Vergleich und AppHost-Beispiel
- Skills blazor-patterns, maui-patterns, api-design-patterns, aspire-architecture: lesen für Render Modes, MVVM, Endpoints und Versioning, AppHost-Integrationen
