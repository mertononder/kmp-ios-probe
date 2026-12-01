#!/usr/bin/env python3
"""Local tile server for the routing probe (127.0.0.1 only).

  tile-server.py PORT NAME=FOLDER [NAME=FOLDER ...]

GET /<kind>/<name>/<tile path>, where kind says how the tile is sent:
  plain     raw bytes                          gz        gzip bytes, no Content-Encoding
  gzce      gzip bytes + Content-Encoding      gztype    gzip bytes + Content-Type: application/gzip
  gzcc      gz + cacheable headers             html      200 with a web page
  trunc     half of the gzip bytes             missing   404
  error     500                                redirect  302 to gz
  slow      answers after 15 seconds
/ctl/up, /ctl/down (every tile answers 503), /ctl/reset (counters), /ctl/log, /ctl/sets
"""
import gzip
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
SETS = dict(arg.split("=", 1) for arg in sys.argv[2:])
LOCK = threading.Lock()
STATE = {"down": False, "requests": 0, "bytes": 0, "status": {}, "paths": [], "headers": {}}


def tile(name, path):
    """Raw bytes of a tile, from `.gph` or `.gph.gz`, or None."""
    root = SETS.get(name)
    base = os.path.normpath(os.path.join(root, path.removesuffix(".gz"))) if root else ""
    if not root or not base.startswith(os.path.normpath(root)):
        return None
    if os.path.isfile(base):
        with open(base, "rb") as source:
            return source.read()
    if os.path.isfile(base + ".gz"):
        with open(base + ".gz", "rb") as source:
            return gzip.decompress(source.read())
    return None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def send(self, status, body=b"", headers=None):
        try:
            self.send_response(status)
            for key, value in (headers or {}).items():
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
        except OSError:
            self.close_connection = True

    def count(self, status, size):
        with LOCK:
            STATE["requests"] += 1
            STATE["bytes"] += size
            STATE["status"][str(status)] = STATE["status"].get(str(status), 0) + 1
            STATE["paths"].append(f"{self.command} {self.path} {status}")
            STATE["headers"] = {k: v for k, v in self.headers.items() if k.lower() != "host"}

    def control(self, action):
        with LOCK:
            if action in ("up", "down"):
                STATE["down"] = action == "down"
            elif action == "reset":
                STATE.update(requests=0, bytes=0, status={}, paths=[], headers={})
            body = {"sets": sorted(SETS)} if action == "sets" else {k: v for k, v in STATE.items() if k != "down"}
            body = json.dumps({**body, "paths": body.get("paths", [])[:12]}).encode()
        self.send(200, body, {"Content-Type": "application/json", "Cache-Control": "no-store"})

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        parts = self.path.lstrip("/").split("/", 2)
        if parts[0] == "ctl":
            return self.control(parts[1])
        kind, name, path = parts if len(parts) == 3 else ("", "", "")
        if STATE["down"]:
            self.count(503, 0)
            return self.send(503)
        raw = None if kind == "missing" else tile(name, path)
        if raw is None:
            self.count(404, 0)
            return self.send(404)
        packed = gzip.compress(raw, 6, mtime=0)
        headers = {"Content-Type": "application/octet-stream", "Cache-Control": "no-store"}
        body = packed
        if kind == "plain":
            body = raw
        elif kind == "gzce":
            headers["Content-Encoding"] = "gzip"
        elif kind == "gztype":
            headers["Content-Type"] = "application/gzip"
        elif kind == "gzcc":
            headers["Cache-Control"] = "public, max-age=86400"
            headers["Last-Modified"] = "Sun, 01 Nov 2026 00:00:00 GMT"
            headers["ETag"] = f'"{len(raw)}"'
        elif kind == "html":
            headers["Content-Type"] = "text/html"
            body = b"<html><body>Please sign in to this network.</body></html>"
        elif kind == "trunc":
            body = packed[: len(packed) // 2]
        elif kind == "error":
            self.count(500, 0)
            return self.send(500)
        elif kind == "redirect":
            self.count(302, 0)
            return self.send(302, b"", {"Location": f"/gz/{name}/{path}"})
        elif kind == "slow":
            self.count(200, 0)
            time.sleep(15)
            return self.send(200, body, headers)
        elif kind != "gz":
            self.count(400, 0)
            return self.send(400)
        self.count(200, len(body))
        self.send(200, body, headers)


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
