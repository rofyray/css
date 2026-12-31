"""A small web server for the control page. Every API call needs the private key from the link."""

import hmac
import json
import logging
import socket
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8787
LONGEST_BODY = 16_384
SPEAKER_SETTINGS = {"enabled": bool, "volume": (int, float), "trimMs": (int, float), "channel": int}

log = logging.getLogger(__name__)


def speaker_changes(body):
    """The settings in a request, or None if one of them makes no sense."""
    changes = {name: body[name] for name in SPEAKER_SETTINGS if name in body}
    for name, value in changes.items():
        if not isinstance(value, SPEAKER_SETTINGS[name]) or (isinstance(value, bool) and name != "enabled"):
            return None
    return None if changes.get("channel", 0) not in (0, 1, 2) else changes


def hang_up_on(connection):
    try:
        connection.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass  # it had already gone


class Server(ThreadingHTTPServer):
    daemon_threads = True
    # Anyone on the Wi-Fi can connect, so nobody gets to use up the Pi's threads and files.
    MOST_CONNECTIONS = 32
    LONGEST_CONNECTION = 15  # seconds

    def __init__(self, engine, key, page, icon, port=PORT):
        self.engine, self.key, self.page, self.icon = engine, key, page.encode(), icon
        self.places = threading.BoundedSemaphore(self.MOST_CONNECTIONS)
        super().__init__(("", port), Handler)

    def process_request(self, request, client_address):
        if self.places.acquire(blocking=False):
            super().process_request(request, client_address)
        else:
            self.shutdown_request(request)

    def process_request_thread(self, request, client_address):
        deadline = threading.Timer(self.LONGEST_CONNECTION, hang_up_on, [request])
        deadline.daemon = True
        deadline.start()
        try:
            super().process_request_thread(request, client_address)
        finally:
            deadline.cancel()
            self.places.release()

    def handle_error(self, request, client_address):
        # A phone that wanders off is no trouble. Anything else is.
        level = logging.DEBUG if isinstance(sys.exception(), OSError) else logging.ERROR
        log.log(level, "A request failed", exc_info=True)


class Handler(BaseHTTPRequestHandler):
    timeout = 15

    def log_message(self, format, *args):
        log.debug(format, *args)

    def do_GET(self):
        if self.path == "/":
            self.reply(200, "text/html; charset=utf-8", self.server.page)
        elif self.path == "/icon.png":  # browsers ask for this without the key
            self.reply(200, "image/png", self.server.icon)
        elif self.path != "/api/state":
            self.json(404, {"error": "Not found"})
        elif self.allowed():
            self.json(200, self.server.engine.state())

    def do_POST(self):
        action = {"/api/mode": self.mode, "/api/speaker": self.speaker, "/api/airplay": self.airplay}.get(self.path)
        if not action:
            self.json(404, {"error": "Not found"})
            return
        if not self.allowed():
            return
        try:
            length = int(self.headers.get("Content-Length", 0))
            body = json.loads(self.rfile.read(length)) if 0 <= length <= LONGEST_BODY else None
        except ValueError:
            body = None
        if not isinstance(body, dict):
            self.json(400, {"error": "That request made no sense"})
        elif trouble := action(body):
            self.json(*trouble)
        else:
            self.json(200, self.server.engine.state())

    def mode(self, body):
        self.server.engine.choose(body.get("mode"))

    def speaker(self, body):
        changes = speaker_changes(body)
        if changes is None:
            return 400, {"error": "That request made no sense"}
        if not self.server.engine.update(str(body.get("uid")), **changes):
            return 404, {"error": "Speaker not found"}

    def airplay(self, body):
        engine = self.server.engine
        match body.get("action"):
            case "search":
                engine.search()
            case "pair":
                engine.pair(str(body.get("host")))
            case "code":
                engine.enter_code(str(body.get("pin")))
            case "cancel":
                engine.cancel_pairing()
            case "forget":
                engine.forget(str(body.get("uid")))

    def allowed(self):
        if hmac.compare_digest(self.headers.get("X-Key", "").encode(), self.server.key.encode()):
            return True
        self.json(403, {"error": "Open the link that css link shows on the Pi"})
        return False

    def json(self, status, value):
        self.reply(status, "application/json", json.dumps(value).encode())

    def reply(self, status, kind, body):
        self.send_response(status)
        for name, value in (("Content-Type", kind), ("Content-Length", str(len(body))), ("Cache-Control", "no-store"),
                            ("X-Frame-Options", "DENY"), ("Referrer-Policy", "no-referrer")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)
