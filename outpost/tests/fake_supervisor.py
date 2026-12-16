#!/usr/bin/env python3
"""A small stand-in for the Supervisor API, for outpost/tests/import.sh.

Serves the endpoints outpost-import uses, in the v1 shapes of
home-assistant/supervisor (supervisor/api/apps.py, supervisor/api/backups.py):
every answer is {"result": "ok", "data": ...} or {"result": "error",
"message": ...} with status 400, except the download, which is the raw tar.

Its directory (argv[1]) holds scenario.json, read on every request:
  self        Outpost's slug
  installed   installed add-on slugs
  archives    {add-on slug: archive file in the directory}
  fail_create Supervisor's error message for backup creation, or absent
  protected   report backups as protected (encrypted)
  token       the bearer token to require
It writes requests.jsonl (method, path, body) and backups.json (the backups
that currently exist). backups.json may be seeded with existing backups.
"""

import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = sys.argv[1]


def path(name):
    return os.path.join(DIR, name)


def load(name, default):
    try:
        with open(path(name)) as f:
            return json.load(f)
    except FileNotFoundError:
        return default


def save_backups(backups):
    tmp = path("backups.json.tmp")
    with open(tmp, "w") as f:
        json.dump(backups, f)
    os.replace(tmp, path("backups.json"))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def ok(self, data):
        self.answer(200, {"result": "ok", "data": data})

    def error(self, message, status=400):
        self.answer(status, {"result": "error", "message": message})

    def handle_any(self, method):
        scenario = load("scenario.json", {})
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = "<invalid json>"
        with open(path("requests.jsonl"), "a") as f:
            f.write(json.dumps({"method": method, "path": self.path, "body": body,
                                "auth": self.headers.get("Authorization") == f"Bearer {scenario.get('token')}"}) + "\n")
        if self.headers.get("Authorization") != f"Bearer {scenario.get('token')}":
            return self.error("Unauthorized", 401)

        backups = load("backups.json", [])
        parts = self.path.split("?")[0].strip("/").split("/")

        if method == "GET" and parts == ["addons", "self", "info"]:
            return self.ok({"slug": scenario["self"], "name": "Outpost for T3 Code"})
        if method == "GET" and parts == ["addons"]:
            return self.ok({"addons": [{"slug": s, "name": s, "state": "started"} for s in scenario["installed"]]})
        if method == "GET" and parts == ["backups"]:
            return self.ok({"backups": [{k: b[k] for k in ("slug", "name", "date", "type", "protected")} for b in backups]})
        if method == "POST" and parts == ["backups", "new", "partial"]:
            if scenario.get("fail_create"):
                return self.error(scenario["fail_create"])
            apps = [a for a in (body or {}).get("addons", []) if a in scenario["installed"]]
            slug = f"{int(time.time() * 1000) % 100000000:08x}"
            backups.append({
                "slug": slug, "name": body.get("name", ""), "date": "2026-01-01T00:00:00+00:00",
                "type": "partial", "protected": bool(scenario.get("protected")), "addons": apps,
            })
            save_backups(backups)
            return self.ok({"job_id": "0" * 32, "slug": slug})

        backup = next((b for b in backups if len(parts) >= 2 and parts[0] == "backups" and b["slug"] == parts[1]), None)
        if parts[:1] == ["backups"] and len(parts) >= 2 and backup is None:
            return self.error(f"Backup {parts[1]} does not exist", 404)
        if method == "GET" and len(parts) == 3 and parts[2] == "info":
            archive = None
            if backup["addons"]:
                archive = path(scenario["archives"][backup["addons"][0]])
            return self.ok({
                "slug": backup["slug"], "name": backup["name"], "type": "partial",
                "protected": backup["protected"], "compressed": True,
                "size_bytes": os.path.getsize(archive) if archive else 10240,
                "addons": [{"slug": a, "name": a, "version": "1.0.0", "size": 0} for a in backup["addons"]],
                "folders": [], "homeassistant": None,
            })
        if method == "GET" and len(parts) == 3 and parts[2] == "download":
            data = b""
            if backup["addons"]:
                with open(path(scenario["archives"][backup["addons"][0]]), "rb") as f:
                    data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "application/tar")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return None
        if method == "DELETE" and len(parts) == 2:
            save_backups([b for b in backups if b["slug"] != backup["slug"]])
            return self.ok({})
        return self.error(f"No route for {method} {self.path}", 404)

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_DELETE(self):
        self.handle_any("DELETE")


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 80), Handler).serve_forever()
