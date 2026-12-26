# Outpost for T3 Code

> **Unofficial.** Outpost is not affiliated with, endorsed by or maintained by T3 Tools, Inc., which owns the T3 Code and T3 Connect names. It runs the official T3 Code release, unmodified: the add-on image carries one downloaded from [T3 Code's GitHub releases](https://github.com/pingdotgg/t3code/releases) and checked against their published checksums, and later versions come from T3 Code's own server update.

Outpost is a Home Assistant add-on that runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine. From the T3 Code app on your computer or phone, you can then run Claude Code or Codex agents that work directly on your Home Assistant configuration in `/config`, check it, and reload or restart Home Assistant.

## Before you start

- A Home Assistant installation with the Supervisor (Home Assistant OS or Supervised) on a 64-bit `aarch64` or `amd64` machine.
- The T3 Code app on another device (desktop, mobile, or the web app at `app.t3.codes`) to use it from.
- A Claude subscription or Anthropic account for Claude Code, and/or a ChatGPT account or OpenAI API key for Codex.
- Memory: the T3 Code server uses about 320 MB while idle. Each running agent adds its own. A Raspberry Pi 5 with 4 GB of memory has run it with both Claude Code and Codex installed. On a 2 GB machine, run one agent at a time and watch the memory figure on the add-on's **Info** tab.
- Disk: the image is about 310 MB to download and about 870 MB once installed (amd64). The Claude Code and Codex installations add a few hundred MB more under the add-on's data.

## Install

1. Add this repository to Home Assistant: **Settings → Apps → App Store → ⋮ → Repositories**, and add `https://github.com/incognitojam/home-assistant-addons`.
2. Find **Outpost for T3 Code** in the store and install it.
3. Choose how you will reach it (next section), fill in the **Configuration** tab, and start the add-on. **Environment name** is what your T3 Code apps call this machine; it defaults to "Home Assistant" (see [Names](#names)).
4. Open the **Log** tab. Every start ends with lines that say how to connect.

## Reaching Outpost

T3 Code doesn't work as a sidebar panel in Home Assistant, because its web app can't run under Home Assistant's ingress path. You connect to it from a T3 Code app on another device in one of two ways.

### T3 Connect (recommended)

T3 Connect links the add-on to your free T3 account through T3's relay. The add-on makes an outbound connection, so nothing is exposed on your network. Every device signed in to the account can then reach it, including the web app.

1. In **Configuration**, set **T3 Connect account email** to the verified email address of your T3 account and save. Check it carefully: whoever owns that address can approve the request and then control the add-on.
2. Start (or restart) the add-on. The log shows a line like `T3 Connect: … approve only if it shows code ABCD-1234`.
3. On a device signed in to that account, open the account menu, then **T3 Connect**, check that the code matches, and approve. You have 7 days. The approval screen names the machine after the add-on's container hostname (something like `1a2b3c4d-outpost`, also printed in the log), not the environment name, because T3 Code takes that name from the operating system.
4. The add-on links itself and appears in your T3 Code apps under its environment name. From then on the log shows `T3 Connect: linked`.

The add-on never receives your T3 account's sign-in. It uses one of your account's T3 Connect host machines: free accounts can link three, and paid T3 Chat plans more. To make new devices need your approval, turn on **Require approval for new devices** in **Settings → Sharing & access** for this environment in a T3 Code app.

The email is only needed to make the request. After the link is made you can leave the field empty, and the log says the link is still active. Changing it doesn't move a linked add-on to another account: the log says so, and to move it you deregister it (account menu → **T3 Connect → Deregister**), then restart the add-on with the new address. Changing or clearing the email while a request is still waiting withdraws that request. If the add-on can't read T3 Connect's state at start, it leaves everything as it is and says so in the log.

### LAN access

Turn on **LAN access** to let devices on your network connect directly on port 3773 of your Home Assistant machine. That option is the only switch. The port is published by default, but with LAN access off, T3 Code listens only inside the add-on and nothing answers on the port.

LAN access is plain HTTP with a pairing code as the only lock. Anyone on your network who reads a valid code can run agents with write access to your configuration and the Supervisor, and anyone who can watch your network traffic can read it. Use it only on a network you trust.

- **Pairing an app:** use the pairing code or link from the log in the T3 Code desktop or mobile app. The hosted web app (`app.t3.codes`) needs HTTPS, so it can't use this route.
- **Linked environments** (agents on another T3 Code machine working here) refuse plain HTTP to LAN addresses. T3 Code allows plain HTTP only to loopback addresses and Tailscale `*.ts.net` names. Use T3 Connect for these.
- If port 3773 is already in use on your machine, choose another host port in the add-on's **Network** card.

## Pairing codes

When T3 Connect or LAN access is set up, each start logs one pairing code:

```
Pairing code (single use, expires 2026-01-01T12:10:00.000Z): XXXXXXXXXXXX
```

It works once and expires 10 minutes after the add-on starts; restart the add-on for a new one. With LAN access on, the log also gives a ready-made link, such as `http://192.0.2.10:3773/pair#token=…`, built from your machine's address and the published port. If it can't read one of them, it says which. Treat codes like passwords: anyone who can read the add-on's log (Home Assistant administrators) can use an unexpired one.

Devices that reach the add-on through T3 Connect need no pairing code. You need one for LAN pairing, or to link the add-on to another T3 Code machine.

T3 Code's own startup message about a `127.0.0.1` pairing URL is replaced in the log, because that address only works inside the add-on.

## Setting up Claude Code and Codex

The add-on doesn't include the agents. Install and sign them in from a connected T3 Code app, in **Settings → Providers** with this add-on's environment selected:

- **Claude Code**: **Set up** installs Claude Code with Anthropic's installer, then starts Claude's sign-in. Open the claude.ai link on your device, sign in, and paste the code it shows back into T3 Code. Or use a [long-lived token](#long-lived-claude-token) instead.
- **Codex**: **Sign in to Codex** installs the Codex CLI, then shows a device code. Open the link, enter the code and sign in with ChatGPT. The first time, turn on device code sign-in in your ChatGPT security settings. You can pick **API key** instead.

Both install into the add-on's data (`/data/home/.local/bin`) and update themselves. Until one is installed, a thread that uses it fails with `process exited with code 127`; each start of the add-on logs an `Agents:` line for an agent that isn't installed yet, or that is installed but doesn't run, saying where to set it up. Other T3 Code providers may work too. The image includes Node.js for those that need it, such as Antigravity, but only Claude Code and Codex have been tried.

To sign a provider out, use **Sign out** on its card in **Settings → Providers**.

## Coming from the terminal add-ons

If you used this repository's **Claude Code** or **Codex for Home Assistant** terminal add-on, Outpost can copy your agents' history and memory over from it. The old add-on is left as it is: the Supervisor backs it up without stopping it, so a running add-on keeps running and a stopped one stays stopped.

What is copied:

- **Claude Code**: what it kept for the `/config` project: session transcripts (with subagent transcripts and tool results) and its memory folder. Claude in Outpost uses that memory straight away.
- **Codex**: its sessions (`sessions` and `archived_sessions`) and its `memories` folder.

Imported sessions don't appear as T3 Code threads, for either agent. They are there for agents to read, and in the agents' own session lists. On a real install, Codex's own resume list showed the imported sessions a person had started; automated review runs and empty sessions aren't listed there.

Only those folders are read. Within them, files whose names look like sign-ins, keys or settings (such as `auth.json`, `.credentials.json`, `credentials.json`, `.env`, `settings.json`, `id_rsa`, `*.pem` and `*.key`, in any letter case and with any suffix such as `.bak`) are left out too, and the log names them.

What isn't copied: sign-ins (sign in again in **Settings → Providers**, or set the long-lived token option here again), settings and MCP servers, Claude's other projects and prompt history, Codex's `config.toml`, global `AGENTS.md`, prompt history and databases, and the installed agents and npm packages. `/config/CLAUDE.md` and `/config/AGENTS.md` are in `/config`, so Outpost's agents already read them.

To copy, either:

- turn on **Import from the terminal add-ons** and restart. At that start, the add-on imports from each terminal add-on once, waiting first for Home Assistant to finish starting if it is booting, and records it in `/data/outpost/imports.json`. A terminal add-on that isn't installed then is recorded as absent. Later starts skip both quietly, so if you install a terminal add-on later, or keep using one, run `outpost-import`; or
- run `outpost-import` in the add-on, for example by asking an agent in a T3 Code thread to run it. It always looks again, whatever `imports.json` records. `outpost-import --dry-run` reports what it would copy without writing anything, and `--only claude` or `--only codex` limits it to one add-on.

The log's `Import:` lines report how many files were copied, by kind (transcripts, memory files, and other files such as subagent and tool results), and the names of memory files, never their contents. If imported transcripts are older than the [Claude history retention](#claude-history-retention) in force, the summary says how many, because Claude Code deletes them the next time it starts. With the default retention that doesn't happen.

Existing files are kept:

- A file that is already here and identical is skipped.
- If a different file has the same name, Outpost keeps its own and saves the incoming one next to it with a `.from-claude_terminal` or `.from-codex_terminal` suffix. There is at most one such copy per file and add-on; a later import replaces it when the incoming file has changed. That usually happens to `MEMORY.md`; the log names it, so you can ask the agent to merge the two.
- The one exception: a `.jsonl` session transcript here that is exactly the beginning of the incoming one is the same session, continued in the old add-on, and is replaced by the longer one. The log counts these as "updated". A transcript that was continued here too is kept, and the incoming one is saved next to it.

So running the import again copies only what changed in the old add-on since the last time.

Don't run the import while a session that was imported is open in an Outpost thread: the import could replace its transcript while the agent is still writing to it.

### Getting back history that Claude deleted after an import

With Outpost 0.1.1, Claude Code's default 30-day transcript cleanup deleted imported session transcripts older than 30 days the first time Claude ran in Outpost (imported files keep their original dates). Memory files were not affected. From 0.1.2 the add-on keeps Claude's history effectively forever by default, so you can copy them back while the old terminal add-on is still installed:

1. Update Outpost to 0.1.2 or later and check that the log says `Claude history: transcripts are kept for 999999 days`.
2. Run `outpost-import --only claude`, for example by asking an agent in a T3 Code thread to run it. A manual run always looks again, even though `/data/outpost/imports.json` records the add-on as done, and it copies back only the files that are missing. Files that are still here and unchanged are skipped.

Turning the option off and on doesn't run the import again; only a manual run does.

### How it works

Outpost asks the Supervisor for a partial backup of just that add-on, unencrypted and in Home Assistant's local backup storage. It reads only the files above from the backup's download, without storing the backup, and deletes the backup as soon as it is done, also when something fails. Only add-ons installed from this same repository are read.

While it exists, that backup contains the old add-on's whole data, **including its sign-ins, unencrypted**. It shows in **Settings → System → Backups** with a name starting `outpost-import-tmp-`, and an add-on that copies new backups elsewhere (for example to cloud storage) could copy it off the machine in that time. If that matters to you, pause such an add-on during the import, and remove any copy it made. If the add-on is stopped or restarted during an import, the backup is deleted when it starts again, once the Supervisor has finished making it. Every start of the add-on looks for such leftovers, whether or not the option is on. If the Supervisor itself restarts, or the power fails, while the backup is being made, it can leave a partial file in Home Assistant's backup folder that no backup list shows and Outpost can't delete; it would have to be removed from the host.

The backup holds the old add-on's whole data, including its Claude Code or Codex installation and npm packages. On real installs it was 1.3 to 3.2 GB and took about 2.5 to 5 minutes to make on a Raspberry Pi, plus the time to read it, so it needs that much free disk space for a few minutes. The Supervisor refuses to make backups with less than 2 GB free, and then raises a repair about disk space. Outpost also stops if less than 256 MB would remain free in its own data.

## Claude history retention

Claude Code deletes its own session transcripts (with their subagent transcripts and tool results) once they are older than its `cleanupPeriodDays` setting, 30 days unless set. It checks when it starts, at most about once a day, and goes by each file's modification time. Its memory files aren't affected. Without a setting, a month-old conversation would be gone from Claude's `/resume` list, and agents could no longer read it.

The **Claude history retention (days)** option sets that number. Its default, 999999, keeps history effectively forever. At every start, before T3 Code or the import can start Claude, the add-on writes it as `cleanupPeriodDays` into Claude's user settings, `/data/home/.claude/settings.json`, which every Claude Code process here reads. The log's `Claude history:` line says which retention is in force and where it comes from.

- The add-on changes only that one key, only when needed, and keeps your other Claude settings and the file's permissions. It replaces the file in one step, so Claude never reads a half-written file. If the file is a symbolic link to another file, the add-on writes into that file and keeps the link.
- It remembers the value it wrote (in `/data/outpost/claude-retention.json`). A different `cleanupPeriodDays` that you put in that file yourself is kept: the log names it and says the option isn't applied. Remove it from the file to use the option again.
- An empty file, or one of only whitespace, counts as no settings, and the add-on writes the option into it. Any other settings file that isn't one valid JSON object is left untouched, and the log says so. Claude Code skips its cleanup while one of its settings files is like that, or holds a `cleanupPeriodDays` it rejects (such as `0`, `30.5` or `"30"`), so nothing is deleted until it is fixed.
- A symbolic link to a file that doesn't exist is left alone too, but Claude Code reads it as no settings and applies its default of 30 days. The log says so as an error; remove the link, or point it at a file, and restart.
- A `cleanupPeriodDays` in `/config/.claude/settings.json` or `/config/.claude/settings.local.json` takes precedence over the user settings, for Claude in `/config`. The log says when one does.
- Lowering the option makes Claude delete older transcripts within about a day. Deleted transcripts can't be recovered from Outpost, only from a backup, or from the terminal add-on while it is installed (see above).
- If you set a **CLAUDE_CONFIG_DIR path** for Claude in T3 Code's provider settings, Claude reads its settings from there, and this option doesn't reach it.

The range is 1 to 999999 days. Claude Code rejects `0`; some older versions took it to mean "don't save transcripts at all".

## Long-lived Claude token

A normal Claude sign-in also lets Claude use your [claude.ai connectors](https://code.claude.com/docs/en/mcp#use-mcp-servers-from-claude-ai), such as Gmail or Google Drive, and anyone who can use this T3 Code environment can use them through Claude. A token from [`claude setup-token`](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token) uses your subscription without that access. It can't fetch claude.ai connectors, start Remote Control sessions, or use other features that need a claude.ai login, such as `/schedule`. MCP servers you configure in the add-on still work. It needs a Pro, Max, Ultra, Team, or Enterprise plan and lasts one year.

1. Run `claude setup-token` on any computer with Claude Code. Approve access in the browser and copy the token it prints. The token isn't saved anywhere, so copy it now.
2. Paste it into **Long-lived Claude token** in **Configuration**, or store it in `/config/secrets.yaml` and enter `!secret claude_code_oauth_token` (the name of your secret) instead. Spaces copied with the token, for example where it wrapped in a terminal, are removed. Save and restart. The log shows `Claude authentication: long-lived token from claude_code_oauth_token`.
3. If Claude was signed in before, use **Sign out** on the Claude Code card. Claude uses the token instead, but the saved sign-in keeps its full access until removed, and the log warns about it at every start. Don't sign in again while the token is set.

When the token expires, create a new one and replace it. To go back to a normal sign-in, clear the field, save, restart, and sign in from **Settings → Providers**.

## Access mode

Agents here work on your **live** Home Assistant configuration as root. What they change in `/config` takes effect when Home Assistant reloads or restarts, and they can use the `ha` CLI with the Supervisor's `manager` role to check the configuration, make backups, and restart Home Assistant or other add-ons.

**By default, T3 Code starts new threads in Full access.** In Full access, agents edit your live Home Assistant configuration and run commands, including `ha` commands that restart Home Assistant or other add-ons, without asking you first. The add-on doesn't change this default; it leaves it to T3 Code.

To have agents ask first, change the default for new threads in a T3 Code app: **Settings → Threads → New threads → Permissions**. A project can override it. To change one thread, use the **Permissions** menu in the composer's model picker (or `mod+shift+a`). The modes are:

- **Supervised:** asks before commands and file changes.
- **Auto-accept edits:** accepts file edits; commands may still ask.
- **Auto:** each provider's own automatic review approves routine actions and asks about risky ones, so what runs without asking differs by provider.
- **Full access:** asks about nothing.

- **Claude Code** works in every mode, including with a long-lived token in Auto (confirmed on a Raspberry Pi 5). For **Full access**, the add-on sets `IS_SANDBOX=1`, without which Claude Code refuses that mode as root. That marker tells Claude Code it is in a sandbox; here the boundary is the add-on's container, which can still change your configuration and talk to the Supervisor.
- **Codex** works, but its filesystem sandbox never engages on Home Assistant. Codex normally runs each command inside a sandbox built with bubblewrap. Here that sandbox can't start: the add-on container's AppArmor profile denies the mounts bubblewrap needs, and each attempt fails with `bwrap: Failed to make / slave: Permission denied`. Codex then asks to run the command outside the sandbox. In **Auto**, Codex's automatic reviewer approves that, so commands run without filesystem confinement and the reviewer's decision is the only check. On a Raspberry Pi 5, a Codex thread in Auto ran `id`, `pwd` and `ha core info` this way. The Codex terminal add-on behaves the same. **Full access** doesn't use the sandbox at all. In the modes below Auto, approval-required and auto-accept-edits, the approval presumably comes to you, but that hasn't been observed yet.

The add-on gives both agents guidance about working safely on Home Assistant (checking the configuration, preferring reloads, not touching `.storage`). It installs that guidance in their global instruction locations in the add-on's data, never in `/config`. Your own `/config/CLAUDE.md` and `/config/AGENTS.md` are left alone and load as project instructions.

## Git

At every start the add-on makes git usable in `/config`, as Home Assistant's version-control add-ons do. It marks `/config` as a safe directory, so git also works on a repository whose files have another owner. If no git identity is set, it sets one ("Outpost", `outpost@local`). An identity you or an agent set is never overwritten, and it persists in the add-on's data.

Agents are told to check whether `/config` is a repository, to leave it alone if it isn't unless you ask, and, if it is, not to commit, rewrite history, change remotes or clean up unless you ask, since a version-control add-on may own it.

T3 Code itself does write into a `/config` repository. Each turn records a checkpoint, used for diffs and undo, as a commit under `refs/t3/…`, authored by "T3 Code". It also adds some index files inside `.git`. It doesn't touch branches, `HEAD`, the working tree, the index or the stash, so a version-control add-on that commits branches doesn't record them. A tool that copies every ref (`git push --mirror`, for example) would copy them too.

## Names

The **Environment name** option names the add-on's T3 Code environment and its `/config` project, and the project gets a house icon. It defaults to "Home Assistant"; an empty value means the same. The name is shown in your T3 account and on every linked device, so don't put private details such as your address in it. The add-on doesn't read your Home Assistant instance's name or the host's name.

You can rename in either place:

- **In the option:** changing it renames both the environment and the project on the next start, even if you had renamed them in T3 Code.
- **In a T3 Code app:** a rename there is kept for as long as the option keeps the value the add-on last applied. The same goes for the project's icon.

Names longer than 64 characters, or containing control characters, aren't used: the log says so and the add-on uses "Home Assistant". The log's `Naming: using …` line shows the name applied. If you remove the `/config` project, T3 Code registers it again and the add-on names it again.

## What is stored where

Everything persists in the add-on's private storage, `/data`, and survives restarts and updates:

- `/data/t3`: T3 Code's database (projects, threads), pairings, settings, and its T3 Connect key. `/data/t3/runtime/versions` holds the T3 Code server itself, about 500 MB per version: the one running and, after an update, the previous one, which T3 Code keeps for rolling back.
- `/data/home`: the home directory, with the Claude Code and Codex installations and their sign-ins (`.claude`, `.codex`).
- `/data/npm`: global npm packages agents install, such as MCP servers. The image includes `npm`, `npx` and `sqlite3`. Commands installed here or in `/data/home/.local/bin` are found after the image's own, so they can't replace `t3`, `ha`, `git`, `node`, `npm` or any other command the image provides.
- `/data/options.json`: written by the Supervisor at each start, with your options, including the Claude token. The add-on reads its options from this file, and passes the token to T3 Code in its environment, so agents can read it with `env`.
- `/data/outpost`: the add-on's own small state files. They record the names and icon it last applied (`names.json`), which email a T3 Connect request was made for, as a hash (`connect.json`), which options had a value at the last start (`options-seen.json`), the Claude history retention it last wrote (`claude-retention.json`), and which terminal add-ons were imported from (`imports.json`, with the first run that copied files and the latest run for each). On installs from a trial build there may also be an unused `runtime-mode-set`.
- `/data/.config`, `/data/.cache` and `/data/.local`: the XDG directories, beside `/data/home` rather than inside it.

Add-on backups include all of this: your T3 Code history, provider sign-ins, and the Claude token. Protect backups with encryption. A backup restores only into this same add-on.

The add-on is stopped while it is backed up, because T3 Code and Codex keep live databases there that a running copy could catch half-written. Home Assistant starts it again afterwards. While it is stopped, agents stop. A turn that was running during a backup, including the nightly automatic one, isn't lost: when the add-on starts again, T3 Code resumes it by itself and shows that it restarted and resumed the turn. On a Raspberry Pi 5, a Claude Code thread that restarted the add-on from inside was resumed about 12 seconds after shutdown.

The same applies after any restart, including a reboot of the Home Assistant machine: an interrupted turn carries on changing your live configuration with nobody watching. If that matters, stop a thread before restarting, or keep threads in a mode that asks before acting.

Agents work in `/config`, which belongs to Home Assistant's own backups. Anything else in the container, such as packages an agent installs with `apt-get`, is lost on restart.

## Updates

The T3 Code server updates from the T3 Code app, as a T3 Code server installed on a computer does: when a newer T3 Code is out, the app offers to update this environment's server. T3 Code downloads the new version into `/data/t3/runtime/versions`, backs up its database, starts the new version and switches to it once it is ready, or goes back to the old version if it isn't. Updating the add-on doesn't change the T3 Code version: the version in the add-on's data is kept, even when the add-on image carries a newer one. The image's copy is only what a new install starts with; on the first start it is copied into `/data`, which takes a little longer than later starts.

Running `t3 update` in the add-on is refused, because it would only download a version the server doesn't switch to; update from the app.

To do this, Outpost starts T3 Code through T3 Code's own service launcher (`t3 __service-launcher`), the program a normally installed T3 Code server runs under. That is an internal T3 Code command, not a documented interface, so a future T3 Code release could change or stop accepting it. If that happens, the app's update is refused and the server keeps running the version it has; Outpost would then need a release to follow.

If T3 Code stops unexpectedly, Outpost starts it again after a few seconds. After 5 unexpected stops within 10 minutes the add-on stops, so Home Assistant shows it as stopped; the log says why.

Claude Code and Codex update themselves, or with **Update now** on their cards in **Settings → Providers**.

## Watchdog

Turn on **Watchdog** on the add-on's **Info** tab. Home Assistant then restarts the add-on when it stops, and also when T3 Code is still running but no longer answers: it checks every 2 minutes and restarts after two failed checks in a row. While T3 Code is updating its server, the check reports healthy, so a slow database migration isn't interrupted. The check asks only whether T3 Code answers inside the add-on, so it works with LAN access off and makes T3 Code reachable to nothing new.

## Limits

- No sidebar panel (see [Reaching Outpost](#reaching-outpost)).
- T3 Code's headless browser (agent browser tabs and HTML renders) isn't set up. It needs extra system libraries and refuses to run as root with its sandbox on.
- T3 Code logs `Agent scopes are off: XDG_RUNTIME_DIR is not set`. There is no systemd in the container, so T3 Code can't put each agent in its own systemd scope for resource tracking.
- Moving a thread to another machine needs a Git repository with at least one commit. `/config` usually isn't one.
- Codex's sandbox can't start in the add-on (see [Access mode](#access-mode)). A custom AppArmor profile that allows the mounts bubblewrap needs may let it work in a later version. That would widen what the add-on is allowed to do, and it can only be tested on a real Home Assistant install.

## Troubleshooting

Check the log after each start. The add-on explains each of these:

- `No access route is configured`: set the T3 Connect email or turn on LAN access.
- `no host port is published for 3773/tcp`: in the **Network** card, show disabled ports and set 3773/tcp, or press **Reset to defaults**.
- `… was set at the last start and is empty now`: a saved email or token disappeared. Enter it again if you didn't clear it.
- `A full Claude sign-in is still saved`: sign Claude out from **Settings → Providers** if you use the token.
- `could not create a request`: the add-on couldn't reach T3's servers; it tries again on the next start.
- `could not read the local settings` or `could not read the link status`: T3 Connect is left as it was; restart the add-on to try again.
- `linked, but to the account of an earlier t3_connect_email`: the add-on stays on the first account. Deregister it there, then restart to request the new address.
- `Import: the Supervisor did not create the backup` or `could not make the backup`: the reason follows, for example another backup running or too little disk space. With the option on, the import tries again at the next start; or run `outpost-import`.
- `Import: deleted temporary backup … left by an interrupted import`: an import was stopped part way; its backup has now been deleted.
- `Import: … not installed from this repository`: there is nothing to import from that add-on.
- `Import: … older than the …-day history retention in force`: Claude Code will delete those imported transcripts. Raise **Claude history retention (days)**, or remove the `cleanupPeriodDays` the line names, restart, and run `outpost-import --only claude` again.
- `Claude history: … set by hand`, `… takes precedence` or `… can't be read as JSON`: the option isn't what Claude Code uses; the line says which file to change.
- `Agents: Claude Code is not installed yet` (or Codex): install it from **Settings → Providers** in a T3 Code app. Threads that use it fail with `process exited with code 127` until then.

For problems, use the [repository issue tracker](https://github.com/incognitojam/home-assistant-addons/issues), with logs that don't include codes, tokens or email addresses.
