# AGENTS.md

This repository is a Home Assistant add-on repository (`repository.yaml`) with three add-ons. Two serve a ttyd web terminal through Home Assistant ingress on port 7681 and start a coding agent in `/config`; the third runs a T3 Code server that T3 Code apps connect to:

- `claude-terminal/` runs Anthropic's Claude Code, installed with the native installer.
- `codex-terminal/` runs OpenAI's Codex CLI, installed from npm.
- `outpost/` is **Outpost for T3 Code**: it runs a pinned T3 Code server (port 3773, no ingress) with `/config` as its project. Claude Code and Codex are installed into `/data` from the T3 Code app, not bundled. It is unofficial. T3 Tools, Inc. owns the T3 Code name and logos, and its trademark policy (`TRADEMARK.md` in `pingdotgg/t3code`) asks for own branding with factual references only. So everything that is ours (slug, image and package names, workflow, job and branch names) is named Outpost, "T3 Code" appears only where it factually describes the server it runs, and the add-on ships no T3 logo or icon. Keep the unofficial notice in the manifest description and at the top of DOCS.md and both READMEs.

## Layout

Every add-on has `config.yaml` (Supervisor manifest, options and defaults), `Dockerfile`, `run.sh` (startup), `DOCS.md` (the documentation Home Assistant shows), `README.md` and `CHANGELOG.md`.

- `claude-terminal/`
  - `build.yaml` lists the per-arch base images.
  - `scripts/` contains the session picker and the build-time ttyd index patch that adds mobile input hints.
  - `tests/` contains the Playwright end-to-end tests.
  - The options are `auto_launch_claude`, `auto_update_claude`, `permission_mode` and `claude_code_oauth_token`; `translations/en.yaml` holds their names and descriptions.
- `codex-terminal/`
  - The `Dockerfile` pins its own multi-arch base image, the Codex release (`CODEX_RELEASE`) and `BUILD_VERSION`.
  - `codex-auth-launcher.sh` is the login menu shown before Codex starts.
  - `codex-defaults.toml` becomes `/etc/codex/config.toml`.
  - `reset-codex-version.sh` removes a user-installed Codex override.
  - `tests/` contains the daemon, approval-default and version-selection checks that CI runs.
  - It has no options.
- `outpost/`
  - The `Dockerfile` pins its Debian base image (`base-debian`, because T3 Code is glibc-linked), `T3_VERSION` and the per-architecture archive checksums `T3_SHA256_ARM64` and `T3_SHA256_X64` from the release's `SHA256SUMS`. It also pins npm from the npm registry (`NPM_VERSION`, `NPM_SHA512`, the SHA-512 behind the registry's `dist.integrity`), because Debian's `npm` package is older and about 100 MB larger. npm 11 is the newest line that supports Debian's Node.js 20. This is a manual pin like the `ha` CLI's `CLI_VERSION`: nothing bumps it automatically. The `ha` CLI is also checked against `CLI_SHA256_AMD64`/`CLI_SHA256_AARCH64`, the SHA-256 digests GitHub records for the release assets (the release publishes no checksum file); claude-terminal and codex-terminal still download `ha` by version without a checksum. Node.js is Debian's `nodejs` package, unpinned inside the pinned base tag, so its patch level follows Debian's security updates at build time (pinning an exact apt version would break builds once Debian replaces it). The add-on version lives only in `config.yaml`.
  - `t3-wrapper.sh` becomes `/usr/local/bin/t3`, which points `t3` at `/data/t3` and refuses `update`, `install`, `uninstall`, `service` and `up`, also after global flags.
  - `home-assistant-context.md` is installed as Claude's rules file and Codex's global `AGENTS.md` under `/data/home`, never in `/config`.
  - `claude-retention.sh` (`/opt/outpost/`, sourced by `run.sh` and `outpost-import`) reads which `cleanupPeriodDays` Claude Code applies in `/config`: managed, then `/config/.claude/settings.local.json` and `settings.json`, then the user's `/data/home/.claude/settings.json`; missing is Claude's default, 30. Its header lists what Claude Code 2.1.350 did offline with each file state: a malformed file, anything but one JSON object, a directory, or a rejected value (0, 30.5, "30", null) pauses the cleanup; a missing file, a dangling symlink or a whitespace-only file counts as no settings (30 days); integer-valued literals such as 30.0 and 1e3 count and are normalised to integers. Only claim "paused" for states real Claude was shown to pause on; `tests/retention.sh` checks the dangling, whitespace and paused cases against real Claude.
  - `outpost-import.sh` becomes `/usr/local/bin/outpost-import`, which imports Claude's `/config` project folder and Codex's `sessions`, `archived_sessions` and `memories` from this repository's `claude_terminal`/`codex_terminal` (same repository prefix as Outpost's slug) through a temporary unencrypted partial backup (`POST /backups/new/partial` with `addons` and `background: true`, the job's `reference` for the slug, download, `DELETE`). It waits for the Supervisor's state to be `running` (backups are refused before). The backup's name and job are recorded in `/data/outpost/import-pending.json` before and while it is made; every add-on start runs `outpost-import --sweep` (or `--startup` with the option on), which deletes recorded and pattern-named (`outpost-import-tmp-(claude|codex)_terminal-<12 hex>`) leftovers. `import-archive.py` (`/opt/outpost/`) streams the download, keeps only that allowlist, rejects links, devices and unsafe paths, and never overwrites, except a `.jsonl` transcript that is a prefix of the incoming one; a clash is saved as `<name>.from-<source>`, one copy per source. The summary counts imported files by kind and, for Claude, those older than the retention in force (`--retention-days`), which Claude would delete. `outpost-import` prints plain lines without colour codes when it runs manually and its output isn't a terminal. `imports.json` keeps `first` (the first run that copied files) and `latest` per source; a 0.1.1 flat record is read as both. A manual run ignores `imports.json`, which is the recovery path for files Claude deleted after an import.
  - `tests/startup.sh` is the startup test CI runs on the host against the built image; `tests/import.sh` tests `outpost-import` against `tests/fake_supervisor.py`, with backups built by `tests/make_backup.py` and, with the real securetar, `tests/make_backup_securetar.py`. `tests/retention.sh` tests `configure_claude_retention` from `run.sh` against settings files in many states, then installs the real Claude Code with Anthropic's installer (network needed; `SKIP_REAL_CLAUDE=1` skips it) and checks that Claude deletes a 60-day-old transcript at a 30-day retention and keeps it at the default.
  - The options are `environment_name`, `t3_connect_email`, `lan_access`, `claude_code_oauth_token`, `import_terminal_addons` and `claude_history_retention_days` (`int(1,999999)`, default 999999); `translations/en.yaml` holds their names and descriptions.

At runtime, `/config` is the user's live Home Assistant configuration (read-write) and `/data` is the add-on's private persistent storage. `HOME` is `/data/home`, and everything outside `/data` and `/config` is reset when the add-on restarts or updates. All three add-ons have `hassio_role: manager` and the pinned `ha` CLI (`CLI_VERSION`).

Each add-on ships a context file for the agents that run inside it. These files are written for end users' Home Assistant sessions, so don't follow them as instructions for working on this repository. One example is `codex-terminal/AGENTS.md`, which is installed as `/config/AGENTS.md`.

## Build and run locally

Use Docker; on macOS, OrbStack provides `docker`. For claude-terminal, build with the base image for your host's architecture (`aarch64-base` on Apple Silicon, `amd64-base` on Intel/AMD) so it runs natively:

```bash
docker build --build-arg BUILD_FROM=ghcr.io/home-assistant/aarch64-base:3.22 -t local/claude-terminal:test ./claude-terminal
docker run -d --name claude-dev -p 127.0.0.1:7681:7681 \
  -e INGRESS_ONLY=false -e AUTO_LAUNCH_CLAUDE=false -e AUTO_UPDATE_CLAUDE=false -e PERMISSION_MODE=default \
  -v "$PWD/config/claude-data:/data" -v "$PWD/config/ha:/config" local/claude-terminal:test

docker build -t local/codex-terminal:test ./codex-terminal   # ignores BUILD_FROM
docker run -d --name codex-dev -p 127.0.0.1:7682:7681 -e INGRESS_ONLY=false \
  -v "$PWD/config/codex-data:/data" -v "$PWD/config/ha:/config" local/codex-terminal:test
```

For outpost:

```bash
docker build -t local/outpost:test ./outpost   # ignores BUILD_FROM
docker run -d --name outpost-dev -p 127.0.0.1:3773:3773 -e LAN_ACCESS=true \
  -v "$PWD/config/outpost-data:/data" -v "$PWD/config/ha:/config" local/outpost:test
IMAGE=local/outpost:test outpost/tests/startup.sh   # what CI runs
```

`LAN_ACCESS=true` makes T3 Code listen beyond the container's loopback; the log then shows a pairing code. `ENVIRONMENT_NAME`, `T3_CONNECT_EMAIL`, `CLAUDE_CODE_OAUTH_TOKEN` and `LAN_HOST_ADDRESS`/`LAN_HOST_PORT` override options and Supervisor lookups for local runs. Use a throwaway `--base-dir` (or a container) for any `t3` experiment, never your own T3 Code data.

`config/` is git-ignored. Open http://localhost:7681 and check `docker logs <name>`. `INGRESS_ONLY=false` lets the published port through; without it, both terminal add-ons refuse every client but ingress (see `forward_web_terminal` in `run.sh`). There is no Supervisor locally, so `ha` commands, `http://supervisor/...` calls and `bashio::config` all fail. claude-terminal reads its options through `get_addon_option` in `run.sh`: an environment override (`AUTO_LAUNCH_CLAUDE=true|false`, `AUTO_UPDATE_CLAUDE=true|false`, `PERMISSION_MODE=default|acceptEdits|auto|plan`, `CLAUDE_CODE_OAUTH_TOKEN=<token>`) takes precedence, otherwise the default applies. If an override is unset, the log shows harmless "Failed to get addon config" errors.

To lint the Dockerfiles, run the same hadolint version as CI:

```bash
docker run --rm -i ghcr.io/hadolint/hadolint:v2.15.1 < claude-terminal/Dockerfile
```

## End-to-end tests (claude-terminal)

The Playwright tests in `claude-terminal/tests/` start their own container from a built image, on a free port, and remove it afterwards. They drive the web terminal directly, through an ingress-like proxy under `/api/hassio_ingress/<token>/`, and under phone emulation.

```bash
npm --prefix claude-terminal/tests ci
npm --prefix claude-terminal/tests run install-browsers   # Chromium + WebKit, once
IMAGE=local/claude-terminal:test npm --prefix claude-terminal/tests test
# Skip the test that needs to reach Anthropic's API
IMAGE=local/claude-terminal:test npm --prefix claude-terminal/tests test -- --grep-invert @network
```

On failure, `claude-terminal/tests/test-results/` holds the terminal buffer, container logs, a screenshot and a trace (`npx playwright show-trace <trace.zip>`). The tests read the screen through ttyd's `window.term` and poll it with timeouts. Select session picker entries by label, not by number.

## CI

`.github/workflows/build.yml` runs on pull requests, on pushes to `main` and on manual dispatch.

- `check` looks up whether `ghcr.io/incognitojam/{arch}-<add-on>:<version>` exists for the version in each `config.yaml`, using `.github/scripts/ghcr-tag-state.sh`, and returns separate missing-tag lists for each add-on.
- `claude`, `codex` and `outpost` each call `validate-addon.yml`. A pull request whose files are all under one add-on's directory validates only that add-on; every other run validates all three. Its `build` matrix builds and tests both amd64 and aarch64 natively, and its `hadolint` job lints that add-on's Dockerfile with hadolint v2.15.1. Codex tests run inside the image; Claude e2e tests include a separate `@network` step and failure artifacts; the outpost startup, import and retention tests run on the runner and start several containers from the image (the import test also builds backups with the real securetar in a `python:3.13-slim` container, and the retention test downloads Claude Code `CLAUDE_VERSION`, pinned in `validate-addon.yml`, with `https://claude.ai/install.sh`; a failed download reports `INSTALL:`). The import test builds its securetar backups with the runner's Python and pip and pulls `python:3.13-slim` from Docker Hub only when the host has no pip. An explicit validation gate requires both architectures and lint to succeed and rejects failed, skipped or canceled jobs.
- `publish_claude`, `publish_codex` and `publish_outpost` each call `publish-addon.yml` only on `main`, after `check` and their own add-on validation succeed and there are missing tags. One add-on's failure or canceled validation does not block the other's release. Canceling the whole workflow prevents new publish jobs; main runs are not automatically canceled by newer runs, and build matrices disable fail-fast cancellation.
- Publishing loads the exact tested image artifact and never rebuilds it. Each image has a publish concurrency group, and the registry is checked again before pushing so existing version tags are never overwritten. Only publish jobs receive `packages: write`; pull requests cannot publish.
- `CI` runs on `ubuntu-slim` and remains the required check. It requires `check` and each add-on validation to succeed, allowing only a validation that `check` deliberately skipped, even when one add-on can publish independently on `main`. It does not wait for publishing.

`.github/workflows/version-bump.yml` (job `Version bump`) runs on pull requests, also when labels change, in its own workflow so a label doesn't restart Build. It runs `.github/scripts/test-version-bump-check.sh`, then `.github/scripts/version-bump-check.sh` against `main`'s tip: every add-on (a top-level directory with a `config.yaml`) whose shipped files changed needs a higher `version`, that version as the newest `CHANGELOG.md` section (keeping the previous one) and, if the Dockerfile has or had `ARG BUILD_VERSION=`, that version there. `tests/`, `README.md`, `DOCS.md`, `CHANGELOG.md`, `icon.png`, `logo.png` and `screenshot.png` are not shipped; `translations/` is. The `no-release` label skips it, and Renovate adds that label to its add-on Dockerfile updates. It is not part of the required `CI` check; making `Version bump` required is a ruleset change for the owner.

`.github/workflows/update-outpost.yml` runs daily and on manual dispatch, with an optional `t3_release` input. When T3 Code's latest stable GitHub release is newer than `T3_VERSION`, `.github/scripts/update-outpost.sh` bumps the pin and both checksums (from the release's `SHA256SUMS`), the add-on patch version and the changelog, then opens or updates a PR from `automation/update-outpost` with the same GitHub App token. The lookup of T3 Code's latest release uses the workflow's read-only `GITHUB_TOKEN`, never the App token. It does not enable auto-merge: a person checks T3 Code's release notes and merges after CI.

`.github/workflows/update-codex-terminal.yml` runs daily and on manual dispatch, with an optional `codex_release` input. When npm's latest `@openai/codex` is newer than `CODEX_RELEASE`, `.github/scripts/update-codex-terminal.sh` bumps the pin, the add-on patch version and the changelog. The workflow then force-pushes `automation/update-codex-cli`, opens or updates its PR and enables auto-merge. It uses a GitHub App token (the `CODEX_UPDATE_APP_CLIENT_ID` and `CODEX_UPDATE_APP_PRIVATE_KEY` secrets; the App needs read and write on Actions, Contents and Pull requests) because a PR opened with `GITHUB_TOKEN` has its `pull_request` run held for approval, a dispatched run's `CI` doesn't satisfy the required check, and a merge made with `GITHUB_TOKEN` doesn't start Build on `main`. If CI fails, the PR stays open and later daily runs retry the failed jobs. Auto-merge finishes the PR if a retry passes, and that merge publishes the release.

## Conventions

- Commit and PR titles use Scoped Commits with the add-on as the scope, for example `claude-terminal: <description>` or `codex-terminal: <description>`. Repository-wide changes use `docs:` or `ci:`.
- A release bumps `version` in the add-on's `config.yaml` and adds a matching section to its `CHANGELOG.md`. Merging a version bump to `main` publishes that version's images, and Home Assistant pulls `image:<version>`. Releases are what ship: changes merged without a version bump don't reach users, and one release can cover several changes. Never reuse a version: its images are already published. For codex-terminal, also keep `ARG BUILD_VERSION` in the `Dockerfile` in step with the version. The `Version bump` check fails a pull request that changes an add-on's shipped files without such a release. Add the `no-release` label only when the change can wait for the add-on's next release.
- Add-on scripts start with `#!/usr/bin/with-contenv bashio` and report through `bashio::log.*`.
- Indent shell with 4 spaces and YAML with 2 spaces.
- Put option defaults in `config.yaml`, and their user-facing names and descriptions in `translations/en.yaml`.

## Gotchas

- `config.yaml`'s `image:` key makes Supervisor pull a prebuilt image; without it, Supervisor builds from source. Local Docker builds still work for development.
- After a release merges, publishing takes a few minutes. Users who update before the image exists get a pull error until publishing finishes.
- `bashio::config` reads options from the Supervisor API, not `/data/options.json`. Without a Supervisor, or if the API call fails, it returns nothing, which is why `get_addon_option` exists.
- Claude Code's native install: the image bakes a binary behind `/root/.local/bin/claude`. On fresh installs or the exact legacy fallback link to that path, `run.sh` copies the resolved bundled executable once to `/data/.local/share/claude/versions/<version>` and links `/data/home/.local/bin/claude` directly to it. Claude treats a chained launcher through `/root` as custom and will download updates without activating them. The direct persistent link lets Claude's native updater repoint it to downloaded versions, which survive restarts. Existing native-managed and custom launchers are preserved. Migration starts with the bundled version rather than guessing a release channel from cached downloads. `auto_update_claude` toggles `DISABLE_AUTOUPDATER`. Don't run `https://claude.ai/install.sh` at startup: it re-downloads the full binary.
- On Alpine (musl), Claude Code needs `USE_BUILTIN_RIPGREP=0` and the system `ripgrep` package.
- Don't install a `$BROWSER` or `xdg-open` shim in claude-terminal. If Claude finds a browser opener, it uses its localhost OAuth callback, which the user's remote browser can't reach. Without one, it shows a login URL and asks the user to paste back the code.
- codex-terminal uses a Codex the user installed into `/data/npm` (`npm install -g`) only if it passes `codex --version` and is newer than the bundled `/usr/local/bin/codex`. Otherwise it uses the bundled one. `codex-defaults.toml` turns off Codex's startup update prompt, because "Update now" installs into `/data/npm`.
- outpost: T3 Code listens on 127.0.0.1 unless `lan_access` is on, so the published 3773 port answers nothing by default; T3 Connect's tunnel (cloudflared, downloaded into `/data/t3/tools`) reaches it from inside the container. T3 Code stores only settings that differ from its defaults in `/data/t3/userdata/settings.json`. The add-on never reads or writes T3's default access mode (`defaultRuntimeMode`), so new threads start in T3 Code's default, Full access. Trial builds once set it to `auto`; such installs keep that until their owner changes it in T3, and the old marker `/data/outpost/runtime-mode-set` is an inert leftover. `IS_SANDBOX=1` is needed for Claude's full-access mode as root.
- outpost: Claude Code deletes session transcripts (and their subagent and tool-result folders, not memory) whose modification time is older than `cleanupPeriodDays`, default 30, when it starts, at most about once a day (`~/.claude/.last-cleanup`). It needs no sign-in or network for that: `claude -p` with a made-up `ANTHROPIC_API_KEY` and no network runs it. `configure_claude_retention` in `run.sh` writes `claude_history_retention_days` into `/data/home/.claude/settings.json` (jq, one key, temp file and `mv`, only when needed) before the server and the import start, and records the value in `/data/outpost/claude-retention.json`: any other value on disk is the owner's and is kept, with a log line. T3 Code 0.1.16 drives Claude through the Agent SDK with the SDK's default setting sources (user, project, local), so the user settings apply, unless the T3 provider setting "CLAUDE_CONFIG_DIR path" points Claude elsewhere. `check_agents` logs an `Agents:` line for `claude` or `codex` that isn't on `PATH` or fails `--version`; T3 Code installs both into `~/.local/bin` with Anthropic's and OpenAI's installers.
- outpost: the add-on reads its options from `/data/options.json` (not `bashio::config`, which caches them in `/tmp`). The add-on's own state lives in `/data/outpost/`: `connect.json` holds hashes of the email the pending request was made for and of the one the machine linked with (T3 only exposes a masked address), `options-seen.json` which options had a value at the last start, `imports.json` which terminal add-ons `import_terminal_addons` has imported from or found absent (so it runs once per source), `import-pending.json` temporary backups being made, `claude-retention.json` the `cleanupPeriodDays` value the add-on last wrote into Claude's user settings, `runtime-mode-set` only on trial installs (an unused leftover), and `names.json` the names, project id, icon flag and `environment_name` value the add-on last applied; a changed option renames both, a rename in T3 is kept while the option is unchanged, and the legacy trial names count as the add-on's only before that file exists. The add-on never reads the Home Assistant instance name or host name for naming: the environment name leaves the box (T3 account, linked devices), and instance names are often addresses. Global npm installs go to `/data/npm` (`NPM_CONFIG_PREFIX`). `run.sh` sets `PATH` to the system directories first and appends `~/.local/bin` and `/data/npm/bin` last, for itself and for the server and agents, so nothing installed into `/data` (for example `npm install -g t3`) can shadow the image's `t3` wrapper, `ha`, `git`, `jq`, `node` or `npm`; the image ships no `claude` or `codex`, so those are found in `~/.local/bin`. Trial builds kept these as `/data/t3-code-*` files; `migrate_state` in `run.sh` moves each into `/data/outpost/` at start, only when the old file exists and the new one doesn't, so it is safe on every start. Names go to `t3` after `--`, since names can start with `-`. `backup: cold` because T3's and Codex's SQLite databases run in WAL mode; T3 resumes an interrupted turn by itself when the add-on starts again.
- outpost: `configure_git` in `run.sh` adds `safe.directory /config` and sets a default identity ("Outpost", `outpost@local`) only when none is set, in `~/.gitconfig` under `/data/home`. T3 itself writes checkpoint commits under `refs/t3/orchestration-v2/checkpoints/…` (author "T3 Code") into a `/config` repository on each turn, plus index files in `.git`; it leaves branches, `HEAD`, the working tree and the stash alone.
- Codex's sandbox can't initialise under Home Assistant in either `codex-terminal` or `outpost`. The Supervisor starts add-ons with Docker's default AppArmor profile, which has `deny mount,`, so bubblewrap fails with `Failed to make / slave: Permission denied`. Codex then retries the command outside the sandbox after approval; in Auto, its automatic reviewer gives that approval, so commands run. When testing this, don't tell Codex to stop at the first error, or you'll see the failure but not the retry. A custom AppArmor profile allowing those mounts is a possible later improvement; it widens the add-on's permissions, so it's the owner's decision, and it can only be tested on a real install.
- outpost: T3 Connect's approval screen shows `os.hostname()`, the container hostname, not the environment name. `t3 environment link` refuses plain HTTP except to loopback and `*.ts.net`. The web client uses root-absolute asset paths, so ingress can't serve it.
- Changing an option's schema: Supervisor keeps saved values across rebuilds only while they still validate. Don't rename options or narrow their types.
- Each ttyd connection attaches to the shared tmux session through `scripts/attach-session.sh` and `/opt/tmux.conf`; tests kill the tmux server between tests.
