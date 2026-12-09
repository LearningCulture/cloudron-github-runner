"""Statusseite und Healthcheck für den GitHub-Actions-Runner auf Cloudron.

Läuft als "nobody" auf Port 8000. Cloudron fragt /healthz direkt am Container ab;
die Seite selbst liegt hinter dem Cloudron-Login (proxyAuth).

/healthz  200, solange der Runner läuft oder bewusst wartet (z. B. auf das
          Registrierungs-Token); 503 nach wiederholten Fehlstarten.
/         Statusseite mit den letzten Meldungen des Runners
"""

import html
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("STATUS_PORT", "8000"))
STATE_FILE = os.environ.get("STATE_FILE", "/run/github-runner/state.json")
OUTPUT_FILE = os.environ.get("OUTPUT_FILE", "/run/github-runner/output.log")
VERSION = os.environ.get("RUNNER_VERSION", "")
MAX_FAILURES = 3

PHASES = {
    "starting": ("Startet", "#888"),
    "waiting_for_token": ("Wartet auf das Registrierungs-Token", "#c80"),
    "registering": ("Registriert sich bei GitHub", "#888"),
    "running": ("Läuft", "#2a2"),
    "backoff": ("Neustart", "#c80"),
}


def read_state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"phase": "starting", "since": time.time(), "failures": 0}


def tail(path, lines=40):
    try:
        with open(path, errors="replace") as f:
            return f.readlines()[-lines:]
    except OSError:
        return []


def healthy(state):
    return not (state.get("phase") == "backoff" and state.get("failures", 0) >= MAX_FAILURES)


def page(state):
    phase = state.get("phase", "starting")
    label, color = PHASES.get(phase, (phase, "#888"))
    since = time.strftime("%d.%m.%Y %H:%M:%S", time.localtime(state.get("since", time.time())))
    rows = [
        ("Status", f'<b style="color:{color}">{html.escape(label)}</b> seit {since}'),
        ("Name", html.escape(state.get("name", ""))),
        ("Ziel", html.escape(state.get("url", ""))),
        ("Labels", "self-hosted, Linux, X64, " + html.escape(state.get("labels", ""))),
        ("Runner-Version (Image)", html.escape(VERSION)),
    ]
    if state.get("failures"):
        rows.append(("Fehlstarts in Folge", str(state["failures"])))
    hint = ""
    if phase == "waiting_for_token":
        hint = (
            "<p>Der Runner ist noch nicht (oder nicht mehr) bei GitHub registriert. "
            "Ein Registrierungs-Token erzeugen und im Terminal dieser App nach "
            "<code>/app/data/registration-token</code> schreiben (siehe README).</p>"
        )
    table = "".join(f"<tr><th>{k}</th><td>{v}</td></tr>" for k, v in rows)
    log = html.escape("".join(tail(OUTPUT_FILE))) or "(noch keine Meldungen)"
    return f"""<!DOCTYPE html>
<html lang="de"><head><meta charset="utf-8"><meta http-equiv="refresh" content="15">
<title>GitHub Runner</title>
<style>
body{{font-family:system-ui,sans-serif;max-width:860px;margin:2rem auto;padding:0 1rem;color:#222}}
th{{text-align:left;padding:.3rem 1rem .3rem 0;color:#555;font-weight:500}}
pre{{background:#f4f4f4;padding:1rem;overflow:auto;font-size:.85rem}}
</style></head><body>
<h1>GitHub-Actions-Runner</h1>
<table>{table}</table>{hint}
<h2>Letzte Meldungen</h2><pre>{log}</pre>
</body></html>"""


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        state = read_state()
        if self.path == "/healthz":
            ok = healthy(state)
            body = b"ok\n" if ok else b"runner failing\n"
            self.send_response(200 if ok else 503)
            ctype = "text/plain"
        elif self.path in ("/", "/index.html"):
            body = page(state).encode()
            self.send_response(200)
            ctype = "text/html; charset=utf-8"
        else:
            body = b"not found\n"
            self.send_response(404)
            ctype = "text/plain"
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
