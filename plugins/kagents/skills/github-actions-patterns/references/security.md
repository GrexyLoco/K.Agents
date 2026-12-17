# GitHub Actions Security

## Inhalt
1. Secrets: Maskierung und Weitergabe
2. Environments und Freigaben
3. Actions auf SHA pinnen
4. Permissions (Least Privilege)
5. Pull Requests und untrusted Input
6. GitHub App Token statt PAT
7. OIDC für Cloud-Zugänge
8. Checkliste

## 1. Secrets: Maskierung und Weitergabe

```yaml
jobs:
  deploy:
    runs-on: ubuntu-24.04
    steps:
      - env:
          API_KEY: ${{ secrets.API_KEY }}
        run: curl -H "Authorization: Bearer $API_KEY" https://api.example.com
# Werte aus secrets.* maskiert GitHub automatisch als ***
```

- Secrets nur über `env:` an den Schritt geben, nicht direkt in den Skripttext interpolieren
- Secrets nie ausgeben, auch nicht "zur Prüfung" (`echo ${{ secrets.X }}`): die Maskierung greift nur beim exakten Wert, nicht bei umgewandelten (Base64, Teilstrings, JSON)
- `::add-mask::` für Werte, die erst im Lauf entstehen (abgeleitete Tokens, ausgelesene Passwörter):

```powershell
$token = ./Get-Token.ps1
"::add-mask::$token"
```

- Secrets-Context nur in den Jobs nutzen, die ihn brauchen; GitLeaks als erster CI-Step

## 2. Environments und Freigaben

```yaml
deploy-prod:
  runs-on: ubuntu-24.04
  environment:
    name: production
    url: https://prod.example.com
  steps:
    - run: ./deploy.sh
```

Settings → Environments → [Name] (docs.github.com, "Deployments and environments"):
- **Required reviewers:** bis zu sechs Personen oder Teams; eine Freigabe genügt
- **Wait timer:** 1 bis 43.200 Minuten (30 Tage)
- **Deployment branches and tags:** keine Einschränkung, nur geschützte Branches oder Namensmuster (z. B. `main`, `release/*`)
- Environment-Secrets sind erst nach der Freigabe verfügbar; Produktions-Secrets deshalb als Environment-Secret, nicht als Repository-Secret
- Produktions-Deployments brauchen eine Freigabe und hinterlassen einen Audit Trail

## 3. Actions auf SHA pinnen

```yaml
# ❌ Tag kann umgebogen werden
- uses: actions/checkout@v7

# ✅ Commit-SHA ist unveränderlich; Version als Kommentar
- uses: actions/checkout@<40-stelliger-commit-sha> # v7.0.1
```

Commit-SHA eines Tags ermitteln (löst auch annotierte Tags auf den Commit auf):

```bash
gh api repos/actions/checkout/commits/v7.0.1 --jq '.sha'
```

Pinnen reduziert das Supply-Chain-Risiko; Dependabot hält gepinnte SHAs aktuell.

## 4. Permissions (Least Privilege)

```yaml
# Workflow-Ebene: nur lesen
permissions:
  contents: read
  pull-requests: read

jobs:
  comment:
    permissions:
      pull-requests: write   # nur dieser Job schreibt
```

- `permissions:` immer explizit; nie `write-all`
- `write` nur für Jobs, die wirklich schreiben (Tags, PRs, Commits, Checks)
- Gefährlich: `contents: write` zusammen mit `pull-requests: write`, wenn in den Repository-Einstellungen "Allow GitHub Actions to create and approve pull requests" aktiv ist. Der Workflow kann dann Code ändern und den PR selbst freigeben

## 5. Pull Requests und untrusted Input

- `pull_request`: Workflows aus Forks bekommen keine Secrets und nur ein lesendes `GITHUB_TOKEN`
- `pull_request_target` läuft mit Secrets und Schreibrechten im Kontext des Ziel-Repos: nie den PR-Code auschecken oder ausführen
- Werte wie `github.event.pull_request.title`, `github.head_ref` oder Issue-Texte nie als `${{ }}` in `run:` einsetzen (Script Injection), sondern über `env:`:

```yaml
- env:
    TITLE: ${{ github.event.pull_request.title }}
  run: echo "$TITLE"
```

## 6. GitHub App Token statt PAT

- Scoped Permissions pro Repository (zusätzlich `permission-*`-Inputs zum Einschränken)
- Audit Trail als Bot-Identity
- Ruleset Bypass als Integration-Actor
- Kurzlebig, an die App gebunden statt an eine Person: kein Risiko bei Mitarbeiterwechsel
- Löst Folge-Workflows (`on: push`) aus, was `GITHUB_TOKEN` absichtlich nicht tut
- Beispiel: SKILL.md 1.2; ReleaseFlow-Variante mit zweitem Repository: releaseflow-domain, references/consumer-setup.md, Token-Strategie

`GITHUB_TOKEN` ist das automatisch erzeugte Token je Lauf; es reicht für Arbeit im eigenen Repository. PATs in Workflows vermeiden: langlebig, an eine Person gebunden, oft zu breit.

## 7. OIDC für Cloud-Zugänge

OIDC ersetzt langlebige Cloud-Keys durch kurzlebige Tokens je Job, die nur für das konfigurierte Repository (und optional Branch oder Environment) gelten. Die Cloud-Rolle vertraut dem GitHub-Identity-Provider.

```yaml
permissions:
  id-token: write   # OIDC-Token anfordern
  contents: read

jobs:
  deploy:
    runs-on: ubuntu-24.04
    steps:
      - uses: aws-actions/configure-aws-credentials@v6
        with:
          role-to-assume: arn:aws:iam::ACCOUNT:role/GitHubActionsRole
          aws-region: eu-central-1
      - uses: azure/login@v3
        with:
          client-id: ${{ secrets.AZURE_CLIENT_ID }}
          tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          subscription-id: ${{ secrets.AZURE_SUBSCRIPTION_ID }}
```

## 8. Checkliste

- [ ] Secrets automatisch maskiert, nie ausgegeben, abgeleitete Werte mit `::add-mask::`
- [ ] Fremde Actions auf SHA gepinnt
- [ ] `permissions:` explizit und minimal
- [ ] Kein `pull_request_target` mit Checkout des PR-Codes; untrusted Input über `env:`
- [ ] OIDC für Cloud statt PATs oder statischer Keys
- [ ] Produktion über Environment mit Reviewern geschützt
- [ ] Keine hartcodierten Secrets im Repository (GitLeaks)
