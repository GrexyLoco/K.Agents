# 1. Contributing

## 1.1 Neuen Agent hinzufügen

1. Erstelle `plugins/kagents/agents/[name].agent.md`
2. YAML-Frontmatter mit `name`, `description`, `tools`, `model`, optional `handoffs`
3. Agent-Body in Markdown: Rolle, Kernkompetenzen, Workflow, Regeln
4. Aktualisiere `plugins/kagents/.github/plugin/plugin.json` (agents-Array)
5. Ergänze die Routing-Tabelle in `plugins/kagents/agents/orchestrator.agent.md` (Dateiname und `kagents:<name>`)
6. Aktualisiere `README.md` (Agents-Tabelle)
7. Prüfe den Kopf: `./scripts/Test-PluginFrontmatter.ps1 -PluginRoot plugins/kagents` (läuft auch im Quality Gate)

Unter `plugins/kagents/agents/` liegen nur Agent-Dateien: Claude Code lädt dort jede `*.md`, auch aus Unterordnern. Evals gehören nach `evals/kagents/[name]/`, Tests nach `tests/kagents/`: Alles unter `plugins/kagents/` wird mit jeder Installation ausgeliefert. `scripts/tests/Test-PluginPackage.Tests.ps1` schlägt fehl, wenn dort eine Test- oder Eval-Datei landet.

### 1.1.1 `tools` und `model`

Copilot und Claude Code lesen dieselbe Datei. `tools` nennt deshalb zuerst die Copilot-Namen, dann die passenden Claude-Code-Namen in exakter Schreibweise:

```yaml
tools: ['search', 'read', 'web', 'Read', 'Grep', 'Glob', 'WebFetch', 'WebSearch']
model: opus
```

- Zuordnung der Namen: [INSTALLATION.md](INSTALLATION.md#188-tool-namen-und-modelle)
- Ohne `edit` kein `Edit`, `Write` oder `NotebookEdit`
- MCP-Werkzeuge nur von Servern aus `plugins/kagents/.mcp.json`, als `mcp__plugin_kagents_<server>__<werkzeug>` und `mcp__<server>__<werkzeug>`, dazu `mcp__claude_ai_<Connector>__<werkzeug>`, wenn es den Server auch als claude.ai-Connector gibt. Die gültigen Werkzeuge und Connector-Namen stehen in `scripts/Test-PluginFrontmatter.ps1`
- `model` ist genau ein Wert: `opus`, `sonnet`, `haiku`, `fable`, `inherit` oder eine volle Kennung wie `claude-opus-5-5`. Ein Anzeigename (`Claude Opus 4.6`) verhindert in Claude Code den Start, eine Liste wird ignoriert
- Keine lokalen Modellnamen (`local-…`)

## 1.2 Neuen Skill hinzufügen

1. Erstelle Ordner `plugins/kagents/skills/[skill-name]/`
2. Erstelle `SKILL.md` mit YAML-Frontmatter (`name`, `description`)
3. Body: Anleitungen, Code-Beispiele, Best Practices
4. Aktualisiere `plugins/kagents/.github/plugin/plugin.json` (skills-Array)
5. Aktualisiere `README.md` (Skills-Tabelle)

## 1.3 OSS-Skill adaptieren

Wenn ein Skill aus einem externen Repo stammt:

1. Quell-Repo und Lizenz im SKILL.md Header angeben: `Basiert auf: [repo](url) (MIT)`
2. An unsere Konventionen anpassen:
   - `Write-Host` → `Write-Information` (überall)
   - xUnit/NUnit → TUnit (async Assertions, `[Test]`, `[ClassDataSource]`)
   - Englische Beispiele beibehalten, deutsche Kommentare wo nötig
3. In `README.md` unter "OSS-adaptierte Skills" eintragen

## 1.4 Konventionen

### 1.4.1 Sprache
- **Code:** Englisch
- **Dokumentation, Kommentare, SKILL.md-Beschreibungen:** Deutsch
- **YAML-Frontmatter `description` von Skills:** Deutsch (gemessen in #332). Diese Regel gilt nicht für `description` von Agents.

### 1.4.2 Commits
Beschreibung klein beginnend, Leerzeile, Rumpf mit Aufzählungspunkten, Leerzeile, `Ref #<Nr>` (nie `Closes`/`Fixes`). Erzwungen von `plugins/kagents/hooks/commit-msg.ps1`.

```
feat(agent): neuen security-auditor-agent hinzugefügt

- Agent prüft Abhängigkeiten und OWASP Top 10
- Skill security-audit eingebunden

Ref #123
```

Weitere Kopfzeilen:
```
fix(skill): tunit-pattern für playwright korrigiert
docs(readme): skill-tabelle aktualisiert
chore(plugin): plugin.json um neuen skill ergänzt
```

### 1.4.3 Qualitätskriterien für Skills
- [ ] YAML-Frontmatter vollständig (`name`, `description`)
- [ ] `description`: ein Satz, was der Skill kann, und einer, wann er zu laden ist; Abgrenzung (`<skill> verwenden`) nur, wo zwei Skills wirklich verwechselt werden. Höchstens 400 Zeichen je Skill und 8.000 für alle zusammen (prüft `scripts/Test-PluginFrontmatter.ps1`)
- [ ] Code-Beispiele kompilierbar (C#) / ausführbar (PowerShell)
- [ ] Keine `Write-Host`-Aufrufe in Beispielen
- [ ] xUnit/NUnit-Beispiele nach TUnit konvertiert (wenn Testing-Skill)
- [ ] Quell-Attribution bei OSS-adaptierten Skills

### 1.4.4 Qualitätskriterien für Agents
- [ ] YAML-Frontmatter: `name`, `description`, `tools` (Copilot- und Claude-Code-Namen), `model` (ein Claude-Code-Wert)
- [ ] `description` beschreibt den Trigger (wann wird dieser Agent genutzt?)
- [ ] Handoffs definiert (wenn sinnvoll)
- [ ] Workflow-Schritte beschrieben
- [ ] Regeln-Sektion vorhanden

## 1.5 Plugin-Version und Release-Gate

Die Versionsangabe steht in vier Manifesten: `plugins/kagents/.claude-plugin/plugin.json`, `plugins/kagents/.github/plugin/plugin.json`, `.claude-plugin/marketplace.json` und `.github/plugin/marketplace.json` (dort zusätzlich `metadata.version`). Das Format ist `X.Y.Z` ohne `v`.

- **Wer setzt die Version:** Niemand von Hand. Nach der ersten Alpha eines Release-Trains setzt `consumer-hooks.yml` (Ereignis `releaseflow-prepare-promotion`) alle Manifeste auf der `dev/vX.Y.Z`-Linie. Nach dem Stable gibt es einen Auffangweg (Ereignis `releaseflow-stable`), der die Version nachzieht, falls der erste Weg nicht gegriffen hat.
- **Was prüft das Gate:** Bei einem Pull Request von `release/vX.Y.Z` nach `master` oder `main` führt `quality-gate` `scripts/Test-PluginVersion.ps1 -ExpectedVersion X.Y.Z` aus. Jede abweichende Datei wird mit Ist und Soll genannt; ein `release/`-Branch, der nicht dem Muster `release/vX.Y.Z` entspricht, ist ebenfalls ein Fehler.
- **Wenn das Gate rot ist:** Die genannten Dateien auf `X.Y.Z` setzen (auf dem Release-Branch über einen `fix/`-Branch und PR, nie direkt) oder prüfen, warum `consumer-hooks.yml` nicht gelaufen ist. Lokal prüfen: `pwsh -File scripts/Test-PluginVersion.ps1 -ExpectedVersion X.Y.Z`.
- **Commit-Lint und Bot-Commits:** `commit-message-lint.yml` überspringt genau zwei Kopfzeilen der Bots (`chore(version): update to X.Y.Z[-alphaN|-betaN]` und `chore(plugin): Version auf X.Y.Z gesetzt`), entschieden von `scripts/Test-BotCommitMessage.ps1`. Alle anderen Commits werden voll geprüft.

## 1.6 Sitzungstest vor dem Freeze

Die CI prüft Skripte und Manifeste, aber keine echte Claude-Sitzung. Vor dem Freeze deshalb auf dem Stand von `dev/vX.Y.Z` lokal ausführen:

```powershell
pwsh -File scripts/Test-PluginSession.ps1
```

- **Was geprüft wird:** Jeder Agent startet und liest eine Datei, jeder Wächter blockiert einen harmlosen Fall, ein Agent erreicht den MCP-Server des Plugins, und jeder Skill mit Plugin-Pfaden lädt mit gültigen Pfaden. Weiter geht es erst mit Exitcode 0.
- **Voraussetzung:** eine angemeldete Claude-CLI und `git`. Der Lauf verbraucht Kontingent. `-WhatIf` zeigt nur die Zahl der Sitzungen.
- **Nur ein Teil:** `-Part Guards,Mcp` oder `-Name 'Code Reviewer'`, zum Beispiel nach einer Korrektur. Das ersetzt nicht den vollen Lauf.
- **`FEHLGESCHLAGEN`:** Der Fehler ist belegt. Mit `-Name <Punkt> -KeepLog` wiederholen und die Ausgabe der Sitzung lesen. Sie enthält lokale Pfade und gehört in keinen Vorgang.
- **`NICHT BEWIESEN`:** Das Modell hat den Schritt nicht versucht, oder die Sitzung brach ab. Den Punkt mit `-Name` wiederholen.
- **`NICHT BEWIESEN` beim MCP-Server:** Nennt das Ergebnis ein Werkzeug ohne `plugin_kagents`, hat ein gleicher Server aus der eigenen Konfiguration geantwortet. Wiederholen hilft dann nicht: den eigenen Server für den Lauf abschalten. Connectors von claude.ai schaltet das Skript selbst ab, den Fall mit aktivem Connector (#308) prüft es deshalb nicht.
- **Neuer Wächter oder MCP-Server:** In `scripts/Test-PluginSession.ps1` einen Fall ergänzen (`Get-GuardCase`, `$McpCases`), sonst meldet das Skript ihn als fehlgeschlagen. Das gilt für Einträge der Liste `$guards` in `pre_tool_use.ps1` und für jeden PreToolUse-Eintrag in `hooks.json`, der nicht über `pre_tool_use.ps1` läuft. Der Fall darf auch ohne den Wächter keinen Schaden anrichten.

Die Auswertung selbst prüft die CI mit einer nachgestellten CLI (`scripts/tests/Test-PluginSession.Tests.ps1`).

## 1.7 Skill-Auswahl messen

Wer Skill-Beschreibungen ändert, prüft mit denselben Aufträgen, ob Claude danach mindestens so oft den passenden Skill lädt wie vorher:

```powershell
pwsh -File scripts/Measure-SkillSelection.ps1 -BaseRef <commit-vorher>
```

- **Was gemessen wird:** Jeder Auftrag aus `scripts/Measure-SkillSelection.prompts.json` läuft je Fassung (Commit und Arbeitsstand) zweimal in einer eigenen Sitzung. Treffer ist der erste kagents-Skill, den die Sitzung lädt, wenn er in `expected` steht; bei leerem `expected` darf keiner laden.
- **Ergebnis:** Markdown-Tabelle mit Trefferquote je Fassung und Lauf, ohne Pfade, für den PR. `haiku` (Standard) ist eine Untergrenze.
- **Voraussetzung und Kosten** wie beim Sitzungstest (1.6); `-WhatIf` zeigt die Zahl der Sitzungen. Die Auswertung prüft die CI mit `scripts/tests/Measure-SkillSelection.Tests.ps1`.
