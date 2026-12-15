# T3 Code (trial)

This add-on runs a [T3 Code](https://github.com/pingdotgg/t3code) server on your Home Assistant machine. You connect to it from the T3 Code app on another device (desktop, web or phone) and run Claude Code or Codex agents against your Home Assistant configuration in `/config`.

It is a trial. It is built on your machine from source, has no published image and is not offered to other users.

## What it does

- Runs T3 Code with `/config` as its project. The project is created on first start, and again if you remove it.
- Names things after your Home Assistant instance (**Settings → System → General → Name**). The environment is called `<name> (Home Assistant)` and the `/config` project `<name> (Home Assistant config)`. If Home Assistant hasn't started yet, the add-on waits up to 5 minutes for it without delaying T3 Code. If the name still can't be read, it uses the host's name (unless that is the default `homeassistant`), else plain `Home Assistant` and `Home Assistant config`. When you rename the instance, the add-on renames both on its next start, unless you have renamed them in T3 Code yourself; your own names are never overwritten.
- Keeps everything under the add-on's private `/data`: T3 Code's database, pairings and T3 Connect key (`/data/t3`), the home directory (`/data/home`), and the Claude Code and Codex installations and sign-ins T3 Code sets up there. Restarts and add-on updates keep them.
- Includes the Home Assistant `ha` CLI with the `manager` role, so agents can check the configuration (`ha core check`) and restart Home Assistant, as in the Claude Code and Codex add-ons.
- Publishes no port and has no sidebar panel.

## Connecting

### T3 Connect (recommended)

T3 Connect reaches the add-on through T3's relay. The add-on opens an outbound connection, so nothing on your network or Home Assistant machine is published. It needs a free T3 account. Free accounts can have up to 3 host machines.

1. In the add-on's **Configuration**, set **T3 Connect account email** to the verified email address of your T3 account, and save. If it isn't an email address, the log shows an error and T3 Connect stays off. Check it carefully: whoever owns that address can approve the request and control the add-on.
2. Start (or restart) the add-on and open **Log**. It shows a line like `T3 Connect: … approve only if it shows code ABCD-1234`.
3. On a device signed in to that T3 account, open the account menu, then **T3 Connect**, check that the code matches, and approve. You have 7 days. The approval screen names the machine after the add-on's container hostname (something like `1a2b3c4d-t3-code`, also shown in the log), not your instance name. T3 Code takes that name from the operating system, and an add-on can't change its hostname.
4. The running add-on then links itself and appears as `<name> (Home Assistant)` in your T3 Code apps. The log shows `T3 Connect: linked` from the next start on.

The add-on never receives your T3 account's sign-in. Any device signed in to the account can connect. To require approval for new devices, turn on **Require approval for new devices** in **Settings → Sharing & access** for this environment.

Clearing the email withdraws a request that hasn't been approved yet. It does not remove a linked machine: use your account menu → **T3 Connect → Deregister**.

### LAN (off by default)

Turning on **LAN access** and giving `3773/tcp` a host port under **Network** lets devices on your network connect directly.

This exposes the whole T3 Code server over plain HTTP: whoever can reach the port and has a valid pairing code can run agents with write access to your configuration and the Supervisor API. Traffic, including the pairing code and session credentials, is unencrypted, so anyone who can watch your network can read it. Both switches are needed: with LAN access off, T3 Code listens only inside the add-on, even if a port is mapped.

What works over this route:

- **Adding the add-on to your T3 Code apps.** T3 Code documents pairing its desktop and mobile apps over plain HTTP on a LAN. This add-on's trial has not tested that from a real app. The hosted web app (`app.t3.codes`) needs HTTPS, so use the desktop or mobile app, or open the pairing link (below) in a browser on your network.
- **Linked environments** (agents on another T3 Code machine working here, set up with `t3 environment link` or **Settings → Environments → Linked environments**; the check is in the server, so it applies to both) are stricter. Over plain HTTP, T3 Code 0.1.16 accepts only loopback addresses (`localhost`, `127.x`, `::1`) and Tailscale names (`*.ts.net`, or Tailscale's `fd7a:115c:a1e0::/48` IPv6 addresses). It refuses LAN IP addresses (`192.168.x`, `10.x`), bare hostnames, `.local` names and Tailscale's `100.x` IPv4 addresses with "is plain http, which would send the link's credentials unencrypted". For a linked environment, use T3 Connect, an HTTPS address, or the machine's `*.ts.net` name if your network has Tailscale (untested with Home Assistant's Tailscale add-on).

## Pairing codes

When T3 Connect or LAN access is set up, each start logs one pairing code:

```
Pairing code (single use, expires 2026-01-01T12:10:00.000Z): XXXXXXXXXXXX
```

It works once and expires 10 minutes after the add-on starts. Restart the add-on to get a new one. Treat it like a password: anyone who can read the add-on's log (Home Assistant administrators) can use an unexpired code. The add-on writes it nowhere else.

With LAN access on, the add-on also logs a ready-made link with the same code, built from your Home Assistant machine's IPv4 address and the host port you mapped to `3773/tcp`:

```
Pairing link for devices on your network (same code, plain HTTP): http://192.0.2.10:3773/pair#token=XXXXXXXXXXXX
```

If the add-on can't read the address or the port from the Supervisor (for example because no host port is mapped), it logs only the code. Combine it with `http://<Home Assistant IP>:<mapped port>` yourself.

T3 Code also logs its own pairing URL on start. That URL points at `127.0.0.1` inside the add-on and can't be used from another device, so the add-on replaces it in the log with a pointer to its own code.

With neither set up, no device can reach the server, so the add-on creates no code and logs a warning naming the two options instead.

Devices that reach the add-on through T3 Connect need no pairing code. You need one for LAN pairing, or to link the add-on as another environment's linked environment.

## Providers

The image includes no agents. Set them up from a connected T3 Code app, in **Settings → Providers** with this add-on's environment selected:

- **Claude Code**: **Set up** installs Claude Code with Anthropic's installer into `/data/home/.local`, then starts Claude's sign-in. Open the claude.ai link on your device, sign in, and paste the code it shows back into T3 Code. Claude Code updates itself in place.
- **Codex**: **Sign in to Codex** installs the Codex CLI, then shows a device code. Open the link, enter the code and sign in with ChatGPT. The first time, turn on device code sign-in in your ChatGPT security settings. You can pick **API key** instead.

To use a long-lived Claude token from `claude setup-token` instead of signing in, add `CLAUDE_CODE_OAUTH_TOKEN` (marked sensitive) to the Claude instance's **Environment variables**.

The add-on runs as root, like the other add-ons. It sets `IS_SANDBOX=1` so Claude Code accepts T3 Code's **Full access** mode as root. The add-on container is the boundary in that mode.

## Limits

- T3 Code logs `Agent scopes are off: XDG_RUNTIME_DIR is not set`. There is no systemd user manager in the container, so T3 Code can't put each agent in its own systemd scope for resource tracking and cleanup.
- T3 Code's headless browser (agent browser tabs and HTML renders) is not set up and refuses to run as root unless sandboxing is turned off.
- The T3 Code version is fixed by the add-on. Don't use T3 Code's own update command in the add-on.
- Idle memory is about 300 MB, before any agent runs. Each running agent adds its own memory.
