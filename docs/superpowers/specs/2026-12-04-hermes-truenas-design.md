# Hermes Agent on TrueNAS — Design

Date: 2026-12-04

## Intent

A personal AI agent (Nous Research's Hermes Agent) that runs all the time on
the home TrueNAS box. It gets models through Andy's OpenRouter account, and
Andy talks to it through a private Discord server that has only Andy and the
bot. This repo is the source of truth for the setup, so it can be rebuilt or
changed from here.

## Goals

- Hermes runs as a TrueNAS custom app. It shows on the Apps page and starts on boot.
- Models come from OpenRouter. The default is `google/gemini-4-hydrogen` (switched from
  `anthropic/claude-sonnet-5.5` on 2026-12-04: similar non-coding scores, cheaper, faster).
  Switching models is a one-line change plus a redeploy, or `/model` in Discord.
- Discord is the only interface, and only Andy's Discord user ID can use the bot.
- Agent state lives on the `primary-disk` pool in its own dataset.
- Secrets never go into git or into chat with Claude.

## Non-goals (for now)

- Web dashboard, OpenAI-compatible API server, webhooks, voice.
- Other chat platforms.
- Access to other datasets (`home-share`, `media`). These can be mounted later.

## Anti-goals

- The bot answers anyone other than Andy.
- API keys or the bot token end up in the repo.
- The agent can change anything on the NAS outside its own folder.

## Constraints (checked on the box)

- TrueNAS Community Edition 25.04.2.6, Docker 27.5.0, Compose v2.32.3.
- SSH as `andy@192.168.50.194` with key auth and passwordless sudo.
- Apps run as `apps` (UID/GID 568). The apps pool is `primary-disk`.
- `midclt` `app.create` / `app.update` accept `custom_compose_config_string` (both are jobs).
- A catalog app named `hermes-agent` (v0.23.6) already exists and is stopped.
  Its data is in `/mnt/.ix-apps/app_mounts/hermes-agent/data`, with empty
  memories and sessions.
- The Hermes image seeds `config.yaml`, `.env` and `SOUL.md` into `/opt/data`
  only if they are missing. It deep-merges `config.yaml` over its built-in
  defaults and reads `/opt/data/.env` itself.

## Approaches

1. **Custom app managed from this repo — chosen.** The repo holds the compose
   file and config, and a deploy script pushes them over SSH. Everything is
   versioned, and it's the same kind of app Andy already runs.
2. **Keep the TrueNAS catalog app.** Updates are easy, but settings live in the
   TrueNAS UI form instead of the repo, and data sits in the hidden `ix-apps` path.
3. **Plain `docker compose` over SSH.** Simplest, but TrueNAS doesn't manage it:
   it isn't on the Apps page and may not restart after a reboot.

## Design

**Storage.** A new dataset `primary-disk/hermes` is mounted at
`/mnt/primary-disk/hermes`. Its `data/` folder is owned by 568:568 and mounted
into the container at `/opt/data`.

**App.** The TrueNAS custom app is named `hermes`, so it doesn't clash with the
catalog `hermes-agent`.

- Image: `nousresearch/hermes-agent:v0.23.6`, command `gateway run`.
- The container starts as root so s6 can fix ownership, then drops to 568 via
  `HERMES_UID` / `HERMES_GID`.
- Capabilities: drop all, then add back only CHOWN, DAC_OVERRIDE, FOWNER,
  KILL, SETGID and SETUID. `no-new-privileges` is set. (KILL was added at
  go-live, with Andy's OK: without it the supervisor can't signal the 568-owned
  gateway, so every stop ended in a SIGKILL.)
- Limits: 2 CPUs and 4 GB of memory. Restart policy: `unless-stopped`.
- No ports are published, because Discord traffic is outbound only.
- Timezone is `America/Los_Angeles`, so reminders fire at local time.

**Repo files**

| File | Purpose |
|---|---|
| `compose.yaml` | The custom app definition |
| `config.yaml` | Minimal Hermes config (OpenRouter provider and model, local terminal, OpenRouter `data_collection: deny`) |
| `.env.example` | Names of the secrets with no values |
| `deploy.sh` | Idempotent deploy over SSH |
| `scripts/set-secret.sh` | Sets one secret on the NAS from a hidden prompt |
| `README.md` | Discord, OpenRouter and deploy steps |
| `.gitignore` | Keeps `.env` and similar files out of git |

**Secrets** live only in `/mnt/primary-disk/hermes/data/.env` (mode 600, owner
568): `OPENROUTER_API_KEY`, `DISCORD_BOT_TOKEN`, `DISCORD_ALLOWED_USERS` and
`DISCORD_HOME_CHANNEL`. Andy runs `scripts/set-secret.sh NAME` in his own
terminal. The value is read with a hidden prompt and sent over SSH stdin, so
it never appears in argv, shell history or this chat.

**Behavior settings** that aren't secret go in the compose environment:
`DISCORD_REQUIRE_MENTION=false` (the server is private, so no @mention is
needed) and `GATEWAY_ALLOW_ALL_USERS=false`.

**deploy.sh** does the following. It's safe to rerun.

1. Create the dataset through `midclt` if it's missing.
2. Create `data/` with the right owner.
3. Push `config.yaml`. If the NAS copy changed (for example after `/model --global`),
   show the diff and ask before overwriting.
4. Create an empty `.env` stub (600) if it's missing.
5. Run `app.create` or `app.update` with the compose file.
6. Print the app state and recent logs.

**Changing models.** Edit `model.default` in `config.yaml` and run
`./deploy.sh`, or type `/model openrouter:<slug>` in Discord. Adding `--global`
in Discord writes the change to the NAS config, and the next deploy flags it.

**Old catalog app.** It stays stopped and untouched. It is deleted only after
the new app works and Andy says yes.

## Custom image (added 2026-12-06)

The app runs `ghcr.io/andykmcc/home-agent:<image/TAG>`: the Hermes image plus
`gh`, with an `/etc/gitconfig` that makes git get GitHub logins from `gh`.
GitHub Actions builds it on pushes to `main` that change `image/`, and never
overwrites a published tag. Tools live in the image; their config and logins
live in the agent's home on the dataset (`/opt/data/home`). Hermes strips
`GH_TOKEN`/`GITHUB_TOKEN` from every shell command it runs, so the GitHub token
is a `gh` login (`scripts/gh-login.sh`), not an `.env` secret. `deploy.sh`
pulls the image first and stops (exit 7) if it isn't published.

Claude Code (added 2026-12-06) is installed from npm at a pinned version with
its auto-updater off. The image sets `CLAUDE_CONFIG_DIR=/opt/data/home/.claude`,
so its login and settings land on the dataset whatever `HOME` a command runs
with. `scripts/claude-login.sh` runs the interactive `claude auth login` there.

## Calls Claude made (check these)

- Dataset name `primary-disk/hermes`, with Hermes data in a `data/` subfolder
  (this leaves room to add a workspace mount later).
- Image pinned to `v0.23.6` by tag. Upgrading means changing the tag and redeploying.
- OpenRouter `data_collection: deny`, which keeps requests on providers that
  don't store or train on prompts.
- No healthcheck, because one would need the API server enabled. TrueNAS still
  shows whether the app is running.
- Timezone taken from this Mac: `America/Los_Angeles`.

## Left to the builder

- README wording and the exact deploy script output.
