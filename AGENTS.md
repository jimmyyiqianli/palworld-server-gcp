# AGENTS.md

Instructions for AI agents (Claude, ChatGPT/Codex, Gemini, Copilot, Cursor, Grok, etc.) helping a user deploy or operate this repo. Human docs: README.md (Traditional Chinese). Read this file first; you usually do not need to read the scripts.

## What this is
Bash tool that deploys a Palworld dedicated server on one Google Compute Engine VM, run from **Google Cloud Shell** (gcloud is preinstalled and already authenticated there). Server runs in Docker (`thijsvanloef/palworld-server-docker`).

## Task → command (run from repo root in Cloud Shell)
| User wants | Command |
|---|---|
| First deploy / re-apply everything | `./deploy.sh` (idempotent, safe to re-run) |
| Is it up? players? CPU/RAM? last backup? | `./palctl.sh status` |
| Values the server is actually using | `./palctl.sh settings` (`settings-all` for every key) |
| Change game settings | edit `game.env` → `./palctl.sh apply` → `./palctl.sh settings` |
| Online players | `./palctl.sh players` |
| Broadcast | `./palctl.sh announce "msg"` |
| Save / restart game server | `./palctl.sh save` / `./palctl.sh restart` |
| Stop VM to save money / start | `./palctl.sh stop` / `./palctl.sh start` |
| Passwords | `./palctl.sh password` |
| Backups | `./palctl.sh backups`, `backup-now` |
| Move world to another server/project | old: `export-save` → new: `./deploy.sh` then `import-save <file.tar.gz>` |
| Logs | `./palctl.sh logs [N]` |

## Files
- `config.env` — infra (bash syntax): PROJECT_ID (blank = current/only project), REGION, ZONE, VM_NAME, MACHINE_TYPE, DISK_SIZE_GB, BACKUP_RETENTION_DAYS, optional passwords, IMAGE.
- `game.env` — game settings as Docker env-file. Variable names = the image's env vars (e.g. `EXP_RATE`, `DEATH_PENALTY`, `PAL_EGG_DEFAULT_HATCHING_TIME`, `BASE_CAMP_WORKER_MAX_NUM`); full list in the image README "Environment variables".
- `deploy.sh` — billing check, APIs, network, static IP `palworld-ip`, firewall, bucket, service account, secrets, VM create or metadata update.
- `palctl.sh` — day-2 operations (table above).
- `lib/common.sh` — shared helpers (config loading, project resolution, IAP ssh, metadata push).
- `vm/startup.sh` — runs on the VM at every boot and on apply; installs Docker and helpers `palapi`, `palworld-backup`, `palworld-restore`; recreates the container only when config hash changes.

## Rules (things that commonly go wrong)
1. **game.env values must not be quoted and must not have inline comments** (Docker env-file keeps quotes/`#` literally). Comments only on their own line.
2. **Do not edit `PalWorldSettings.ini` on the VM.** The image regenerates it from env vars on every start. Change `game.env` and run `apply`.
3. Verify settings with `./palctl.sh settings` (queries the live REST API), not by reading the ini.
4. If settings are ignored, check for `WorldOption.sav` in `/palworld/Pal/Saved/SaveGames/0/<id>/` (usually from an uploaded single-player/co-op world); it overrides most ini settings.
5. Eggs already in an incubator keep their old timer; take them out and put them back.
6. Never print, commit, or paste the admin password. Secrets live only in `~/.palworld/<project>.secrets.env` (Cloud Shell) and VM metadata. `.gitignore` excludes them.
7. Do not open firewall ports beyond UDP 8211. SSH is IAP-only (35.235.240.0/20); REST API 8212 is bound to 127.0.0.1 on the VM. To call it, use `vm_ssh "sudo palapi GET /v1/api/<info|players|metrics|settings>"` (POST: `save`, `announce`, `shutdown`).
8. `apply`, `restart`, `stop`, `import-save` restart the game server (~1–2 min) and disconnect players; warn the user first. They save before stopping.
9. A brand-new VM needs ~5–10 min (Docker install + game download) before `status` shows "回應正常". Do not treat "尚未回應" as failure before that.
10. Multiple GCP projects: run `gcloud config set project <ID>` or set `PROJECT_ID` in config.env.
11. If typing long commands into a browser-based Cloud Shell via automation, keep each command short; very long pastes can freeze the terminal.

## Output language
Script output and README are Traditional Chinese. Reply to the user in their language.

## Cost reference (asia-east1, e2-standard-4)
VM ≈ US$0.16/h while running; 50 GB disk ≈ US$5/month; stopped VM pays only disk + static IP.
