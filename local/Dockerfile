# The box the agent and the gate run in. It holds toolchains only: no keys, no home folder.
# run.sh builds it on first use; rebuild with ./local/run.sh --rebuild.
# Pinned by digest, like every tool below: bump on purpose, with the image tag in lib/box.sh.
FROM node:24-bookworm@sha256:2eff7bfe375e165896a9398f15ec98647a1882909c9fb31fca16dd3e1dfe3624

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

# Go: pinned, and checked against go.dev's SHA-256. 1.27.3 matches the work repos; govulncheck
# reports its standard-library advisories without failing the gate. Bump on purpose: the version
# and both sums together (https://go.dev/dl/?mode=json), and the image tag in lib/box.sh.
ARG GO_VERSION=1.27.3
ARG GO_SHA256_ARM64=a06e99309dbcbdca1a8ccd2282c3ee146e55930886e26b4f1193269587165f49
ARG GO_SHA256_AMD64=65efbc80fdc1fa2cd2631cad5b481777a68e8725f34e89f50fc6ac714e379b40
RUN set -eu; arch="$(dpkg --print-architecture)"; \
    case "$arch" in arm64) sum="$GO_SHA256_ARM64" ;; amd64) sum="$GO_SHA256_AMD64" ;; *) echo "no Go sum for $arch" >&2; exit 1 ;; esac; \
    curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz"; \
    echo "$sum  /tmp/go.tgz" | sha256sum -c -; tar -C /usr/local -xzf /tmp/go.tgz; rm /tmp/go.tgz
ENV PATH=/usr/local/go/bin:$PATH
# shellcheck from its release, not Debian's 0.9.0: that one reports functions a trap calls as unreachable (SC2317),
# so a repo's own shellcheck target fails in the box on code CI passes.
ARG SHELLCHECK_VERSION=v0.12.0
ARG SHELLCHECK_SHA256_ARM64=67c620344c90f87fe229844d537bc45499c9e6bb93efeb136d0ccf05b6f51aed
ARG SHELLCHECK_SHA256_AMD64=11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e
RUN set -eu; arch="$(dpkg --print-architecture)"; \
    case "$arch" in arm64) a=aarch64; sum="$SHELLCHECK_SHA256_ARM64" ;; amd64) a=x86_64; sum="$SHELLCHECK_SHA256_AMD64" ;; *) echo "no shellcheck sum for $arch" >&2; exit 1 ;; esac; \
    curl -fsSL -o /tmp/sc.tgz "https://github.com/koalaman/shellcheck/releases/download/${SHELLCHECK_VERSION}/shellcheck-${SHELLCHECK_VERSION}.linux.${a}.tar.gz"; \
    echo "$sum  /tmp/sc.tgz" | sha256sum -c -; tar -xzf /tmp/sc.tgz -C /tmp; mv "/tmp/shellcheck-${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/; rm -rf /tmp/sc.tgz "/tmp/shellcheck-${SHELLCHECK_VERSION}"

# Python: uv brings any Python version a repo asks for. Pinned by digest: its binary runs in every
# box, live.sh's with keys included. Bump on purpose, with the image tag in lib/box.sh.
COPY --from=ghcr.io/astral-sh/uv:0.13.15@sha256:9e1afff0fa28872489c48436636abdb8b81f1a7cb4ad2052e73cb28b834f0027 /uv /uvx /usr/local/bin/

# The install script of the same release, which checks the binary against the release's checksums.
RUN curl -sSfL "https://raw.githubusercontent.com/golangci/golangci-lint/${GOLANGCI_LINT_VERSION}/install.sh" \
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
