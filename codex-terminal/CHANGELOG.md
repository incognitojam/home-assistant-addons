# Changelog

## 0.2.53

### Maintenance
- Update the pinned Codex CLI fallback to 0.180.0.

## 0.2.52

### Maintenance
- Update the pinned Codex CLI fallback to 0.179.0.

## 0.2.51

### Documentation
- Mention Outpost for T3 Code, another add-on in this repository that lets you use Codex and Claude Code from the T3 Code apps and can import this app's Codex sessions. This app works as before; see the new Outpost section in the documentation.

## 0.2.50

### Maintenance
- Update the pinned Codex CLI fallback to 0.178.0.

## 0.2.49

### Maintenance
- Update the pinned Codex CLI fallback to 0.177.4.

## 0.2.48

### Maintenance
- Update the pinned Codex CLI fallback to 0.177.3.

## 0.2.47

### Maintenance
- Update the pinned Codex CLI fallback to 0.177.0.

## 0.2.46

### Security
- Accept web terminal connections only from Home Assistant's ingress proxy. Other apps on your Home Assistant host could open the terminal directly over Home Assistant's internal network, skipping the administrator check. The sidebar panel and **OPEN WEB UI** work as before.

## 0.2.45

### Security
- Remove the optional, unauthenticated direct web terminal port (`7681/tcp`). The terminal is only reachable through the sidebar panel (or **OPEN WEB UI**), which requires a Home Assistant administrator. If you had enabled the port, it stops working after this update; use the sidebar panel instead.

## 0.2.44

### Maintenance
- Update the pinned Codex CLI fallback to 0.175.0.

## 0.2.43

### Maintenance
- Update the pinned Codex CLI fallback to 0.174.0.

## 0.2.42

### Maintenance
- Update the pinned Codex CLI fallback to 0.173.0.

## 0.2.41

### Maintenance
- Update the pinned Codex CLI fallback to 0.172.0.

## 0.2.40

### Maintenance
- Update the pinned Codex CLI fallback to 0.171.0.

## 0.2.39

### Maintenance
- Update the pinned Codex CLI fallback to 0.170.0.

## 0.2.38

### Maintenance
- Update the pinned Codex CLI fallback to 0.169.0.

## 0.2.37

### Maintenance
- Update the pinned Codex CLI fallback to 0.167.2.

## 0.2.36

### Maintenance
- Update the pinned Codex CLI fallback to 0.167.1.

## 0.2.35

### Improvements
- Stop showing Codex's update prompt at startup. New Codex releases arrive as tested app updates. Set `check_for_update_on_startup = true` in `/data/.codex/config.toml` to turn the prompt back on.
- Use a Codex installed under `/data/npm`, including with the prompt's "Update now", only while it is newer than the bundled version. App updates now move past an older copy instead of leaving you on it.

## 0.2.34

### Maintenance
- Update the pinned Codex CLI fallback to 0.167.0.

## 0.2.33

### Maintenance
- Update the pinned Codex CLI fallback to 0.166.0.

## 0.2.32

### Maintenance
- Update the pinned Codex CLI fallback to 0.165.0.

## 0.2.31

### Maintenance
- Update the pinned Codex CLI fallback to 0.164.0.

## 0.2.30

### Improvements
- Include Python 3, so Codex can use it for scripted edits and checks instead of failing with `python3: not found`.
- Include SQLite, so Codex can query the Home Assistant history database (`home-assistant_v2.db`).

## 0.2.29

### Improvements
- Codex now asks before restarting Home Assistant Core, and checks that no other Supervisor job is running first.

## 0.2.28

### Maintenance
- Update the pinned Codex CLI fallback to 0.163.0.

## 0.2.27

### Improvements
- Installs and updates now download a ready-built image instead of building on your Home Assistant device, saving time and avoiding build failures on small devices.

## 0.2.26

### Fixes
- Move Codex's Home Assistant instructions from `/config/AGENTS.md` to private add-on storage at `/data/.codex/AGENTS.md`, preserving your own instructions there and preventing Claude Code from picking up Codex's instructions. Automatically remove an unmodified `/config/AGENTS.md` installed by an earlier version; keep edited copies.

## 0.2.25

### Maintenance
- Update the pinned Codex CLI fallback to 0.162.1.

## 0.2.24

### Maintenance
- Update the pinned Codex CLI fallback to 0.162.0.

## 0.2.23

### Maintenance
- Update the pinned Codex CLI fallback to 0.160.1.

## 0.2.22

### Improvements
- Default to Codex's Approve for me mode for automatic command approval review while retaining the workspace sandbox.
- Preserve saved Codex permission settings through the native configuration precedence.

## 0.2.21

### Fixes
- Install procps so Codex can read daemon process start times and launch successfully.

## 0.2.20

### Maintenance
- Update the pinned Codex CLI fallback to 0.160.0.

## 0.2.19

### Maintenance
- Update the pinned Codex CLI fallback to 0.159.3.

## 0.2.18

### Maintenance
- Update the pinned Codex CLI fallback to 0.159.2.

## 0.2.17

### Maintenance
- Update the pinned Codex CLI fallback to 0.159.0.

## 0.2.16

### Maintenance
- Update the pinned Codex CLI fallback to 0.158.0.

## 0.2.15

### Maintenance
- Update the pinned Codex CLI fallback to 0.157.1.

## 0.2.14

### Maintenance
- Update the pinned Codex CLI fallback to 0.157.0.

## 0.2.13

### Maintenance
- Update the pinned Codex CLI fallback to 0.156.1.

## 0.2.12

### Maintenance
- Update the pinned Codex CLI fallback to 0.155.1.

## 0.2.11

### Maintenance
- Update the pinned Codex CLI fallback to 0.154.0.

## 0.2.10

### Maintenance
- Update the pinned Codex CLI fallback to 0.153.2.

## 0.2.9

### Maintenance
- Update the pinned Codex CLI fallback to 0.153.1.

## 0.2.8

### Maintenance
- Update the pinned Codex CLI fallback to 0.153.0.

## 0.2.7

### Maintenance
- Update the pinned Codex CLI fallback to 0.152.1.

## 0.2.6

### Maintenance
- Update the pinned Codex CLI fallback to 0.152.0.

## 0.2.5

### Maintenance
- Update the pinned Codex CLI fallback to 0.151.0.

## 0.2.4

### Maintenance
- Update the pinned Codex CLI fallback to 0.150.1.

## 0.2.3

### Maintenance
- Update the pinned Codex CLI fallback to 0.150.0.

## 0.2.2

### Maintenance
- Update the pinned Codex CLI fallback to 0.149.1.

## 0.2.1

### Maintenance
- Update the pinned Codex CLI fallback to 0.148.0.

## 0.2.0

### Improvements
- Install the pinned Codex fallback from npm and include Node.js and npm in the app image.
- Support Codex's native `codex update` command, fall back automatically when a persistent update cannot run, and add `reset-codex-version` for returning to the bundled release.
- Store Codex updates under the `/data/npm` global prefix so they take precedence over the bundled version and survive app image upgrades.

## 0.1.16

### Maintenance
- Update the pinned Codex standalone release to CLI 0.147.0.

## 0.1.15

### Maintenance
- Update the Home Assistant base image from Alpine 3.22 release 2026.03.1 to Alpine 3.24 release 2026.06.1.

## 0.1.14

### Maintenance
- Update Home Assistant CLI from 4.43.0 to 5.2.0.

## 0.1.13

### Maintenance
- Update the pinned Codex standalone release to CLI 0.146.1.

## 0.1.12

### Maintenance
- Update the pinned Codex standalone release to CLI 0.146.0.

## 0.1.11

### Maintenance
- Update the pinned Codex standalone release to CLI 0.145.0.

## 0.1.10

### Maintenance
- Update the pinned Codex standalone release to CLI 0.144.3.

## 0.1.9

### Maintenance
- Update the pinned Codex standalone release to CLI 0.142.5.

## 0.1.8

### Maintenance
- Update the pinned Codex standalone release to CLI 0.142.4.

## 0.1.7

### Maintenance
- Update the pinned Codex standalone release to CLI 0.142.2.

## 0.1.6

### Maintenance
- Update the pinned Codex standalone release to CLI 0.142.0.

## 0.1.5

### Maintenance
- Update the pinned Codex standalone release to CLI 0.141.0.

## 0.1.4

### Maintenance
- Pin the Codex standalone release to CLI 0.140.0 for reproducible add-on builds.
- Document plugin state as part of the persistent Codex data under `/data/.codex`.

## 0.1.3

### Improvements
- Add Perl and GNU sed to the Codex container image.
- Document the additional shell tools in the bundled Codex `AGENTS.md` context.

## 0.1.2

### Improvements
- Add bundled Codex `AGENTS.md` context for the Home Assistant add-on environment.
- Install `/config/AGENTS.md` on launch without overwriting local edits.

## 0.1.1

### Improvements
- Add a pre-launch Codex authentication picker for device code or API key sign-in.
- Disable the direct web terminal host port by default; ingress remains enabled.

## 0.1.0

- Initial Codex for Home Assistant app.
