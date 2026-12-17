# Codex for Home Assistant

Codex for Home Assistant provides a browser terminal that launches the OpenAI Codex CLI inside Home Assistant.

## First Run

Open the app from the Home Assistant sidebar. Codex starts in `/config`, so it can inspect and edit your Home Assistant configuration files.

On first launch, the app checks whether Codex is already authenticated. If not, it shows a terminal picker with two options:

- Sign in with Device Code
- Provide your own API key

The browser-based ChatGPT sign-in option is intentionally not shown because it does not work reliably from the app's remote terminal environment. After authentication succeeds, Codex starts automatically.

## Command Approvals

The app defaults to Codex's **Approve for me** mode. Routine workspace commands run within the workspace sandbox, and a separate reviewer agent approves or denies requests that would otherwise require your approval. Denied requests may still need your input. See the [official auto-review documentation](https://learn.chatgpt.com/docs/sandboxing/auto-review).

Use `/permissions` to change the mode in your current session. The app supplies defaults through `/etc/codex/config.toml`; saved user settings in `/data/.codex/config.toml`, selected profiles, trusted project settings, and command-line overrides take precedence. Existing preferences are not overwritten, and there is no separate Home Assistant option.

To keep manual approval as your default, set this top-level value in `/data/.codex/config.toml`, then restart the app:

```toml
approvals_reviewer = "user"
```

## Persistence

Codex state is stored in `/data/.codex`, including authentication, configuration, logs, sessions, plugins, and skills. Home Assistant includes `/data` in app backups unless you exclude it in a future app release.

The shell home directory and XDG directories are also stored under `/data` so command history and CLI state survive restarts.

The app includes a pinned Codex version. Opt-in npm updates are installed under `/data/npm` and survive app image upgrades. Each time it starts, the app uses the persistent version only if it is newer than the bundled one.

## Codex Updates

Codex updates reach you as app updates, which are tested before release. Update the app from Home Assistant, or turn on its automatic updates. Codex doesn't prompt you to update when it starts. To turn the prompt back on, add `check_for_update_on_startup = true` to `/data/.codex/config.toml`.

To get a new Codex release before the app update arrives, run `!codex update` in the Codex terminal, approve `/data/npm` access if prompted, then restart the app. From a regular container shell, run `codex update`. You can't stay on an older version this way: once an app update bundles the same or a newer Codex, the app uses that. See the [official Codex command reference](https://learn.chatgpt.com/docs/developer-commands?surface=cli#codex-update).

If a persistent version cannot run, the app uses the bundled version. Remove the persistent version with `!/usr/local/bin/reset-codex-version`, then restart the app.

## Home Assistant Access

The app starts in `/config` with write access to the Home Assistant configuration directory.

The Home Assistant CLI is installed as `ha`. The app also has Supervisor API and Home Assistant Core API access so CLI commands can interact with the local Home Assistant instance.

## Codex Instructions

The add-on installs short Home Assistant guidance at `/data/.codex/AGENTS.md`, Codex's global instructions location in private add-on storage. Updates replace it only while it matches the last bundled copy; existing user instructions and local edits are preserved. Put project instructions in `/config/AGENTS.md`. A user-created `/data/.codex/AGENTS.override.md` takes precedence over the global file.

Earlier versions installed this guidance at `/config/AGENTS.md`. On startup, the add-on removes only unchanged copies it shipped, preserves modified copies, and retires the old checksum stamp.

## Terminal

The web terminal is served by `ttyd` and is available only through Home Assistant ingress: the sidebar panel or **OPEN WEB UI**. Both require a Home Assistant administrator login. The app publishes no host port, and it accepts terminal connections only from the address of Home Assistant's ingress proxy, so other apps cannot connect to the terminal directly.

## Architectures

This app supports:

- `amd64`
- `aarch64`

Other architectures are not included because the Codex npm package supports Linux x64 and arm64 binaries.

## Outpost

This repository also has **Outpost for T3 Code**, an add-on that runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine. With it, you use Codex and Claude Code from the T3 Code apps on your computer or phone instead of a browser terminal. Outpost is unofficial and not affiliated with T3 Tools, Inc.

This app keeps working as it is, and you don't need to move. If you want to try Outpost, version 0.1.2 or later can copy this app's Codex sessions, and its `memories` folder if there is one, with its **Import from the terminal add-ons** option or its `outpost-import` command. Sign-ins are never copied, so you sign in to Codex again in Outpost. The import reads from this app, so keep it installed until you have checked the result in Outpost.

For what is copied and how, see [Coming from the terminal add-ons](https://github.com/incognitojam/home-assistant-addons/blob/main/outpost/DOCS.md#coming-from-the-terminal-add-ons) in Outpost's documentation.

## Security Notes

Codex can edit files in `/config` and can run commands inside this app container. Only run tasks you trust and review changes before restarting Home Assistant.

Codex credentials are stored in the app's persistent `/data/.codex` directory and are included in Home Assistant backups.
