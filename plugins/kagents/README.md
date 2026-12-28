# 1. K.Agents

**16 AI-Agents (15 spezialisierte + 1 Orchestrator) und 32 Skills** für .NET 10, C# 14, Blazor, MAUI, PowerShell Core, GitHub Actions und Azure.

## 1.1 Überblick

Kuratierte Sammlung von Custom Agents und Skills für VS Code Copilot, Visual Studio 2026 und Claude Code. Jeder Agent hat eine klar definierte Rolle mit Handoff-Buttons zur nahtlosen Zusammenarbeit.

## 1.2 Agents

### 1.2.1 Einstieg

| Agent | Beschreibung | Model |
|-------|-------------|-------|
| Orchestrator | Automatisches Routing — analysiert Aufgabe und delegiert sofort | Haiku |

### 1.2.2 Strategie & Planung

| Agent | Beschreibung | Model |
|-------|-------------|-------|
| Planning Agent | Feature-Planung → GitHub Issues/Milestones (legt über `gh` erst nach deiner Freigabe an; ohne Anmeldung gibt er die Texte aus) | Opus |
| App Architect | .NET/Blazor/MAUI Architektur, Modular Monolith | Opus |
| Automation Architect | CI/CD, Workflows, Release-Strategie | Opus |
| .NET Architect | .NET-Technologieauswahl, Refactoring-Pläne | Opus |

### 1.2.3 Implementierung

| Agent | Beschreibung | Model |
|-------|-------------|-------|
| .NET Developer | C# 14, Blazor, MAUI, APIs | Sonnet |
| PowerShell Engineer | Cross-Platform PS Core, GitHub Actions | Sonnet |
| Azure Specialist | Aspire, Monitoring + EU-Alternativen | Sonnet |
| Database Engineer | EF Core, Migrations, Performance | Sonnet |

### 1.2.4 Qualitätssicherung

| Agent | Beschreibung | Model |
|-------|-------------|-------|
| TUnit Tester | .NET Tests mit TUnit | Sonnet |
| Pester Tester | PowerShell Tests mit Pester 5.6 | Sonnet |
| Security Auditor | OWASP, Dependency Scanning | Sonnet |
| Code Reviewer | Patterns, Performance, Architektur | Opus |

### 1.2.5 Querschnitt

| Agent | Beschreibung | Model |
|-------|-------------|-------|
| Documentation | README, Changelog, API-Docs | Sonnet |
| Git Forensics | Blame, Bisect, Conventional Commits | Sonnet |
| Commit Messenger | Commit-Nachrichten formulieren und prüfen | Sonnet |

### 1.2.6 Werkzeuge und Modelle

Dieselben Agent-Dateien gelten für Copilot und Claude Code. Das Feld `tools` nennt deshalb beide Schreibweisen, `model` genau einen Claude-Code-Wert (`opus`, `sonnet`, `haiku`). Agents ohne `edit` haben kein Datei-Schreibwerkzeug. Zuordnung: [INSTALLATION.md](../../INSTALLATION.md#188-tool-namen-und-modelle).

In Claude Code heißen die Agents `kagents:<Name>`, z. B. `kagents:.NET Developer`.

## 1.3 Skills (32)

| Kategorie | Skills |
|-----------|--------|
| C# / .NET | `csharp-patterns`, `csharp-concurrency-patterns`, `api-design-patterns` |
| Blazor | `blazor-patterns`, `playwright-blazor-testing` |
| MAUI | `maui-patterns`, `maui-blazor-hybrid` |
| Aspire | `aspire-architecture`, `aspire-integration-testing` |
| EF Core | `efcore-patterns` |
| Testing | `tunit-patterns`, `pester-patterns` |
| CI/CD | `github-actions-patterns`, `github-actions-debugging` |
| PowerShell | `powershell-module-design` |
| Azure | `azure-monitoring` |
| Security | `security-audit` |
| Release | `release-notes-patterns`, `conventional-commits`, `releaseflow-domain`, `releaseflow-coding-patterns`, `releaseflow-train-status`, `releaseflow-conflict-fix`, `releaseflow-push` |
| Build | `dotnet-build-diagnosis`, `dotnet-aot-compat` |
| Architektur | `app-architecture` |
| VCS/Git | `git-forensics` |
| GitHub | `github-text` |
| Dokumentation | `documentation-patterns` |
| Setup | `init-project`, `setup-identity` |

### 1.3.1 Zusammengelegte Skills

Seit v1.23.0 (#318) sind 49 Skills auf 31 zusammengelegt. Die Inhalte der alten Skills stehen im neuen Skill, Details unter dessen `references/`.

| Alter Skill | Jetzt |
|-------------|-------|
| `readme-patterns` | `documentation-patterns` |
| `api-documentation` | `documentation-patterns` |
| `inline-documentation` | `documentation-patterns` |
| `changelog-automation` | `release-notes-patterns` |
| `release-management` | entfällt (widersprach ReleaseFlow); Changelog-Regeln in `release-notes-patterns` |
| `owasp-dotnet` | `security-audit` |
| `code-security-review` | `security-audit` |
| `dotnet-dependency-scanning` | `security-audit` |
| `github-actions-architecture` | `github-actions-patterns` |
| `github-actions-security` | `github-actions-patterns` |
| `automation-architecture` | `github-actions-patterns`, PowerShell-Modulteile in `powershell-module-design` |
| `powershell-module-publishing` | `powershell-module-design` |
| `maui-performance` | `maui-patterns` |
| `maui-hot-reload` | `maui-patterns` |
| `maui-accessibility` | `maui-patterns` |
| `database-performance` | `efcore-patterns` |
| `minimal-api-patterns` | `api-design-patterns` |
| `solution-layer-design` | `app-architecture` |

## 1.4 Tools

Ausführbare PowerShell-Scripts für KI-Agenten: deterministische ReleaseFlow-Steuerung, sicheres Schreiben nach GitHub (Skill `github-text`) und Geheimnisprüfung vor dem Commit (Skill `conventional-commits`).

| Tool | Beschreibung |
|------|-------------|
| `releaseflow/Get-ReleaseTrain` | Train-Status, Phase, erlaubte Branches, Milestone, blockierende Issues; enthält die eine Zug-Regel (Milestone + Draft + dev/release-Branch), die auch der Push-Guardrail nutzt; auf Wunsch einzelner Train (`-Version`) oder alle (`-All`) |
| `releaseflow/Invoke-ReleaseConflictFix` | ReleaseFlow-spezifischer Merge-Konflikt-Workflow |
| `github/Set-GhText` | Issue-, PR- und Kommentartext aus einer UTF-8-Datei schreiben, zurücklesen und vergleichen (neu, Kommentar, ersetzen, Zeilen einfügen); prüft Referenzlisten nach der ReleaseFlow-Regel; Phasen-Labels bei `-New -Labels` sind gesperrt (`-ProtectedLabels`) und werden zurückgelesen |
| `github/Set-GhRelation` | Blocker-Relationen und Labels setzen oder entfernen, idempotent und zurückgelesen; Phasen-Labels sind gesperrt (`-ProtectedLabels`) |
| `github/GhCommon` | gemeinsamer Code beider Werkzeuge (kein eigener Aufruf) |
| `security/Invoke-SecretScan` | prüft vorgemerkte Änderungen vor dem Commit mit GitLeaks auf Geheimnisse (Ersatz für die Push Protection); installiert nichts, die Ausgabe nennt nie das Geheimnis |

## 1.5 Skill-Mechanismus

Skills werden über zwei Mechanismen geladen:
- **`skills:` Frontmatter** (Claude Code): Automatisches Laden beim Agent-Start
- **Markdown-Links** im Agent-Body (VS Code Copilot): Via `## Skill-Referenzen` Sektion

Beide Mechanismen verwenden denselben `SKILL.md`-Inhalt — das Verhalten ist plattformunabhängig identisch.

## 1.6 Besonderheiten

- **TUnit** als .NET-Testframework (nicht xUnit/NUnit)
- **Pester 5.6.x** für PowerShell-Tests
- **ReleaseFlow-Integration** (K.Actions.ReleaseFlow Domänenwissen)
- **EU-Souveränitäts-Pflicht** beim Azure Specialist
- **Write-Host überall verboten** (auch CI-Scripts)
- **Deutsch** als Arbeitssprache für Doku, Issues, Commits

## 1.7 Copilot Chat Integration

K.Agents funktioniert am besten, wenn Copilot Chat weiss, wie es die CLIs und den Orchestrator nutzen soll.

### 1.7.1 Option A: Template kopieren (empfohlen)

```powershell
# Fuer ein einzelnes Repo
& (Join-Path $PSScriptRoot 'scripts' 'Setup-Instructions.ps1') -Path 'C:\repos\MeinProjekt'

# Global fuer alle Repos
& (Join-Path $PSScriptRoot 'scripts' 'Setup-Instructions.ps1')
```

Passe danach den Abschnitt `## Projekt-Kontext` in der installierten Datei an.

### 1.7.2 Option B: Manuell kopieren

```powershell
# Repo-spezifisch
Copy-Item (Join-Path $PSScriptRoot 'templates' 'copilot-instructions.md') `
          (Join-Path 'C:\repos\MeinProjekt' '.github' 'copilot-instructions.md')

# Global
Copy-Item (Join-Path $PSScriptRoot 'templates' 'copilot-instructions.md') `
          (Join-Path $env:USERPROFILE '.github' 'copilot-instructions.md')
```

### 1.7.3 Verifizieren

Nach Setup, frage Copilot Chat:
> "Welche CLIs und Agenten stehen dir zur Verfuegung?"

Die Antwort sollte Claude CLI, Copilot CLI und den Orchestrator erwaehnen.

## 1.8 MCP-Server

K.Agents bringt einen vorkonfigurierten MCP-Server mit. Bei Plugin-Installation wird er automatisch registriert.

### 1.8.1 Inkludierte MCPs

| MCP | Typ | Funktion | Genutzt von |
|-----|-----|----------|-------------|
| **Microsoft Learn** | HTTP | Offizielle MS/Azure Dokumentation, Code-Samples | `azure-specialist`, `database-engineer`, `dotnet-developer`, `powershell-engineer` |

Einen GitHub-MCP liefert das Plugin nicht mit. Für GitHub (Issues, PRs, Workflows) nutzen die Agents die `gh`-CLI.

### 1.8.2 MCP-Status pruefen

```bash
# Claude CLI
claude mcp list

# Copilot CLI
copilot mcp list
```

### 1.8.3 Manuell MCP hinzufuegen

Falls ein MCP nach Installation fehlt:

```bash
# Microsoft Learn (HTTP, keine lokale Installation noetig)
claude mcp add --transport http microsoftdocs https://learn.microsoft.com/api/mcp
```

### 1.8.4 GitHub-MCP selbst ergaenzen (optional)

Nach dem Update von 1.21 oder aelter verschwindet der fruehere GitHub-Server des Plugins. Wer ihn braucht, traegt ihn selbst ein. Der Token kommt aus der Umgebungsvariable `GITHUB_PERSONAL_ACCESS_TOKEN`, nie als Klartext in eine Datei oder den Befehl. Eintrag in der `.mcp.json` des Projekts (Claude Code ersetzt `${…}` beim Start):

```json
{
  "mcpServers": {
    "github": {
      "type": "http",
      "url": "https://api.githubcopilot.com/mcp/",
      "headers": { "Authorization": "Bearer ${GITHUB_PERSONAL_ACCESS_TOKEN}" }
    }
  }
}
```

Vollstaendige Anleitung, auch fuer VS Code: [INSTALLATION.md](../../INSTALLATION.md#162-mcp-server).

## 1.9 Logging & Audit-Trail

K.Agents notiert Blockaden und Umgehungen der Schutz-Hooks immer (ohne Befehlstext: nur Zeit, Sitzung, Ereignis, Werkzeug, Mustername). Das Protokoll jedes Werkzeugaufrufs ist standardmäßig aus und per Plugin-Einstellung `tool_logging` zuschaltbar. Ohne `CLAUDE_PLUGIN_DATA` (z. B. Copilot) wird nichts protokolliert.

Alle Prüfungen vor einem Aufruf laufen in einem PowerShell-Prozess (`hooks/pre_tool_use.ps1`). Kann der `secret-scanner` nicht prüfen, blockiert er jeden Aufruf. Die übrigen Wächter blockieren dann nur, wenn ihre schnelle Vorprüfung anschlägt (riskantes Wort im Befehl, `git push` oder `gh pr …`, Schreiben einer `.ps1`-Datei). Die Antwort nennt den Grund.

> **Ohne PowerShell 7.4 ist jeder Werkzeugaufruf gesperrt (ab Claude Code 2.1.295).** Fehlt `pwsh`, ist es älter als 7.4 oder ist `pre_tool_use.ps1` selbst nicht vorhanden oder defekt, kann keine Prüfung laufen. `hooks/hooks.json` setzt dafür `"onFailure": "block"`: Claude Code blockiert dann den Aufruf, statt ihn ungeprüft auszuführen. Dasselbe gilt, wenn der Hook sein Zeitlimit von 180 Sekunden erreicht ([Quelle](https://code.claude.com/docs/en/hooks#block-the-action-when-a-hook-fails)). Die Meldung enthält `blocking because onFailure is "block"`.
>
> **Weg zurück:** PowerShell 7.4 oder neuer installieren, oder das Plugin abschalten: im Terminal mit `claude plugin disable kagents@kagents` (Plugin-Id wie in `/plugin` angezeigt) oder im Dialog `/plugin` der laufenden Sitzung, denn ein Slash-Befehl ist kein Werkzeugaufruf. Danach eine neue Sitzung starten.
>
> Claude Code vor 2.1.295 kennt das Feld nicht und verhält sich wie bisher: Ohne `pwsh` oder nach dem Zeitlimit geht der Aufruf ungeprüft durch. Copilot CLI (geprüft mit 1.0.47) verwirft das Feld und übernimmt das Zeitlimit (sonst 30 Sekunden); laut seiner Dokumentation sperrt dort ein Hook-Fehler den Aufruf ohnehin, ein Zeitlimit lässt ihn durch ([Copilot Hooks](https://docs.github.com/en/copilot/reference/hooks-reference)). VS Code ist nicht in einer echten Sitzung geprüft; seine Dokumentation nennt `onFailure` nicht ([VS Code Hooks](https://code.visualstudio.com/docs/copilot/customization/hooks)).

### 1.9.1 Log-Verzeichnis

```
${CLAUDE_PLUGIN_DATA}/logs/
├── 2026-04-05.jsonl
├── 2026-04-06.jsonl
└── ...
```

Format: **JSONL** — eine JSON-Zeile pro Event, ein File pro Tag.

### 1.9.2 Events

Immer notiert (ohne Befehlstext, Dateipfad oder Inhalt; nur `timestamp`, `session_id`, `event`, `tool_name`, optional `pattern_name`):

| Event | Trigger |
|-------|---------|
| `destructive_guard_block` / `destructive_guard_bypass` | destructive-command-guard blockiert (Mustername) / Bypass genutzt |
| `secret_scanner_block` / `secret_scanner_bypass` | secret-scanner blockiert (Mustername) / Bypass genutzt |
| `releaseflow_guardrail_block` / `releaseflow_guardrail_bypass` | releaseflow-guardrail blockiert (Check-Name) / Bypass genutzt |
| `lint_guard_block` / `lint_guard_bypass` | crossplatform-lint-guard blockiert (Regelname) / Bypass genutzt |

Nur mit `tool_logging` = `true` (enthält Auszüge der Eingaben, gekürzt auf 200 Zeichen, bekannte Secret-Muster geschwärzt; Commit-Nummern bleiben lesbar, wo der secret-scanner sie erlaubt):

| Event | Trigger |
|-------|---------|
| `pre_tool_use` | vor jedem Werkzeugaufruf (Bash, PowerShell, Write, Edit, NotebookEdit) |
| `post_tool_use` / `post_tool_use_failure` | nach dem Aufruf, Erfolg bzw. Fehler |
| `session_summary` | beim Wechsel der Sitzung, Zusammenfassung der vorigen |

### 1.9.3 Log analysieren

`CLAUDE_PLUGIN_DATA` ist nur in den Hook-Prozessen gesetzt, nicht in der eigenen Shell. Vorher selbst setzen, z. B. auf den dokumentierten Ort `~/.claude/plugins/data/<plugin-id>/`:

```powershell
$env:CLAUDE_PLUGIN_DATA = Join-Path $HOME '.claude' 'plugins' 'data' '<plugin-id>'

# Alle Blockaden
Get-Content (Join-Path $env:CLAUDE_PLUGIN_DATA 'logs' '*.jsonl') |
    ConvertFrom-Json |
    Where-Object { $_.event -like '*_block' }

# Haeufigkeit pro Muster
Get-Content (Join-Path $env:CLAUDE_PLUGIN_DATA 'logs' '*.jsonl') |
    ConvertFrom-Json |
    Group-Object pattern_name |
    Sort-Object Count -Descending
```

### 1.9.4 Log-Rotation

Beim Sitzungsstart werden `*.jsonl` älter als `log_retention_days` (Standard 14, höchstens 365) gelöscht. Manuell (mit gesetztem `CLAUDE_PLUGIN_DATA`, siehe oben; `<Plugin-Ordner>` ist der Installationsordner des Plugins unter `~/.claude/plugins/cache/`):

```powershell
& '<Plugin-Ordner>/tools/cleanup-logs.ps1' -RetentionDays 14
```

## 1.10 ReleaseFlow-Guardrail

K.Agents schuetzt den [K.Actions.ReleaseFlow](https://github.com/GrexyLoco/K.Actions.ReleaseFlow)-Prozess
automatisch via PreToolUse-Hook. Der Guardrail blockiert direkte `master`/`main`-Merges und PRs von `feature/*`
nach `release/v*`, die den Branching-Prozess umgehen wuerden.

### 1.10.1 Geschuetzte Kommandos

| Kommando | Geprueft | Erlaubt |
|----------|----------|---------|
| `gh pr create --base master` | Head-Branch muss `release/v*` sein (ausgecheckter Branch und ein festes `--head`) | Nur Stable-PRs |
| `gh pr create --base release/vX.Y.Z` | Head-Branch (festes `--head`, sonst der ausgecheckte) darf nicht `feature/*` sein (#341) | `fix/*` (Beta-Fix), `dev/v*` (Freeze-Promotion); `feature/*` geht nach `dev/vX.Y.Z` |
| `gh pr create` (ohne `--base`) | Warnung: Default-Target koennte master sein | Explizit `--base` setzen (nur in Repos ohne `auto-pr.yml`, auf Befehl des Users) |
| `gh pr merge` | Ziel des PR (Nummer, URL oder Branch, sonst der PR des aktuellen Branches) | Ziel nicht `master`/`main`, oder Head des PR `release/vX.Y.Z` aus demselben Repo (ohne festes Ziel: Aufruf von `release/v*`). Steht das Ziel in einer Variable oder ist es nicht abfragbar, blockiert der Aufruf. Ein PR von `feature/*` nach `release/v*` blockiert (#341): bei festem Ziel zählt der Head des PR, sonst der ausgecheckte Branch |
| `git push` auf `feature/*` oder `fix/*` | Es muss ein aktiver Release-Train existieren | Nur mit aktivem Train; nach dem Freeze nur `fix/*` |

> **Hinweis:** In ReleaseFlow-Repos legt `auto-pr.yml` den PR fuer `feature/*` und `fix/*` beim Push an
> (Retry: `gh workflow run auto-pr.yml --ref <branch>`). `gh pr create` ist nur die Ausnahme fuer Repos
> ohne `auto-pr.yml` und nur auf ausdruecklichen Befehl des Users.

Geprüft werden nur Befehle, die ausgeführt würden, in Bash und PowerShell: auch hinter `&&`, in `$( )`, in
`bash -c "…"` und mit Optionen davor (`gh -R owner/repo pr create`, `git -C <pfad> push`). Bei `git -C <pfad>` zählen
Repo und Branch dieses Pfads, wenn er fest angegeben ist und existiert. `--base x`, `--base=x` und `-B x` sind gleichwertig.

Bei `git push` zählen die Branches, auf die der Befehl schiebt: `feature/x`, `HEAD:feature/x`, `+quelle:ziel`, bei `--all` und
`--mirror` alle lokalen. Ohne Angabe zählt der ausgecheckte Branch. Variablen löst der Guardrail hier nicht auf, auch nicht mit
festem Wert (`$b = 'feature/x'; git push origin $b`): dann zählt ebenfalls der ausgecheckte. Geht der Push nicht auf `feature/*`
oder `fix/*` (`HEAD:release/vX.Y.Z`), zählt der Branch, aus dem er kommt. Das Löschen eines Branches (`--delete`, `:feature/x`)
ist kein Push.

> **Wichtig:** Einen Push auf `master` oder `main` (`git push origin main`) hält der Guardrail nicht auf. Diese Branches muss ein
> GitHub-Ruleset schützen.

`gh pr merge` wird im selben Repo geprüft, das auch `gh` nähme: `--repo` vor `GH_REPO` (aus der Umgebung oder im Befehl
gesetzt) vor dem Repo im Arbeitsordner. Kann der Guardrail den Wert nicht lesen (Variable, Zuweisung in einem `if`), blockiert
der Merge; mit festem `--repo owner/name` passiert das nicht.
Bei festem Ziel (Nummer, URL oder Branch) entscheidet der Head des PR, nicht der Branch im Arbeitsordner: Ein PR
`release/vX.Y.Z` → `master` aus demselben Repo darf gemergt werden; ein PR von `feature/*`, `fix/*` oder `dev/v*` oder aus einem
Fork nach `master` bleibt blockiert, auch wenn `release/v*` ausgecheckt ist (#348). Ist der PR nicht abfragbar, blockiert der Merge,
außer im Arbeitsordner ist `release/v*` ausgecheckt.

Text blockiert nicht: Suchmuster (`rg "gh pr create"`), Commit-Nachrichten, `--body` und `--title`, Heredocs, Kommentare.
Zwei Ausnahmen, in denen wie früher der ganze Text zählt: Der Befehl ist nicht sicher lesbar (offene Anführungszeichen,
Befehl aus einer Variable), oder ein unbekanntes Programm bzw. eine Skriptdatei könnte den Text ausführen
(`npx x "git push"`).
Beispiel (#350): Ein Skript bekommt einen Titel, der `gh pr merge` nennt (`./Set-GhText.ps1 -Titel '… bei gh pr merge …'`). Der
Wächter blockiert vorsichtshalber, und die Meldung sagt dann, dass der Text nur als Argument steht: Text umformulieren oder aus
einer Datei lesen lassen (beim Titel: `-Titel <datei>`).

### 1.10.2 ReleaseFlow-Branching-Modell

```
feature/* oder fix/*  →  dev/vX.Y.Z  →  release/vX.Y.Z  →  master
```

### 1.10.3 Repo-Erkennung

Der Guardrail ist nur aktiv in Repos, die ReleaseFlow verwenden. Erkennungs-Marker:

- `.releaseflow` Datei im Repo-Root
- `releaseflow.json` Datei im Repo-Root oder `.github/releaseflow.json`
- `action.yml` mit `K.Actions.ReleaseFlow`-Referenz
- `.github/workflows/*.yml` mit `K.Actions.ReleaseFlow`-Referenz

Der Arbeitsordner darf ein Unterordner sein, es zählt der Stammordner des Repos.

### 1.10.4 Break-Glass

Wenn ein direkter Master-Merge beabsichtigt ist (z.B. Hotfix ausserhalb ReleaseFlow), kann der
Guardrail mit der Umgebungsvariable `RELEASEFLOW_BYPASS=1` umgangen werden:

```powershell
# Break-Glass aktivieren (nur fuer aktuelle Shell-Session)
$env:RELEASEFLOW_BYPASS = '1'

# Kommando ausfuehren
gh pr create --base master --title 'Emergency Fix'

# Break-Glass danach deaktivieren
Remove-Item Env:RELEASEFLOW_BYPASS
```

> **Hinweis:** Jede Bypass-Nutzung wird ins Audit-Log geschrieben (`event: releaseflow_guardrail_bypass`).

### 1.10.5 Guardrail deaktivieren

Der Guardrail ist Teil der K.Agents Hooks. Wer die Hooks ohne Plugin nutzt, trägt sie mit `tools/Install-Hooks.ps1` ein (alle Wächter aus `hooks/hooks.json`, ohne Protokoll; bei aktivem Plugin nur mit `-Force`) und entfernt sie per Uninstall-Script, dann alle Wächter zusammen. `Uninstall-Hooks.ps1` und `Install-Hooks.ps1 -Uninstall` verwenden dieselbe Logik und entfernen nur K.Agents-Hooks (eigene Hook-Skripte aus einem Ordner `…/kagents/hooks` bzw. `…/kagents/<Version>/hooks` (auch `k-agents`/`k_agents`) oder dem Hooks-Ordner der Installation); fremde Hooks und Einstellungen bleiben erhalten, nicht eindeutig zuordenbare Einträge werden behalten und genannt. `-WhatIf` zeigt vorab, was entfernt würde (nur bei `Uninstall-Hooks.ps1`):

```powershell
& (Join-Path $PSScriptRoot 'tools' 'Uninstall-Hooks.ps1')
```

## 1.11 Lizenz

MIT — Siehe [LICENSE](../../LICENSE) für Details.
