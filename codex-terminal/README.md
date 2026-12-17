# Codex for Home Assistant

A Home Assistant app that opens the OpenAI Codex CLI in a browser terminal.

## Features

- Pinned Codex CLI installed with npm and updated through tested app releases
- Opt-in early Codex updates that persist until an app release catches up
- Pre-launch authentication picker for device code or API key sign-in
- Automatic command approval review through Codex's Approve for me mode
- Browser terminal through Home Assistant ingress
- Starts in `/config` with write access to Home Assistant configuration
- Private global Home Assistant guidance for Home Assistant-aware Codex sessions
- Persistent Codex state in `/data/.codex`
- Home Assistant `ha` CLI included
- Supports `amd64` and `aarch64`

See [DOCS.md](DOCS.md) for setup and usage details.

To use Codex from the T3 Code apps instead of a browser terminal, this repository also has [Outpost for T3 Code](https://github.com/incognitojam/home-assistant-addons/tree/main/outpost), which can import this app's Codex sessions. This app keeps working as it is; see the Outpost section in [DOCS.md](DOCS.md).

## Development

CI builds both supported architectures and tests actual Codex daemon startup, version reporting, and shutdown. The daemon test uses a disposable container with empty state, no network access, and no credentials or model requests. Approval tests exercise the installed authentication launcher and native config loading with synthetic credentials, checking automatic review defaults and saved user overrides without model requests.

Run the same test locally after building the image:

```bash
docker build --build-arg BUILD_ARCH=aarch64 -t local/codex-terminal:test codex-terminal
docker run --rm --interactive --network none \
  --entrypoint /bin/bash \
  --env HOME=/data/home \
  --env CODEX_HOME=/data/.codex \
  --env CODEX_SQLITE_HOME=/data/.codex \
  local/codex-terminal:test -s < codex-terminal/tests/daemon-startup.sh
```

Use `BUILD_ARCH=amd64` when building on an x86-64 host.
