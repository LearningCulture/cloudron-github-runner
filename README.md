# GitHub Actions Runner für Cloudron

Ein self-hosted Runner für GitHub Actions als Cloudron-App. Er ist bei der
Organisation **LearningCulture** registriert und nimmt Jobs aller Repositories an,
die ihn über ihr Label anfordern:

```yaml
jobs:
  build:
    runs-on: [self-hosted, cloudron]
```

Läuft unter `github-runner.server.learningculture.ch`. Die Seite der App (hinter dem
Cloudron-Login) zeigt den Status und die letzten Meldungen des Runners.

## Aufbau

- `Dockerfile`: Ubuntu 24.04 mit dem offiziellen Runner (`actions/runner`, Prüfsumme
  geprüft) und den üblichen Build-Werkzeugen (git, build-essential, Node, Python, gh, jq).
- `start.sh`: legt `/app/data/runner.env` an, registriert den Runner einmalig und
  startet ihn als Benutzer `runner` (nicht root). Stürzt er ab, startet das Skript ihn neu.
- `status.py`: Statusseite und Healthcheck auf Port 8000.
- `.github/workflows/build.yml`: baut bei jedem Push auf `main` das Image
  `ghcr.io/learningculture/cloudron-github-runner` (Tags `latest` und Commit-SHA).

Der Runner liegt zur Laufzeit in `/tmp/runner` und aktualisiert sich dort selbst.
Dauerhaft gespeichert ist nur die Registrierung in `/app/data/registration`.

## Grenzen

- **Kein Docker.** Jobs mit `container:`, `services:` oder Docker-Actions laufen hier
  nicht. Docker im Runner hiesse Zugriff auf den Docker-Dienst des Servers, also auf
  alle Apps.
- **Kein `sudo apt-get install`.** Das Dateisystem ist schreibgeschützt. Fehlende
  Pakete ins `Dockerfile` aufnehmen. `actions/setup-node`, `setup-python` usw.
  funktionieren (Tool-Cache in `/tmp`).
- **Ein Job auf einmal.** Für mehr parallele Jobs die App ein zweites Mal installieren
  (anderer `RUNNER_NAME`).
- Das Arbeitsverzeichnis `/tmp/runner-work` bleibt zwischen Jobs erhalten und wird
  bei jedem Neustart der App geleert.

## Registrieren

Ein Registrierungs-Token gilt eine Stunde. Erzeugen in GitHub unter
Organisation → Settings → Actions → Runners → New runner, oder mit:

```bash
gh api -X POST orgs/LearningCulture/actions/runners/registration-token --jq .token
```

Dann im Cloudron-Terminal der App:

```bash
(umask 077 && cat > /app/data/registration-token)
```

Token einfügen, Enter, Ctrl-D. Der Runner registriert sich und löscht das Token.

## Neu registrieren

Nötig nach einer Änderung von `GITHUB_URL`, `RUNNER_NAME`, `RUNNER_LABELS` oder
`RUNNER_GROUP`, oder wenn GitHub den Runner gelöscht hat (geschieht nach 14 Tagen
offline). Im Terminal der App `rm -rf /app/data/registration/*`, neues Token wie
oben hineinschreiben, App neu starten. Den alten Eintrag in GitHub entfernt
`--replace` automatisch, wenn der Name gleich bleibt.

## Update

Der Runner aktualisiert sich selbst. Für ein neueres Grund-Image `RUNNER_VERSION`
und `RUNNER_SHA256` im `Dockerfile` anpassen (beides in den
[Release Notes](https://github.com/actions/runner/releases)), pushen, dann:

```bash
cloudron update --app github-runner.server.learningculture.ch --image ghcr.io/learningculture/cloudron-github-runner:<commit-sha>
```
