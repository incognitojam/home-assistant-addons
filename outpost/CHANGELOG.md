# Changelog

## 0.2.1

- Outpost no longer restarts T3 Code itself after a crash: the app stops with it. Turn on **Watchdog** to have Home Assistant start it again.
- The documentation and log messages now say "app" instead of "add-on", as Home Assistant does.

## 0.2.0

- **T3 Code now updates from the T3 Code app.** When a newer T3 Code is out, the app offers to update this server, as it does for a T3 Code server on a computer, and Outpost keeps that version across restarts and add-on updates. Add-on updates no longer change the T3 Code version of an existing install. See "Updates" in the documentation.
- The first start after this update copies T3 Code into the add-on's storage, so it takes a little longer than usual.
- The add-on's data grows by about 0.5 to 1 GB: T3 Code keeps each version it runs in `/data/t3/runtime/versions` (about 500 MB each), the current one and the previous one for rolling back.
- If T3 Code stops unexpectedly, Outpost starts it again after a few seconds; after 5 stops within 10 minutes the add-on stops.
- With **Watchdog** on, the health check reports healthy while T3 Code is updating its server, so an update isn't cut short by a restart.

## 0.1.4

### Maintenance
- Update T3 Code to 0.1.18.

## 0.1.3

- **Watchdog health check.** With **Watchdog** on (the add-on's **Info** tab), Home Assistant now also restarts the add-on when T3 Code is running but stops answering, not only when it exits. It works with LAN access on or off and opens nothing new to the network.
- The log no longer repeats a `keep-awake sleep inhibitor stopped` warning while agents work.
- A Claude settings file holding only a byte-order mark or non-breaking spaces is now treated as empty, like Claude Code does, so the history retention option is written into it.

## 0.1.2

- **Claude's history is kept effectively forever by default.** Claude Code deletes session transcripts older than 30 days when it starts, going by the files' dates. With 0.1.1, that removed imported transcripts older than 30 days the first time Claude ran in Outpost (memory files were not affected). The new **Claude history retention (days)** option, default 999999, sets Claude Code's `cleanupPeriodDays` in its user settings at every start, before anything can start Claude. Your other Claude settings and the file's permissions are kept, a `cleanupPeriodDays` you set yourself is left alone, and a settings file that isn't one valid JSON object isn't touched. The log's `Claude history:` line says which retention is in force and why. See "Claude history retention" in the documentation.
- **Getting deleted history back:** if the 0.1.1 import lost old transcripts and the terminal add-on is still installed, update, then run `outpost-import --only claude` (for example by asking an agent). It copies back the files that are missing, although the add-on is recorded as already imported. The automatic import doesn't run again by itself.
- The import summary now counts files by kind (transcripts, memory files, other), lists memory file names in full across several lines, and warns when imported transcripts are older than the retention in force, because Claude Code would delete them.
- The import says whether the terminal add-on is running (it keeps running) or stopped (it stays stopped), instead of always saying it keeps running. It always says when its temporary backup was deleted, also after a run that imported nothing.
- `/data/outpost/imports.json` keeps the first import that copied files as well as the latest run, so a later run that finds nothing new no longer hides what was imported.
- `outpost-import` prints plain lines, without colour codes, when its output isn't a terminal, for example when an agent runs it.
- Each start logs an `Agents:` line for Claude Code or Codex when it isn't installed yet (until then a thread fails with "process exited with code 127"), saying where to set it up in the T3 Code app.
- Shorter description for **Import from the terminal add-ons**; the details are in the documentation, which now gives real sizes for the temporary backup (1.3 to 3.2 GB, about 2.5 to 5 minutes on a Raspberry Pi).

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
