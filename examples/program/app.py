"""A small web server that counts its visits in a file and finishes cleanly when it is told to stop."""

import os
import signal
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

COUNTER = Path("data/visits.txt")
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        with LOCK:
            visits = int(COUNTER.read_text()) + 1 if COUNTER.exists() else 1
            COUNTER.write_text(str(visits))
        body = f"{os.environ.get('GREETING', 'Hello')}\nVisits: {visits}\n".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    server = ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("PORT", "18080"))), Handler)

    def stop(*_):
        # shutdown() waits for serve_forever(), so it cannot run in the thread that serves
        threading.Thread(target=server.shutdown).start()

    # systemd sends SIGTERM. On Windows the toolkit sends Ctrl+C, which arrives as SIGINT.
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print(f"Listening on port {server.server_port}", flush=True)
    # The short interval lets Python on Windows notice the signal.
    server.serve_forever(poll_interval=0.5)
    print("Stopped cleanly", flush=True)


if __name__ == "__main__":
    sys.exit(main())
