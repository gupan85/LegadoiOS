#!/usr/bin/env python3
"""本地 WebDAV mock 服务（仅用于 Phase 6 验证 PUT/GET/PROPFIND/MKCOL/DELETE，无第三方依赖）。

用法：python3 webdav_mock_server.py [port] [storage_dir]
默认监听 127.0.0.1:18080，存储目录为系统临时目录下的 legado-webdav-mock。
"""
import base64
import os
import sys
import tempfile
import threading
from email.utils import formatdate, parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit
from xml.sax.saxutils import escape

ROOT = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else os.path.join(tempfile.gettempdir(), "legado-webdav-mock"))
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18080
AUTH = None  # 形如 ("user", "pass") 时启用 Basic 认证
LOCK = threading.Lock()


def fs_path(url_path: str) -> str:
    rel = unquote(url_path).lstrip("/")
    target = os.path.abspath(os.path.join(ROOT, rel))
    if not target.startswith(ROOT):
        raise ValueError("path escapes root")
    return target


def href_for(url_path: str, is_dir: bool) -> str:
    path = "/" + unquote(url_path).lstrip("/")
    if is_dir and not path.endswith("/"):
        path += "/"
    return path


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # 静默
        pass

    def _auth_ok(self) -> bool:
        if not AUTH:
            return True
        expected = "Basic " + base64.b64encode(f"{AUTH[0]}:{AUTH[1]}".encode()).decode()
        if self.headers.get("Authorization") == expected:
            return True
        self._send(401, b"Unauthorized", {"WWW-Authenticate": 'Basic realm="legado"'})
        return False

    def _send(self, status: int, body: bytes = b"", headers=None):
        self.send_response(status)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length > 0 else b""

    def _resolve(self):
        try:
            return fs_path(urlsplit(self.path).path)
        except ValueError:
            self._send(400, b"Bad path")
            return None

    def do_MKCOL(self):
        if not self._auth_ok():
            return
        target = self._resolve()
        if target is None:
            return
        with LOCK:
            if os.path.isdir(target):
                self._send(405, b"Already exists")
                return
            if not os.path.isdir(os.path.dirname(target)):
                self._send(409, b"Parent missing")
                return
            os.makedirs(target, exist_ok=True)
        self._send(201)

    def do_PUT(self):
        if not self._auth_ok():
            return
        target = self._resolve()
        if target is None:
            return
        body = self._read_body()
        with LOCK:
            if not os.path.isdir(os.path.dirname(target)):
                self._send(409, b"Parent missing")
                return
            with open(target, "wb") as handle:
                handle.write(body)
        self._send(201)

    def do_GET(self):
        if not self._auth_ok():
            return
        target = self._resolve()
        if target is None:
            return
        with LOCK:
            if not os.path.isfile(target):
                self._send(404, b"Not found")
                return
            with open(target, "rb") as handle:
                data = handle.read()
        self._send(200, data, {"Content-Type": "application/octet-stream"})

    def do_DELETE(self):
        if not self._auth_ok():
            return
        target = self._resolve()
        if target is None:
            return
        with LOCK:
            if os.path.isfile(target):
                os.remove(target)
                self._send(204)
            elif os.path.isdir(target):
                try:
                    os.rmdir(target)
                    self._send(204)
                except OSError:
                    self._send(409, b"Not empty")
            else:
                self._send(404, b"Not found")

    def do_PROPFIND(self):
        if not self._auth_ok():
            return
        self._read_body()
        target = self._resolve()
        if target is None:
            return
        depth = self.headers.get("Depth", "1")
        url_path = urlsplit(self.path).path

        def entry(path: str, is_dir: bool, size: int = 0, mtime: float = 0.0) -> str:
            props = "<D:resourcetype><D:collection/></D:resourcetype>" if is_dir else (
                f"<D:resourcetype/><D:getcontentlength>{size}</D:getcontentlength>"
                f"<D:getlastmodified>{formatdate(mtime, usegmt=True)}</D:getlastmodified>"
            )
            return (
                f"<D:response><D:href>{escape(href_for(path, is_dir))}</D:href>"
                f"<D:propstat><D:prop>{props}</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            )

        with LOCK:
            if not os.path.exists(target):
                self._send(404, b"Not found")
                return
            parts = [entry(url_path, os.path.isdir(target), os.path.getsize(target) if os.path.isfile(target) else 0, os.path.getmtime(target))]
            if depth != "0" and os.path.isdir(target):
                for name in sorted(os.listdir(target)):
                    child = os.path.join(target, name)
                    child_url = url_path.rstrip("/") + "/" + name
                    is_dir = os.path.isdir(child)
                    parts.append(entry(child_url, is_dir, 0 if is_dir else os.path.getsize(child), os.path.getmtime(child)))
        xml = ('<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">' + "".join(parts) + "</D:multistatus>").encode()
        self._send(207, xml, {"Content-Type": "application/xml; charset=utf-8"})


if __name__ == "__main__":
    os.makedirs(ROOT, exist_ok=True)
    if len(sys.argv) > 3 and ":" in sys.argv[3]:
        user, _, password = sys.argv[3].partition(":")
        AUTH = (user, password)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"WebDAV mock listening on http://127.0.0.1:{PORT} root={ROOT}", flush=True)
    server.serve_forever()
