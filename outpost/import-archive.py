#!/usr/bin/env python3
"""Read one app's data out of a Supervisor backup on stdin, and merge an
allowlist of it into Outpost's home.

Used by outpost-import. The backup is read as a stream and never stored:
a Supervisor backup is an uncompressed tar holding one `<app slug>.tar.gz`
per app (securetar writes the name without "./"), possibly
`supervisor.tar.gz`, and `./backup.json`, written last. Each app's tar.gz
holds `./addon.json` and the app's /data under `data/`. Only regular files
under the allowlisted directories are written, into a staging directory,
then moved into place.

Merging never replaces a file, with one exception: a `.jsonl` transcript
here that is a byte-for-byte prefix of the incoming one is the same session,
only shorter, and is replaced by the incoming one ("updated"). A different
file of the same name is kept, and the incoming one is saved next to it as
`<name>.from-<source>`, one such copy per source, replaced when it differs.

The archive is untrusted: absolute names, `..`, links, devices and anything
but regular files and directories are rejected. Nothing read from the
archive is printed except memory file names, sanitised; the summary on
stdout is counts (by kind: transcripts, memory files, other), sizes and
those names.

With --retention-days, it also counts the imported Claude files that Claude
Code's transcript cleanup would delete at that retention: transcripts and
their session folders (subagents, tool results) whose modification time,
kept from the source, is older. Memory files are never deleted by it.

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
import time

# Where each source keeps what we import, inside the app's /data, and where
# it goes under Outpost's home (/data/home). claude-terminal runs Claude with
# HOME=/data/home; codex-terminal sets CODEX_HOME=/data/.codex. Outpost runs
# both with HOME=/data/home and default config directories. This location
# allowlist is what keeps sign-ins out; the denylist below is a second check.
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

# Never imported, even inside an allowlisted directory, compared in lower
# case: these names and anything starting with them (auth.json.bak,
# .env.local), and these suffixes.
DENIED_PREFIXES = (
    ".credentials.json", "credentials.json", ".claude.json", "auth.json",
    "config.toml", "settings.json", "settings.local.json",
    ".env", ".netrc", ".npmrc", ".pypirc", ".git-credentials",
    "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519",
)
DENIED_SUFFIXES = (".pem", ".key", ".p12", ".pfx", ".jks", ".keystore")

# Directories whose file names may be logged.
MEMORY_DIRS = (".claude/projects/-config/memory/", ".codex/memories/")
CLAUDE_PROJECT = ".claude/projects/-config/"

SECURETAR_MAGIC = b"SecureTar"
GZIP_MAGIC = b"\x1f\x8b"
CHUNK = 1024 * 1024
# Modification times outside this range are not applied.
MAX_MTIME = 4102444800  # 2100-01-01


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
    """Map archive components to (path relative to the home, is the
    allowlisted directory itself), or None."""
    for source, target in allowlist:
        source_parts = source.split("/")
        n = len(source_parts)
        if parts[:n] == source_parts:
            rest = parts[n:]
            return "/".join(target.split("/") + rest), not rest
    return None


def is_denied(rel):
    base = rel.rsplit("/", 1)[-1].lower()
    return base.startswith(DENIED_PREFIXES) or base.endswith(DENIED_SUFFIXES)


def printable(text, limit=80):
    """An archive-derived string made safe for a log line."""
    text = "".join(c if c.isprintable() and c != "\\" else "?" for c in text)
    return text if len(text) <= limit else text[: limit - 1] + "…"


def hash_file(path, limit=None):
    h = hashlib.sha256()
    remaining = limit
    with open(path, "rb", buffering=0) as f:
        while True:
            size = CHUNK if remaining is None else min(CHUNK, remaining)
            if size == 0:
                break
            chunk = f.read(size)
            if not chunk:
                break
            h.update(chunk)
            if remaining is not None:
                remaining -= len(chunk)
    return h.hexdigest()


def free_bytes(path):
    st = os.statvfs(path)
    return st.f_bavail * st.f_frsize


def plain_size(path):
    """The size of a regular file (not a link), else None."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None
    return st.st_size if stat.S_ISREG(st.st_mode) else None


def safe_parent(home, rel, create):
    """Check (and with create, make) the parent directories of home/rel,
    refusing links or files on the way. Returns the absolute path, or None."""
    parts = rel.split("/")
    current = home
    for part in parts[:-1]:
        current = os.path.join(current, part)
        try:
            mode = os.lstat(current).st_mode
        except FileNotFoundError:
            if not create:
                # Everything below would be created.
                break
            os.mkdir(current, 0o700)
            continue
        if not stat.S_ISDIR(mode):
            return None
    return os.path.join(home, rel)


def transcript_prefix(path, rel, incoming_size):
    """For a .jsonl transcript here that is shorter than the incoming one,
    its size, to compare against the incoming file's first bytes."""
    if not rel.endswith(".jsonl"):
        return None
    size = plain_size(path)
    if size is None or size >= incoming_size:
        return None
    return size


def kind_of(final):
    """transcripts, memory or other, for the summary's counts."""
    if final.startswith(MEMORY_DIRS):
        return "memory"
    if final.endswith(".jsonl"):
        return "transcripts"
    return "other"


def claude_session_of(final):
    """For a file Claude Code's transcript cleanup covers, the relative path
    of the transcript it is dated by, else None. A session transcript in the
    project folder is dated by itself; anything in a session's folder by
    that session's transcript, as Claude removes the folder with it (checked
    with Claude Code 2.1.350). The memory folder and other files at the top
    are left alone."""
    if not final.startswith(CLAUDE_PROJECT):
        return None
    parts = final[len(CLAUDE_PROJECT):].split("/")
    if parts[0] == "memory":
        return None
    if len(parts) > 1:
        return f"{CLAUDE_PROJECT}{parts[0]}.jsonl"
    return final if parts[0].endswith(".jsonl") else None


def transcript_mtime(home, rel, staged, outcomes):
    """The modification time a transcript has after this import: the
    incoming one's if it is placed, else the one already here, else None."""
    if outcomes.get(rel) in ("new", "updated"):
        return staged[rel]["mtime"]
    try:
        st = os.lstat(os.path.join(home, rel))
    except FileNotFoundError:
        return None
    return st.st_mtime if stat.S_ISREG(st.st_mode) else None


def place(home, rel, item, label, dry_run):
    """Put one file in place. Returns (outcome, final relative path)."""
    target = safe_parent(home, rel, create=not dry_run)
    if target is None:
        return "blocked", rel
    staged = item["staged"]

    size = plain_size(target)
    if not os.path.lexists(target):
        if not dry_run:
            try:
                # link() never replaces an existing file.
                os.link(staged, target)
                os.unlink(staged)
            except FileExistsError:
                return "blocked", rel
        return "new", rel
    if size is not None:
        if size == item["size"] and hash_file(target) == item["hash"]:
            return "identical", rel
        prefix = item.get("prefix")
        if prefix and prefix[0] == size and hash_file(target, size) == prefix[1]:
            # The same session, continued in the old add-on: the one
            # exception to never overwriting.
            if not dry_run:
                os.replace(staged, target)
            return "updated", rel

    copy = f"{rel}.from-{label}"
    copy_path = os.path.join(home, copy)
    copy_size = plain_size(copy_path)
    if os.path.lexists(copy_path) and copy_size is None:
        return "blocked", rel
    if copy_size == item["size"] and hash_file(copy_path) == item["hash"]:
        return "identical", copy
    if not dry_run:
        # The one copy per source is ours, so a changed one is replaced.
        os.replace(staged, copy_path)
    return "renamed", copy


def read_inner(inner, allowlist, stage, home, dry_run, reserve, summary):
    """Stage the allowlisted files of the app's inner tar. Returns
    {relative path: item}."""
    staged = {}
    counter = 0
    for member in inner:
        parts = split_name(member.name)
        if parts is None:
            # Unsafe names are rejected wherever they are.
            summary["rejected"] += 1
            continue
        mapped = map_member(parts, allowlist)
        if mapped is None:
            continue
        rel, is_root = mapped
        if member.isdir():
            continue
        if not member.isreg() or is_root:
            summary["rejected"] += 1
            continue
        if is_denied(rel):
            summary["withheld"] += 1
            if len(summary["withheld_names"]) < 20:
                summary["withheld_names"].append(printable(rel.rsplit("/", 1)[-1]))
            continue

        # Hash the incoming file's first bytes too, when a shorter transcript
        # of the same name is here, to tell whether it was continued.
        prefix_len = transcript_prefix(os.path.join(home, rel), rel, member.size)
        prefix_hash = hashlib.sha256() if prefix_len else None
        seen = 0
        source = inner.extractfile(member)
        h = hashlib.sha256()
        out = None
        staged_path = None
        if not dry_run:
            if free_bytes(stage) < member.size + reserve:
                raise Fail(4, "not enough free space in /data")
            counter += 1
            staged_path = os.path.join(stage, f"{counter:08d}")
            fd = os.open(staged_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            out = os.fdopen(fd, "wb")
        try:
            while chunk := source.read(CHUNK):
                h.update(chunk)
                if prefix_hash is not None and seen < prefix_len:
                    prefix_hash.update(chunk[: prefix_len - seen])
                seen += len(chunk)
                if out:
                    out.write(chunk)
        finally:
            if out:
                out.close()
        mtime = member.mtime
        if not (isinstance(mtime, (int, float)) and 0 <= mtime <= MAX_MTIME):
            mtime = None
        if staged_path and mtime is not None:
            os.utime(staged_path, (mtime, mtime))
        if rel in staged and staged[rel]["staged"]:
            # A repeated name: the later copy wins, as when tar extracts.
            os.unlink(staged[rel]["staged"])
        staged[rel] = {
            "staged": staged_path, "hash": h.hexdigest(), "size": seen, "mtime": mtime,
            "prefix": (prefix_len, prefix_hash.hexdigest()) if prefix_hash else None,
        }
    return staged


def run(args):
    allowlist = ALLOWLISTS[args.kind]
    home = os.path.realpath(args.home)
    summary = {
        "files": 0, "bytes": 0, "new": 0, "identical": 0, "updated": 0, "renamed": 0,
        "blocked": 0, "rejected": 0, "withheld": 0, "withheld_names": [], "memory": [], "renamed_memory": [],
        "kinds": {"transcripts": 0, "memory": 0, "other": 0}, "expiring": 0,
    }
    # Imported files older than this are deleted by Claude Code's cleanup.
    cutoff = time.time() - args.retention_days * 86400 if args.retention_days > 0 else None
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

    summary["withheld_names"].sort()
    outcomes = {}
    placed = []
    for rel in sorted(staged):
        item = staged[rel]
        outcome, final = place(home, rel, item, args.label, args.dry_run)
        outcomes[rel] = outcome
        summary[outcome] += 1
        summary["files"] += 1
        if outcome in ("new", "updated", "renamed"):
            summary["bytes"] += item["size"]
            summary["kinds"][kind_of(final)] += 1
            placed.append((final, item))
            if final.startswith(MEMORY_DIRS):
                # Whole names (a file name is at most 255 bytes): the log
                # wraps the list between names, never inside one.
                name = printable(final.rsplit("/", 1)[-1], limit=300)
                summary["memory"].append(name)
                if outcome == "renamed":
                    summary["renamed_memory"].append(name)
    if cutoff is not None:
        for final, item in placed:
            session = claude_session_of(final)
            if session is None:
                continue
            dated = transcript_mtime(home, session, staged, outcomes)
            # A session folder without a transcript goes by its own files'
            # dates (approximately what Claude does with such leftovers).
            if dated is None:
                dated = item["mtime"]
            if dated is not None and dated < cutoff:
                summary["expiring"] += 1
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
    parser.add_argument("--retention-days", type=int, default=0,
                        help="Claude Code's cleanupPeriodDays in force; 0 when unknown or paused")
    args = parser.parse_args()
    try:
        run(args)
    except Fail as err:
        print(err.message, file=sys.stderr)
        return err.code
    except (tarfile.TarError, EOFError, OSError, ValueError, OverflowError) as err:
        # The exception's class only: its text could quote archive names.
        print(f"could not read the backup ({type(err).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
