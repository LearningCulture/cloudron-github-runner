#!/bin/bash
# Startskript für den self-hosted GitHub-Actions-Runner auf Cloudron.
#
# Läuft als root: legt die Konfiguration an, startet die Statusseite und danach
# den Runner als Benutzer "runner". Der Runner liegt in /tmp/runner, damit er sich
# selbst aktualisieren kann (das App-Dateisystem ist schreibgeschützt). Nur seine
# Registrierung (.runner, .credentials, .credentials_rsaparams) liegt dauerhaft in
# /app/data/registration und wird bei jedem Start hineinkopiert.
set -euo pipefail

DATA=/app/data
CONFIG="$DATA/runner.env"
TOKEN_FILE="$DATA/registration-token"
REG_DIR="$DATA/registration"
REG_FILES=(.runner .credentials .credentials_rsaparams)
RUN_DIR=/run/github-runner
STATE="$RUN_DIR/state.json"
OUTPUT="$RUN_DIR/output.log"
RUNNER_SRC=/app/code/runner
RUNNER_DIR=/tmp/runner
RUNNER_HOME=/tmp/runner-home
RUNNER_USER=runner

log() { echo "==> $*" 2>/dev/null || true; }

write_state() {  # phase failures last_exit
    jq -n --arg phase "$1" --argjson failures "${2:-0}" --arg last_exit "${3:-}" \
          --arg name "${RUNNER_NAME:-}" --arg labels "${RUNNER_LABELS:-}" \
          --arg url "${GITHUB_URL:-}" --argjson since "$(date +%s)" \
          '{phase: $phase, since: $since, failures: $failures, last_exit: $last_exit,
            name: $name, labels: $labels, url: $url}' > "$STATE.tmp"
    chmod 644 "$STATE.tmp"
    mv "$STATE.tmp" "$STATE"
}

# --- Verzeichnisse und Standardkonfiguration ---------------------------------
mkdir -p "$DATA" "$RUN_DIR" "$REG_DIR"
chmod 755 "$RUN_DIR"
: > "$OUTPUT"; chmod 644 "$OUTPUT"

if [ ! -f "$CONFIG" ]; then
    log "Erster Start: lege $CONFIG an"
    cat > "$CONFIG" <<'EOF'
# Einstellungen für den GitHub-Actions-Runner. Nach einer Änderung die App neu starten.
# Änderungen an GITHUB_URL, RUNNER_NAME, RUNNER_LABELS oder RUNNER_GROUP gelten erst
# nach einer neuen Registrierung (siehe README: "Neu registrieren").

# Organisation (https://github.com/ORG) oder einzelnes Repository (https://github.com/ORG/REPO)
GITHUB_URL="https://github.com/LearningCulture"

# Name des Runners in GitHub
RUNNER_NAME="cloudron"

# Zusätzliche Labels (kommagetrennt). self-hosted, Linux und X64 setzt GitHub selbst.
# Im Workflow: runs-on: [self-hosted, cloudron]
RUNNER_LABELS="cloudron"

# Runner-Gruppe der Organisation (leer = Default)
RUNNER_GROUP=""

# Arbeitsverzeichnis der Jobs. Wird bei jedem Neustart der App geleert.
WORK_DIR="/tmp/runner-work"

# Umgebungsvariablen für alle Jobs mit export setzen, z. B.:
# export HTTPS_PROXY="http://proxy.example:3128"
EOF
fi

# Konfiguration und Registrierung gehören root; die Jobs kommen nicht heran.
chown root:root "$DATA" "$CONFIG" "$REG_DIR"
chmod 755 "$DATA"
chmod 600 "$CONFIG"
chmod 700 "$REG_DIR"

load_config() {
    GITHUB_URL="" RUNNER_NAME=cloudron RUNNER_LABELS=cloudron RUNNER_GROUP=""
    WORK_DIR=/tmp/runner-work
    # shellcheck source=/dev/null
    . "$CONFIG"
    case "$WORK_DIR" in
        /tmp/?*) ;;
        *) log "WORK_DIR=$WORK_DIR ist nicht erlaubt (nur unter /tmp/)"; exit 1 ;;
    esac
    case "$GITHUB_URL" in
        https://github.com/?*) ;;
        *) log "GITHUB_URL=$GITHUB_URL ist keine GitHub-Adresse"; exit 1 ;;
    esac
}
load_config

is_registered() { [ -s "$REG_DIR/.runner" ] && [ -s "$REG_DIR/.credentials" ]; }

# --- Statusseite (Port 8000, Cloudron-Healthcheck) --------------------------
write_state starting 0 ""
setpriv --reuid=nobody --regid=nogroup --clear-groups --no-new-privs \
    env STATE_FILE="$STATE" OUTPUT_FILE="$OUTPUT" \
    python3 -u /app/pkg/status.py &
STATUS_PID=$!

STOP=0
CHILD=0
on_signal() {
    STOP=1
    if [ "$CHILD" -ne 0 ]; then
        log "Stoppe Runner (ein laufender Job wird abgebrochen)"
        kill -TERM "$CHILD" 2>/dev/null || true
    fi
}
trap on_signal TERM INT

pause() { sleep "$1" & wait $! || true; }

# Nur in einer Subshell aufrufen: exec ersetzt sie, damit Signale den Runner direkt erreichen
as_runner() {
    exec setpriv --reuid="$RUNNER_USER" --regid="$RUNNER_USER" --init-groups --no-new-privs \
        env HOME="$RUNNER_HOME" USER="$RUNNER_USER" LOGNAME="$RUNNER_USER" \
            PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
            RUNNER_TOOL_CACHE=/tmp/runner-toolcache AGENT_TOOLSDIRECTORY=/tmp/runner-toolcache \
        "$@"
}

# Frische Kopie des Runners aus dem Image (Selbst-Updates landen hier)
prepare_runner_dir() {
    rm -rf "$RUNNER_DIR" "$RUNNER_HOME" "$WORK_DIR"
    cp -a "$RUNNER_SRC" "$RUNNER_DIR"
    install -d -m 755 /tmp/runner-toolcache
    chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_DIR" /tmp/runner-toolcache
    install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 700 "$RUNNER_HOME" "$WORK_DIR"
}

# --- Registrierung -----------------------------------------------------------
register() {
    if [ ! -s "$TOKEN_FILE" ]; then
        log "Nicht registriert. Registrierungs-Token nach $TOKEN_FILE schreiben (siehe README)."
        write_state waiting_for_token 0 ""
        while [ ! -s "$TOKEN_FILE" ] && [ "$STOP" -eq 0 ]; do pause 5; done
        [ "$STOP" -eq 1 ] && return 1
    fi
    load_config
    prepare_runner_dir
    write_state registering 0 ""
    log "Registriere Runner \"$RUNNER_NAME\" bei $GITHUB_URL"

    local token
    token="$(tr -d '[:space:]' < "$TOKEN_FILE")"
    local args=(--unattended --replace --url "$GITHUB_URL" --token "$token"
                --name "$RUNNER_NAME" --work "$WORK_DIR")
    [ -n "$RUNNER_LABELS" ] && args+=(--labels "$RUNNER_LABELS")
    [ -n "$RUNNER_GROUP" ] && args+=(--runnergroup "$RUNNER_GROUP")

    if (cd "$RUNNER_DIR" && as_runner ./config.sh "${args[@]}"); then
        for f in "${REG_FILES[@]}"; do install -o root -g root -m 600 "$RUNNER_DIR/$f" "$REG_DIR/$f"; done
        rm -f "$TOKEN_FILE"
        log "Registrierung gespeichert"
        return 0
    fi
    log "Registrierung fehlgeschlagen. Das Token gilt nur eine Stunde; ein neues erzeugen."
    rm -f "$TOKEN_FILE"
    write_state waiting_for_token 1 "config"
    return 1
}

# --- Runner starten und bei Bedarf neu starten -------------------------------
FAILURES=0
while [ "$STOP" -eq 0 ]; do
    if ! is_registered; then
        register || { pause 5; continue; }
    fi

    load_config
    prepare_runner_dir
    for f in "${REG_FILES[@]}"; do
        install -o "$RUNNER_USER" -g "$RUNNER_USER" -m 600 "$REG_DIR/$f" "$RUNNER_DIR/$f"
    done
    [ "$(stat -c %s "$OUTPUT")" -gt 1048576 ] && : > "$OUTPUT"

    log "Starte Runner \"$RUNNER_NAME\" ($GITHUB_URL, Labels: $RUNNER_LABELS)"
    write_state running "$FAILURES" ""
    started=$(date +%s)

    (cd "$RUNNER_DIR" && as_runner ./run.sh) > >(tee -a "$OUTPUT") 2>&1 &
    CHILD=$!

    set +e
    wait "$CHILD"; rc=$?
    while kill -0 "$CHILD" 2>/dev/null; do wait "$CHILD"; rc=$?; done
    set -e
    CHILD=0
    [ "$STOP" -eq 1 ] && break

    # Runner in GitHub gelöscht oder länger als 14 Tage offline: neu registrieren
    if tail -n 50 "$OUTPUT" | grep -qiE 'registration (has been deleted|was not found)|re-configure the runner|runner (was )?not found'; then
        log "GitHub kennt diesen Runner nicht mehr. Registrierung verworfen; neues Token nötig."
        rm -rf "$REG_DIR.invalid"; mv "$REG_DIR" "$REG_DIR.invalid"
        install -d -o root -g root -m 700 "$REG_DIR"
        FAILURES=0
        continue
    fi

    runtime=$(( $(date +%s) - started ))
    if [ "$runtime" -lt 60 ]; then
        FAILURES=$((FAILURES + 1))
        delay=$(( 5 * 2 ** (FAILURES < 6 ? FAILURES : 6) ))
        [ "$delay" -gt 300 ] && delay=300
        log "Runner nach ${runtime}s beendet (Code $rc). Neuer Versuch in ${delay}s."
    else
        FAILURES=0
        delay=3
        log "Runner beendet (Code $rc). Starte neu."
    fi
    write_state backoff "$FAILURES" "$rc"
    pause "$delay"
done

log "Beendet"
kill "$STATUS_PID" 2>/dev/null || true
exit 0
