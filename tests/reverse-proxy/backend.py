"""The application behind the proxy: answers with what it received, and accepts WebSockets."""
import base64
import gzip
import hashlib
import json
import os
import signal
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# Held while an answer is written. An application that is asked to stop finishes its answers first: no balancer can repair half of one.
answering = threading.Lock()


def stop(*_):
    answering.acquire()
    os._exit(0)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        if self.headers.get("Upgrade", "").lower() == "websocket":
            self.accept_websocket()
        elif self.path == "/stream":
            self.stream()
        else:
            self.answer()

    def do_POST(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            received = 0
            while size := int(self.rfile.readline(), 16):
                received += len(self.rfile.read(size))
                self.rfile.readline()
            self.rfile.readline()
        else:
            received = len(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        self.answer(received)

    def answer(self, received=0):
        body = json.dumps({"server": socket.gethostname(), "path": self.path, "received": received, "headers": dict(self.headers)}).encode()
        with answering:
            self.send_response(404 if self.path == "/missing" else 200)
            self.send_header("Content-Type", "application/json")
            if self.path == "/compressed":
                body = gzip.compress(body)
                self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(body)))
            if self.path == "/no-frames":
                self.send_header("X-Frame-Options", "DENY")
            self.end_headers()
            self.wfile.write(body)

    def stream(self):
        """Server-sent events: one at once, and one three seconds later."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("X-Accel-Buffering", "no")  # for nginx, see docs/reverse-proxy.md
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for data, pause in ((b"data: first\n\n", 3), (b"data: second\n\n", 0)):
            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
            self.wfile.flush()
            time.sleep(pause)
        self.wfile.write(b"0\r\n\r\n")

    def accept_websocket(self):
        # The fixed text is part of the protocol, RFC 6455.
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        # One short text message: two bytes of header, four of mask, four of text. The answer has no mask. Then the end.
        message = self.rfile.read(10)
        text = b"echo:" + bytes(a ^ b for a, b in zip(message[6:], message[2:6]))
        self.wfile.write(b"\x81" + bytes([len(text)]) + text + b"\x88\x00")
        self.close_connection = True

    def log_message(self, *args):
        pass


signal.signal(signal.SIGTERM, stop)
ThreadingHTTPServer((os.environ.get("BIND", ""), 8080), Handler).serve_forever()
