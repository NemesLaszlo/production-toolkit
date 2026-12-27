# The smallest application for docker/python/Dockerfile. GET /write writes to /data.
import pathlib


async def app(scope, receive, send):
    if scope["type"] != "http":
        return
    status, body = 200, b"ok"
    if scope["path"] == "/write":
        file = pathlib.Path("/data/file")
        file.write_text("written")
        body = file.read_bytes()
    elif scope["path"] != "/health":
        status, body = 404, b""
    await send({"type": "http.response.start", "status": status, "headers": []})
    await send({"type": "http.response.body", "body": body})
