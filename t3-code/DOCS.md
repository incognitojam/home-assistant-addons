# T3 Code (trial)

This add-on runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine. You connect to it from the T3 Code app on another device (desktop, web or phone) and run Claude Code or Codex agents against your Home Assistant configuration in `/config`.

It is a trial. It is built on your machine from source, has no published image and is not offered to other users.

## What it does

- Runs T3 Code with `/config` as its project. The project is created on first start, and again if you remove it.
- Names the environment and the `/config` project after your Home Assistant instance (the log's `Naming: using …` line says which name it used and where it came from) (**Settings → System → General → Name**), and gives the project a house icon. If Home Assistant hasn't started yet, the add-on waits up to 5 minutes for it without delaying T3 Code. If the instance has the default name `Home`, or its name can't be read, the add-on uses the host's name (unless that is the default `homeassistant`), else `Home Assistant`. When you rename the instance, the add-on renames both on its next start, unless you have renamed them in T3 Code yourself. Names and an icon you choose in T3 Code are never overwritten, and the icon is set only once.
- New threads start in T3 Code's **Auto** mode, not its usual default of **Full access**. See [Access mode](#access-mode).
- Keeps everything under the add-on's private `/data`: T3 Code's database, pairings and T3 Connect key (`/data/t3`), the home directory (`/data/home`), and the Claude Code and Codex installations and sign-ins T3 Code sets up there. Restarts and add-on updates keep them.
- Includes the Home Assistant `ha` CLI with the `manager` role, so agents can check the configuration (`ha core check`) and restart Home Assistant, as in the Claude Code and Codex add-ons.
- Has no sidebar panel. Port `3773/tcp` is published, but nothing answers on it unless **LAN access** is on.

## Connecting

### T3 Connect (recommended)

T3 Connect reaches the add-on through T3's relay. The add-on opens an outbound connection, so nothing on your network or Home Assistant machine is published. It needs a free T3 account. Free accounts can have up to 3 host machines.

1. In the add-on's **Configuration**, set **T3 Connect account email** to the verified email address of your T3 account, and save. If it isn't an email address, the log shows an error and T3 Connect stays off. Check it carefully: whoever owns that address can approve the request and control the add-on.
2. Start (or restart) the add-on and open **Log**. It shows a line like `T3 Connect: … approve only if it shows code ABCD-1234`.
3. On a device signed in to that T3 account, open the account menu, then **T3 Connect**, check that the code matches, and approve. You have 7 days. The approval screen names the machine after the add-on's container hostname (something like `1a2b3c4d-t3-code`, also shown in the log), not your instance name. T3 Code takes that name from the operating system, and an add-on can't change its hostname.
4. The running add-on then links itself and appears under your instance's name in your T3 Code apps. The log shows `T3 Connect: linked` from the next start on.

The add-on never receives your T3 account's sign-in. Any device signed in to the account can connect. To require approval for new devices, turn on **Require approval for new devices** in **Settings → Sharing & access** for this environment.

The email is only needed to make the request. Once the log shows `T3 Connect: linked`, you can leave the field empty: the link stays, and the log says so. Clearing the email while a request is still waiting for approval withdraws that request. To remove a linked machine, use your account menu → **T3 Connect → Deregister**.

If a value you saved in the Configuration tab (this email or the Claude token) is empty at the next start without you clearing it, the log warns about it, so check the log after a rebuild.

### LAN (off by default)

Turning on **LAN access** lets devices on your network connect directly to port 3773 of your Home Assistant machine. That one option is the switch: the add-on publishes the port by default, and with LAN access off, T3 Code listens only inside the add-on, so connections to the port are refused.

This exposes the whole T3 Code server over plain HTTP: whoever can reach the port and has a valid pairing code can run agents with write access to your configuration and the Supervisor API. Traffic, including the pairing code and session credentials, is unencrypted, so anyone who can watch your network can read it.

What works over this route:

- **Adding the add-on to your T3 Code apps.** T3 Code documents pairing its desktop and mobile apps over plain HTTP on a LAN. This add-on's trial has not tested that from a real app. The hosted web app (`app.t3.codes`) needs HTTPS, so use the desktop or mobile app, or open the pairing link (below) in a browser on your network.
- **Linked environments** (agents on another T3 Code machine working here, set up with `t3 environment link` or **Settings → Environments → Linked environments**; the check is in the server, so it applies to both) are stricter. Over plain HTTP, T3 Code 0.1.16 accepts only loopback addresses (`localhost`, `127.x`, `::1`) and Tailscale names (`*.ts.net`, or Tailscale's `fd7a:115c:a1e0::/48` IPv6 addresses). It refuses LAN IP addresses (`192.168.x`, `10.x`), bare hostnames, `.local` names and Tailscale's `100.x` IPv4 addresses with "is plain http, which would send the link's credentials unencrypted". For a linked environment, use T3 Connect, an HTTPS address, or the machine's `*.ts.net` name if your network has Tailscale (untested with Home Assistant's Tailscale add-on).

## Pairing codes

When T3 Connect or LAN access is set up, each start logs one pairing code:

```
Pairing code (single use, expires 2026-01-01T12:10:00.000Z): XXXXXXXXXXXX
```

It works once and expires 10 minutes after the add-on starts. Restart the add-on to get a new one. Treat it like a password: anyone who can read the add-on's log (Home Assistant administrators) can use an unexpired code. The add-on writes it nowhere else.

With LAN access on, the add-on also logs a ready-made link with the same code, built from your Home Assistant machine's IPv4 address and the host port published for `3773/tcp` (3773 unless you change it under **Network**):

```
Pairing link for devices on your network (same code, plain HTTP): http://192.0.2.10:3773/pair#token=XXXXXXXXXXXX
```

If the port isn't published (for example because you cleared it under **Network**), the log says so: no device can reach T3 Code until you set it again. Use **Show disabled ports**, or **Reset to defaults** in the Network card. If the add-on can't read the address or the port from the Supervisor, the log says which, and gives the code with whatever part it knows, for example `http://<Home Assistant IP>:3773`.

If port 3773 is already used by something else on your Home Assistant machine, the add-on can't start; choose another host port under **Network**.

T3 Code also logs its own pairing URL on start. That URL points at `127.0.0.1` inside the add-on and can't be used from another device, so the add-on replaces it in the log with a pointer to its own code.

With neither set up, no device can reach the server, so the add-on creates no code and logs a warning naming the two options instead.

Devices that reach the add-on through T3 Connect need no pairing code. You need one for LAN pairing, or to link the add-on as another environment's linked environment.

## Providers

The image includes no agents. Set them up from a connected T3 Code app, in **Settings → Providers** with this add-on's environment selected:

- **Claude Code**: **Set up** installs Claude Code with Anthropic's installer into `/data/home/.local`, then starts Claude's sign-in. Open the claude.ai link on your device, sign in, and paste the code it shows back into T3 Code. Claude Code updates itself in place. Or use a [long-lived token](#long-lived-claude-token) instead of signing in.
- **Codex**: **Sign in to Codex** installs the Codex CLI, then shows a device code. Open the link, enter the code and sign in with ChatGPT. The first time, turn on device code sign-in in your ChatGPT security settings. You can pick **API key** instead.
- **Antigravity** and T3 Code's local device support need Node.js, which the image includes (Debian's Node.js 20).

To sign a provider out, use **Sign out** on its card in **Settings → Providers**. For Claude Code this runs `claude auth logout` in the add-on, which deletes the saved sign-in from `/data/home/.claude`.

## Long-lived Claude token

A normal Claude sign-in also lets Claude use your [claude.ai connectors](https://code.claude.com/docs/en/mcp#use-mcp-servers-from-claude-ai), such as Gmail or Google Drive, and anyone who can use this T3 Code environment can use them through Claude. A token from [`claude setup-token`](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token) uses your subscription without that access: it can't fetch claude.ai connectors, start Remote Control sessions, or use other features that need a claude.ai login, such as `/schedule`. MCP servers you configure in the add-on still work. It needs a Pro, Max, Ultra, Team, or Enterprise plan and lasts one year.

1. Run `claude setup-token` on any computer with Claude Code. Approve access in the browser and copy the token it prints. The token isn't saved anywhere, so copy it now.
2. Paste it into **Long-lived Claude token** (`claude_code_oauth_token`) in the add-on's **Configuration** tab. Or store it in `/config/secrets.yaml` and enter `!secret claude_code_oauth_token` (the name of your secret) instead. Spaces copied with the token, for example where it wrapped in the terminal, are removed. Save and restart the add-on. The log shows `Claude authentication: long-lived token from claude_code_oauth_token`.
3. If Claude was signed in before, use **Sign out** on the Claude Code card in **Settings → Providers**. Claude uses the token instead, but the saved sign-in keeps its full access until it is removed, and the add-on log warns at each start while it exists. Don't sign in again while the token is set.

The add-on passes the token to Claude Code through the environment T3 Code runs in; it is never logged or put on a command line. T3 Code shows Claude as signed in. When the token expires, create a new one and replace it. To return to a normal sign-in, clear the option, save, restart, and sign in from **Settings → Providers**.

Where the token is stored:

- **Configuration tab**: the field is masked, but Supervisor stores the value with the add-on's options, and Home Assistant administrators and add-ons with manager or admin Supervisor access can read it.
- **`!secret`**: Supervisor 2026.09.3 or later stores only the reference; older versions may also store the value itself. The token stays in `/config/secrets.yaml`, which agents in this add-on can read like the rest of `/config`.
- **Either way**: Supervisor writes the value to `/data/options.json` when the add-on starts, and it is in the environment of T3 Code and of every agent and terminal it starts, so commands such as `env` print it. Add-on backups include `/data/options.json`, and Home Assistant backups include `secrets.yaml`, so protect backups with encryption.

## Access mode

Agents in this add-on work on your **live** Home Assistant configuration: what they change in `/config` takes effect as soon as Home Assistant reloads or restarts, and they can use the `ha` CLI with the Supervisor's `manager` role.

T3 Code normally starts new threads in **Full access**, where agents act without asking. On its first start, this add-on changes that default to **Auto** if you haven't set one. Auto uses each provider's own automatic-approval mode (for Claude Code, its native auto mode), so what runs without asking differs by provider. You can still pick another mode per thread, or change the default in T3 Code's settings, and the add-on never changes it again.

Notes for this add-on, which runs agents as root:

- **Claude Code** works in every mode. For **Full access** the add-on sets `IS_SANDBOX=1`: without it Claude Code refuses that mode as root ("cannot be used with root/sudo privileges").
- **Codex**'s Auto mode runs commands in Codex's own sandbox, which needs Linux namespaces. In this trial's Docker tests the container's default syscall filter blocked them, so sandboxed commands could not run. On Home Assistant this is untested. If Codex commands fail in Auto, use **Full access** for that thread, or a mode where Codex asks before running commands.

## Limits

- T3 Code logs `Agent scopes are off: XDG_RUNTIME_DIR is not set`. There is no systemd user manager in the container, so T3 Code can't put each agent in its own systemd scope for resource tracking and cleanup.
- T3 Code's headless browser (agent browser tabs and HTML renders) is not set up and refuses to run as root unless sandboxing is turned off.
- The T3 Code version is fixed by the add-on. Don't use T3 Code's own update command in the add-on.
- Idle memory is about 300 MB, before any agent runs. Each running agent adds its own memory.
