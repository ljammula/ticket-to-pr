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

# Go: pinned, and checked against go.dev's SHA-256. Bump on purpose: the version and both sums
# together (https://go.dev/dl/?mode=json), and the image tag in lib/box.sh.
ARG GO_VERSION=1.27.5
ARG GO_SHA256_ARM64=6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb
ARG GO_SHA256_AMD64=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
RUN set -eu; arch="$(dpkg --print-architecture)"; \
    case "$arch" in arm64) sum="$GO_SHA256_ARM64" ;; amd64) sum="$GO_SHA256_AMD64" ;; *) echo "no Go sum for $arch" >&2; exit 1 ;; esac; \
    curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz"; \
    echo "$sum  /tmp/go.tgz" | sha256sum -c -; tar -C /usr/local -xzf /tmp/go.tgz; rm /tmp/go.tgz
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
