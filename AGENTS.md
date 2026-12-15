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
  - `tests/startup.sh` is the startup test CI runs on the host against the built image.
  - The options are `environment_name`, `t3_connect_email`, `lan_access` and `claude_code_oauth_token`; `translations/en.yaml` holds their names and descriptions.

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
- `changes` runs `.github/scripts/changes.sh check`. It fails on a malformed change note (see Releases), on a codex-terminal `BUILD_VERSION` that doesn't match `version`, on a `CHANGELOG.md` that doesn't start with `# Changelog` and a blank line, and on an add-on missing from `build.yml`'s hand-written add-on lists. On pull requests it also runs:
  - `changes.sh guard`, which fails if the merge would release an add-on without a version newer than `main`'s, unpublished on GHCR, and with a matching newest changelog section, or while leaving notes for that add-on pending. A merge releases an add-on when it changes the version, or when it deletes notes on a `release/` or `automation/` branch or together with a `CHANGELOG.md` change. Deleting or renaming a note in an ordinary PR, such as a revert, is not a release.
  - `changes.sh review`, which only warns: about an add-on's shipped files changing without a new note, and about `version` or `CHANGELOG.md` edited by hand. Branches under `release/` and `automation/` are exempt.
- `claude`, `codex` and `outpost` each call `validate-addon.yml`. A pull request whose files are all under one add-on's directory validates only that add-on; every other run validates all three. Its `build` matrix builds and tests both amd64 and aarch64 natively, and its `hadolint` job lints that add-on's Dockerfile with hadolint v2.15.1. Codex tests run inside the image; Claude e2e tests include a separate `@network` step and failure artifacts; the outpost startup test runs on the runner and starts several containers from the image. An explicit validation gate requires both architectures and lint to succeed and rejects failed, skipped or canceled jobs.
- `publish_claude`, `publish_codex` and `publish_outpost` each call `publish-addon.yml` only on `main`, after `check` and their own add-on validation succeed and there are missing tags. One add-on's failure or canceled validation does not block the other's release. Canceling the whole workflow prevents new publish jobs; main runs are not automatically canceled by newer runs, and build matrices disable fail-fast cancellation.
- Publishing loads the exact tested image artifact and never rebuilds it. Each image has a publish concurrency group, and the registry is checked again before pushing so existing version tags are never overwritten. Only publish jobs receive `packages: write`; pull requests cannot publish.
- `CI` runs on `ubuntu-slim` and remains the required check. It requires every job in its `needs` (`check`, `changes` and each add-on validation) to succeed; the gate is derived from that list, so a new add-on's validation job only needs adding there, allowing only a validation that `check` deliberately skipped, even when one add-on can publish independently on `main`. It does not wait for publishing.

`.github/workflows/release.yml` runs on every push to `main` and runs `.github/scripts/release-prs.sh`. For each add-on with change notes, in its own process so one failure doesn't stop the others, it rebuilds `release/<add-on>` from `main` with the notes applied and opens or updates the PR `<add-on>: release <version>`, whose body shows the changelog section and the commits since the last release. It rebuilds whenever `main`'s files for that add-on changed, refuses a version that already has an image (checking the registry with the workflow's read-only token), and closes an add-on's release PR once it has no notes left. It only adopts same-repository PRs opened by the App, never a fork's PR with the same branch name. It uses the same GitHub App token as the Codex update, limited to Contents and Pull requests write. Those permissions could merge, but the script never asks to and `main` requires `CI`: a person merges, and that merge publishes.

`.github/workflows/update-outpost.yml` runs daily, on manual dispatch (with an optional `t3_release` input) and on pushes to `main` that touch `outpost/`. When T3 Code's latest stable GitHub release is newer than `T3_VERSION`, `.github/scripts/update-outpost.sh` bumps the pin and both checksums (from the release's `SHA256SUMS`) and writes a patch `maintenance` note, `outpost/changes/t3-code-<release>.md`. It doesn't touch `version` or `CHANGELOG.md`. `.github/scripts/outpost-update-pr.sh` then opens or updates an ordinary PR from `automation/update-outpost`, without auto-merge: a person checks T3 Code's release notes and merges it after CI, and the update ships with Outpost's next release PR. It rebuilds that PR whenever `main`'s `outpost/` has changed since the PR was built or the PR no longer matches what the current `main` would produce, retries a failed title or body edit, and closes the PR once `main` already pins that release or a newer one. Closing it unmerged skips that T3 Code release until a manual run names it. Like the release workflow, it only adopts same-repository PRs opened by the App, and the App token has only Contents and Pull requests write. The lookup of T3 Code's latest release uses the workflow's read-only `GITHUB_TOKEN`, never the App token.

`.github/workflows/update-codex-terminal.yml` runs daily and on manual dispatch, with an optional `codex_release` input. When npm's latest `@openai/codex` is newer than `CODEX_RELEASE`, `.github/scripts/update-codex-terminal.sh` bumps the pin, writes a patch change note for it and runs `changes.sh release codex-terminal`, so the release also takes every pending codex-terminal note (their code is already on `main` and ships in this image). `.github/scripts/codex-update-pr.sh` then force-pushes `automation/update-codex-cli` and opens or updates its PR. With no other notes pending it enables auto-merge. With other notes pending (any note on `main` when the run starts, that is, not the one it just wrote), it turns auto-merge off, says in the title and body that it is waiting for pending changes, lists them, and leaves the merge to a person. The workflow also runs on pushes to `main` that touch `codex-terminal/`, and rebuilds its open PR whenever `main`'s `codex-terminal/` has changed since the PR was built or the PR no longer matches what the current `main` would release. An open PR for a release newer than npm's latest (from a manual run) keeps that release and is rebuilt under the same rules. When `main` already pins the release, the PR is closed. It uses a GitHub App token (the `CODEX_UPDATE_APP_CLIENT_ID` and `CODEX_UPDATE_APP_PRIVATE_KEY` secrets; the App needs read and write on Actions, Contents and Pull requests) because a PR opened with `GITHUB_TOKEN` has its `pull_request` run held for approval, a dispatched run's `CI` doesn't satisfy the required check, and a merge made with `GITHUB_TOKEN` doesn't start Build on `main`. If CI fails, the PR stays open and later runs retry the failed jobs. Auto-merge finishes the PR if a retry passes, and that merge publishes the release.

## Conventions

- Commit and PR titles use Scoped Commits with the add-on as the scope, for example `claude-terminal: <description>` or `codex-terminal: <description>`. Repository-wide changes use `docs:` or `ci:`.
- Don't edit `version`, `CHANGELOG.md` or codex-terminal's `ARG BUILD_VERSION` in a change. Add a change note instead; see Releases.
- Add-on scripts start with `#!/usr/bin/with-contenv bashio` and report through `bashio::log.*`.
- Indent shell with 4 spaces and YAML with 2 spaces.
- Put option defaults in `config.yaml`, and their user-facing names and descriptions in `translations/en.yaml`.

## Releases

Home Assistant offers an update when `version` in an add-on's `config.yaml` on `main` changes, then pulls `image:<version>`. Merging a version bump to `main` publishes that version's images. Changes merged without one don't reach users until the add-on's next release, and that release ships everything on `main`. Never reuse a version: its images are already published. `changes.sh guard` in CI enforces that: a pull request that releases an add-on needs a version newer than `main`'s, without an image, and a matching `## <version>` changelog section. Release branches are rebuilt whenever `main` changes their add-on, so a stale one gets a fresh CI run that the guard checks.

A pull request that changes what users of an add-on get adds a change note, `<add-on>/changes/<short-name>.md`. One note per add-on affected; a pull request can add several.

```markdown
---
bump: patch
type: fix
---
- **Keep the final screen when a session exits**: Exiting Claude now leaves its output visible.
```

- `bump`: `patch` (fixes, small improvements, pin updates), `minor` (new features or options) or `major` (breaking changes, such as removed options). A release takes the largest bump among its notes.
- `type`: the changelog heading. `security`, `removed`, `feature`, `improvement`, `fix`, `docs` or `maintenance`. claude-terminal's headings get its usual emoji (`fix` becomes `🐛 Bug Fixes`); other add-ons use plain headings (`Fixes`).
- The body is the changelog text exactly as users will read it: one or more `- ` items, with continuation lines indented by two spaces. claude-terminal entries start with a bold title; codex-terminal and Outpost entries are plain sentences. Write for Home Assistant users, not developers.
- No note is needed for changes users don't get: tests, CI, repository docs, the add-on's `README.md`, `DOCS.md`, icon or logo (Supervisor reads those from the repository checkout), or Renovate's dev-dependency updates. Translations do need a release: Supervisor copies an installed add-on's translations when it installs or updates it.
- Check notes with `.github/scripts/changes.sh check`. Preview a release with `.github/scripts/changes.sh release <add-on>` in a scratch checkout; it edits files.

To release, merge the add-on's open `<add-on>: release <version>` PR once CI passes. To hold an add-on, leave its release PR open; other add-ons release independently. That holds codex-terminal too, at a cost: while codex-terminal notes are pending, the Codex update PR includes them and waits for you instead of merging itself, so Codex updates wait as well. Merge the waiting Codex PR to release everything, or merge the codex-terminal release PR and the Codex PR is rebuilt with only the update and merges itself again. Closing a release PR is not a hold: it is opened again on the next push to `main` while notes remain. To drop a change from a release, revert it, notes included; deleting or renaming a pending note in an ordinary PR is fine too. `release/<add-on>` branches are rebuilt from `main` on every push that changes the add-on, so commits pushed to one by hand are lost: fix changelog wording in the note, on `main`.

One gap is left to the owner: `main`'s ruleset doesn't require branches to be up to date before merging. So if a note lands on `main` while an auto-merging Codex update PR already has a passing `CI`, GitHub can merge the update before the workflow rebuilds it and turns auto-merge off. The release then ships that note's code without its changelog entry, and the note goes out with the next release. `changes.sh guard` fails any release that leaves notes pending, but only in a CI run against the current `main`. Turning on "Require branches to be up to date before merging" makes GitHub require that run, which closes the gap; the push-triggered rebuild then updates the Codex PR, Renovate rebases its own PRs, and a person's PR needs "Update branch" when `main` has moved.

A brand-new add-on has no release PR yet: its first `version` and `## <version>` changelog section are written by hand in the PR that adds it, together with its entries in `build.yml`: both add-on loops in `check`, a `validate_<key>` output and its targets output in `check`, a `validate-addon.yml` job named exactly `<key>` (the `CI` gate allows that job to be skipped only when `validate_<key>` is `false`), a publish job, and the `CI` job's `needs`. `changes.sh check` fails until it is in an add-on loop, the targets output and a validation job. Notes take over from the next release. Outpost was added that way at 0.1.0, and releases through notes like the others from then on.

Renovate opens updates for dependencies in the add-on images, such as base images, and merges minor, patch and digest updates on its own once CI passes. It can't write a note, so such an update is on `main` but doesn't reach users until the add-on's next release. For codex-terminal that is usually the next Codex update; claude-terminal and Outpost wait for their next note. That is how base image updates already worked before change notes: Renovate never bumped versions. To ship one sooner, for example a base image with a security fix, add a note for it in a follow-up PR (`type: security` or `maintenance`). `changes.sh review` points such PRs out with a warning, but it doesn't block them.

## Gotchas

- `config.yaml`'s `image:` key makes Supervisor pull a prebuilt image; without it, Supervisor builds from source. Local Docker builds still work for development.
- After a release merges, publishing takes a few minutes. Users who update before the image exists get a pull error until publishing finishes.
- `bashio::config` reads options from the Supervisor API, not `/data/options.json`. Without a Supervisor, or if the API call fails, it returns nothing, which is why `get_addon_option` exists.
- Claude Code's native install: the image bakes a binary behind `/root/.local/bin/claude`. On fresh installs or the exact legacy fallback link to that path, `run.sh` copies the resolved bundled executable once to `/data/.local/share/claude/versions/<version>` and links `/data/home/.local/bin/claude` directly to it. Claude treats a chained launcher through `/root` as custom and will download updates without activating them. The direct persistent link lets Claude's native updater repoint it to downloaded versions, which survive restarts. Existing native-managed and custom launchers are preserved. Migration starts with the bundled version rather than guessing a release channel from cached downloads. `auto_update_claude` toggles `DISABLE_AUTOUPDATER`. Don't run `https://claude.ai/install.sh` at startup: it re-downloads the full binary.
- On Alpine (musl), Claude Code needs `USE_BUILTIN_RIPGREP=0` and the system `ripgrep` package.
- Don't install a `$BROWSER` or `xdg-open` shim in claude-terminal. If Claude finds a browser opener, it uses its localhost OAuth callback, which the user's remote browser can't reach. Without one, it shows a login URL and asks the user to paste back the code.
- codex-terminal uses a Codex the user installed into `/data/npm` (`npm install -g`) only if it passes `codex --version` and is newer than the bundled `/usr/local/bin/codex`. Otherwise it uses the bundled one. `codex-defaults.toml` turns off Codex's startup update prompt, because "Update now" installs into `/data/npm`.
- outpost: T3 Code listens on 127.0.0.1 unless `lan_access` is on, so the published 3773 port answers nothing by default; T3 Connect's tunnel (cloudflared, downloaded into `/data/t3/tools`) reaches it from inside the container. T3 Code stores only settings that differ from its defaults in `/data/t3/userdata/settings.json`. The add-on never reads or writes T3's default access mode (`defaultRuntimeMode`), so new threads start in T3 Code's default, Full access. Trial builds once set it to `auto`; such installs keep that until their owner changes it in T3, and the old marker `/data/outpost/runtime-mode-set` is an inert leftover. `IS_SANDBOX=1` is needed for Claude's full-access mode as root.
- outpost: the add-on reads its options from `/data/options.json` (not `bashio::config`, which caches them in `/tmp`). The add-on's own state lives in `/data/outpost/`: `connect.json` holds hashes of the email the pending request was made for and of the one the machine linked with (T3 only exposes a masked address), `options-seen.json` which options had a value at the last start, `runtime-mode-set` only on trial installs (an unused leftover), and `names.json` the names, project id, icon flag and `environment_name` value the add-on last applied; a changed option renames both, a rename in T3 is kept while the option is unchanged, and the legacy trial names count as the add-on's only before that file exists. The add-on never reads the Home Assistant instance name or host name for naming: the environment name leaves the box (T3 account, linked devices), and instance names are often addresses. Global npm installs go to `/data/npm` (`NPM_CONFIG_PREFIX`). `run.sh` sets `PATH` to the system directories first and appends `~/.local/bin` and `/data/npm/bin` last, for itself and for the server and agents, so nothing installed into `/data` (for example `npm install -g t3`) can shadow the image's `t3` wrapper, `ha`, `git`, `jq`, `node` or `npm`; the image ships no `claude` or `codex`, so those are found in `~/.local/bin`. Trial builds kept these as `/data/t3-code-*` files; `migrate_state` in `run.sh` moves each into `/data/outpost/` at start, only when the old file exists and the new one doesn't, so it is safe on every start. Names go to `t3` after `--`, since names can start with `-`. `backup: cold` because T3's and Codex's SQLite databases run in WAL mode; T3 resumes an interrupted turn by itself when the add-on starts again.
- outpost: `configure_git` in `run.sh` adds `safe.directory /config` and sets a default identity ("Outpost", `outpost@local`) only when none is set, in `~/.gitconfig` under `/data/home`. T3 itself writes checkpoint commits under `refs/t3/orchestration-v2/checkpoints/…` (author "T3 Code") into a `/config` repository on each turn, plus index files in `.git`; it leaves branches, `HEAD`, the working tree and the stash alone.
- Codex's sandbox can't initialise under Home Assistant in either `codex-terminal` or `outpost`. The Supervisor starts add-ons with Docker's default AppArmor profile, which has `deny mount,`, so bubblewrap fails with `Failed to make / slave: Permission denied`. Codex then retries the command outside the sandbox after approval; in Auto, its automatic reviewer gives that approval, so commands run. When testing this, don't tell Codex to stop at the first error, or you'll see the failure but not the retry. A custom AppArmor profile allowing those mounts is a possible later improvement; it widens the add-on's permissions, so it's the owner's decision, and it can only be tested on a real install.
- outpost: T3 Connect's approval screen shows `os.hostname()`, the container hostname, not the environment name. `t3 environment link` refuses plain HTTP except to loopback and `*.ts.net`. The web client uses root-absolute asset paths, so ingress can't serve it.
- Changing an option's schema: Supervisor keeps saved values across rebuilds only while they still validate. Don't rename options or narrow their types.
- Each ttyd connection attaches to the shared tmux session through `scripts/attach-session.sh` and `/opt/tmux.conf`; tests kill the tmux server between tests.
