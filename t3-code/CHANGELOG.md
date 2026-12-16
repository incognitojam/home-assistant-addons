# Changelog

## 0.0.8

- The add-on no longer sets T3 Code's default access mode; new installs start threads in T3 Code's own default, Full access. An install an earlier trial build set to Auto keeps Auto until you change it in T3 Code (**Settings → Threads → New threads → Permissions**).

## 0.0.7

- The add-on's own state files move from `/data/t3-code-*` into `/data/outpost/` on this update. Names, the T3 Connect request and the access-mode setting carry over unchanged.
- Pairing codes and the add-on's short-lived sessions are labelled "Outpost" in T3 Code's list of connections.

## 0.0.6

- Commands installed into the add-on's data (by npm, an agent or a provider) can no longer replace the image's own `t3`, `ha`, `git`, `jq`, `node` or `npm`, or stop the add-on from starting.
- Agents are told to back up with a partial backup (`ha backups new --folders homeassistant`), because a full backup stops this add-on.
- A git identity kept in an included file is respected.
- A failed rename is retried at the next start instead of being forgotten.
- A pending T3 Connect request is left alone when its state can't be read.
- The `ha` CLI is verified against a checksum.

## 0.0.5

- Git in `/config`: the add-on marks `/config` as a safe directory, so git also works when the repository's files have another owner, and sets a default identity ("Outpost", `outpost@local`) only if none is set. An identity you set is kept.
- Agent guidance on working in a `/config` that is a git repository, possibly managed by a version-control add-on.
- npm is now version 11.21.3 from the npm registry instead of Debian's older npm, which makes the image about 100 MB smaller.

## 0.0.4

- New **Environment name** option, default "Home Assistant", names the environment and the /config project. The add-on no longer reads your Home Assistant instance name or host name, so names it took from them change to the option's value on this update; names you set yourself in a T3 Code app are kept. Changing the option renames both.
- `npm`, `npx` and `sqlite3` are included; global npm installs persist in `/data/npm`.
- Agent guidance mentions npm, sqlite3 and searching `home-assistant.log`. Log lines and guidance call the add-on Outpost, the release name.

## 0.0.3

- Trial update with the review fixes from the release branch: a T3 Connect request is matched by the full email address, an unreadable T3 Connect state changes nothing, a linked add-on warns when the email no longer matches, backups stop the add-on, names starting with "-" apply, names you set in T3 Code are kept, `t3 up` is refused, and Claude Code and Codex get Home Assistant guidance.

## 0.0.2

- Trial update: the changes below since the first trial build, offered as an update instead of a rebuild. Later trial builds bump the version on every push.

## 0.0.1

- Trial release: T3 Code 0.1.16 server with `/config` as its project, T3 Connect requests from the add-on options, opt-in LAN access, and a single-use pairing code in the log on each start (with a ready-made LAN link when LAN access is on).
- Names the T3 Code environment and the `/config` project after the Home Assistant instance, with a house icon on the project; names and icons changed in T3 Code are kept.
- New threads default to Auto instead of Full access.
- Optional long-lived Claude token (`claude_code_oauth_token`) instead of a full Claude sign-in.
- Node.js included, for Antigravity and T3 Code's local device support.
- LAN access is a single switch: port 3773 is published by default and answers only while LAN access is on. The log says when no host port is published or the address can't be read.
- The log names where the environment name came from, and warns when a saved email or Claude token is empty at the next start.
