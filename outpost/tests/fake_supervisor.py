#!/usr/bin/env python3
"""A small stand-in for the Supervisor API, for outpost/tests/import.sh.

Serves the endpoints outpost-import uses, in the v1 shapes of
home-assistant/supervisor (supervisor/api/apps.py, backups.py, jobs.py,
root.py): every answer is {"result": "ok", "data": ...} or {"result":
"error", "message": ...}, except the download, which is the raw tar. As in
the Supervisor:
- POST /backups/new/partial with background true answers {job_id} once the
  backup is started, and the job's `reference` is the backup's slug; the
  backup is listed only once the job is done;
- partial backups are refused with "... system is not running - startup"
  until the Supervisor's state is "running";
- a backup or job that doesn't exist answers "Backup does not exist" /
  "Job does not exist" with status 404.

Its directory (argv[1]) holds scenario.json, read on every request:
  self           Outpost's slug
  installed      installed add-on slugs
  archives       {add-on slug: archive file in the directory}
  token          the bearer token to require
  fail_create    an error message for backup creation, or absent
  protected      report backups as protected (encrypted)
  starting_until epoch seconds until which the state is "startup"
  states         {slug: add-on state} in the add-on list (default "started")
  refuse_posts   refuse this many backup requests as "not running" first
  job_seconds    how long a backup job runs before it is done (default 0)
  fail_job       finish jobs with this error and no backup, or absent
It writes requests.jsonl (method, path, body, auth ok), backups.json (the
backups that exist; may be seeded) and jobs.json.
"""

import json
import os
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock

DIR = sys.argv[1]
LOCK = Lock()


def path(name):
    return os.path.join(DIR, name)


def load(name, default):
    try:
        with open(path(name)) as f:
            return json.load(f)
    except (FileNotFoundError, ValueError):
        return default


def save(name, value):
    tmp = path(name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(value, f)
    os.chmod(tmp, 0o666)
    os.replace(tmp, path(name))


def advance_jobs(scenario):
    """Finish jobs whose time has come, listing their backups."""
    jobs = load("jobs.json", {})
    backups = load("backups.json", [])
    changed = False
    for job in jobs.values():
        if not job["done"] and time.time() >= job["finish_at"]:
            job["done"] = True
            changed = True
            if scenario.get("fail_job"):
                job["errors"] = [{"type": "BackupError", "message": scenario["fail_job"], "stage": None}]
            else:
                backups.append(job["backup"])
    if changed:
        save("jobs.json", jobs)
        save("backups.json", backups)
    return jobs, backups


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
        with LOCK:
            self.route(method)

    def route(self, method):
        scenario = load("scenario.json", {})
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = "<invalid json>"
        authorized = self.headers.get("Authorization") == f"Bearer {scenario.get('token')}"
        with open(path("requests.jsonl"), "a") as f:
            f.write(json.dumps({"method": method, "path": self.path, "body": body, "auth": authorized}) + "\n")
        if not authorized:
            return self.error("Unauthorized", 401)

        jobs, backups = advance_jobs(scenario)
        running = time.time() >= scenario.get("starting_until", 0)
        parts = self.path.split("?")[0].strip("/").split("/")

        if method == "GET" and parts == ["info"]:
            return self.ok({"state": "running" if running else "startup", "supervisor": "2026.12.0"})
        if method == "GET" and parts == ["addons", "self", "info"]:
            return self.ok({"slug": scenario["self"], "name": "Outpost for T3 Code"})
        if method == "GET" and parts == ["addons"]:
            return self.ok({"addons": [{"slug": s, "name": s, "state": scenario.get("states", {}).get(s, "started")}
                                        for s in scenario["installed"]]})
        if method == "GET" and parts == ["backups"]:
            return self.ok({"backups": [{k: b[k] for k in ("slug", "name", "date", "type", "protected")} for b in backups]})
        if method == "GET" and len(parts) == 2 and parts[0] == "jobs":
            job = jobs.get(parts[1])
            if job is None:
                return self.error("Job does not exist", 404)
            return self.ok({"name": "backup_manager_partial_backup", "reference": job["backup"]["slug"],
                            "uuid": parts[1], "progress": 100 if job["done"] else 0, "stage": None,
                            "done": job["done"], "errors": job.get("errors", []), "child_jobs": []})
        if method == "POST" and parts == ["backups", "new", "partial"]:
            refused = load("refused.json", 0)
            if refused < scenario.get("refuse_posts", 0) or not running:
                save("refused.json", refused + 1)
                return self.error("'BackupManager.do_backup_partial' blocked from execution, system is not running - startup")
            if scenario.get("fail_create"):
                return self.error(scenario["fail_create"])
            apps = [a for a in (body or {}).get("addons", []) if a in scenario["installed"]]
            slug = uuid.uuid4().hex[:8]
            job_id = uuid.uuid4().hex
            jobs[job_id] = {
                "done": False, "finish_at": time.time() + scenario.get("job_seconds", 0),
                "backup": {"slug": slug, "name": body.get("name", ""), "date": "2026-01-01T00:00:00+00:00",
                           "type": "partial", "protected": bool(scenario.get("protected")), "addons": apps},
            }
            save("jobs.json", jobs)
            if not body.get("background"):
                return self.error("this fake only makes backups in the background")
            return self.ok({"job_id": job_id})

        backup = next((b for b in backups if len(parts) >= 2 and parts[0] == "backups" and b["slug"] == parts[1]), None)
        if parts[:1] == ["backups"] and len(parts) >= 2 and backup is None:
            return self.error("Backup does not exist", 404)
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
            save("backups.json", [b for b in backups if b["slug"] != backup["slug"]])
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
