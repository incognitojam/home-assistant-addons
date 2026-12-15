# Changelog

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
