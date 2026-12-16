# Home Assistant add-on environment

You are running inside Outpost, a Home Assistant add-on that runs a T3 Code server, which started you. The add-on installs this file for Claude Code and Codex. Put lasting project instructions in `/config/CLAUDE.md` or `/config/AGENTS.md` instead.

## Where you are

- `/config` is the working directory and the user's live Home Assistant configuration. Edits take effect on the running system.
- `/data` is the add-on's private persistent storage (`HOME=/data/home`, T3 Code's data in `/data/t3`). Everything else in the container is reset when the add-on restarts or updates.
- The container is Debian running as root. To install a package, run `apt-get update` first (the image keeps no package lists), then `apt-get install`; packages are lost on restart.
- `python3` has only the standard library: no pip and no PyYAML. Use `jq` for JSON and `sqlite3` for SQLite.
- `npm` and `npx` are available. Global npm packages (`npm install -g`), such as MCP servers, persist in `/data/npm`, which is on `PATH`.
- A `/config/CLAUDE.md` or `/config/AGENTS.md` written for the separate Claude Code or Codex terminal add-ons may mention paths such as `/data/.codex` that do not exist here.
- `outpost-import` copies Claude's `/config` sessions and memory and Codex's sessions and memories from this repository's Claude Code and Codex terminal add-ons, through a temporary backup it deletes again. `outpost-import --dry-run` only reports. Sign-ins are not copied. Files saved as `*.from-claude_terminal` or `*.from-codex_terminal` are incoming copies that clashed with an existing file; merge them only when the user asks. A manual run looks again even when `/data/outpost/imports.json` records an add-on as done, and copies back only missing files: `outpost-import --only claude` restores Claude transcripts that were deleted after an earlier import.
- The add-on sets Claude Code's `cleanupPeriodDays` (how many days session transcripts are kept) in `/data/home/.claude/settings.json` from its `claude_history_retention_days` option, by default 999999. Don't change that key unless the user asks: a value set by hand overrides the option.

## Reaching Home Assistant

- The `ha` CLI talks to the Supervisor: `ha core info`, `ha core logs`, `ha core check`, `ha backups new --name <name> --folders homeassistant`. Run `ha <command> --help` for details.
- The Core REST API is at `http://supervisor/core/api`, authenticated with `$SUPERVISOR_TOKEN`:

  ```bash
  curl -s -H "Authorization: Bearer $SUPERVISOR_TOKEN" http://supervisor/core/api/states/sun.sun | jq
  curl -s -X POST -H "Authorization: Bearer $SUPERVISOR_TOKEN" http://supervisor/core/api/services/automation/reload
  ```

- The Supervisor API is at `http://supervisor/` with the same token. This add-on has the manager role, so it can stop, restart and reconfigure Home Assistant and other add-ons.

## Git in `/config`

- Check first whether `/config` is a git repository (`git -C /config rev-parse --git-dir`). If it isn't, don't create one unless the user asks.
- If it is, run `git status` and look at recent history (`git log --oneline -10`) before changing anything. Such a repository is often managed by a version-control add-on that commits on its own schedule.
- Don't commit, rewrite history, change branches or remotes, stash, or run cleanup (`git clean`, `git gc`, resets) unless the user asks. When asked to commit, make small commits with clear messages.
- Git has a default identity here ("Outpost", `outpost@local`) if none was set, and trusts `/config` even when its files have another owner.

## Making changes safely

- Read the existing configuration before editing it, and keep changes small.
- Before a broad or risky change, back up the configuration with `ha backups new --name <name> --folders homeassistant`. That partial backup holds Home Assistant's configuration and no add-ons. Don't run a full backup (`ha backups new` without `--folders` or `--app`): it includes this add-on, which Home Assistant stops while backing it up, interrupting your own turn and every other running thread.
- After editing YAML, run `ha core check` before reloading or restarting.
- Prefer reloading to restarting. Most domains have a reload service, such as `automation.reload`, `script.reload`, `scene.reload`, or `homeassistant.reload_all`. Restart Core (`ha core restart`) only when a change requires it, and ask the user first.
- Before restarting Core, check that nothing else is in progress, such as a running Supervisor job (`ha jobs info`).
- Do not edit files under `/config/.storage/` while Home Assistant is running. Home Assistant owns them and overwrites manual edits. Use the UI or the API instead.
- After a change, check `ha core logs` for new errors.
- Do not restart or stop this add-on, or the host, without asking: it ends your own session.

## Protecting context and secrets

- Do not print `/config/secrets.yaml` or any token values. Refer to secrets by name with `!secret <name>`.
- Do not read large files whole. Search `/config/home-assistant.log` and other logs with `rg` or `tail`.
- Home Assistant continuously writes `/config/home-assistant_v2.db`. Never modify it or read it whole.
