# Changelog

## 0.1.0

First release of Outpost for T3 Code. Unofficial: not affiliated with, endorsed by or maintained by T3 Tools, Inc.

- Runs a T3 Code 0.1.16 server on your Home Assistant machine, so the T3 Code apps on your other devices can run Claude Code and Codex on your Home Assistant configuration in `/config`.
- Reach it through T3 Connect, with nothing exposed on your network, or turn on LAN access to connect directly on port 3773.
- Optional long-lived Claude token instead of a full Claude sign-in.
- New threads start in Auto mode rather than Full access.
- An **Environment name** option, default "Home Assistant", names the machine in your T3 Code apps and its `/config` project. The add-on doesn't read your Home Assistant instance name or host name, since the environment name is shown in your T3 account and on linked devices.
- Gives Claude Code and Codex guidance about working safely on Home Assistant, including git in `/config` and backups that don't stop the add-on.
- Includes `npm`, `npx` and `sqlite3`; global npm installs persist. Git works in `/config`, with a default identity if none is set.
- T3 Code's data, the agents' installations and their sign-ins persist across restarts and updates.
- The add-on is stopped while it is backed up, so its databases are copied consistently. An agent turn interrupted by a backup or restart resumes by itself afterwards.
