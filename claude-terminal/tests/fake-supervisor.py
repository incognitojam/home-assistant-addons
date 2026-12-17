"""A stand-in for the Supervisor's add-on options endpoint, for tests.

Usage: python3 fake-supervisor.py PORT OPTIONS_JSON

Answers GET /addons/self/options/config with OPTIONS_JSON the way the
Supervisor does, so bashio::config (with SUPERVISOR_API pointing here) reads
the add-on's options through its production code path.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/addons/self/options/config":
            status, body = 200, {"result": "ok", "data": json.loads(sys.argv[2])}
        else:
            status, body = 404, {"result": "error", "message": "not found"}
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
