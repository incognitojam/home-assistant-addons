# T3 Code (trial)

A Home Assistant add-on that runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine, so the T3 Code app on your other devices can run Claude Code and Codex agents against your Home Assistant configuration.

This is a trial. It has no published image: Home Assistant builds it from source, and it is not listed for other users.

- T3 Code 0.1.16, pinned and checked against the release's `SHA256SUMS`
- Debian-based image for `amd64` and `aarch64`
- Reached through T3 Connect (outbound only); direct LAN access is one opt-in switch
- `/config` registered as a T3 Code project
- T3 Code state, provider installations and sign-ins persist in `/data`
- New threads default to Auto rather than Full access
- Optional long-lived Claude token instead of a full Claude sign-in
- Node.js included for Antigravity
- Home Assistant `ha` CLI included

See [DOCS.md](DOCS.md) for setup and security notes.
