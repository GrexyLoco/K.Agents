#Requires -Version 7.4
<#
.SYNOPSIS
    K.Agents PreToolUse-Hook: Scannt tool_input aller Tools auf Secret-Patterns.

.DESCRIPTION
    Prueft bei jedem Tool-Aufruf alle Zeichenketten des tool_input (auch verschachtelt, samt Schluesselnamen)
    und den serialisierten tool_input auf bekannte Secret-Muster und blockiert die Ausfuehrung, wenn ein
    Pattern passt. Gross-/Kleinschreibung spielt keine Rolle. Die Muster stehen in HookHelpers.ps1
    (Get-SecretPatternMap) und gelten auch fuer die Schwaerzung im Protokoll.

    Geprueft werden folgende Patterns (alle Tools):

      Pattern                 Regex
      ----------------------- ----------------------------------------------------------
      GitHub Token            gh[pour]_[A-Za-z0-9]{36} (altes Format), ghs_[A-Za-z0-9_.-]{36,} (App-Token, auch
                              das neue Format mit rund 520 Zeichen; keine Obergrenze). Bei ghs_ muss in den ersten
                              36 Zeichen eine Ziffer oder ein Grossbuchstabe stehen: ghs_snake_case_name trifft nicht.
                              Keine Wortgrenze davor. Die Schwaerzung entfernt das ganze Token.
      GitHub Fine-grained PAT github_pat_[A-Za-z0-9_]{82}
      AWS Access Key          AKIA[A-Z0-9]{16}
      AWS Secret Key          aws.{0,20}['"][0-9a-zA-Z/+]{40}['"]
                              und aws_secret_access_key = <40 Zeichen>, auch ohne Anfuehrungszeichen
      OpenAI Key              sk-[A-Za-z0-9]{48}
      Azure Connection String (AccountKey|SharedAccessKey|Password)=[A-Za-z0-9+/=]{20,}
      Private Key             -----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----
      JWT                     eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}

    Zusaetzlich bei Bash- und PowerShell-Tool-Aufrufen:

      Generic Hex Token       [a-f0-9]{40,}

    Genau 40 oder 64 Hexzeichen (Commit-Nummer, SHA-256) blockieren nicht, wenn der Bezug erkennbar ist:

      1. in einem Befehl git oder gh, auch in Nachrichten und Heredocs
         (nicht git config, git credential, gh secret, variable, auth, ssh-key, gpg-key, codespace)
         und als Wert einer Variable, die git als Argument bekommt: OLD=<sha>; git diff $OLD
      2. hinter einer Kennung: sha=, "sha": , rev: , commit: , ref=, digest=, checksum=, BASE_SHA=, sha256:,
         auch als Option: --base <sha>, --head-sha <sha>, -CommitSha <sha>, --from <sha>, --to <sha>
         (nicht, wenn der Name ein Schluesselwort enthaelt, z. B. passwordhash= oder --token-sha)
      3. in Pfaden und Festlegungen: owner/repo@<sha>, /commit/<sha>, /compare/<sha>...<sha>, image@sha256:<digest>
      4. als Argument von sha256sum, shasum oder Get-FileHash, in Zeilen der Form '<sha256>  datei' und im
         Vergleich mit deren Ergebnis oder dem von git: "$(git rev-parse HEAD)" = "<sha>"

    Eine Zuweisung, Option, Kopfzeile oder Anmeldung direkt davor blockiert immer, auch in git und gh:
    token=<hex>, TOKEN: "<hex>", --token <hex>, Authorization: Bearer <hex>, https://user:<hex>@host.
    Alles andere blockiert, auch echo <hex> und cache-key: <hex>. Laesst sich ein Befehl nicht sicher zerlegen,
    gilt Regel 1 nicht. Scheitert die Pruefung selbst, wird blockiert; die Begruendung nennt dann die fehlende oder
    defekte Datei des Plugins statt eines Geheimnisses (#308).

    Break-Glass-Anleitung:
        Wenn der Scanner einen legitimen Wert faelschlicherweise blockiert, kann der
        Hook einmalig umgangen werden:

            $env:KAGENTS_SECRET_BYPASS = '1'

        Der Bypass-Vorgang wird als 'secret_scanner_bypass' Event in die tagesaktuelle
        Log-Datei geschrieben (JSONL, Pfad: ${CLAUDE_PLUGIN_DATA}/logs/<datum>.jsonl, ohne Befehlstext).
        Nach der Session bitte die Variable wieder entfernen:

            Remove-Item Env:KAGENTS_SECRET_BYPASS

.PARAMETER DefineOnly
    Nur die Funktionen laden, nichts pruefen. So bindet pre_tool_use.ps1 diese Datei ein (#306).

.NOTES
    Gibt JSON via stdout aus, um den Tool-Aufruf in Claude Code zu blockieren:
        {"decision":"block","reason":"..."}
    Exit-Code 0: kein Block (kein Match oder Bypass).
    Exit-Code 0 + JSON-Block: Tool-Aufruf blockiert, Begruendung an Claude weitergeleitet.

    Issue #26 — PreToolUse ohne Matcher (alle Tools).
#>
param([switch]$DefineOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-RevisionCheck {
    <#
    .SYNOPSIS
        Laesst sich BashCommand.ps1 laden? Ohne sie gilt jede Commit-Nummer in einem git-Befehl als Geheimnis.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    try { Import-HookLibrary -LibraryName 'BashCommand.ps1'; Test-Path Function:Get-RevisionCommandRange } catch { $false }
}

function Invoke-SecretScannerGuard {
    <#
    .SYNOPSIS
        Prueft einen Werkzeugaufruf auf Geheimnisse. Liefert die Begruendung der Blockade oder nichts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$HookData)

    # --- Break-Glass: KAGENTS_SECRET_BYPASS=1 (VOR allem anderen) ---
    if ($env:KAGENTS_SECRET_BYPASS -eq '1') {
        Write-GuardEvent -EventName 'secret_scanner_bypass' -HookData $HookData
        return
    }

    # --- tool_input pruefen: Zeichenketten vor der JSON-Umwandlung und JSON-Text (HookHelpers.ps1) ---
    # Scheitert die Pruefung selbst, wird blockiert: Exit-Code 1 liesse den Aufruf durch. Der Fehlertext bleibt ungenannt,
    # er koennte Teile der Eingabe enthalten.
    $failure = ''
    $patternName = try { Find-SecretPattern -ToolName "$($HookData['tool_name'])" -ToolInput $HookData['tool_input'] } catch {
        $failure = if (Test-Path Function:Get-HexSecretRange) { $_.Exception.GetType().Name } else { 'hooks/HookHelpers.ps1 fehlt oder ist defekt' }
        'Pruefung fehlgeschlagen'
    }
    if (-not $patternName) { return }
    if ($failure) {
        "Secret Scanner: Pruefung nicht moeglich ($failure), deshalb ist der Aufruf blockiert. Der Fehler liegt im kagents-Plugin, nicht im Aufruf. Break-Glass: KAGENTS_SECRET_BYPASS=1"
    } elseif ($patternName -eq 'Generic Hex Token' -and -not (Test-RevisionCheck)) {
        "Secret Scanner: Pattern '$patternName' erkannt. Ob es nur eine Commit-Nummer ist, laesst sich nicht pruefen: Das kagents-Plugin ist beschaedigt (hooks/BashCommand.ps1 fehlt oder ist defekt). Plugin neu installieren oder aktualisieren. Break-Glass: KAGENTS_SECRET_BYPASS=1"
    } else {
        "Secret Scanner: Pattern '$patternName' erkannt. Entferne den Secret vor der Ausfuehrung. Break-Glass: KAGENTS_SECRET_BYPASS=1"
    }
    Write-GuardEvent -EventName 'secret_scanner_block' -HookData $HookData -PatternName $patternName
}

if ($DefineOnly) { return }

. (Join-Path $PSScriptRoot 'HookHelpers.ps1')
Invoke-SecretScannerGuard -HookData (Read-HookStdin) | Write-BlockAnswer
exit 0
