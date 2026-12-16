#!/usr/bin/env python3
"""Build a partial backup with the real securetar library, the way the
Supervisor does, for outpost/tests/import.sh.

  make_backup_securetar.py <out.tar> <app slug> <claude|codex>

Needs securetar (the version Supervisor pins in requirements.txt). It
follows supervisor/backups/backup.py and supervisor/apps/app.py:
- the outer archive is SecureTarArchive(path, "w", password=None) (create(),
  opened before anything is added);
- the app's tar is outer.create_tar(f"./{slug}.tar.gz", gzip=True), written
  with backup.add(<temp dir with addon.json>, arcname=".") and
  atomic_contents_add(backup, <app data>, file_filter=..., arcname="data")
  (App.backup);
- then supervisor.tar.gz (store_supervisor_config), and last ./backup.json,
  added with outer_archive.tar.addfile (finalize).
The app's /data is laid out on disk from the same file lists as
make_backup.py, so the expectations in import.sh hold for both.
"""

import io
import json
import os
import sys
import tarfile
import tempfile
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from make_backup import claude_files, codex_files  # noqa: E402
from securetar import SecureTarArchive, atomic_contents_add  # noqa: E402


def write_tree(root, files):
    for name, content in files.items():
        path = Path(root, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        # Old enough for import.sh's modification-time check.
        os.utime(path, (time.time() - 86400.5, time.time() - 86400.5))


def main():
    out, slug, variant = sys.argv[1:4]
    files = {"claude": claude_files, "codex": codex_files}[variant]()
    with tempfile.TemporaryDirectory() as work:
        # The app's /data: the file lists start with "data/".
        write_tree(work, files)
        data = Path(work, "data")
        meta = Path(work, "meta")
        meta.mkdir()
        Path(meta, "addon.json").write_text(json.dumps({"user": {}, "system": {}, "version": "1.0.0", "state": "started"}))

        outer = SecureTarArchive(Path(out), "w", password=None)
        outer.open()
        try:
            with outer.create_tar(f"./{slug}.tar.gz", gzip=True) as backup:
                backup.add(str(meta), arcname=".")
                atomic_contents_add(backup, data, file_filter=lambda _path: False, arcname="data")
            with outer.create_tar("./supervisor.tar.gz", gzip=True) as backup:
                raw = json.dumps({"registries": {}}).encode()
                info = tarfile.TarInfo("docker.json")
                info.size = len(raw)
                backup.addfile(info, io.BytesIO(raw))
            raw = json.dumps({"slug": "0" * 8, "name": "outpost-import-tmp", "type": "partial",
                              "compressed": True, "protected": False}).encode()
            info = tarfile.TarInfo(name="./backup.json")
            info.size = len(raw)
            info.mtime = int(time.time())
            outer.tar.addfile(info, fileobj=io.BytesIO(raw))
        finally:
            outer.close()


if __name__ == "__main__":
    main()
