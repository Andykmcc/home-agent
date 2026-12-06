# Hermes plus the extra CLIs the agent may use (gh, Claude Code). GitHub Actions builds this and
# pushes it to ghcr.io/andykmcc/home-agent:<image/TAG> (.github/workflows/image.yml).
# To change the image, edit this file and bump image/TAG.
#
# Tools go here; their config and logins live in the agent's home on the NAS
# (/opt/data/home), so they survive restarts, redeploys and image upgrades.

# Set from image/TAG by CI: v0.23.6-1 builds on nousresearch/hermes-agent:v0.23.6.
ARG HERMES_VERSION
FROM nousresearch/hermes-agent:${HERMES_VERSION}

# GitHub CLI, from GitHub's apt repository.
RUN set -eux; \
    install -d -m 755 /etc/apt/keyrings; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends gh; \
    rm -rf /var/lib/apt/lists/*; \
    gh --version

# Claude Code, pinned. Its login (.credentials.json) and settings (.claude.json)
# go in CLAUDE_CONFIG_DIR, in the agent's home on the dataset, whatever HOME a
# command runs with. npm 12 blocks install scripts, so this package (which fetches
# its native binary that way) is allowed by name. The pinned version can't update
# itself, so the updater is off; to upgrade, change the version here and bump image/TAG.
ARG CLAUDE_CODE_VERSION=2.1.337
RUN set -eux; \
    npm install -g --prefix /usr/local --allow-scripts=@anthropic-ai/claude-code \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}"; \
    npm cache clean --force; \
    claude --version
ENV CLAUDE_CONFIG_DIR=/opt/data/home/.claude \
    DISABLE_AUTOUPDATER=1

# Git gets GitHub logins from gh. Root-owned, so the agent can't change it.
COPY gitconfig /etc/gitconfig

LABEL org.opencontainers.image.source=https://github.com/Andykmcc/home-agent
