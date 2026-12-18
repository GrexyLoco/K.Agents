#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
Set-StrictMode -Version Latest

# #331: Die OWASP-Checkliste im Skill security-audit folgt der Ausgabe 2025.
# Nummern und Namen stehen nach https://top10.owasp.org/2025 (Ueberschrift der Kategorieseite).
Describe 'security-audit: OWASP Top 10:2025' {
    BeforeAll {
        $script:SkillDir = Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents' 'skills' 'security-audit'
        $script:Checklist = Join-Path $script:SkillDir 'references' 'owasp-top10.md'
        $script:Lines = Get-Content -LiteralPath $script:Checklist -Encoding utf8
        $script:Text = $script:Lines -join "`n"
        $script:Expected = @(
            'A01 Broken Access Control'
            'A02 Security Misconfiguration'
            'A03 Software Supply Chain Failures'
            'A04 Cryptographic Failures'
            'A05 Injection'
            'A06 Insecure Design'
            'A07 Authentication Failures'
            'A08 Software or Data Integrity Failures'
            'A09 Security Logging & Alerting Failures'
            'A10 Mishandling of Exceptional Conditions'
        )
    }

    It 'enthaelt die zehn Kategorien mit Nummer und Name in der Reihenfolge von 2025' {
        $headings = @($script:Lines | Where-Object { $_ -match '^## A\d{2} ' } | ForEach-Object { $_.Substring(3) })
        $headings | Should -Be $script:Expected
    }

    It 'nennt die Ausgabe 2025 in der Ueberschrift' {
        $script:Lines[0] | Should -Match 'Top 10:2025'
    }

    It 'fuehrt die Kategorien im Inhaltsverzeichnis' {
        foreach ($name in $script:Expected) {
            $script:Text | Should -Match ('(?m)^- ' + [regex]::Escape($name) + '$')
        }
    }

    It 'nennt ":2021" nur in der Zeile mit dem Hinweis zur Umstellung' {
        $hits = @(Get-ChildItem -LiteralPath $script:SkillDir -Recurse -Filter *.md |
            ForEach-Object { Select-String -LiteralPath $_.FullName -Pattern ':2021' -SimpleMatch })
        foreach ($h in $hits) {
            $h.Path | Should -Be (Resolve-Path -LiteralPath $script:Checklist).Path
            $h.Line | Should -Match 'Umstellung'
        }
    }

    It 'nennt in SKILL.md die Ausgabe 2025' {
        Get-Content -LiteralPath (Join-Path $script:SkillDir 'SKILL.md') -Raw -Encoding utf8 | Should -Match 'Top 10:2025'
    }

    It 'bezeichnet veraltete Pakete in dependency-scanning.md als A03:2025' {
        $dep = Get-Content -LiteralPath (Join-Path $script:SkillDir 'references' 'dependency-scanning.md') -Raw -Encoding utf8
        $dep | Should -Match 'A03:2025'
        $dep | Should -Not -Match 'OWASP A06'
    }

    Context 'Regeln der Ausgabe 2021 bleiben erhalten' {
        # Marker je alter Regel; die Zuordnung zur Kategorie steht im PR-Text.
        It 'findet "<Marker>" unter <Category>' -ForEach @(
            @{ Category = 'A01'; Marker = 'AllowAnyOrigin' }
            @{ Category = 'A01'; Marker = '[Authorize]' }
            @{ Category = 'A01'; Marker = 'Resource-Level' }
            @{ Category = 'A01'; Marker = 'DNS Rebinding' }
            @{ Category = 'A01'; Marker = 'Allowlist-Zielen' }
            @{ Category = 'A02'; Marker = 'ASPNETCORE_ENVIRONMENT' }
            @{ Category = 'A02'; Marker = 'Default-Credentials' }
            @{ Category = 'A02'; Marker = 'frame-ancestors' }
            @{ Category = 'A03'; Marker = '--vulnerable --include-transitive' }
            @{ Category = 'A03'; Marker = 'NuGetAudit' }
            @{ Category = 'A03'; Marker = '--outdated' }
            @{ Category = 'A04'; Marker = 'Argon2' }
            @{ Category = 'A04'; Marker = 'UseHttpsRedirection' }
            @{ Category = 'A04'; Marker = 'Key Vault' }
            @{ Category = 'A04'; Marker = 'SslProtocol Tls12, Tls13' }
            @{ Category = 'A05'; Marker = 'FromSqlRaw' }
            @{ Category = 'A05'; Marker = 'MarkupString' }
            @{ Category = 'A05'; Marker = 'Process.Start' }
            @{ Category = 'A05'; Marker = 'Invoke-Expression' }
            @{ Category = 'A06'; Marker = 'Rate Limiting' }
            @{ Category = 'A06'; Marker = 'IDOR' }
            @{ Category = 'A06'; Marker = 'Zustandsübergänge' }
            @{ Category = 'A07'; Marker = 'MFA' }
            @{ Category = 'A07'; Marker = 'Lockout' }
            @{ Category = 'A08'; Marker = 'TypeNameHandling' }
            @{ Category = 'A08'; Marker = 'HMAC' }
            @{ Category = 'A09'; Marker = 'Audit-Trails' }
            @{ Category = 'A09'; Marker = 'Information Disclosure' }
            @{ Category = 'A09'; Marker = 'PII' }
        ) {
            $next = [string[]]($script:Expected | Where-Object { $_.Substring(0, 3) -gt $Category })
            $from = [array]::FindIndex($script:Lines, [Predicate[string]] { param($l) $l -like "## $Category *" })
            $to = if ($next.Count) { [array]::FindIndex($script:Lines, [Predicate[string]] { param($l) $l -like ('## ' + $next[0].Substring(0, 3) + ' *') }) } else { $script:Lines.Count }
            $from | Should -BeGreaterOrEqual 0
            ($script:Lines[$from..($to - 1)] -join "`n").Contains($Marker) | Should -BeTrue -Because "Marker $Marker unter $Category"
        }
    }
}
