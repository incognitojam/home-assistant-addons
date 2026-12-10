# Claude Code for Home Assistant

## Getting started

1. In Home Assistant, open **Settings → Apps → App Store** (called **Add-ons** on older versions).
2. Open the three-dot menu, choose **Repositories**, and add `https://github.com/incognitojam/home-assistant-addons`.
3. Install **Claude Code**, start it, and select **OPEN WEB UI** or its sidebar panel.
4. Follow Claude's onboarding and sign-in prompts in the terminal, opening the login link in your browser when asked. Authentication is handled by Claude itself. To sign in without giving the add-on access to your claude.ai connectors, use a [long-lived token](#long-lived-token) instead.

The terminal starts in `/config` and launches Claude by default. The add-on gives Claude Home Assistant-specific context and includes the Home Assistant CLI. To use a plain shell, disable `auto_launch_claude`, save, restart the add-on, and choose **Drop to bash shell**.

## Options

Set these in the add-on's **Configuration** tab, then save and restart:

| Option | Default | Behaviour |
|--------|---------|-----------|
| `auto_launch_claude` | `true` | Launch Claude whenever a terminal opens. When disabled, show the session picker. |
| `auto_update_claude` | `true` | Enable Claude's native background updater; a downloaded version takes effect on the next Claude launch. Disabling sets `DISABLE_AUTOUPDATER=1`; it does not roll back a version already installed in persistent storage. |
| `permission_mode` | `auto` | Set Claude's `permissions.defaultMode` at add-on startup for automatic, picker, and manual launches. Choose `auto`, `acceptEdits`, `default`, or `plan`. |
| `claude_code_oauth_token` | empty | Sign Claude in with a [long-lived token](#long-lived-token) instead of `/login`. Leave empty to use `/login`. |

Permission modes: `auto` uses an AI classifier to approve or deny actions; `acceptEdits` automatically accepts file edits; `default` prompts before risky actions; `plan` is read-only planning. The add-on opts into auto mode, and availability depends on your Claude account/model. Use `default` if you prefer to approve actions yourself. **Shift+Tab** changes modes within a session.

## Long-lived token

By default you sign in with `/login`, which also lets Claude use your [claude.ai connectors](https://code.claude.com/docs/en/mcp#use-mcp-servers-from-claude-ai), such as Gmail or Google Drive. Any Home Assistant administrator can open this terminal and use them. A token from [`claude setup-token`](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token) uses your subscription without that access: it can't fetch claude.ai connectors, start Remote Control sessions, or use other features that need a claude.ai login, such as `/schedule`. MCP servers you configure in the add-on still work. It needs a Pro, Max, Ultra, Team, or Enterprise plan and lasts one year.

1. Run `claude setup-token` on any computer with Claude Code, or in this add-on's shell. Approve access in the browser and copy the token it prints. The token isn't saved anywhere, so copy it now.
2. Paste it into `claude_code_oauth_token` in the **Configuration** tab, or store it in `/config/secrets.yaml` and enter `!secret claude_code_oauth_token` (the name of your secret) instead. Spaces copied with the token, for example where it wrapped in the terminal, are removed. Save and restart the add-on.
3. If you signed in with `/login` before, run `claude auth logout` in the add-on's shell. Claude uses the token instead, but the saved login keeps its full access until removed, and the add-on log warns at startup while it exists. Don't run `/login` while the token is set: it switches that session back to a full login and saves it again.
4. In Claude, `/status` should show `Auth token: CLAUDE_CODE_OAUTH_TOKEN`, `/mcp` should list no claude.ai connectors, and `/remote-control` should refuse.

When the token expires, create a new one and replace it. To return to `/login`, clear the option, save, restart, and run `/login`.

Where the token is stored:

- **Configuration tab**: the field is masked, but Supervisor stores the value with the add-on's options, and Home Assistant administrators and add-ons with manager or admin Supervisor access can read it.
- **`!secret`**: Supervisor 2026.09.3 or later stores only the reference; older versions may also store the value itself. The token stays in `/config/secrets.yaml`, which this terminal and Claude can read like the rest of `/config`.
- **Either way**: Supervisor writes the value to `/data/options.json` when the add-on starts, and it is in the environment of every terminal session, so commands such as `env` print it. Add-on backups include `/data/options.json`, and Home Assistant backups include `secrets.yaml`, so protect backups with encryption.

The add-on doesn't log the token or put it on any command line.

## Session picker and shell

With auto-launch disabled, the picker offers:

- **New interactive session (default)** — starts `claude`.
- **Continue most recent conversation (-c)** — runs `claude -c` for the current directory.
- **Resume from conversation list (-r)** — runs `claude -r` to select a saved conversation.
- **Custom Claude command (manual flags)** — enter arguments only, such as `--help`.
- **Drop to bash shell** — use the terminal without starting Claude.
- **Exit** — ends the terminal session.

From the shell, run `claude` for an interactive session, `claude --help` for CLI options, or `ha --help` for Home Assistant management commands.

### Terminal rendering

The add-on sets [`CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1`](https://code.claude.com/docs/en/env-vars) for normal interactive Claude launches, including the picker and shell. This keeps the classic renderer and avoids the fullscreen startup offer so conversations remain in terminal scrollback for browser scrolling and selection. Fullscreen rendering is not supported in this web terminal yet; its compatibility is still being evaluated.

Saved renderer preferences are preserved, but this override takes precedence over `tui=fullscreen` and `CLAUDE_CODE_NO_FLICKER`. Claude's background sessions opened from agent view or `claude attach` always use fullscreen and are outside this override.

### Refreshing and reconnecting

Refreshing or closing the page, or an ingress reconnect, leaves the terminal running; opening it again in any tab or on any device returns to the same shared session with its recent output. To start a fresh session, exit (`/exit` in Claude or `exit` in the shell) and press Enter to reconnect. Restarting the add-on also ends the session; use `claude -c` to continue the last conversation.

## Network and security

The terminal is available only through Home Assistant ingress: the sidebar panel or **OPEN WEB UI**. Both require a Home Assistant administrator login. The add-on publishes no host port, and it accepts terminal connections only from the address of Home Assistant's ingress proxy, so other add-ons cannot connect to the terminal directly.

Claude can read and change your live HA configuration and use HA APIs. Back up before major edits, review proposed changes, and avoid putting secrets into prompts unnecessarily.

## Persistent data

- `/config` is your **live Home Assistant configuration**, mounted read/write, and the terminal's working directory.
- `/data/home` is the persistent terminal home. Claude credentials, settings, and conversation data live under `/data/home/.claude`; onboarding and global configuration live in `/data/home/.claude.json`.
- Claude's launcher is `/data/home/.local/bin/claude`, linked directly to a native executable under `/data/.local/share/claude/versions/`. The bundled executable is copied there once on first start. Authentication and installed updates survive add-on restarts through the `/data` volume.

### Home Assistant context

The add-on writes Claude's Home Assistant context to `/data/home/.claude/rules/home-assistant.md` on every start; don't edit this file because it is replaced. Put your own instructions in `/config/CLAUDE.md`. An unmodified `/config/CLAUDE.md` installed by an earlier version is removed; an edited copy is kept.

## Home Assistant examples

Ask these in an interactive Claude session:

- “Review my motion-light automation and suggest how to limit it to after sunset.”
- “Explain the YAML validation error in my configuration and propose a minimal fix.”
- “Help me draft a template sensor that averages these temperature entities.”
- “Read this integration error and suggest diagnostic steps before changing anything.”

Review edits before applying them. From the shell, `ha core check` validates HA configuration; use `ha core logs` to inspect Core errors.

## Troubleshooting

- **Terminal will not load:** check that the add-on is running and inspect its **Logs** tab. The terminal is only served through ingress (the sidebar panel or **OPEN WEB UI**).
- **Sign-in or API errors:** follow Claude's login prompts and check internet connectivity. With `claude_code_oauth_token` set, a wrong or expired token still starts Claude and fails on the first message, for example `API Error: 401 OAuth access token is invalid.` Ignore its hint to run `/login`: replace the token with a new one from `claude setup-token`, or clear the option to use `/login`. From the shell, `claude auth --help` shows the installed CLI's authentication commands. Authentication belongs to Claude, not a separate add-on helper.
- **Unexpected permission mode:** confirm the option, save, and restart; inspect the add-on logs for the selected mode or a settings-write warning. Startup reapplies the configured default.
- **Claude version does not change:** check `auto_update_claude` and the startup log. The native updater runs in the background; after it installs an update, exit Claude with `/exit` and reconnect to start the new version. Refreshing alone resumes the running version. Run `claude --version` and `claude doctor` from the shell to check the selected version and installation health. Older add-on launchers are migrated to the bundled version once; Claude then selects updates according to its configured release channel. An already downloaded newer file is not automatically selected during migration, and disabling auto-update keeps the selected version.

For add-on problems, use the [repository issue tracker](https://github.com/incognitojam/home-assistant-addons/issues). Include relevant logs without credentials or tokens.
