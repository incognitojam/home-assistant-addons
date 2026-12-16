#!/usr/bin/env python3
"""Read one app's data out of a Supervisor backup on stdin, and merge an
allowlist of it into Outpost's home.

Used by outpost-import. The backup is read as a stream and never stored:
a Supervisor backup is an uncompressed tar holding `./backup.json` and one
`./<app slug>.tar.gz` per app, whose members are `./addon.json` and the
app's /data under `data/`. Only regular files under the allowlisted
directories are written, into a staging directory, then moved into place
without ever replacing an existing file.

The archive is untrusted: absolute names, `..`, links, devices and anything
but regular files and directories are rejected. Nothing read from the
archive (file contents, or names outside the memory directories) is printed;
the summary on stdout is counts, sizes and memory file names.

Exit codes: 0 done (summary JSON on stdout), 2 the app is not in the backup,
3 the backup is encrypted, 4 not enough free space, 1 anything else.
"""

import argparse
import hashlib
import json
import os
import stat
import sys
import tarfile

# Where each source keeps what we import, inside the app's /data, and where
# it goes under Outpost's home (/data/home). claude-terminal runs Claude with
# HOME=/data/home; codex-terminal sets CODEX_HOME=/data/.codex. Outpost runs
# both with HOME=/data/home and default config directories.
ALLOWLISTS = {
    "claude": [
        # Transcripts, subagent transcripts, tool results and auto memory of
        # the /config project.
        ("data/home/.claude/projects/-config", ".claude/projects/-config"),
    ],
    "codex": [
        ("data/.codex/sessions", ".codex/sessions"),
        ("data/.codex/archived_sessions", ".codex/archived_sessions"),
        ("data/.codex/memories", ".codex/memories"),
    ],
}

# Never imported, even inside an allowlisted directory: sign-in state and
# configuration that can hold keys.
DENIED_NAMES = {
    ".credentials.json",
    ".claude.json",
    "auth.json",
    "config.toml",
    "settings.json",
    "settings.local.json",
    ".env",
}
DENIED_SUFFIXES = (".pem", ".key")

# Directories whose file names may be logged.
MEMORY_DIRS = (".claude/projects/-config/memory/", ".codex/memories/")

SECURETAR_MAGIC = b"SecureTar"
GZIP_MAGIC = b"\x1f\x8b"
CHUNK = 1024 * 1024


class Fail(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def split_name(name):
    """Return the path components of an archive name, or None if unsafe."""
    if not name or "\x00" in name or name.startswith("/"):
        return None
    parts = [p for p in name.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        return None
    return parts


def map_member(parts, allowlist):
    """Map archive components to a path relative to the home, or None."""
    for source, target in allowlist:
        source_parts = source.split("/")
        n = len(source_parts)
        if parts[:n] == source_parts:
            rest = parts[n:]
            return "/".join(target.split("/") + rest) if rest else target
    return None


def is_denied(rel):
    base = rel.rsplit("/", 1)[-1]
    return base in DENIED_NAMES or base.lower().endswith(DENIED_SUFFIXES)


def file_hash(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(CHUNK):
            h.update(chunk)
    return h.hexdigest()


def free_bytes(path):
    st = os.statvfs(path)
    return st.f_bavail * st.f_frsize


def is_plain_file(path):
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except FileNotFoundError:
        return False


def safe_parent(home, rel):
    """Create the parent directories of home/rel, refusing symlinks or files
    on the way. Returns the absolute path, or None."""
    parts = rel.split("/")
    current = home
    for part in parts[:-1]:
        current = os.path.join(current, part)
        try:
            mode = os.lstat(current).st_mode
        except FileNotFoundError:
            os.mkdir(current, 0o700)
            continue
        if not stat.S_ISDIR(mode):
            return None
    return os.path.join(current, parts[-1])


def place(home, rel, staged, label, dry_run, incoming_hash):
    """Put one file in place. Returns (outcome, final relative path)."""
    target = safe_parent(home, rel) if not dry_run else os.path.join(home, rel)
    if target is None:
        return "blocked", rel
    candidates = [rel] + [f"{rel}.from-{label}"] + [f"{rel}.from-{label}-{i}" for i in range(2, 100)]
    for candidate in candidates:
        path = os.path.join(home, candidate)
        if not os.path.lexists(path):
            if not dry_run:
                # link() never replaces an existing file.
                try:
                    os.link(staged, path)
                except FileExistsError:
                    continue
                os.unlink(staged)
            return ("new" if candidate == rel else "renamed"), candidate
        if is_plain_file(path) and file_hash(path) == incoming_hash:
            return "identical", candidate
    return "blocked", rel


def read_inner(inner, allowlist, stage, home, dry_run, reserve, summary):
    """Stage the allowlisted files of the app's inner tar. Returns a list of
    (relative path, staged path or None, sha256)."""
    staged = {}
    for member in inner:
        parts = split_name(member.name)
        if parts is None:
            # Unsafe names are rejected wherever they are.
            summary["rejected"] += 1
            continue
        rel = map_member(parts, allowlist)
        if rel is None:
            continue
        if member.isdir():
            continue
        if not member.isreg():
            summary["rejected"] += 1
            continue
        if is_denied(rel):
            summary["withheld"] += 1
            continue
        source = inner.extractfile(member)
        h = hashlib.sha256()
        staged_path = None
        if dry_run:
            while chunk := source.read(CHUNK):
                h.update(chunk)
        else:
            if free_bytes(stage) < member.size + reserve:
                raise Fail(4, "not enough free space in /data")
            staged_path = os.path.join(stage, f"{len(staged):08d}")
            fd = os.open(staged_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            with os.fdopen(fd, "wb") as out:
                while chunk := source.read(CHUNK):
                    h.update(chunk)
                    out.write(chunk)
            os.utime(staged_path, (member.mtime, member.mtime))
        if rel in staged and staged[rel][0]:
            # A repeated name: the later copy wins, as when tar extracts.
            os.unlink(staged[rel][0])
        staged[rel] = (staged_path, h.hexdigest(), member.size)
    return staged


def run(args):
    allowlist = ALLOWLISTS[args.kind]
    home = os.path.realpath(args.home)
    summary = {
        "files": 0, "bytes": 0, "new": 0, "identical": 0, "renamed": 0,
        "blocked": 0, "rejected": 0, "withheld": 0, "memory": [], "renamed_memory": [],
    }
    wanted = {f"{args.app}.tar.gz": "gz", f"{args.app}.tar": ""}
    outer = tarfile.open(fileobj=sys.stdin.buffer, mode="r|")
    staged = None
    complete = False
    for member in outer:
        parts = split_name(member.name)
        # The Supervisor writes backup.json last, so seeing it means the
        # download wasn't cut short.
        if parts == ["backup.json"] and member.isreg():
            complete = True
            continue
        if staged is not None or parts is None or len(parts) != 1 or parts[0] not in wanted or not member.isreg():
            continue
        source = outer.extractfile(member)
        head = source.peek(len(SECURETAR_MAGIC))[: len(SECURETAR_MAGIC)]
        if head.startswith(SECURETAR_MAGIC):
            raise Fail(3, "the backup is encrypted")
        compression = wanted[parts[0]]
        if compression == "gz" and not head.startswith(GZIP_MAGIC):
            raise Fail(1, "the app's archive is not gzip as expected")
        with tarfile.open(fileobj=source, mode=f"r|{compression}") as inner:
            staged = read_inner(inner, allowlist, args.stage, home, args.dry_run, args.reserve, summary)
    # Read to the end, so the download finishes cleanly.
    while sys.stdin.buffer.read(CHUNK):
        pass
    if staged is None:
        raise Fail(2, "the app is not in the backup")
    if not complete:
        raise Fail(1, "the backup is incomplete")

    for rel in sorted(staged):
        staged_path, digest, size = staged[rel]
        outcome, final = place(home, rel, staged_path, args.label, args.dry_run, digest)
        summary[outcome] += 1
        summary["files"] += 1
        if outcome in ("new", "renamed"):
            summary["bytes"] += size
        if final.startswith(MEMORY_DIRS) and outcome in ("new", "renamed"):
            summary["memory"].append(final.rsplit("/", 1)[-1])
            if outcome == "renamed":
                summary["renamed_memory"].append(final.rsplit("/", 1)[-1])
    print(json.dumps(summary))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--kind", required=True, choices=sorted(ALLOWLISTS))
    parser.add_argument("--app", required=True, help="the source app's full slug")
    parser.add_argument("--label", required=True, help="suffix for clashing files")
    parser.add_argument("--home", required=True)
    parser.add_argument("--stage", required=True)
    parser.add_argument("--reserve", type=int, default=256 * 1024 * 1024)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    try:
        run(args)
    except Fail as err:
        print(err.message, file=sys.stderr)
        return err.code
    except (tarfile.TarError, EOFError, OSError, ValueError) as err:
        # The exception's class only: its text could quote archive names.
        print(f"could not read the backup ({type(err).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
