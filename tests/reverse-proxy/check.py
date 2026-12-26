"""Checks one proxy from the outside. Usage: check.py <host of the proxy> <host name> <certificate>"""
import base64
import gzip
import http.client
import json
import socket
import ssl
import sys
import time
import warnings

proxy, name, certificate = sys.argv[1:]
warnings.simplefilter("ignore", DeprecationWarning)  # TLS 1.1 is asked for on purpose
failed = 0


def check(description, ok, seen=""):
    global failed
    failed += not ok
    print(f"{'ok  ' if ok else 'FAIL'}  {description}" + ("" if ok else f": {seen}"))


def context(version=None):
    result = ssl.create_default_context(cafile=certificate)
    result.minimum_version = ssl.TLSVersion.TLSv1_2
    if version:
        result.set_ciphers("DEFAULT:@SECLEVEL=0")
        result.minimum_version = result.maximum_version = version
    return result


def connect(tls=None):
    raw = socket.create_connection((proxy, 443), timeout=10)
    return (tls or context()).wrap_socket(raw, server_hostname=name)


def request(method, path, body=None, headers=None):
    connection = http.client.HTTPSConnection(name, timeout=30)
    connection.sock = connect()
    connection.request(method, path, body, headers or {})
    response = connection.getresponse()
    return response.status, response.read()


def refused_upload(headers, send_body):
    """The status line of the answer to a large upload. The server may answer, and hang up, before all of it is sent."""
    with connect() as sock:
        sock.sendall(f"POST /upload HTTP/1.1\r\nHost: {name}\r\n{headers}\r\n\r\n".encode())
        try:
            send_body(sock)
        except OSError:
            pass
        try:
            return sock.recv(4096).decode("latin-1").split("\r\n")[0]
        except OSError as error:
            return repr(error)


def send_chunks(sock):
    chunk = b"%x\r\n%s\r\n" % (1_000_000, b"x" * 1_000_000)
    for _ in range(60):
        sock.sendall(chunk)
    sock.sendall(b"0\r\n\r\n")


for _ in range(60):
    try:
        connect().close()
        break
    except OSError:
        time.sleep(0.5)

plain = http.client.HTTPConnection(proxy, timeout=10)
plain.request("GET", "/some/page?a=1&b=2", headers={"Host": name})
answer = plain.getresponse()
location = answer.getheader("Location")
check("HTTP goes to HTTPS and keeps the address", (answer.status, location) == (301, f"https://{name}/some/page?a=1&b=2"),
      (answer.status, location))

status, body = request("GET", "/page?x=%20y")
seen = json.loads(body)
headers = {key.lower(): value for key, value in seen["headers"].items()}
own_address = socket.gethostbyname(socket.gethostname())
check("HTTPS reaches the application", status == 200 and seen["path"] == "/page?x=%20y", (status, seen))
check("the application sees the host", (headers.get("host"), headers.get("x-forwarded-host")) == (name, name), headers)
check("the application sees HTTPS", headers.get("x-forwarded-proto") == "https", headers)
check("the application sees the client address", headers.get("x-forwarded-for") == own_address, headers)
check("an ordinary request is no upgrade", "upgrade" not in headers.get("connection", "").lower(), headers)

_, body = request("GET", "/", headers={"X-Forwarded-For": "6.6.6.6", "X-Real-IP": "6.6.6.6", "X-Forwarded-Host": "evil.example",
                                       "X-Forwarded-Proto": "gopher"})
forged = json.loads(body)["headers"]
check("a client cannot forge the headers", not any(value in str(forged) for value in ("6.6.6.6", "evil.example", "gopher")), forged)

# The application builds links from this name, also those in mails for a new password. Another name must not reach it.
with connect() as sock:
    sock.sendall(b"GET / HTTP/1.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n")
    answer = b""
    while chunk := sock.recv(4096):
        answer += chunk
check("a client cannot choose the host name", b"evil.example" not in answer, answer[:600])


def get(path):
    connection = http.client.HTTPSConnection(name, timeout=30)
    connection.sock = connect()
    connection.request("GET", path, headers={"Accept-Encoding": "gzip"})
    return connection.getresponse()


def frame_options(path):
    return get(path).headers.get_all("X-Frame-Options")


for path in ("/", "/missing"):
    seen = frame_options(path)
    check(f"another site cannot show {path} in a frame", seen == ["SAMEORIGIN"], seen)
seen = frame_options("/no-frames")
check("the application can decide about frames itself", seen == ["DENY"], seen)

answer = get("/compressed")
seen, body = (answer.status, answer.getheader("Content-Encoding"), answer.getheader("X-Frame-Options")), answer.read()
check("a compressed answer arrives as it was sent",
      seen == (200, "gzip", "SAMEORIGIN") and b"/compressed" in gzip.decompress(body), (seen, body[:80]))

answer = get("/stream")
first, start = answer.readline(), time.monotonic()
rest, waited = answer.read(), time.monotonic() - start
check("events arrive one by one", first == b"data: first\n" and rest.endswith(b"data: second\n\n") and waited > 1, (first, rest, waited))

for version, wanted in ((ssl.TLSVersion.TLSv1_2, True), (ssl.TLSVersion.TLSv1_3, True), (ssl.TLSVersion.TLSv1_1, False)):
    try:
        connect(context(version)).close()
        accepted, reason = True, "accepted"
    except ssl.SSLError as error:
        accepted, reason = False, str(error)
    except ConnectionResetError: # IIS refuses without an alert
        accepted, reason = False, "no alert, the server closed the connection"
    # "alert" is the refusal of the server. Another reason would mean that this client cannot speak the version.
    good = accepted if wanted else (not accepted and "alert" in reason.lower())
    check(f"{version.name} is {'accepted' if wanted else 'refused'}", good, reason)

key = base64.b64encode(b"0123456789abcdef").decode()
with connect() as sock:
    sock.sendall((f"GET /socket HTTP/1.1\r\nHost: {name}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                  f"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: {key}\r\n\r\n").encode())
    reply = b""
    while b"\r\n\r\n" not in reply:
        part = sock.recv(4096)
        if not part:
            break
        reply += part
    check("a WebSocket is accepted (101)", reply.startswith(b"HTTP/1.1 101") and b"sec-websocket-accept" in reply.lower(), reply)
    # A text message as RFC 6455 wants it from a client: masked, here with 1234. IIS reads the messages that it passes on.
    sock.sendall(b"\x81\x841234" + bytes(a ^ b for a, b in zip(b"ping", b"1234")))
    while b"echo:ping" not in reply:
        part = sock.recv(4096)
        if not part:
            break
        reply += part
    check("bytes pass through it both ways", b"echo:ping" in reply, reply)

status, body = request("POST", "/upload", b"x" * 5_000_000)
check("5 MB are accepted", status == 200 and json.loads(body)["received"] == 5_000_000, status)
line = refused_upload("Content-Length: 60000000", lambda sock: None)
check("60 MB are refused (413)", " 413 " in line, line)
line = refused_upload("Transfer-Encoding: chunked", send_chunks)
check("60 MB without a stated size are refused (413 or 411)", " 413 " in line or " 411 " in line, line)

sys.exit(failed > 0)
