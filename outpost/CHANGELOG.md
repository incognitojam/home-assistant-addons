# Changelog

## 0.1.0

First release of Outpost for T3 Code. Unofficial: not affiliated with, endorsed by or maintained by T3 Tools, Inc.

- Runs a T3 Code 0.1.16 server on your Home Assistant machine, so the T3 Code apps on your other devices can run Claude Code and Codex on your Home Assistant configuration in `/config`.
- Reach it through T3 Connect, with nothing exposed on your network, or turn on LAN access to connect directly on port 3773.
- Optional long-lived Claude token instead of a full Claude sign-in.
- New threads start in Auto mode rather than Full access.
- Names its T3 Code environment and `/config` project after your Home Assistant instance.
- Gives Claude Code and Codex guidance about working safely on Home Assistant.
- T3 Code's data, the agents' installations and their sign-ins persist across restarts and updates.
- The add-on is stopped while it is backed up, so its databases are copied consistently.
