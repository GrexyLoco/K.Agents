# 1. Installation & Setup

## 1.1 Überblick: Wie kommen die Agents in dein Projekt?

Es gibt **vier Installationswege** mit unterschiedlichen Eigenschaften:

| Methode | Scope | Automatische Updates | Multi-Repo | Empfohlen für |
|---------|-------|---------------------|------------|--------------|
| **Plugin Marketplace** | User-global | Ja (`/plugin update`) | ✅ Einmal installieren, überall nutzen | Empfohlen |
| **VS Code Settings** | User-global | Ja (VS Code Marketplace-Sync) | ✅ Einmal konfigurieren, überall nutzen | Empfohlen |
| **Claude Code (CLI + Extension)** | User-global | Ja (`/plugin update`) | ✅ Einmal installieren, überall nutzen | Empfohlen |
| **Manuelle Kopie** | Pro Repo | Nein (manuell) | ❌ Pro Repo kopieren | Isolierte Projekte |

---

## 1.2 Methode 1: Plugin Marketplace (Copilot CLI / Claude Code)

**Funktionsprinzip:** Du registrierst dieses Repo als „Marketplace" — eine Art privater App Store für AI-Customizations. Die `marketplace.json` sagt dem Tool, welche Plugins verfügbar sind. Die `plugin.json` in jedem Plugin definiert welche Agents, Skills, Hooks etc. enthalten sind.

> **Offizielle Dokumentation:**
> - [Agent Plugins in VS Code (Preview)](https://code.visualstudio.com/docs/copilot/customization/agent-plugins) — Microsoft
> - [Creating Agent Plugins for VS Code and Copilot CLI](https://www.kenmuse.com/blog/creating-agent-plugins-for-vs-code-and-copilot-cli/) — Ken Muse
> - [Extend your coding agent with .NET Skills](https://devblogs.microsoft.com/dotnet/extend-your-coding-agent-with-dotnet-skills/) — .NET Blog (Microsoft)

### 1.2.1 Einrichtung via Copilot CLI

Die folgenden Befehle sind **Slash-Commands** die im **Copilot CLI-Prompt** ausgeführt werden — nicht in PowerShell oder Bash.

```bash
# 1. Copilot CLI starten (das hier ist der einzige Terminal-Befehl)
#    In PowerShell, Bash oder einem beliebigen Terminal:
copilot

# 2. Im Copilot CLI-Prompt (nicht im Terminal!):
/plugin marketplace add GrexyLoco/K.Agents

# 3. Plugin installieren:
/plugin install kagents@kagents

# 4. Prüfen:
/skills
/agents
```

### 1.2.2 Einrichtung via Claude Code

Die folgenden Befehle werden im **Claude Code CLI-Prompt** ausgeführt — nicht in PowerShell oder Bash.

```bash
# 1. Claude Code starten (das hier ist der einzige Terminal-Befehl)
#    In PowerShell, Bash oder einem beliebigen Terminal:
claude

# 2. Im Claude Code Prompt (nicht im Terminal!):
/plugin marketplace add GrexyLoco/K.Agents

# 3. Plugin installieren:
/plugin install kagents@kagents

# 4. Prüfen:
/skills
/agents
```

### 1.2.3 Update

Im **Copilot CLI- oder Claude Code-Prompt** (nicht im Terminal):

```
# Marketplace-Index aktualisieren
/plugin marketplace update kagents

# Plugin auf neueste Version bringen
/plugin update kagents@kagents
```

#### Upgrade von v1.22.0

Vier Dinge ändern sich:

**1. 18 alte Skill-Namen gibt es nicht mehr.** Statt 49 sind es jetzt 31 Skills. Die Inhalte stehen in anderen Skills, nur `release-management` entfällt. Welcher Name wohin gehört, zeigt die Tabelle [Zusammengelegte Skills](plugins/kagents/README.md#131-zusammengelegte-skills). Steht ein alter Name in eigenen Agents (`skills:`), in eigenen Anweisungen oder in Aufrufen wie `/kagents:readme-patterns`, trage den neuen ein.

**2. Ohne PowerShell 7.4 sperrt Claude Code jeden Werkzeugaufruf.** Das gilt ab Claude Code 2.1.295, auch für `Read` und `Edit`. Gesperrt wird, wenn die Prüfung vor dem Aufruf nicht starten kann (`pwsh` fehlt oder ist älter als 7.4), abstürzt oder länger als 180 Sekunden braucht. Prüfe vor dem Update mit `pwsh --version`. Der Weg zurück steht unter [Guards (PreToolUse)](#guards-pretooluse). Ältere Versionen von Claude Code verhalten sich wie bisher: Der Aufruf läuft dann ungeprüft weiter, nach einem Zeitlimit jetzt schon nach 180 statt 600 Sekunden.

**3. Der ReleaseFlow-Wächter beurteilt bei `git push` den Branch aus dem Befehl.** Bisher zählte immer der ausgecheckte Branch.

- Neu geprüft: `git push origin feature/x`, auch wenn gerade ein anderer Branch ausgecheckt ist. Ohne aktiven Release-Train wird der Push blockiert, nach dem Freeze für `feature/*` auch mit Train. Bei `--all` und `--mirror` zählen alle lokalen Branches.
- Nicht mehr aufgehalten, wenn ein `feature/*`- oder `fix/*`-Branch ausgecheckt ist: `git push origin main` und das Löschen eines Branches auf GitHub (`git push origin --delete feature/x`). Schütze `master` und `main` mit einem GitHub-Ruleset.
- Unverändert: Nennt der Befehl keinen Branch, zählt der ausgecheckte.

**4. Kopierte Skills brauchen einen eigenen Schritt.**

- Visual Studio: Nimm `Update-KAgentsVS.ps1` ([Update](#184-update)).
- Von Hand kopiert (`.github/skills/`, `.claude/skills/` oder `%USERPROFILE%\.github\skills\`): Lösche zuerst die 18 alten Ordner aus der Tabelle, dann kopiere neu. Das Kopieren allein lässt sie liegen. Prüfe vorher, ob ein Ordner mit so einem Namen dein eigener ist.

### 1.2.4 Multi-Repo-Verhalten

**Plugins werden auf User-Level installiert, nicht pro Workspace.** Das bedeutet:

- Du installierst das Plugin **einmal** und es ist in **allen** Workspaces verfügbar
- Bei einem Workspace mit 10 Repos haben alle Repos Zugriff auf die gleichen Agents und Skills
- Kein doppelter Token-Verbrauch, kein doppeltes Setup

### 1.2.5 Token-Verbrauch (Context Window)

Skills verwenden **Progressive Disclosure** — ein dreistufiges Ladesystem:

1. **Discovery (immer geladen):** Nur `name` und `description` aus dem YAML-Frontmatter jedes Skills. Alle 32 Beschreibungen zusammen haben höchstens 8.000 Zeichen; die CI prüft das.
2. **Instructions (bei Bedarf):** Der vollständige SKILL.md-Body wird erst geladen, wenn Copilot erkennt, dass der Skill für die aktuelle Aufgabe relevant ist.
3. **Resources (bei Bedarf):** Zusätzliche Dateien im Skill-Ordner (Scripts, Templates) werden nur geladen, wenn der Skill sie referenziert.

**In der Praxis:** Bei einem typischen Prompt werden 1–3 Skills geladen, nicht alle 32. Dauerhaft im Kontext stehen nur Namen und Beschreibungen.

> **Quelle:** [Agent Skills in VS Code](https://code.visualstudio.com/docs/copilot/customization/agent-skills) — *"This three-level loading system means you can install many skills without consuming context. Copilot loads only what is relevant for each task."*

---

## 1.3 Methode 2: VS Code Settings (VS Code Insiders / Stable)

**Funktionsprinzip:** Du trägst das Repo als Marketplace-URL in deine VS Code User Settings ein. VS Code erkennt die `marketplace.json` und bietet die Plugins zur Installation an — ähnlich wie VS Code Extensions.

> **Voraussetzung:** Preview-Feature aktivieren.

### 1.3.1 Einrichtung

Alles in **VS Code** (kein Terminal nötig):

1. VS Code Settings öffnen (`Ctrl+,`)
2. Nach `chat.plugins.enabled` suchen → auf `true` setzen
3. Nach `chat.plugins.marketplaces` suchen → Array ergänzen:

```json
// settings.json (User-Level, nicht Workspace!)
// Öffnen via: Ctrl+Shift+P → "Preferences: Open User Settings (JSON)"
{
  "chat.plugins.enabled": true,
  "chat.plugins.marketplaces": [
    "GrexyLoco/K.Agents"
  ]
}
```

4. Extensions-Sidebar öffnen (`Ctrl+Shift+X`) → `@agentPlugins` in die Suche eingeben
5. `kagents` auswählen und installieren

### 1.3.2 Wichtige Hinweise

- Die Marketplace-Einstellung **muss auf User-Level** stehen, nicht in Workspace Settings
- In Dev Containern funktioniert die Marketplace-Registrierung aktuell nicht zuverlässig
- Einmal installiert, sind die Plugins in **allen Workspaces** verfügbar

> **Quelle:** [Agent Plugins in VS Code](https://code.visualstudio.com/docs/copilot/customization/agent-plugins) — *"By default, VS Code discovers plugins from copilot-plugins and awesome-copilot. You can add additional marketplaces with the chat.plugins.marketplaces setting."*

---

## 1.4 Methode 3: Manuelle Kopie (Repo-Level)

**Funktionsprinzip:** Die Dateien werden direkt in das `.github/`-Verzeichnis des Consumer-Repos kopiert. VS Code erkennt `.github/agents/` und `.github/skills/` automatisch.

> **Offizielle Dokumentation:**
> - [Custom Agents in VS Code](https://code.visualstudio.com/docs/copilot/customization/custom-agents)
> - [Agent Skills in VS Code](https://code.visualstudio.com/docs/copilot/customization/agent-skills)
> - [Custom Instructions](https://code.visualstudio.com/docs/copilot/customization/custom-instructions)

### 1.4.1 Manuell kopieren

Im **Terminal** (PowerShell Core / Bash):

```bash
# Einmal klonen (beliebiges Verzeichnis)
git clone https://github.com/GrexyLoco/K.Agents.git ~/K.Agents

# In jedes Consumer-Repo kopieren (im Verzeichnis des Consumer-Repos ausführen)
cp -r ~/K.Agents/plugins/kagents/agents/* .github/agents/
cp -r ~/K.Agents/plugins/kagents/skills/* .github/skills/
cp ~/K.Agents/AGENTS.md ./AGENTS.md
cp ~/K.Agents/.github/copilot-instructions.md .github/copilot-instructions.md
```

### 1.4.2 Multi-Repo bei manueller Kopie

Bei einem Workspace mit 10 Repos musst du die Dateien in **jedes Repo** kopieren. Das ist der Hauptnachteil gegenüber der Plugin-Methode.

**Alternativ:** Nutze VS Code Settings um einen zentralen Ordner zu definieren (in **VS Code Settings**, nicht im Terminal):

```json
// settings.json (User-Level)
// Öffnen via: Ctrl+Shift+P → "Preferences: Open User Settings (JSON)"
{
  "chat.agentFilesLocations": [
    "~/K.Agents/plugins/kagents/agents"
  ],
  "chat.agentSkillsLocations": [
    "~/K.Agents/plugins/kagents/skills"
  ]
}
```

So werden die Agents und Skills aus dem zentralen K.Agents-Ordner geladen, ohne in jedes Repo zu kopieren.

> **Quelle:** [Custom Agents in VS Code](https://code.visualstudio.com/docs/copilot/customization/custom-agents) — *"You can configure additional file locations for workspace custom agent files with the chat.agentFilesLocations setting."*

---

## 1.5 Methode 4: Claude Code (CLI + VS Code Extension)

Im **Terminal** (PowerShell Core / Bash):

```bash
# Claude Code starten
claude
```

Dann im **Claude Code Prompt** (nicht im Terminal):

```
# Plugin Marketplace
/plugin marketplace add GrexyLoco/K.Agents
/plugin install kagents@kagents
```

Oder manuell im **Terminal**:

```bash
cp -r .github/agents/* .claude/agents/
cp -r .github/skills/* .claude/skills/
```

### 1.5.1 Claude Code Extension (VS Code)

Alles in **VS Code**:

1. Extension-Ansicht oeffnen (`Ctrl+Shift+X`) und nach `Claude Code` suchen
2. Extension `anthropic.claude-code` installieren
3. Claude-Panel oeffnen und anmelden
4. Plugin-Dialog oeffnen (`/plugins`) und `kagents@kagents` installieren

Die Extension nutzt dieselbe Plugin-Basis wie die Claude CLI. Installierte Plugins und Marketplaces sind zwischen CLI und Extension synchron.

> **Offizielle Dokumentation:**
> - [Claude Code Sub-Agents](https://code.claude.com/docs/en/sub-agents)
> - [Claude Code Skills](https://code.claude.com/docs/en/skills)

---

## 1.6 Was das Plugin mitliefert

Neben Agents und Skills liefert das Plugin auch **Hooks** und **MCP-Server** automatisch aus. Diese müssen nicht separat konfiguriert werden.

### 1.6.1 Hooks (Guards & Audit-Trail)

Das Plugin registriert **Guards** (präventive Prüfungen vor einem Tool-Aufruf) und **Lifecycle-Hooks** (Aufräumen beim Sitzungsstart, Logging nach Shell- und Schreib-Aufrufen; das Protokoll jedes Aufrufs ist standardmäßig aus).

#### Guards (PreToolUse)

`hooks.json` hat dafür genau einen Eintrag ohne Matcher: `pre_tool_use.ps1`. Er führt alle Prüfungen in **einem** PowerShell-Prozess aus, entscheidet nach dem Werkzeug, welche Guards prüfen, und gibt höchstens eine Antwort (bei mehreren Blockaden mit allen Begründungen). Jeder Guard bleibt eine eigene Datei und lässt sich weiterhin allein starten. Ein Befehl im Werkzeug `Monitor` wird wie `Bash` geprüft.

Kann ein Guard nicht prüfen (Datei fehlt oder ist defekt, Fehler), prüfen die übrigen trotzdem:

- Der `secret-scanner` blockiert dann jeden Aufruf.
- Die anderen Guards blockieren nur, wenn ihre schnelle Vorprüfung anschlägt: ein riskantes Wort im Befehl, `git push` oder `gh pr …`, das Schreiben einer `.ps1`-Datei. Harmlose Aufrufe laufen weiter.
- Ist die Eingabe nicht lesbar, blockiert der Aufruf immer.
- Die Antwort nennt den Grund. Liegt es an einer Datei des Plugins, nennt sie auch alle fehlenden oder defekten Dateien und die Bypass-Variablen, die zusammen die Blockade aufheben.

**Fällt der Hook selbst aus, ist der Aufruf blockiert (ab Claude Code 2.1.295).** Fehlt `pwsh`, ist es älter als 7.4 oder ist `pre_tool_use.ps1` selbst nicht vorhanden oder defekt, kann keine Prüfung laufen. Der Eintrag in `hooks.json` setzt `"onFailure": "block"` und ein Zeitlimit von 180 Sekunden (statt der voreingestellten 600): Startet der Hook nicht, endet er mit einem anderen Exitcode als 0 oder 2, liefert er unlesbare Ausgabe oder erreicht er das Zeitlimit, blockiert Claude Code den Aufruf. Die Meldung enthält `blocking because onFailure is "block"` ([Quelle](https://code.claude.com/docs/en/hooks#block-the-action-when-a-hook-fails)).

> **Folge: Ohne PowerShell 7.4 ist jeder Werkzeugaufruf gesperrt**, auch `Read` und `Edit`. Weg zurück:
>
> - PowerShell 7.4 oder neuer installieren ([Anleitung](https://learn.microsoft.com/powershell/scripting/install/installing-powershell)), dann eine neue Sitzung starten.
> - Oder das Plugin abschalten: im Terminal `claude plugin disable kagents@kagents` (Plugin-Id wie in `/plugin` angezeigt) oder in der laufenden Sitzung über den Dialog `/plugin`; ein Slash-Befehl ist kein Werkzeugaufruf und wird nicht gesperrt. Danach eine neue Sitzung starten.
> - Über `Install-Hooks.ps1` eingetragene Hooks lassen sich ohne `pwsh` nicht mit `Uninstall-Hooks.ps1` entfernen: In `~/.claude/settings.json` (bzw. `.claude/settings.json` des Projekts) unter `hooks.PreToolUse` den Eintrag mit `pre_tool_use.ps1` von Hand löschen.

Andere Umgebungen:

- **Claude Code vor 2.1.295** kennt `onFailure` nicht und lädt die Datei trotzdem. Es verhält sich wie in v1.22.0: Ohne `pwsh` oder bei fehlender `pre_tool_use.ps1` meldet es höchstens einen Hook-Fehler und führt den Aufruf ungeprüft aus; nach dem Zeitlimit (jetzt 180 statt 600 Sekunden) ebenso.
- **Copilot CLI** (geprüft mit 1.0.47): Ihr Parser akzeptiert die Datei, verwirft `onFailure` und übernimmt `timeout` als Zeitlimit von 180 Sekunden (sonst 30). Laut [Copilot Hooks](https://docs.github.com/en/copilot/reference/hooks-reference) verweigert ein abgestürzter Hook oder ein Exitcode ungleich 0 den Aufruf dort ohnehin; ein Zeitlimit lässt ihn immer durch.
- **VS Code** ist nicht in einer echten Sitzung geprüft. Seine [Hook-Dokumentation](https://code.visualstudio.com/docs/copilot/customization/hooks) nennt `onFailure` nicht, beschreibt das Zeitlimit als `timeoutSec` und verweist für Exitcodes und Zeitlimit auf die Regeln der Copilot-Referenz.

| Guard | Werkzeuge | Prüft | Break-Glass |
|-------|---------|-------|-------------|
| `secret-scanner.ps1` | — (alle Tools) | Secrets/Tokens im Tool-Input (API-Keys, GitHub-Token der Präfixe `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` auch im langen App-Token-Format, Passwörter, Zertifikate; in den Shell-Werkzeugen zusätzlich Hexfolgen ab 40 Zeichen. Genau 40 oder 64 Zeichen sind erlaubt, wenn sie erkennbar eine Commit-Nummer oder Prüfsumme sind: in `git`- und `gh`-Befehlen, hinter `sha=`, `ref=`, `sha256:` u. ä., in Pfaden wie `owner/repo@…` und `/commit/…`, bei `sha256sum` und `Get-FileHash`. `token=…`, `--token …`, `Authorization: Bearer …` und `https://user:…@host` blockieren immer) | `KAGENTS_SECRET_BYPASS=1` |
| `destructive-command-guard.ps1` | `Bash\|PowerShell` | Destruktive Shell-Kommandos (`rm -rf` auf Wurzel, Laufwerk, Heimat-, persönliche und Systemordner, `git push --force` auch als `-f` oder `+branch`, `git reset --hard` auch mit `git -C`, `git clean -f`, `find -delete` und `find … \| xargs rm` auf geschützte Ordner, `chmod 777` auch als `u=rwx,g=rwx,o=rwx`, `Format-Volume`, `DROP TABLE` etc.; Text von Datenbefehlen wie `grep`, `echo`, `git commit` oder `gh` zählt nicht, außer der Befehl enthält etwas, das Text ausführt (`bash`, `eval`, `ssh`, Skriptdatei …), oder gibt ihn an ein anderes Programm weiter; im PowerShell-Werkzeug zusätzlich `Remove-Item -Recurse -Force` und `[IO.Directory]::Delete(…, $true)` auf dieselben Ordner, auch wenn das Ziel als fester Wert in einer Variable, Schleife oder beim Splatting steht; Text, der dort nur in eine Datei geschrieben wird, zählt nicht) | `KAGENTS_DESTRUCTIVE_BYPASS=1` |
| `releaseflow-guardrail.ps1` | `Bash\|PowerShell` | Direkte `gh pr create/merge` auf master ohne ReleaseFlow-Pfad; `git push` auf `feature/*` und `fix/*` ohne aktiven Release-Train, nach dem Freeze auch `feature/*` mit Train. Es zählt der Branch aus dem Befehl (`git push origin feature/x`), ohne Angabe oder mit einer Variable der ausgecheckte; das Löschen eines Branches zählt nicht. Pushes auf `master`/`main` hält nicht dieser Hook auf, sondern ein GitHub-Ruleset. Das gilt auch in Unterordnern des Repos. Es zählen nur Befehle, die ausgeführt würden, auch `git -C <pfad> push` und `bash -c "…"`; bloßer Text (Suchmuster, Commit-Nachricht, Vorgangstext) blockiert nicht | `RELEASEFLOW_BYPASS=1` |
| `crossplatform-lint-guard.ps1` | `Write` | Cross-Platform-Probleme in `.ps1`-Dateien (`Write-Host`, Hardcoded-Pfade etc.) | `KAGENTS_LINT_BYPASS=1` |
| `pre_tool_call.ps1` | `Bash\|PowerShell\|Write\|Edit\|NotebookEdit` | Kein Block — Logging + Session-Wechsel-Erkennung (Session Summary) | — |

#### Lifecycle-Hooks

| Hook | Event (Matcher) | Funktion |
|------|-----------------|----------|
| `session_start.ps1` | `SessionStart` | Löscht Protokolle, die älter als `log_retention_days` sind (ohne `CLAUDE_PLUGIN_DATA` passiert nichts) |
| `post_tool_call.ps1` | `PostToolUse` (`Bash\|PowerShell\|Write\|Edit\|NotebookEdit`) | Loggt Erfolg- (`post_tool_use`) und Fehler-Events (`post_tool_use_failure`); VS-Code-kompatibel |

**Break-Glass:** Bypass-Variable in der Shell setzen und den Agenten neu starten. Jede Variable schaltet nur ihren eigenen Guard ab. Der Bypass wird ins Log geschrieben.

**Log-Format:** JSONL (ein JSON-Objekt pro Zeile), eine Datei pro Tag.
**Log-Pfad:** `${CLAUDE_PLUGIN_DATA}/logs/` (überlebt Plugin-Updates; ohne `CLAUDE_PLUGIN_DATA` wird nichts protokolliert). Das Protokoll jedes Werkzeugaufrufs ist per Plugin-Einstellung `tool_logging` zuschaltbar (Standard: aus); Blockaden und Umgehungen werden immer ohne Befehlstext notiert. Aufbewahrung: `log_retention_days` (Standard 14 Tage), Aufräumen beim Sitzungsstart.

**Hinweis:** Hooks, die über `Install-Hooks.ps1` registriert werden, bekommen kein `CLAUDE_PLUGIN_DATA` und protokollieren daher nichts (auch keine Blockaden). Das Protokoll gibt es nur bei Installation als Plugin.

Die Hooks sind in `plugins/kagents/hooks/hooks.json` (Claude Code Format) definiert. Die Datei verwendet `${CLAUDE_PLUGIN_ROOT}` Token-Syntax und OS-spezifische Command-Overrides.

**Warum nach jedem Aufruf PowerShell startet, auch ohne Protokoll:** Eine Bedingung auf `tool_logging` gibt es in `hooks.json` nicht (`matcher` und `if` sehen nur Werkzeug und Eingabe). Eine Abfrage im Befehl selbst wäre nicht überall gültig: Claude Code führt `command` je nach Rechner in `sh`, Git Bash oder PowerShell aus, Copilot nimmt die Schlüssel `windows`, `linux` und `osx`. `post_tool_call.ps1` endet deshalb ohne Protokoll sofort, ohne weitere Dateien zu laden oder die Eingabe zu lesen. Quellen: [Claude Code Hooks](https://code.claude.com/docs/en/hooks), [Copilot Hooks](https://docs.github.com/en/copilot/reference/hooks-reference).

**VS Code:** Hooks werden automatisch beim Plugin-Start aktiviert — keine manuelle Konfiguration nötig.
**Claude Code:** Mit installiertem Plugin kommen die Hooks automatisch über `hooks.json`; `Install-Hooks.ps1` ist nur für die Nutzung **ohne** das Plugin gedacht.

**Ohne Plugin (`Install-Hooks.ps1`):** Das Skript trägt die PreToolUse-Einträge aus `hooks.json` mit absoluten Pfaden und denselben Matchern in die `settings.json` ein, also alle Guards, samt `timeout` und `onFailure` (Folge ohne `pwsh` siehe oben). Einträge aus v1.22.0 ohne diese Felder ersetzt ein neuer Lauf. Protokoll und Aufräumen (`PostToolUse`, `SessionStart`) lässt es weg, weil sie ohne `CLAUDE_PLUGIN_DATA` nichts tun.

- **Plugin installiert und aktiv:** Das Skript ändert nichts, nennt den Grund und endet mit Exit-Code 3, weil sonst jede Prüfung doppelt liefe. Es liest dafür `~/.claude/plugins/installed_plugins.json` und `enabledPlugins` aus den Einstellungen (Vorrang: `.claude/settings.local.json`, `.claude/settings.json` des Projekts, `~/.claude/settings.json`). Im User-Scope zählt das Plugin auch dann als aktiv, wenn es nur im aktuellen Projekt abgeschaltet ist.
- **Eine dieser Dateien ist nicht lesbar:** Das Skript ändert ebenfalls nichts (Exit-Code 4).
- **`-Force`:** trägt in beiden Fällen trotzdem ein. Zum Ersetzen älterer Einträge ist es nicht nötig: Einträge früherer Versionen werden immer ersetzt, ein zweiter Lauf ändert nichts, fremde Hooks bleiben.
- **Nicht erkannt** werden Plugins aus verwalteten Richtlinien, `--plugin-dir`, `~/.claude/skills` oder einem claude.ai-Konto, Plugins aus einem Marktplatz mit lokalem Pfad ohne Eintrag in `installed_plugins.json` sowie ein eigener Ordner in `CLAUDE_CONFIG_DIR`.
- **Worktree unter Windows oder Unterordner eines Repos:** Die Erkennung liest dort unter Umständen andere Projekt-Einstellungen als Claude Code, im Worktree die `.claude/settings.local.json` des Haupt-Checkouts. Verweigert das Skript zu Unrecht, hilft `-Force`. Trägt es ein, obwohl das Plugin aktiv ist, entfernt `-Uninstall` mit demselben `-Scope` wie bei der Installation die Einträge wieder: `-Uninstall -Scope project`, ohne `-Scope` installiert nur `-Uninstall`.
- **Alte Einträge neben dem aktiven Plugin:** Das Skript nennt sie, lässt sie aber stehen. Sie laufen doppelt; entfernen mit `Install-Hooks.ps1 -Uninstall`.

#### Git Hook (commit-msg)

Der `commit-msg` Hook wird als nativer git Hook installiert — er läuft bei JEDEM Commit, unabhängig vom verwendeten Tool (Terminal, IDE, Script):

```powershell
# Nur git commit-msg Hook installieren (auch bei aktivem Plugin, ändert keine Claude-Code-Hooks):
./plugins/kagents/tools/Install-Hooks.ps1 -GitHooks

# Alle Hooks (Claude Code + git):
./plugins/kagents/tools/Install-Hooks.ps1 -Target All -GitHooks
```

**Bestehende Nutzer** (Upgrade von einer früheren Version): Der `conventional-commit-guard` PreToolUse-Hook wurde entfernt. Falls er noch in `~/.claude/settings.json` registriert ist, muss der Eintrag manuell gelöscht werden:
1. `~/.claude/settings.json` öffnen
2. Den Block mit `conventional-commit-guard.ps1` aus `hooks.PreToolUse` entfernen
3. Alternativ: `Install-Hooks.ps1 -Uninstall` + `Install-Hooks.ps1` ausführen (ohne aktives Plugin trägt der zweite Aufruf alle Guards neu ein; mit aktivem Plugin genügt `-Uninstall`). `-Uninstall` (gleiche Logik wie `Uninstall-Hooks.ps1`; nur dieses hat `-WhatIf` zur Vorschau) entfernt nur K.Agents-Hooks; fremde Hooks und übrige Einstellungen bleiben erhalten, der `hooks`-Block verschwindet nur, wenn er danach leer ist. Einträge, die sich nicht eindeutig K.Agents zuordnen lassen, bleiben bestehen und werden in der Ausgabe genannt.

> **Wichtig:** Hooks werden von **Visual Studio 2026** nicht unterstützt (kein Plugin-System für Hooks).

> **Quelle:** [Agent Plugins — Hooks in plugins](https://code.visualstudio.com/docs/copilot/customization/agent-plugins#_hooks-in-plugins)

### 1.6.2 MCP-Server

Das Plugin liefert einen MCP-Server mit, der automatisch gestartet wird:

| Server | Funktion |
|--------|----------|
| **Microsoft Learn** | Docs-Suche, API-Referenzen, Code-Beispiele (`microsoft_docs_search`, `microsoft_docs_fetch`, `microsoft_code_sample_search`) |

Er ist in `.mcp.json` definiert und wird vom Plugin-System automatisch registriert.

**GitHub:** Einen GitHub-MCP-Server liefert das Plugin nicht mit. Die Agents und Skills arbeiten mit der GitHub CLI (`gh`); Voraussetzung ist, dass `gh auth login` einmalig ausgeführt wurde. Wer den GitHub-MCP zusätzlich möchte, richtet ihn selbst ein (siehe unten).

#### GitHub-MCP selbst ergänzen (optional)

Das Token gehört in eine Umgebungsvariable, nie im Klartext in eine Konfigurationsdatei und nie in den Befehl. Lege dafür einen Personal Access Token an und setze ihn als `GITHUB_PERSONAL_ACCESS_TOKEN`.

**Claude Code:** Trage den Server in die `.mcp.json` des Projekts ein. Claude Code ersetzt `${GITHUB_PERSONAL_ACCESS_TOKEN}` beim Start durch den Wert der Umgebungsvariable:

```json
{
  "mcpServers": {
    "github": {
      "type": "http",
      "url": "https://api.githubcopilot.com/mcp/",
      "headers": {
        "Authorization": "Bearer ${GITHUB_PERSONAL_ACCESS_TOKEN}"
      }
    }
  }
}
```

Der Befehl `claude mcp add --transport http github https://api.githubcopilot.com/mcp/ --header "Authorization: Bearer <token>"` funktioniert ebenfalls, speichert den Token aber im Klartext in `~/.claude.json` und legt ihn in die Shell-History. Nutze ihn deshalb nur, wenn du das in Kauf nimmst. Quelle: [Claude Code — MCP](https://code.claude.com/docs/en/mcp).

**VS Code:** `Ctrl+Shift+P` → `MCP: Add Server` → HTTP, oder die Datei `.vscode/mcp.json` anlegen. Der Token wird beim ersten Start abgefragt und im geschützten Speicher von VS Code abgelegt, nicht in der Datei:

```json
{
  "inputs": [
    { "type": "promptString", "id": "github-pat", "description": "GitHub Personal Access Token", "password": true }
  ],
  "servers": {
    "github": {
      "type": "http",
      "url": "https://api.githubcopilot.com/mcp/",
      "headers": { "Authorization": "Bearer ${input:github-pat}" }
    }
  }
}
```

Quelle: [VS Code — MCP-Server](https://code.visualstudio.com/docs/copilot/customization/mcp-servers) und [MCP-Konfiguration](https://code.visualstudio.com/docs/agents/reference/mcp-configuration). Dort steht auch: Server mit `inputs` werden nicht an Copilot-Harness-Sitzungen weitergereicht.

> **Update von einer älteren Version:** Bis 1.21 brachte das Plugin den GitHub-Server selbst mit. Nach dem Update verschwindet er. Wer ihn braucht, ergänzt ihn wie oben.

> **Wichtig:** MCP-Server werden von **Visual Studio 2026** nicht unterstützt.

> **Quelle:** [Agent Plugins — MCP servers in plugins](https://code.visualstudio.com/docs/copilot/customization/agent-plugins#_mcp-servers-in-plugins)

### 1.6.3 Prüfen ob Hooks und MCPs aktiv sind

1. **Hooks:** Im Chat View auf `...` → `Show Agent Debug Logs` klicken — Hook-Events erscheinen im Log
2. **MCP-Server:** `Ctrl+Shift+P` → `MCP: List Servers` — Plugin-Server erscheinen in der Liste
3. **Tools:** Im Chat auf das Zahnrad-Icon → `Configure Tools` — MCP-Tools wie `microsoft_docs_search` müssen sichtbar sein

---

## 1.7 Monorepo-Unterstützung

Wenn du in VS Code nur einen Unterordner eines Monorepos öffnest, werden Customizations im Repo-Root standardmäßig **nicht** gefunden.

Aktiviere dazu in **VS Code Settings** (`Ctrl+,`):

```json
// settings.json
{
  "chat.useCustomizationsInParentRepositories": true
}
```

> **Quelle:** [Customize AI in VS Code](https://code.visualstudio.com/docs/copilot/customization/overview) — *"Enable chat.useCustomizationsInParentRepositories to also discover customizations from the parent repository."*

---

## 1.8 Visual Studio 2026

Visual Studio 2026 unterstützt Custom Agents und Skills nativ. Es gibt **keinen Plugin-Marketplace** — die Installation erfolgt ausschließlich über das Dateisystem (User-Level Copy).

> **Wichtig:** Plugins, die über Copilot CLI (`/plugin install`), Claude CLI oder VS Code Plugin-Marketplaces installiert wurden, werden von Visual Studio 2026 **nicht** erkannt. VS 2026 nutzt ein eigenes Discovery-System — eine separate Installation ist erforderlich.

> **Mindestversion:** K.Agents erfordert **Visual Studio 2026 Version 18.5** (Insiders) oder höher. Ältere Versionen unterstützen keine User-Level Agents/Skills und werden nicht unterstützt.

| Feature | Verfügbar ab | Quelle |
|---------|-------------|--------|
| Custom Agents (Repo-Level) | 18.4.0 (Stable) | [Release Notes 18.4](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes#march-update-1840) |
| Agent Skills (Repo-Level) | 18.4.1 (Stable) | [Release Notes 18.4.1](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes#18.4.1) |
| **User-Level Agents** (`%USERPROFILE%\.github\agents\`) | **18.5 (Insiders)** | [Insiders Release Notes](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes-insiders#features) |
| **User-Level Skills** (`.github/skills/` etc.) | **18.5 (Insiders)** | [Insiders Release Notes](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes-insiders#features) |

> **Offizielle Dokumentation:**
> - [Use built-in and custom agents with GitHub Copilot](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=visualstudio) — Microsoft Learn (aktualisiert 26.03.2026)
> - [Custom Agents in Visual Studio: Built in and Build-Your-Own agents](https://devblogs.microsoft.com/visualstudio/custom-agents-in-visual-studio-built-in-and-build-your-own-agents/) — VS Blog (19.02.2026)
> - [Visual Studio 2026 Release Notes](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes) — Microsoft Learn

### 1.8.1 Voraussetzungen

1. **Visual Studio 2026 Version 18.5** (Insiders) oder höher
2. **GitHub Copilot Subscription** (Free, Pro, Business oder Enterprise)
3. Copilot Chat muss aktiv sein (Badge unten rechts in der Statusleiste)

### 1.8.2 Installation per Script (empfohlen)

Das Install-Script kopiert Agents, Skills und die Werkzeuge der Skills auf **User-Level** — sie sind danach in **allen** Solutions/Repos verfügbar, ohne Dateien ins Repo zu kopieren.

Im **Terminal** (PowerShell Core):

```powershell
# 1. K.Agents klonen (einmalig)
git clone https://github.com/GrexyLoco/K.Agents.git ~/K.Agents

# 2. Install-Script ausführen
~/K.Agents/scripts/Install-KAgentsVS.ps1

# 3. Dry-Run (zeigt was passieren würde, ohne Änderungen)
~/K.Agents/scripts/Install-KAgentsVS.ps1 -WhatIf
```

Das Script kopiert in folgende Verzeichnisse (laut [Insiders Release Notes](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-notes-insiders#features)):

| Typ | Ziel-Pfad |
|-----|-----------|
| Agents | `%USERPROFILE%\.github\agents\` |
| Skills | `%USERPROFILE%\.github\skills\` |
| Werkzeuge (ganzer Ordner `plugins/kagents/tools`: `releaseflow/`, `github/` u. a.) | `%USERPROFILE%\.github\kagents\tools\` |

Mehrere Skills (`releaseflow-train-status`, `releaseflow-push`, `releaseflow-conflict-fix`, `github-text`, `conventional-commits` für `tools/security/Invoke-SecretScan.ps1`) rufen Skripte aus `tools/` über den Platzhalter `${CLAUDE_PLUGIN_ROOT}` auf. Visual Studio ersetzt ihn nicht, deshalb ersetzt das Script ihn beim Kopieren in Skills und Agents durch den Ordner über `tools` (Standard: `%USERPROFILE%/.github/kagents`) und streicht den Erklärsatz dazu. Der Zielordner der Werkzeuge ist mit `-ToolsPath` änderbar (der Ordner muss `tools` heißen). Update ersetzt den Werkzeugordner vollständig, Uninstall entfernt den Ordner `-ToolsPath` (muss `tools` heißen, Löschen nach Ordnername wie bei Skills) und danach den Ordner `kagents`, falls er leer ist. Eine frühere Handkopie von `tools/github` kann entfallen.

Wenn das K.Agents Copilot-Plugin bereits installiert ist, kopiert `Install-KAgentsVS.ps1` keine Agents nach `%USERPROFILE%\.github\agents\`. Stattdessen werden nur bekannte K.Agents-Legacy-Dateien in diesem Verzeichnis bereinigt, um Duplikate im Agent Picker zu vermeiden.

> **Die Scripts löschen nach Ordnername, nicht nach Inhalt.** Liegt in `%USERPROFILE%\.github\skills\` ein eigener Ordner mit demselben Namen wie ein Skill von K.Agents, geht er verloren; dasselbe gilt für gleichnamige Dateien in `%USERPROFILE%\.github\agents\`. Benenne sie vorher um. `-WhatIf` zeigt die betroffenen Ordner, ohne etwas zu ändern.
>
> - Alle drei Scripts (Install, Update, Uninstall) löschen Ordner mit den Namen der [32 Skills](plugins/kagents/README.md#13-skills-32); Install und Update legen sie danach neu an.
> - Update und Uninstall löschen immer auch Ordner mit den Namen der [18 alten Skills](plugins/kagents/README.md#131-zusammengelegte-skills), z. B. `readme-patterns`.
> - Install löscht diese 18 nur, wenn im Zielordner eine K.Agents-Version vor v1.23.0 liegt: `releaseflow-domain` ist vorhanden, `security-audit/references` fehlt.

Der Agents-Pfad kann in VS angepasst werden unter:
`Tools → Options → GitHub → Copilot Chat → Custom agents user directory`

### 1.8.3 Manuelle Installation

Falls du das Script nicht nutzen willst, kannst du die Dateien manuell kopieren.

Im **Terminal** (PowerShell Core):

```powershell
# K.Agents klonen (einmalig)
git clone https://github.com/GrexyLoco/K.Agents.git ~/K.Agents

# User-Level Verzeichnisse erstellen
New-Item -ItemType Directory -Path "$env:USERPROFILE\.github\agents" -Force
New-Item -ItemType Directory -Path "$env:USERPROFILE\.github\skills" -Force

# Agents und Skills kopieren
Copy-Item -Path ~/K.Agents/plugins/kagents/agents/* -Destination "$env:USERPROFILE\.github\agents\" -Force
Copy-Item -Path ~/K.Agents/plugins/kagents/skills/* -Destination "$env:USERPROFILE\.github\skills\" -Recurse -Force
```

> **⚠️ Manuelle Kopie kopiert die Werkzeuge nicht und ersetzt `${CLAUDE_PLUGIN_ROOT}` nicht.** Die Skills `releaseflow-*`, `github-text` und `conventional-commits` finden ihre Skripte dann nicht. Nutze dafür die Scripts ([Details](#182-installation-per-script-empfohlen)).

> **⚠️ Manuelle Kopie passt den Agent-Kopf nicht an.** Die Dateien enthalten dann auch die Claude-Code-Namen in `tools` und `model`. Nutze bevorzugt die Scripts (`Install-KAgentsVS.ps1`, `Update-KAgentsVS.ps1`), die beides entfernen ([Details](#188-tool-namen-und-modelle)).

### 1.8.4 Update

Voraussetzung: Lokales K.Agents-Repo ist aktuell (`git pull`).

```powershell
# Repo aktualisieren und Update-Script ausfuehren
Push-Location ~/K.Agents; git pull; Pop-Location
~/K.Agents/scripts/Update-KAgentsVS.ps1

# Dry-Run
~/K.Agents/scripts/Update-KAgentsVS.ps1 -WhatIf
```

Das Update-Script entfernt zuerst alle K.Agents-Dateien und kopiert dann die aktuelle Version. Eigene Agents/Skills im selben Verzeichnis bleiben erhalten, außer sie heißen wie welche von K.Agents ([Details](#182-installation-per-script-empfohlen)).

Beim Agent-Teil gilt derselbe Duplikat-Schutz wie bei der Installation:

- **Plugin erkannt** (`%USERPROFILE%\.copilot\installed-plugins\kagents\kagents\agents\` vorhanden):
  - bekannte K.Agents-Legacy-Agentdateien in `%USERPROFILE%\.github\agents\` werden bereinigt
  - Agent-Kopie nach `%USERPROFILE%\.github\agents\` wird uebersprungen
- **Plugin nicht erkannt**:
  - normale Aktualisierung (entfernen + neu kopieren) wird ausgefuehrt

Eigene fremde `*.agent.md`-Dateien werden nicht entfernt.

### 1.8.5 Deinstallation

Entfernt **nur** die Agents und Skills, die aus K.Agents stammen. Eigene Custom Agents/Skills bleiben erhalten, außer sie heißen genauso ([Details](#182-installation-per-script-empfohlen)).

```powershell
~/K.Agents/scripts/Uninstall-KAgentsVS.ps1

# Dry-Run
~/K.Agents/scripts/Uninstall-KAgentsVS.ps1 -WhatIf
```

### 1.8.6 Prüfen ob es funktioniert

1. Visual Studio 2026 öffnen → Solution laden
2. Copilot Chat öffnen (`Ctrl+\, Ctrl+C` oder über den Copilot-Badge)
3. **Agent Picker** klicken (Dropdown oben im Chat) → Custom Agents müssen in der Liste erscheinen
4. Alternativ: `@dotnet-developer Erstelle eine Blazor-Komponente` eingeben
5. Über das **Tools-Icon** im Chat die verfügbaren Tool-Namen prüfen

> **Hinweis:** Hooks und MCP-Server werden in Visual Studio 2026 **nicht** unterstützt. Diese Features stehen nur über das Plugin-System in VS Code und Claude Code zur Verfügung. Das bedeutet: kein automatisches Logging und keine MCP-Tools (Microsoft Learn) in VS 2026.

> **Quelle:** [Use built-in and custom agents](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=visualstudio#access-custom-agents) — *"In the Copilot Chat window, select the agent picker dropdown to see available agents."*

### 1.8.7 Wichtige Unterschiede zu VS Code, Copilot CLI und Claude

| Feature | VS Code | Copilot CLI | Claude CLI | Claude Code Extension (VS Code) | Visual Studio 2026 |
|---------|---------|-------------|------------|----------------------------------|-------------------|
| Plugin Marketplace | [✅ `chat.plugins.marketplaces`](https://code.visualstudio.com/docs/copilot/customization/agent-plugins#_configure-plugin-marketplaces) | [✅ `/plugin install`](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/plugins-finding-installing#installing-plugins) | [✅ `/plugin install`](https://code.claude.com/docs/en/discover-plugins#install-plugins) | [✅ UI + `/plugins`](https://code.claude.com/docs/en/ide-integrations#manage-plugins) | [❌ Fokus auf `.github/agents`/Skills, kein Plugin-Marketplace-Flow](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=vs-2022#create-a-custom-agent) |
| User-Level Agents | [✅ `~/.copilot/agents` + `chat.agentFilesLocations`](https://code.visualstudio.com/docs/copilot/customization/custom-agents#_custom-agent-file-locations) | [✅ Plugin-basiert](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/plugins-finding-installing) | [✅ `~/.claude/agents/`](https://code.claude.com/docs/en/sub-agents#choose-the-subagent-scope) | [✅ gemeinsame Basis mit Claude CLI](https://code.claude.com/docs/en/ide-integrations#configure-settings) | [✅ `%USERPROFILE%\.github\agents\`](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=vs-2022#create-a-custom-agent) |
| User-Level Skills | [✅ `~/.copilot/skills` + `chat.agentSkillsLocations`](https://code.visualstudio.com/docs/copilot/customization/agent-skills#create-a-skill) | [✅ Agent Skills Standard (inkl. Copilot CLI)](https://code.visualstudio.com/docs/copilot/customization/agent-skills#_agent-skills-standard) | [✅ `~/.claude/skills/`](https://code.claude.com/docs/en/skills#where-skills-live) | [✅ gemeinsame Basis mit Claude CLI](https://code.claude.com/docs/en/ide-integrations#configure-settings) | [✅ `%USERPROFILE%\.github\skills\` und `.github/skills/`](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-agent-skills?view=visualstudio#skill-locations) |
| Plugin-Sharing / Discovery | [✅ entdeckt Copilot-CLI-Plugins aus `~/.copilot/installed-plugins/`](https://code.visualstudio.com/docs/copilot/customization/agent-plugins#_plugins-installed-by-github-copilot-cli) | [✅ Plugins sind in VS Code wiederverwendbar](https://code.visualstudio.com/docs/copilot/customization/agent-plugins#_plugins-installed-by-github-copilot-cli) | [✅ gleiche Plugin-Ebene wie Extension](https://code.claude.com/docs/en/ide-integrations#manage-plugins) | [✅ gleiche Plugin-Ebene wie CLI](https://code.claude.com/docs/en/ide-integrations#manage-plugins) | [❌ getrennte VS-Discovery ueber `.github`-Dateien](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=vs-2022#custom-agents) |
| Tool-Namen | [✅ Tool-Sets wie `#search` und `#edit`](https://code.visualstudio.com/docs/copilot/agents/agent-tools#_group-tools-with-tool-sets) | [✅ CLI-/Plugin-Commands (z. B. `copilot plugin ...`)](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/plugins-finding-installing) | [✅ interne Tools wie `Read`, `Edit`, `Bash`](https://code.claude.com/docs/en/sub-agents#available-tools) | [✅ Extension nutzt CLI-Basis, aber als GUI/Teilmenge](https://code.claude.com/docs/en/ide-integrations#vs-code-extension-vs-claude-code-cli) | [✅ einzelne Tools (`get_file`, `code_search`, ...)](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=vs-2022#specify-tools) |

> **⚠️ Kein direktes Sharing mit VS 2026:** VS Code/Copilot CLI und Claude CLI/Claude Extension koennen jeweils intern teilen. Visual Studio 2026 bleibt jedoch ein eigener Discovery-Pfad ueber `.github/agents` und `.github/skills`.

> **⚠️ Pro IDE nur eine Agent-Quelle verwenden:**
> In VS Code/Copilot und Claude Code sollte jeweils nur **eine** Quelle aktiv sein (Plugin **oder** manuelle Datei-Kopie), um Doppelanzeigen/Shadowing zu vermeiden.

### 1.8.8 Tool-Namen und Modelle

Alle Programme nutzen dieselben Agent-Dateien. Das Feld `tools` nennt deshalb die Copilot-Namen und die Claude-Code-Namen nebeneinander. Jedes Programm nimmt die Namen, die es kennt.

| Copilot ([Aliase](https://docs.github.com/en/copilot/reference/custom-agents-configuration#tool-aliases)) | Claude Code ([Werkzeuge](https://code.claude.com/docs/en/tools-reference)) |
|---|---|
| `search` | `Grep`, `Glob` |
| `read` | `Read` |
| `edit` | `Edit`, `Write` |
| `execute` | `Bash`, `PowerShell` |
| `web` | `WebFetch`, `WebSearch` |
| — (nur vier Agents) | `mcp__plugin_kagents_microsoftdocs__…`, `mcp__microsoftdocs__…` und `mcp__claude_ai_Microsoft_Learn__…` (siehe unten) |
| `agent` (nur Orchestrator) | `Agent`, dazu `Read`, `Grep`, `Glob` |

`azure-specialist`, `database-engineer`, `dotnet-developer` und `powershell-engineer` nennen die drei Werkzeuge des Microsoft-Learn-Servers. In Claude Code heißen sie mit Plugin `mcp__plugin_kagents_microsoftdocs__<werkzeug>` ([Quelle](https://code.claude.com/docs/en/mcp#plugin-mcp-tool-names)); wer denselben Server selbst einrichtet, bekommt `mcp__microsoftdocs__<werkzeug>`. Mit dem claude.ai-Connector „Microsoft Learn“ lässt Claude Code den Server des Plugins weg, und die Werkzeuge heißen `mcp__claude_ai_Microsoft_Learn__<werkzeug>`. Alle drei Formen stehen in der Liste: Claude Code startet einen Agent, solange ein Eintrag passt, und Copilot ignoriert unbekannte Namen ([Quelle](https://docs.github.com/en/copilot/reference/custom-agents-configuration)).

Agents ohne `edit` haben kein Datei-Schreibwerkzeug. Mit `execute` können sie trotzdem Befehle ausführen.

Das Feld `model` enthält genau einen Claude-Code-Wert: `opus`, `sonnet` oder `haiku`. Kennt VS Code den Namen nicht, läuft der Agent erwartungsgemäß mit dem im Chat gewählten Modell (nicht geprüft).

**Visual Studio 2026:** `Install-KAgentsVS.ps1` und `Update-KAgentsVS.ps1` entfernen beim Kopieren die Claude-Code-Namen und das Feld `model`. Es bleiben die Copilot-Aliase, und es gilt das Modell aus dem Model Picker. Tool-Namen unterscheiden sich je Copilot-Programm ([Microsoft Learn](https://learn.microsoft.com/en-us/visualstudio/ide/copilot-specialized-agents?view=visualstudio#specify-tools)): Prüfe über das **Tools-Icon** im Copilot Chat, welche Tools aktiv sind.

---

## 1.9 Copilot Instructions (optional)

Copilot Chat und die CLIs wissen nicht automatisch, dass K.Agents installiert ist und wie der Orchestrator zu verwenden ist. Das **Instructions Template** erklaert Copilot Chat:

- Welche CLIs verfuegbar sind (`claude`, `copilot`)
- Wie der Orchestrator aufgerufen wird
- Welche Agenten fuer welche Aufgaben zustaendig sind
- Wie bei Rate Limits verfahren wird

### 1.9.1 Wohin werden die Instructions installiert?

| Scope | Pfad | Wirkung |
|-------|------|---------|
| **Global** (Standard) | `%USERPROFILE%\.github\copilot-instructions.md` | Gilt fuer alle Repos, die keine eigene Instructions-Datei haben |
| **Pro Repo** | `<repo>\.github\copilot-instructions.md` | Gilt nur fuer dieses Repo, ueberschreibt globale Instructions |

### 1.9.2 Automatisch via Install-Script (VS 2026)

Die VS 2026 Install- und Update-Scripts kopieren die Instructions **automatisch** global:

```powershell
# Agents, Skills UND Instructions installieren (Standard)
~/K.Agents/scripts/Install-KAgentsVS.ps1

# Nur Agents und Skills, OHNE Instructions
~/K.Agents/scripts/Install-KAgentsVS.ps1 -SkipInstructions
```

Bei Updates werden die Instructions ebenfalls automatisch aktualisiert:

```powershell
~/K.Agents/scripts/Update-KAgentsVS.ps1

# Update ohne Instructions
~/K.Agents/scripts/Update-KAgentsVS.ps1 -SkipInstructions
```

### 1.9.3 Manuell via Setup-Script (ohne VS 2026)

Wenn du **kein Visual Studio 2026** nutzt (nur CLIs und/oder VS Code), kannst du die Instructions separat installieren:

```powershell
# Global (fuer alle Repos)
~/K.Agents/scripts/Setup-Instructions.ps1

# Fuer ein einzelnes Repo
~/K.Agents/scripts/Setup-Instructions.ps1 -Path C:\repos\MeinProjekt

# Bestehende ueberschreiben
~/K.Agents/scripts/Setup-Instructions.ps1 -Force
```

Nach Repo-Installation den Projekt-Kontext anpassen:

```powershell
code C:\repos\MeinProjekt\.github\copilot-instructions.md
```

### 1.9.4 Testen

1. VS Code oder VS 2026 mit Copilot Chat oeffnen
2. Fragen: "Welche Agenten stehen dir zur Verfuegung?"
3. Erwartung: Antwort erwaehnt Orchestrator, spezialisierte Agenten und CLI-Aufruf-Pattern

---

## 1.10 FAQ

### 1.10.1 Verbrauchen 32 Skills nicht zu viele Tokens?
Nein. Im Discovery-Schritt werden nur Name und Description geladen (alle 32 Beschreibungen zusammen höchstens 8.000 Zeichen). Der vollständige Skill-Inhalt wird erst bei Bedarf geladen (1-3 Skills pro Prompt).

### 1.10.2 Muss ich das Plugin in jedem Repo installieren?
Nein. Plugin-Installation ist User-global. Einmal installieren = in allen Repos verfügbar.

### 1.10.3 Kann ich einzelne Agents/Skills deaktivieren?
Ja. In VS Code unter Extensions → Agent Plugins → Plugin rechtsklicken → Disable. Oder einzelne Skill-Ordner löschen.

### 1.10.4 Funktioniert das auch ohne Internet?
Ja, sobald installiert. Die Plugin-Dateien liegen lokal. Nur für Updates wird Internet benötigt.

### 1.10.5 Kann ich eigene Skills ergänzen ohne K.Agents zu forken?
Ja. Lege zusätzliche Skills in `.github/skills/` deines eigenen Repos an. Sie werden neben den Plugin-Skills erkannt. Lokale Skills haben Vorrang bei Namenskonflikten.

### 1.10.6 Was ist der Unterschied zwischen `/plugin` und Terminal-Befehlen?
`/plugin`-Befehle sind **Slash-Commands** die im Chat-Eingabefeld von Copilot CLI oder Claude Code ausgeführt werden — nicht in PowerShell oder Bash. Terminal-Befehle wie `git`, `cp`, `ln -s` werden in deinem normalen Terminal ausgeführt.
