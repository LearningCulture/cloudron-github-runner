# Cloudron-Paket für einen self-hosted GitHub-Actions-Runner
# Doku: https://docs.github.com/en/actions/hosting-your-own-runners
#
# Für ein Update RUNNER_VERSION und RUNNER_SHA256 anpassen (beides steht in den
# Release Notes: https://github.com/actions/runner/releases). Der Runner
# aktualisiert sich zur Laufzeit auch selbst; das Image gibt nur den Startpunkt vor.
FROM ubuntu:24.04

ARG RUNNER_VERSION=2.338.2
ARG RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40

ENV DEBIAN_FRONTEND=noninteractive

# Das Dateisystem einer Cloudron-App ist zur Laufzeit schreibgeschützt: "sudo
# apt-get install" im Workflow geht nicht. Was die Jobs brauchen, muss hier rein.
# Sprachen über setup-node, setup-python usw. funktionieren (Tool-Cache in /tmp).
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl wget git git-lfs openssh-client gnupg jq \
      build-essential pkg-config zip unzip xz-utils zstd rsync file \
      python3 python3-venv python3-pip nodejs npm \
      procps less tzdata locales \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

# Runner herunterladen, Prüfsumme prüfen, Abhängigkeiten (libicu usw.) installieren
RUN set -eux; \
    mkdir -p /app/code/runner; cd /app/code/runner; \
    curl -fsSL -o runner.tar.gz \
      "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"; \
    echo "${RUNNER_SHA256}  runner.tar.gz" | sha256sum -c -; \
    tar xzf runner.tar.gz; rm runner.tar.gz; \
    ./bin/installdependencies.sh; \
    rm -rf /var/lib/apt/lists/*

# Jobs laufen als Benutzer "runner" (nicht root). Sein Home liegt im beschreibbaren /tmp.
RUN userdel -r ubuntu 2>/dev/null || true; \
    useradd --uid 1000 --user-group --no-create-home --home-dir /tmp/runner-home --shell /bin/bash runner; \
    git config --system --add safe.directory '*'

ENV LANG=C.UTF-8 \
    TMPDIR=/tmp \
    RUNNER_VERSION=${RUNNER_VERSION}

COPY --chmod=755 start.sh /app/pkg/start.sh
COPY --chmod=644 status.py /app/pkg/status.py

# 8000: Statusseite und Cloudron-Healthcheck. Der Runner selbst verbindet sich nur
# ausgehend mit GitHub; eingehend braucht er nichts.
EXPOSE 8000
CMD ["/app/pkg/start.sh"]
