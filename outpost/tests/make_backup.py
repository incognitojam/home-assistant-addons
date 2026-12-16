#!/usr/bin/env python3
"""Build Supervisor-style partial backups of the terminal add-ons for
outpost/tests/import.sh.

The layout follows home-assistant/supervisor and securetar, for a backup made
without a password:
- the backup is an uncompressed tar (securetar's SecureTarArchive) holding
  `./<app slug>.tar.gz` (Backup._app_save, create_tar with gzip) and, written
  last, `./backup.json` (Backup.finalize);
- the app's inner tar.gz (App.backup) holds `.` and `./addon.json`, from a
  temporary directory added with arcname ".", then the app's /data added with
  securetar's atomic_contents_add under arcname "data": `data`,
  `data/home`, `data/home/.claude`, ... (no leading "./").

  make_backup.py <out.tar> <app slug> <variant>

Variants: claude, codex (realistic /data of each add-on, with sign-ins,
binaries and other projects next to what is imported), malicious (claude
plus unsafe entries), encrypted (the inner tar is a SecureTar stream),
corrupt (codex, cut off half way through the app's archive).
"""

import io
import json
import sys
import tarfile
import time

SECRET = "CI-SECRET-MUST-NOT-BE-IMPORTED"
TRANSCRIPT = "CI-TRANSCRIPT-TEXT-MUST-NOT-BE-LOGGED"
NOW = int(time.time()) - 86400


def claude_files():
    session = "0b2f9c1e-1111-4222-8333-944455556666"
    return {
        # Imported: the /config project.
        f"data/home/.claude/projects/-config/{session}.jsonl":
            json.dumps({"type": "user", "message": TRANSCRIPT, "cwd": "/config"}) + "\n",
        f"data/home/.claude/projects/-config/{session}/subagents/agent-a1.jsonl":
            json.dumps({"type": "assistant", "message": TRANSCRIPT}) + "\n",
        f"data/home/.claude/projects/-config/{session}/tool-results/toolu_01.txt": "tool output\n",
        "data/home/.claude/projects/-config/memory/MEMORY.md": "- [Lights](lights.md) — living room scenes\n",
        "data/home/.claude/projects/-config/memory/lights.md": "Scenes are in scenes.yaml.\n",
        # Withheld, though inside the allowlisted folder.
        "data/home/.claude/projects/-config/settings.local.json": json.dumps({"env": {"KEY": SECRET}}),
        # Not imported: sign-ins, configuration, other projects, binaries.
        "data/home/.claude/.credentials.json": json.dumps({"claudeAiOauth": {"accessToken": SECRET}}),
        "data/home/.claude.json": json.dumps({"oauthAccount": SECRET}),
        "data/home/.claude/settings.json": json.dumps({"env": {"TOKEN": SECRET}}),
        "data/home/.claude/history.jsonl": json.dumps({"display": SECRET}) + "\n",
        "data/home/.claude/projects/-tmp/other.jsonl": SECRET + "\n",
        "data/.local/share/claude/versions/2.1.0": "ELF " + SECRET,
        "data/options.json": json.dumps({"claude_code_oauth_token": SECRET}),
    }


def codex_files():
    rollout = "rollout-2026-11-01T10-00-00-01a1a68b-d103-79f0-99d2-6b90f815e889.jsonl"
    return {
        f"data/.codex/sessions/2026/11/01/{rollout}":
            json.dumps({"type": "session_meta", "payload": {"cwd": "/config", "text": TRANSCRIPT}}) + "\n",
        "data/.codex/archived_sessions/rollout-2026-10-01T09-00-00-01a0aaaa-0000-7000-8000-000000000000.jsonl":
            json.dumps({"type": "response_item", "text": TRANSCRIPT}) + "\n",
        "data/.codex/memories/MEMORY.md": "Automations live in automations.yaml.\n",
        "data/.codex/memories/memory_summary.md": "Summary.\n",
        "data/.codex/memories/rollout_summaries/2026-11-01.md": "Summary of a session.\n",
        "data/.codex/auth.json": json.dumps({"OPENAI_API_KEY": SECRET}),
        "data/.codex/config.toml": f'model = "x"\n# {SECRET}\n',
        "data/.codex/history.jsonl": json.dumps({"text": SECRET}) + "\n",
        "data/.codex/state_5.sqlite": "SQLite format 3\x00" + SECRET,
        "data/.codex/AGENTS.md": "Codex terminal guidance.\n",
        "data/npm/lib/node_modules/@openai/codex/bin/codex.js": SECRET,
        "data/home/.bashrc": "export X=1\n",
    }


def add_dir(tar, name):
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE
    info.mode = 0o755
    info.mtime = NOW
    tar.addfile(info)


def add_file(tar, name, content, mode=0o644):
    data = content.encode() if isinstance(content, str) else content
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.mtime = NOW
    tar.addfile(info, io.BytesIO(data))


def add_special(tar, name, kind, target=""):
    info = tarfile.TarInfo(name)
    info.type = kind
    info.linkname = target
    info.mtime = NOW
    tar.addfile(info)


def inner_archive(files, extra=None):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
        add_dir(tar, ".")
        add_file(tar, "./addon.json", json.dumps({"user": {}, "system": {}, "version": "1.0.0", "state": "started"}))
        added = {"data"}
        add_dir(tar, "data")
        for name in sorted(files):
            parts = name.split("/")
            for i in range(2, len(parts)):
                directory = "/".join(parts[:i])
                if directory not in added:
                    added.add(directory)
                    add_dir(tar, directory)
            add_file(tar, name, files[name])
        if extra:
            extra(tar)
    return buffer.getvalue()


def malicious(tar):
    base = "data/home/.claude/projects/-config"
    add_special(tar, f"{base}/evil-link.jsonl", tarfile.SYMTYPE, "/data/options.json")
    add_special(tar, f"{base}/memory/hard.md", tarfile.LNKTYPE, "data/home/.claude/.credentials.json")
    add_special(tar, f"{base}/fifo", tarfile.FIFOTYPE)
    add_special(tar, f"{base}/memory/escape", tarfile.SYMTYPE, "/tmp")
    add_file(tar, f"{base}/memory/escape/through-link.md", "written through a link?\n")
    add_file(tar, f"{base}/../../../../../../tmp/traversal-pwned", SECRET)
    add_file(tar, "/tmp/absolute-pwned", SECRET)
    add_file(tar, f"{base}/memory/../../../../../../../tmp/traversal2-pwned", SECRET)


def main():
    out, slug, variant = sys.argv[1:4]
    if variant in ("claude", "malicious"):
        inner = inner_archive(claude_files(), malicious if variant == "malicious" else None)
    elif variant in ("codex", "corrupt"):
        inner = inner_archive(codex_files())
    elif variant == "encrypted":
        inner = b"SecureTar\x02\x00\x00\x00\x00\x00\x00" + bytes(range(256)) * 8
    else:
        raise SystemExit(f"unknown variant {variant}")

    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        add_file(tar, f"./{slug}.tar.gz", inner)
        add_file(tar, "./backup.json", json.dumps({
            "slug": "00000000", "name": "outpost-import-tmp", "type": "partial", "compressed": True,
            "protected": variant == "encrypted", "addons": [{"slug": slug, "name": slug, "version": "1.0.0", "size": 0}],
        }))
    data = buffer.getvalue()
    if variant == "corrupt":
        # Cut inside the app's archive, after its first header block.
        data = data[: 512 + len(inner) // 2]
    with open(out, "wb") as f:
        f.write(data)


if __name__ == "__main__":
    main()
