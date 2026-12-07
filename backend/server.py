"""Serve the public SideCue example catalog behind a TLS reverse proxy."""

import hashlib
import json
import os
import re
import sys
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import BoundedSemaphore


def load_catalog():
    body = Path(__file__).with_name("examples.json").read_bytes()
    if len(body) > 1_048_576:
        raise ValueError("Catalog exceeds the client download limit")
    catalog = json.loads(body)
    ids = set()
    if catalog.get("version") != 1 or not catalog.get("examples"):
        raise ValueError("Expected a nonempty version 1 example catalog")
    for example in catalog["examples"]:
        identifier = example["id"]
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", identifier) or identifier in ids or not example["title"].strip():
            raise ValueError("Each example needs a unique ID and a title")
        ids.add(identifier)
        if not example["exchanges"]:
            raise ValueError("An example needs at least one exchange")
        for exchange in example["exchanges"]:
            if not exchange["question"].strip() or not exchange["suggestion"].strip():
                raise ValueError("An exchange needs a question and a suggestion")
            if "spokenReply" in exchange and not isinstance(exchange["spokenReply"], str):
                raise ValueError("A supplied spokenReply must be text")
    return body, '"' + hashlib.sha256(body).hexdigest() + '"'


class CatalogServer(ThreadingHTTPServer):
    def __init__(self, *args):
        self.slots = BoundedSemaphore(32)
        super().__init__(*args)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        # The default traceback includes the client's IP and port.
        error_type = sys.exc_info()[0]
        print("Request failed ({})".format(error_type.__name__), file=sys.stderr)


class Handler(BaseHTTPRequestHandler):
    server_version = "SideCue"
    sys_version = ""
    timeout = 10

    def log_message(self, *args):
        # Requests never contain data needed for diagnostics. Keep no access log.
        pass

    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/health":
            self.reply(HTTPStatus.OK, b'{"status":"ok"}\n')
        elif path == "/v1/examples.json":
            etag = self.server.catalog_etag
            validators = self.headers.get("If-None-Match", "").split(",")
            matched = any(value.strip() in ("*", etag, "W/" + etag) for value in validators)
            if matched:
                self.reply(HTTPStatus.NOT_MODIFIED, etag=etag)
            else:
                self.reply(HTTPStatus.OK, self.server.catalog_body, etag=etag)
        else:
            self.send_error(HTTPStatus.NOT_FOUND)

    do_HEAD = do_GET

    def send_error(self, code, message=None, explain=None):
        # BaseHTTPRequestHandler dispatches unimplemented methods here as 501.
        if code == HTTPStatus.NOT_IMPLEMENTED:
            code = HTTPStatus.METHOD_NOT_ALLOWED
        body = json.dumps({"error": HTTPStatus(code).phrase}).encode("ascii")
        self.reply(code, body)

    def reply(self, status, body=b"", etag=None):
        self.send_response(status)
        self.send_header("Cache-Control", "public, max-age=300" if etag else "no-store")
        if etag:
            self.send_header("ETag", etag)
        if status == HTTPStatus.METHOD_NOT_ALLOWED:
            self.send_header("Allow", "GET, HEAD")
        if status != HTTPStatus.NOT_MODIFIED:
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)


if __name__ == "__main__":
    body, etag = load_catalog()
    port = int(os.environ.get("SIDECUE_PORT", "8796"))
    with CatalogServer(("127.0.0.1", port), Handler) as server:
        server.catalog_body = body
        server.catalog_etag = etag
        server.serve_forever()
