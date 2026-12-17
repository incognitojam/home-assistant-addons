# Claude Code for Home Assistant

Use Anthropic's Claude Code from a browser terminal in your Home Assistant dashboard to work on configuration, automations, and troubleshooting.

![Claude Code Screenshot](https://github.com/incognitojam/home-assistant-addons/raw/main/claude-terminal/screenshot.png)

## Features

- Browser terminal through Home Assistant ingress.
- Pre-installed Claude Code with optional background updates.
- Direct access to your live Home Assistant configuration in `/config`.
- Automatic Claude launch or a picker for new sessions, saved conversations, and a bash shell.
- Persistent Claude authentication and settings, with a configurable starting permission mode.
- Claude's session history kept effectively forever by default (a retention option sets Claude Code's `cleanupPeriodDays`).
- Home Assistant CLI (`ha`) and Home Assistant-specific context; supports `amd64` and `aarch64`.

## Get started

Install **Claude Code** from this repository in the Home Assistant store, start it, and open the web UI. Follow Claude's own sign-in prompts in the terminal.

See the add-on's **Documentation** tab in Home Assistant, or [DOCS.md](DOCS.md), for:

- Installation and sign-in.
- Options and the session picker.
- Network access, security, and persistent data.
- Examples and troubleshooting.

This repository also has **Outpost for T3 Code** (unofficial), which runs Claude Code and Codex for the T3 Code apps instead of a browser terminal. This add-on keeps working; see "Outpost, another add-on in this repository" in [DOCS.md](DOCS.md) if you're curious.

## Project

Release notes are in [CHANGELOG.md](CHANGELOG.md).

MIT licensed — see [LICENSE](../LICENSE). Created with assistance from Claude Code; Claude Code is made by Anthropic.
