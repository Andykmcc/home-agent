# Hermes Agent on TrueNAS Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run Hermes Agent as a repo-managed TrueNAS custom app that uses OpenRouter for models and Discord for chat.

**Architecture:** The repo holds `compose.yaml` and `config.yaml`. `deploy.sh` runs on the Mac and drives the NAS over SSH with `midclt`: it creates the dataset, pushes the config, and creates or updates the custom app. Secrets go into the NAS-side `.env` through `scripts/set-secret.sh` and never touch the repo.

**Tech Stack:** Bash, SSH, TrueNAS middleware (`midclt`), Docker Compose (TrueNAS custom app), Hermes Agent `v0.23.6`, OpenRouter, Discord.

**Spec:** `docs/superpowers/specs/2026-12-04-hermes-truenas-design.md`

## Global Constraints

- NAS: `andy@192.168.50.194` (override with `NAS_HOST`). Commands that need sudo run under passwordless `sudo`.
- App name `hermes`. Image `nousresearch/hermes-agent:v0.23.6`. Command `gateway run`.
- Dataset `primary-disk/hermes` mounted at `/mnt/primary-disk/hermes`. Data in `/mnt/primary-disk/hermes/data`, owned 568:568, mounted at `/opt/data`.
- Container: `user: "0:0"`, `HERMES_UID=568`, `HERMES_GID=568`, `cap_drop: [ALL]`, `cap_add: [CHOWN, DAC_OVERRIDE, FOWNER, SETGID, SETUID]`, `security_opt: [no-new-privileges=true]`, limits 2 CPUs / 4096M, `restart: unless-stopped`, no `ports`, `TZ=America/Los_Angeles`.
- Compose environment: `DISCORD_REQUIRE_MENTION=false`, `GATEWAY_ALLOW_ALL_USERS=false`.
- `config.yaml`: `model.provider: openrouter`, `model.default: anthropic/claude-sonnet-5.5`, `terminal.backend: local`, `provider_routing.data_collection: deny`.
- Secrets live only in `/mnt/primary-disk/hermes/data/.env` (mode 600, owner 568:568). Allowed names: `OPENROUTER_API_KEY`, `DISCORD_BOT_TOKEN`, `DISCORD_ALLOWED_USERS`, `DISCORD_HOME_CHANNEL`. The first three are required before the app is created.
- No script ever prints a secret value.
- Leave the catalog app `hermes-agent` and `/mnt/.ix-apps/app_mounts/hermes-agent` untouched.
- Commit to branch `hermes-setup` (the repo has no commits yet; `main` is unborn).

## Review Focus

1. A secret value with spaces, quotes, `$`, `#` or a newline would corrupt `.env`. `set-secret.sh` must reject it, leave the file unchanged, and exit non-zero (tested in Task 2).
2. Setting the same secret twice must leave exactly one line holding the newest value (tested in Task 2).
3. Running `deploy.sh` before the required secrets are set must stop before `app.create` and list only the missing *names* (tested in Task 3).
4. Hermes may rewrite `config.yaml` at startup, which would make every deploy report "changed on NAS". Check this after the first real start (Task 4, Step 4).
5. If the NAS is unreachable, `deploy.sh` and `set-secret.sh` must fail within about 10 seconds with a clear message and change nothing. This comes from `ConnectTimeout=8` and a preflight `true` check (tested in Task 3).

---

### Task 1: App definition and config

**Files:**
- Create: `.gitignore`, `.env.example`, `config.yaml`, `compose.yaml`
- Test: `tests/validate-config.sh`

**Interfaces:**
- Produces: `compose.yaml`, a valid TrueNAS custom-app compose file with one service, `hermes`. Produces `config.yaml`, a minimal Hermes config that Hermes deep-merges over its defaults.

- [ ] **Step 1: Write `tests/validate-config.sh`.** It pipes each file over SSH to the NAS and checks:
  - `compose.yaml` passes `sudo docker compose -f - config -q`.
  - Both files parse with the NAS's `python3 -c 'import yaml,sys; yaml.safe_load(sys.stdin)'`.
  - `compose.yaml` has no `ports:` key and no `env_file:` key.
  - `config.yaml` has `model.default == "anthropic/claude-sonnet-5.5"`, `model.provider == "openrouter"` and `provider_routing.data_collection == "deny"`.
  - Neither file contains `sk-or-` or a string that looks like a Discord token (`[A-Za-z0-9_-]{24,}\.[A-Za-z0-9_-]{6}\.`).

  It prints `PASS`/`FAIL` per check and exits non-zero on any failure.
- [ ] **Step 2: Run it.** `bash tests/validate-config.sh` should FAIL because the files don't exist yet.
- [ ] **Step 3: Write the four files.**
  - `compose.yaml` follows the Global Constraints exactly, with service name `hermes`. Model it on the catalog app's hardening, with a bind volume `/mnt/primary-disk/hermes/data:/opt/data`.
  - `config.yaml` holds only the keys in the Global Constraints, plus a comment that says how to switch models.
  - `.env.example` lists the four secret names with empty values and a one-line comment each.
  - `.gitignore` covers `.env`, `*.env` except `.env.example`, and `.DS_Store`.
- [ ] **Step 4: Run it again.** `bash tests/validate-config.sh` should print all PASS.
- [ ] **Step 5: Commit.** `git checkout -b hermes-setup`, then commit these files plus the spec and this plan: `feat: hermes compose and config for TrueNAS custom app`.

### Task 2: `scripts/set-secret.sh`

**Files:**
- Create: `scripts/set-secret.sh`, `scripts/lib.sh`
- Test: `tests/test-set-secret.sh`

**Interfaces:**
- Produces `scripts/lib.sh`, which is sourced by both scripts:
  - `NAS_HOST` (default `andy@192.168.50.194`)
  - `DATA_DIR=/mnt/primary-disk/hermes/data`
  - `ENV_PATH="${HERMES_ENV_PATH:-$DATA_DIR/.env}"`
  - `nas() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$NAS_HOST" "$@"; }`
  - `preflight()`, which runs `nas true` or exits 2 with `cannot reach $NAS_HOST over SSH`
  - `SECRET_NAMES=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS DISCORD_HOME_CHANNEL)`
  - `REQUIRED_SECRETS=(OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS)`
- Produces the CLI `scripts/set-secret.sh NAME`. It reads the value from a hidden prompt (`read -rs`), or from stdin when stdin is not a TTY. Exit codes: 0 ok, 1 bad name or value, 2 NAS unreachable.

- [ ] **Step 1: Write `tests/test-set-secret.sh`.** It sets `HERMES_ENV_PATH=/tmp/hermes-test-$$.env` and removes that file on the NAS at exit. It asserts:
  - `echo 'sk-or-v1-abc123' | scripts/set-secret.sh OPENROUTER_API_KEY` exits 0. Afterwards the remote file has exactly one line `OPENROUTER_API_KEY=sk-or-v1-abc123`, mode `600`, owner `568:568`.
  - Setting it again to `sk-or-v1-def456` leaves exactly one `OPENROUTER_API_KEY=` line, holding the new value.
  - `echo 'has space' | …`, `echo 'a$b' | …`, `echo "a'b" | …` and `echo 'a#b' | …` each exit 1, and the remote file's sha256 is unchanged.
  - `echo x | scripts/set-secret.sh NOT_A_SECRET` exits 1.
  - The script's stdout and stderr across all runs never contain `abc123` or `def456`.
- [ ] **Step 2: Run it.** `bash tests/test-set-secret.sh` should FAIL (script missing).
- [ ] **Step 3: Implement `scripts/lib.sh` and `scripts/set-secret.sh`.**
  - Accept only values matching `^[A-Za-z0-9._,:/+=-]+$`. That covers OpenRouter keys, Discord tokens and comma-separated IDs, so the line can be written unquoted.
  - On the NAS, run a `sudo python3 -I` snippet sent over stdin. The name and value go as lines on stdin after the script, never in argv. The snippet replaces or appends the line, writes a temp file in the same directory, sets `chmod 600` and `chown 568:568`, then `os.replace`s it into place.
  - Print only `set NAME on NAS`.
- [ ] **Step 4: Run it again.** `bash tests/test-set-secret.sh` should print all PASS. `bash -n scripts/*.sh` should be clean.
- [ ] **Step 5: Commit.** `feat: set-secret script writes NAS .env without exposing values`.

### Task 3: `deploy.sh`

**Files:**
- Create: `deploy.sh`
- Test: `tests/test-deploy-gates.sh`

**Interfaces:**
- Consumes: `scripts/lib.sh` (`nas`, `preflight`, `DATA_DIR`, `ENV_PATH`, `REQUIRED_SECRETS`).
- Produces the CLI `./deploy.sh [--yes]`, which is idempotent. Exit codes:
  - 0 when the app is deployed.
  - 3 when stopped at the secrets gate.
  - 4 when the user declined to overwrite a config that was changed on the NAS.
  - 2 when the NAS is unreachable.

  It writes the marker `/mnt/primary-disk/hermes/.deployed-config.sha256`.

- [ ] **Step 1: Write `tests/test-deploy-gates.sh`.** It asserts:
  - `NAS_HOST=andy@192.0.2.1 ./deploy.sh` exits 2 within 15 seconds and prints `cannot reach`.
  - With `HERMES_ENV_PATH` pointing at an empty temp file, `./deploy.sh --yes` exits 3. Its output names every entry of `REQUIRED_SECRETS` and contains no `=` followed by a value.
  - `sudo midclt call app.query '[["name","=","hermes"]]'` still returns `[]` after that run.
- [ ] **Step 2: Run it.** `bash tests/test-deploy-gates.sh` should FAIL.
- [ ] **Step 3: Implement `deploy.sh`.** Steps, in order, each printing a one-line status:
  1. Run `preflight`.
  2. If `zfs list primary-disk/hermes` fails, run `sudo midclt call pool.dataset.create '{"name":"primary-disk/hermes"}'`.
  3. Run `sudo install -d -o 568 -g 568 -m 750 "$DATA_DIR"`.
  4. Push `config.yaml`:
     - Read the NAS file's sha256 and the marker.
     - If the NAS file exists and its hash differs from the marker, print `diff -u` (NAS against repo) and ask `Overwrite NAS config.yaml with repo version? [y/N]`. `--yes` skips the prompt; a "no" exits 4.
     - Otherwise write the file with `sudo install -o 568 -g 568 -m 640` from stdin and update the marker.
  5. If `ENV_PATH` is missing, create an empty one (600, 568:568).
  6. Check each `REQUIRED_SECRETS` name with `sudo grep -qE "^NAME=.+" "$ENV_PATH"`. If any are missing, print `missing secrets: …`, give the `scripts/set-secret.sh NAME` hint, and exit 3.
  7. Build the JSON payload locally with `python3 -c 'import json,sys; …'`. Pipe it into `nas 'sudo midclt call -j app.create "$(cat)"'` if the app is absent; otherwise use `app.update hermes` followed by `app.redeploy hermes`.
  8. Print the app `state` and the last 30 lines of `sudo docker logs` for the `hermes` container, found with `docker ps --filter label=com.docker.compose.project=ix-hermes`.
- [ ] **Step 4: Run the tests again.** `bash tests/test-deploy-gates.sh` should print all PASS. `bash -n deploy.sh` should be clean.
- [ ] **Step 5: Run `./deploy.sh` against the real env path.** Expected: the dataset is created, `config.yaml` is pushed, and the script exits 3 with `missing secrets: OPENROUTER_API_KEY DISCORD_BOT_TOKEN DISCORD_ALLOWED_USERS`. Rerun it to confirm it is idempotent (same result, no prompt).
- [ ] **Step 6: Commit.** `feat: deploy script creates dataset, pushes config, manages custom app`.

### Task 4: README, go-live, verification

**Files:**
- Create: `README.md`

- [ ] **Step 1: Write `README.md`.** Sections:
  - What this is.
  - One-time Discord setup: Developer Portal → New Application → Bot → Reset Token. Turn on Message Content Intent. Under OAuth2 URL Generator, pick scopes `bot` and `applications.commands` and the permissions View Channels, Send Messages, Send Messages in Threads, Create Public Threads, Read Message History, Attach Files, Embed Links and Add Reactions. Then invite the bot. Turn on Developer Mode, then copy your user ID and channel ID.
  - OpenRouter key with a credit limit.
  - Setting secrets with `scripts/set-secret.sh`.
  - Deploy.
  - Changing models: edit `config.yaml` + deploy, or `/model openrouter:<slug>` with `--global` in Discord.
  - Upgrading Hermes: change the tag, then deploy.
  - Logs: `ssh … sudo docker logs`.
  - Where the data lives.
  - The old catalog app.
- [ ] **Step 2: Hand off to Andy.** Andy does the Discord and OpenRouter setup from the README, then runs `scripts/set-secret.sh` for all four names in his own terminal. Wait for his go-ahead.
- [ ] **Step 3: Run `./deploy.sh`.** Expected: it exits 0, the app state is `RUNNING`, and the logs show the Discord gateway connected with no auth errors. A missing or invalid `OPENROUTER_API_KEY`, or a missing `DISCORD_BOT_TOKEN`, shows up here.
- [ ] **Step 4: Check whether config.yaml is rewritten (Review Focus 4).** After 60 seconds, compare the NAS `config.yaml` sha256 with the marker.
  - If they differ, Hermes rewrites the file at startup. Change step 7 of `deploy.sh` to refresh the marker after the app reports `RUNNING` and the hash has been stable for 10 seconds.
  - Rerun `./deploy.sh` and confirm it doesn't prompt.
- [ ] **Step 5: End-to-end check with Andy.**
  - Andy sends a message in the channel. The bot replies without an @mention.
  - `/model` shows `anthropic/claude-sonnet-5.5` via OpenRouter.
  - Restart check, with no NAS reboot needed: `sudo midclt call -j app.stop hermes` then `app.start hermes` brings the app back `RUNNING`, and the bot replies again.
- [ ] **Step 6: Commit.** `docs: README for setup, model switching, upgrades`. Then follow superpowers:finishing-a-development-branch.
- [ ] **Step 7: Old catalog app.** Ask Andy whether to delete the stopped `hermes-agent` catalog app and its ix-apps data. Do nothing without a yes.
