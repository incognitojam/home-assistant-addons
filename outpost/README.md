# Outpost for T3 Code

A Home Assistant add-on that runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine, so the T3 Code apps on your other devices can run Claude Code and Codex agents on your Home Assistant configuration.

**Unofficial:** not affiliated with, endorsed by or maintained by T3 Tools, Inc. Outpost runs the official T3 Code release, unmodified and checksum-verified, and uses no T3 logos or icons.

- Reached through T3 Connect (outbound only), or opt-in LAN access
- `/config` as the agents' project, with the Home Assistant `ha` CLI and Supervisor access
- Claude Code and Codex installed and signed in from the T3 Code app, kept across restarts and updates
- Optional long-lived Claude token instead of a full Claude sign-in
- New threads start in T3 Code's default mode, Full access: agents change your live configuration without asking unless you choose a stricter mode in the T3 Code app
- Supports `amd64` and `aarch64`

See [DOCS.md](DOCS.md) for setup, access routes and security notes.

## Development

CI builds both architectures natively and runs [`tests/startup.sh`](tests/startup.sh) against the image on the runner. It needs no Supervisor, credentials or T3 account. Run it locally after building:

```bash
docker build -t local/outpost:test ./outpost
IMAGE=local/outpost:test outpost/tests/startup.sh
```

The pinned T3 Code release and its checksums are bumped by the **Update Outpost's T3 Code pin** workflow (`.github/scripts/update-outpost.sh`).
