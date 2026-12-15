# The box the agent and the gate run in. It holds toolchains only: no keys, no home folder.
# run.sh builds it on first use; rebuild with ./local/run.sh --rebuild.
FROM node:24-bookworm

# Extra root certificates, for networks that inspect TLS (Zscaler and the like): run.sh copies the
# .crt files in ~/.cache/ticket-to-pr/ca/ here (none on most machines). Every tool below, and the
# agents and gates later, trust them through the system bundle.
COPY ca/ /usr/local/share/ca-certificates/extra/
RUN update-ca-certificates >/dev/null
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt \
    REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt PIP_CERT=/etc/ssl/certs/ca-certificates.crt \
    GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt UV_NATIVE_TLS=1

ARG GOLANGCI_LINT_VERSION=v2.14.0

RUN apt-get update \
 && apt-get install -y --no-install-recommends git jq ca-certificates curl make python3 python3-venv \
      postgresql-client \
 && rm -rf /var/lib/apt/lists/*

# Go: the latest stable release at build time.
RUN set -eu; arch="$(dpkg --print-architecture)"; v="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -1)"; \
    curl -fsSL "https://go.dev/dl/${v}.linux-${arch}.tar.gz" | tar -C /usr/local -xz
ENV PATH=/usr/local/go/bin:$PATH

# Python: uv brings any Python version a repo asks for.
COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/

RUN curl -sSfL https://raw.githubusercontent.com/golangci/golangci-lint/HEAD/install.sh \
      | sh -s -- -b /usr/local/bin "${GOLANGCI_LINT_VERSION}"

# Agents (one file each in agents/), plus pnpm and yarn through corepack. Adding an agent: add its
# npm package here, or its own RUN line, and see agents/README.md.
ARG AGENT_PACKAGES="@anthropic-ai/claude-code @openai/codex @github/copilot"
RUN npm install -g ${AGENT_PACKAGES} && corepack enable

# Caches live in a volume mounted at /cache; HOME is a fresh folder per run.
ENV GOMODCACHE=/cache/go/mod GOCACHE=/cache/go/build GOLANGCI_LINT_CACHE=/cache/golangci \
    npm_config_cache=/cache/npm UV_CACHE_DIR=/cache/uv COREPACK_HOME=/cache/corepack \
    XDG_CACHE_HOME=/cache/xdg UV_LINK_MODE=copy CI=true \
    UV_PYTHON_INSTALL_DIR=/cache/uv-python
# uv's Pythons live in the cache volume, not in HOME: HOME is a folder on the Mac's case-insensitive
# disk, where CPython's terminfo files (2621a and 2621A) collide and the extraction fails.
WORKDIR /work
