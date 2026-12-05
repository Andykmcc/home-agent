# home-agent

[Hermes Agent](https://github.com/nousresearch/hermes-agent) running on the home TrueNAS box as the custom app `hermes`. It gets models through OpenRouter, and you talk to it in a private Discord server.

| What | Where |
|---|---|
| App definition | [compose.yaml](compose.yaml) |
| Hermes settings (model and so on) | [config.yaml](config.yaml) |
| Secret names (no values) | [.env.example](.env.example) |
| Deploy | [deploy.sh](deploy.sh) |
| Set a secret | [scripts/set-secret.sh](scripts/set-secret.sh) |
| Agent data on the NAS | `/mnt/primary-disk/hermes/data` (dataset `primary-disk/hermes`) |
| Secrets on the NAS | `/mnt/primary-disk/hermes/data/.env` (mode 600, never in git) |

Everything runs from this Mac over SSH to `andy@192.168.50.194`. To use another host, set `NAS_HOST`.

## One-time setup

### 1. Discord bot

1. Go to <https://discord.com/developers/applications>, click **New Application**, and name it (for example "Hermes"). Copy the **Application ID**.
2. On the **Bot** page:
   - Click **Reset Token** and keep the token for step 4. Treat it like a password.
   - Turn **Public Bot** off, so only you can add it to servers.
   - Under **Privileged Gateway Intents**, turn on **Message Content Intent** and **Server Members Intent**, then click **Save Changes**. Without Message Content, Discord refuses the bot's connection.
3. Invite the bot to your private server. Open this URL with your Application ID filled in:
   ```
   https://discord.com/oauth2/authorize?client_id=YOUR_APP_ID&scope=bot+applications.commands&permissions=309237763136
   ```
   This grants View Channels, Send Messages, Embed Links, Attach Files, Read Message History, Create Public Threads, Send Messages in Threads and Add Reactions.
4. In Discord, go to **User Settings → Advanced** and turn on **Developer Mode**. Then:
   - Right-click your name and choose **Copy User ID**.
   - Right-click the channel you'll chat in and choose **Copy Channel ID**.

### 2. OpenRouter key

At <https://openrouter.ai/settings/keys>, create a key just for this agent and give it a **credit limit**. It starts with `sk-or-`.

### 3. Create the dataset, then set secrets

```bash
./deploy.sh
```

The first run creates the dataset and pushes `config.yaml`. It then stops with `missing secrets: …`, which is expected at this point.

Set each secret. Every command asks for the value with a hidden prompt:

```bash
scripts/set-secret.sh OPENROUTER_API_KEY
scripts/set-secret.sh DISCORD_BOT_TOKEN
scripts/set-secret.sh DISCORD_ALLOWED_USERS   # your user ID
scripts/set-secret.sh DISCORD_HOME_CHANNEL    # optional: channel for reminders and cron output
```

Values are sent over SSH stdin, so they never land in shell history, process lists or this repo.

### 4. Deploy

```bash
./deploy.sh
```

This creates the app (or updates it and restarts it) and prints its state and the last 30 log lines. Message the bot in your channel; it answers without an @mention.

## Day to day

**Change model.** You can do it from the repo or from Discord:
- In the repo: edit `model.default` in [config.yaml](config.yaml) to any slug from <https://openrouter.ai/models>, then run `./deploy.sh`.
- In Discord: `/model openrouter:anthropic/claude-opus-5.5` switches the current chat only. Add `--global` to save it to the NAS config. The next `./deploy.sh` then shows the difference and asks before replacing it with the repo version, so copy the change into `config.yaml` if you want to keep it.

**Upgrade Hermes.** Change the image tag in [compose.yaml](compose.yaml) (tags are listed at <https://hub.docker.com/r/nousresearch/hermes-agent/tags>), then run `./deploy.sh`.

**Rotate a secret.** Run `scripts/set-secret.sh NAME`, then `./deploy.sh`.

**Logs.**
```bash
ssh andy@192.168.50.194 'sudo docker logs -f $(sudo docker ps -q --filter label=com.docker.compose.project=ix-hermes)'
```

**Stop or start.** Use the TrueNAS web UI (**Apps → hermes**), or `sudo midclt call -j app.stop hermes` / `app.start hermes` over SSH.

## What it can touch

- Shell commands run inside the container only.
- The only host folder it sees is `/mnt/primary-disk/hermes/data`. `home-share` and `media` are not mounted.
- It runs as the TrueNAS `apps` user (568), with Linux capabilities dropped to the minimum the image needs.
- No ports are published, because Discord traffic is outbound only.

## Tests

These run against the real NAS:

```bash
bash tests/validate-config.sh     # compose + config sanity
bash tests/test-set-secret.sh     # uses a throwaway .env
bash tests/test-deploy-gates.sh   # safety gates; skips once the app exists
bash tests/test-nas-safety.sh     # root never follows agent-planted links; skips once the app exists
```

## Old catalog app

An earlier install from the TrueNAS catalog, `hermes-agent`, was removed on 2026-12-04. Its data dataset, `primary-disk/ix-apps/app_mounts/hermes-agent`, was still there afterwards; this setup doesn't use it.
