# The Supervisor watchdog's health check, on port 3774 of every interface:
# 200 while T3 Code answers on loopback, 503 once it stops answering. Only the
# status leaves; T3 Code itself stays on loopback. Before the server has
# answered once (while it starts), it reports healthy.
import http.server
import urllib.request

URL = "http://127.0.0.1:3773/.well-known/t3/environment"
seen = False


class Health(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        global seen
        try:
            urllib.request.urlopen(URL, timeout=8).close()
            seen = ok = True
        except Exception:
            ok = False
        self.send_response(200 if ok or not seen else 503)
        self.end_headers()

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("0.0.0.0", 3774), Health).serve_forever()
