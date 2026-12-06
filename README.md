# home-agent

[Hermes Agent](https://github.com/nousresearch/hermes-agent) running on the home TrueNAS box as the custom app `hermes`. It gets models through OpenRouter, and you talk to it in a private Discord server.

| What | Where |
|---|---|
| App definition | [compose.yaml](compose.yaml) |
| Container image (Hermes + `gh` + Claude Code) | [image/](image/), built by [.github/workflows/image.yml](.github/workflows/image.yml) into `ghcr.io/andykmcc/home-agent` |
| Hermes settings (model and so on) | [config.yaml](config.yaml) |
| Secret names (no values) | [.env.example](.env.example) |
| Deploy | [deploy.sh](deploy.sh) |
| Set a secret | [scripts/set-secret.sh](scripts/set-secret.sh) |
| Agent data on the NAS | `/mnt/primary-disk/hermes/data` (dataset `primary-disk/hermes`) |
| Secrets on the NAS | `/mnt/primary-disk/hermes/data/.env` (mode 600, never in git) |
| Tool logins and settings on the NAS | `/mnt/primary-disk/hermes/data/home`, the agent's `~`: `gh` in `.config/gh/hosts.yml`, Claude Code in `.claude/` |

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

### 5. GitHub access (optional)

1. At <https://github.com/settings/personal-access-tokens/new>, create a fine-grained token with an expiry date. Under **Repository access** pick only the repos Hermes should work on, and give it **Contents**, **Pull requests** and **Issues** read and write.
2. Log Hermes in:
   ```bash
   scripts/gh-login.sh
   ```
   The token is read with a hidden prompt and sent over SSH stdin. `gh` saves it in the agent's home on the dataset, so it survives restarts and upgrades. Rerun the script to rotate it.
3. Tell Hermes in Discord which name and email to commit as (it runs `git config --global user.name …` and `user.email …`).

`git clone https://github.com/you/private-repo` then works inside Hermes, because the image's `/etc/gitconfig` makes git get GitHub logins from `gh`.

### 6. Claude Code (optional)

```bash
scripts/claude-login.sh             # Claude subscription
scripts/claude-login.sh --console   # or an Anthropic Console account (API billing)
```

It opens `claude auth login` inside Hermes over SSH. Open the URL it prints, sign in, and paste the code back. The login is saved in `.claude/.credentials.json` in the agent's home on the dataset, so it survives restarts and upgrades. Rerun it to switch accounts.

## Day to day

**Change model.** You can do it from the repo or from Discord:
- In the repo: edit `model.default` in [config.yaml](config.yaml) to any slug from <https://openrouter.ai/models>, then run `./deploy.sh`.
- In Discord: `/model openrouter:anthropic/claude-opus-5.5` switches the current chat only. Add `--global` to save it to the NAS config. The next `./deploy.sh` then shows the difference and asks before replacing it with the repo version, so copy the change into `config.yaml` if you want to keep it.

**Add a CLI, or upgrade Hermes.** The image is built by GitHub Actions on every push to `main` that changes `image/`.
1. Edit [image/Dockerfile](image/Dockerfile) to add the tool. To upgrade Hermes instead, use a new version (from <https://hub.docker.com/r/nousresearch/hermes-agent/tags>) in [image/TAG](image/TAG).
2. Bump [image/TAG](image/TAG): `v<hermes version>-<build>`, for example `v0.23.6-2`, or `v0.24.0-1` for a new Hermes. A tag that's already published is never overwritten, so the build fails if you forget.
3. Put the same tag in the `image:` line of [compose.yaml](compose.yaml).
4. Push to `main` and wait for the **image** workflow to finish.
5. Run `./deploy.sh`. If the build isn't done yet, it stops with exit 7 before touching the app.

Tool config and logins belong in the agent's home (`/opt/data/home`), not in the image.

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
- On GitHub it can do whatever the token from `scripts/gh-login.sh` allows. It can also read that token, so keep the token's repos and permissions narrow.
- It can use (and read) the Claude Code login from `scripts/claude-login.sh`, so its Claude Code use counts against that account.
- No ports are published, because Discord traffic is outbound only.

## Tests

These run against the real NAS:

```bash
bash tests/validate-config.sh     # compose + config sanity
bash tests/test-set-secret.sh     # uses a throwaway .env
bash tests/test-deploy-gates.sh   # safety gates; skips once the app exists
bash tests/test-nas-safety.sh     # root never follows agent-planted links; skips once the app exists
bash tests/test-image.sh          # builds image/ on the NAS and checks gh, git and the entrypoint
bash tests/test-image-gate.sh     # deploy stops (exit 7) if the image isn't published
bash tests/test-gh-login.sh       # token checks; live check once the gh image is deployed
bash tests/test-claude-login.sh   # option and terminal checks (the sign-in itself is interactive)
```

## Old catalog app

An earlier install from the TrueNAS catalog, `hermes-agent`, was removed on 2026-12-04. Its data dataset, `primary-disk/ix-apps/app_mounts/hermes-agent`, was still there afterwards; this setup doesn't use it.
