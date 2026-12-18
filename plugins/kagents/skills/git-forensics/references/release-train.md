# Git-Forensics: ReleaseFlow-Release-Train

## Inhalt
1. Branch-Struktur
2. Tag-Typen
3. Release-Train-Analyse

Prozess, Phasen und Guardrails: Skill `releaseflow-domain`.

## 1. Branch-Struktur
```
feature/* → dev/vX.Y.Z (Alpha-Phase)
fix/*     → dev/vX.Y.Z oder release/vX.Y.Z (Alpha/Beta)
dev/vX.Y.Z → release/vX.Y.Z (Feature-Freeze Promotion)
release/vX.Y.Z → main (Stable-Release)
```

## 2. Tag-Typen
- **Alpha:** `vX.Y.Z-alphaN` (instabil, Development)
- **Beta:** `vX.Y.Z-betaN` (pre-release Testing)
- **Freeze:** `vX.Y.Z-freeze` (Feature-Freeze Markierung)
- **Stable:** `vX.Y.Z` (Release-Tag)
- **Smart Tags:** `vX`, `vX.Y`, `latest` (automatisch verschoben bei Stable-Release)

## 3. Release-Train Analyse
```bash
# Commits im Release-Train finden
git log --all --grep="dev/v" --oneline

# Zwischen Release-Versions
git log vX.Y.Z-freeze..release/vX.Y.Z
```

Freeze-Tags markieren den Feature-Freeze-Punkt. Backflow PRs (`main` → offene `dev/*`) nach Stable-Release prüfen.

