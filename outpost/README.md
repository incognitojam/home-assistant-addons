# Outpost for T3 Code

A Home Assistant add-on that runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine, so the T3 Code apps on your other devices can run Claude Code and Codex agents on your Home Assistant configuration.

**Unofficial:** not affiliated with, endorsed by or maintained by T3 Tools, Inc. Outpost runs the official T3 Code release, unmodified (the image's copy checksum-verified, later versions from T3 Code's own server update), and uses no T3 logos or icons.

- Reached through T3 Connect (outbound only), or opt-in LAN access
- `/config` as the agents' project, with the Home Assistant `ha` CLI and Supervisor access
- The T3 Code server updates from the T3 Code app, through T3 Code's own launcher
- Claude Code and Codex installed and signed in from the T3 Code app, kept across restarts and updates
- Optional long-lived Claude token instead of a full Claude sign-in
- Claude's session history kept effectively forever by default (a retention option sets Claude Code's `cleanupPeriodDays`)
- Optional one-time import of history and memory from this repository's Claude Code and Codex terminal add-ons
- New threads start in T3 Code's default mode, Full access: agents change your live configuration without asking unless you choose a stricter mode in the T3 Code app
- Supports `amd64` and `aarch64`

See [DOCS.md](DOCS.md) for setup, access routes and security notes.

## Development

CI builds both architectures natively and runs these against the image on the runner. None needs a Supervisor, credentials or T3 account:

- [`tests/startup.sh`](tests/startup.sh): the server is copied into `/data` and starts through T3 Code's launcher, offers self-update, keeps its identity, is restarted after a crash, and is reachable only as configured.
- [`tests/import.sh`](tests/import.sh): `outpost-import` against a fake Supervisor.
- [`tests/retention.sh`](tests/retention.sh): the Claude history retention option, then the real Claude Code, installed with Anthropic's installer (this part needs the internet; `SKIP_REAL_CLAUDE=1` skips it), deleting or keeping a 60-day-old transcript.

```bash
docker build -t local/outpost:test ./outpost
IMAGE=local/outpost:test outpost/tests/startup.sh
IMAGE=local/outpost:test outpost/tests/import.sh
IMAGE=local/outpost:test outpost/tests/retention.sh
```

[`tests/self-update.sh`](tests/self-update.sh) updates the server to a newer T3 Code release the way the app does and checks it survives a restart. It needs the internet and depends on T3 Code's releases, so it runs daily in the **Outpost self-update compatibility** workflow, not on pull requests:

```bash
IMAGE=local/outpost:test TARGET=0.1.19 outpost/tests/self-update.sh
```

The image's T3 Code is only the seed for new installs. The **Update Outpost's T3 Code seed** workflow (`.github/scripts/update-outpost.sh`) bumps it and its checksums once it is 3 or more stable releases behind T3 Code's latest.
