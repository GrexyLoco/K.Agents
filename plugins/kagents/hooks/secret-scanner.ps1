#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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
      GitHub PAT              ghp_[A-Za-z0-9]{36}
      GitHub Fine-grained PAT github_pat_[A-Za-z0-9_]{82}
      AWS Access Key          AKIA[A-Z0-9]{16}
      AWS Secret Key          aws.{0,20}['"][0-9a-zA-Z/+]{40}['"]
      OpenAI Key              sk-[A-Za-z0-9]{48}
      Azure Connection String (AccountKey|SharedAccessKey|Password)=[A-Za-z0-9+/=]{20,}
      Private Key             -----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----
      JWT                     eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}

    Zusaetzlich bei Bash- und PowerShell-Tool-Aufrufen:

      Generic Hex Token       [a-f0-9]{40,}

    Genau 40 oder 64 Hexzeichen (Commit-Nummer, SHA-256) blockieren nur, wenn direkt davor ein Schluesselwort
    (token, secret, key, password, passwd, pwd, auth, bearer, credential, pass, pat ...) als Zuweisung, Option oder
    Header steht oder die Folge Teil einer Anmeldung ist (https://user:x@host, curl -u user:x). Beispiele:

      erlaubt:    git show <sha>, gh api .../compare/<sha>...<sha>, image@sha256:<digest>
      blockiert:  token=<hex>, --token <hex>, Authorization: Bearer <hex>, cache-key: <hex>

    Nicht erkannt wird eine solche Folge ohne Bezug davor, z. B. echo <hex> | docker login --password-stdin.

    Break-Glass-Anleitung:
        Wenn der Scanner einen legitimen Wert faelschlicherweise blockiert, kann der
        Hook einmalig umgangen werden:

            $env:KAGENTS_SECRET_BYPASS = '1'

        Der Bypass-Vorgang wird als 'secret_scanner_bypass' Event in die tagesaktuelle
        Log-Datei geschrieben (JSONL, Pfad: ${CLAUDE_PLUGIN_DATA}/logs/<datum>.jsonl, ohne Befehlstext).
        Nach der Session bitte die Variable wieder entfernen:

            Remove-Item Env:KAGENTS_SECRET_BYPASS

.NOTES
    Gibt JSON via stdout aus, um den Tool-Aufruf in Claude Code zu blockieren:
        {"decision":"block","reason":"..."}
    Exit-Code 0: kein Block (kein Match oder Bypass).
    Exit-Code 0 + JSON-Block: Tool-Aufruf blockiert, Begruendung an Claude weitergeleitet.

    Issue #26 — PreToolUse ohne Matcher (alle Tools).
#>

. (Join-Path $PSScriptRoot 'HookHelpers.ps1')
$hookData = Read-HookStdin

# --- Break-Glass: KAGENTS_SECRET_BYPASS=1 (VOR allem anderen) ---
if ($env:KAGENTS_SECRET_BYPASS -eq '1') {
    Write-GuardEvent -EventName 'secret_scanner_bypass' -HookData $hookData
    exit 0
}

# --- tool_input pruefen: Zeichenketten vor der JSON-Umwandlung und JSON-Text (HookHelpers.ps1) ---
$patternName = Find-SecretPattern -ToolName "$($hookData['tool_name'])" -ToolInput $hookData['tool_input']
if ($patternName) {
    Write-GuardEvent -EventName 'secret_scanner_block' -HookData $hookData -PatternName $patternName
    Write-Output (ConvertTo-Json ([ordered]@{
        decision = 'block'
        reason   = "Secret Scanner: Pattern '$patternName' erkannt. Entferne den Secret vor der Ausfuehrung. Break-Glass: KAGENTS_SECRET_BYPASS=1"
    }) -Compress)
}

# Kein Match → kein Output, exit 0
exit 0
