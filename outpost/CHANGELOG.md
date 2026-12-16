# Changelog

## 0.1.1

- Bring Claude Code's and Codex's history and memory over from this repository's Claude Code and Codex terminal add-ons: turn on **Import from the terminal add-ons**, or run `outpost-import` (`--dry-run` to see what it would copy). It copies Claude's `/config` session transcripts and memory, and Codex's sessions and memories, never sign-ins or settings. Existing files are kept: a clashing file is saved next to them, and only a session that was continued in the old add-on is updated. It reads them through a temporary backup of just that add-on, which briefly holds the old add-on's sign-ins unencrypted and is deleted straight away, or at the next start if the import is interrupted; the old add-on keeps running. See "Coming from the terminal add-ons" in the documentation.

## 0.1.0

First release of Outpost for T3 Code. Unofficial: not affiliated with, endorsed by or maintained by T3 Tools, Inc.

- Runs a T3 Code 0.1.16 server on your Home Assistant machine, so the T3 Code apps on your other devices can run Claude Code and Codex on your Home Assistant configuration in `/config`.
- Reach it through T3 Connect, with nothing exposed on your network, or turn on LAN access to connect directly on port 3773.
- Optional long-lived Claude token instead of a full Claude sign-in.
- An **Environment name** option, default "Home Assistant", names the machine in your T3 Code apps and its `/config` project. The add-on doesn't read your Home Assistant instance name or host name, since the environment name is shown in your T3 account and on linked devices.
- Gives Claude Code and Codex guidance about working safely on Home Assistant, including git in `/config` and backups that don't stop the add-on.
- Includes `npm`, `npx` and `sqlite3`; global npm installs persist. Git works in `/config`, with a default identity if none is set.
- T3 Code's data, the agents' installations and their sign-ins persist across restarts and updates.
- The add-on is stopped while it is backed up, so its databases are copied consistently. An agent turn interrupted by a backup or restart resumes by itself afterwards.
