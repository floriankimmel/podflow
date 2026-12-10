"""Minimal Auphonic API stub (plus the WordPress episode list) for script tests. Usage: stub_auphonic.py <port> <log-file>"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, LOG = int(sys.argv[1]), sys.argv[2]
state = {"status": 0, "polls": 0, "metadata": {}, "published": False}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code, payload, raw=False):
        body = payload.encode() if raw else json.dumps({"data": payload}).encode()
        self.send_response(code)
        self.end_headers()
        self.wfile.write(body)

    def _record(self, body):
        with open(LOG, "a") as fh:
            fh.write(json.dumps({"method": self.command, "path": self.path,
                                 "auth": self.headers.get("Authorization", ""),
                                 "key": self.headers.get("X-Workspace-Key", ""), "body": body}) + "\n")

    def _details(self):
        files = [{"format": "mp3", "ending": "mp3", "download_url": f"http://127.0.0.1:{PORT}/dl/a.mp3"},
                 {"format": "transcript", "ending": "txt", "download_url": f"http://127.0.0.1:{PORT}/dl/t.txt"}]
        services = [{"type": "youtube", "result_urls": ["https://www.youtube.com/watch?v=abc123"]}] if state["published"] else []
        return {"uuid": "UUID1", "status": state["status"],
                "status_string": {0: "File Upload", 3: "Done", 4: "Audio Processing", 15: "Production Changed"}.get(state["status"], "?"),
                "in_review": state["status"] in (3, 15) and not state["published"],
                "error_message": "", "output_files": files, "outgoing_services": services,
                "metadata": state["metadata"]}

    def _changed(self):
        # Like Auphonic: changing a processed production needs a new run before publishing.
        if state["status"] == 3:
            state["status"] = 15

    def _episodes(self):
        # Page 1 is full (100), page 2 has the rest, later pages are 400 like WordPress.
        page = int(dict(p.split("=") for p in self.path.split("?", 1)[1].split("&")).get("page", "1"))
        if page == 1:
            titles = ["LEP#392 &#8211; Ein Gespr\u00e4ch mit Julia Mayer",
                      "LEP#391 &#8211; Peter &amp; Christian&#8217;s Test"] + [f"LEP#{n} &#8211; Folge {n}" for n in range(390, 292, -1)]
        elif page == 2:
            titles = ["LEP #095 &#8211; Interview &#8211; Julia Lipeles", "LEP#071- Herbst der hundert Rekorde"]
        else:
            return self._send(400, {"code": "rest_post_invalid_page_number"})
        body = json.dumps([{"title": {"rendered": t}} for t in titles]).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._record("")
        if self.path.startswith("/wp-json/wp/v2/episodes?"):
            return self._episodes()
        if self.path.startswith("/dl/t.txt"):
            return self._send(200, "Hallo und willkommen zur Folge.\n", raw=True)
        if self.path == "/api/production/UUID1.json":
            if state["status"] == 4:
                state["polls"] += 1
                if state["polls"] >= 2:
                    state["status"] = 3
            return self._send(200, self._details())
        self._send(404, {})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        is_json = "json" in self.headers.get("Content-Type", "")
        body = json.loads(raw) if is_json and raw else f"<{len(raw)} bytes>"
        self._record(body)
        if self.headers.get("Authorization", "") == "bearer bad":
            return self._send(401, {})
        if self.path == "/api/productions.json":
            return self._send(200, {"uuid": "UUID1"})
        if self.path == "/api/production/UUID1/upload.json":
            if b"slow" in raw:
                time.sleep(3)
            self._changed()
            return self._send(200, {"uuid": "UUID1"})
        if self.path == "/api/production/UUID1/start.json":
            state["status"], state["polls"] = 4, 0
            return self._send(200, self._details())
        if self.path == "/api/production/UUID1.json":
            state["metadata"] = body.get("metadata", {})
            self._changed()
            return self._send(200, self._details())
        if self.path == "/api/production/UUID1/publish.json":
            if state["status"] != 3:
                return self._send(400, {"error": "Publishing is only allowed when the production status is 'Done'"})
            state["published"] = True
            return self._send(200, {})  # like Auphonic: no status in the reply
        self._send(404, {})


HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
