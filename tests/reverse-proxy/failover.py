"""Asks a load balancer without a pause while its servers stop and come back. Usage: failover.py <host> <host name> <certificate>

Prints "ready" when both servers have answered, and ends when somebody creates /test/stop. Every request has to succeed.
"""
import http.client
import json
import os
import socket
import ssl
import sys
import time

host, name, certificate = sys.argv[1:]


def context():
    result = ssl.create_default_context(cafile=certificate)
    result.minimum_version = ssl.TLSVersion.TLSv1_2
    return result


tls = context()


def ask():
    connection = http.client.HTTPSConnection(name, timeout=30)
    connection.sock = tls.wrap_socket(socket.create_connection((host, 443), timeout=10), server_hostname=name)
    connection.request("GET", "/")
    response = connection.getresponse()
    body = response.read()
    connection.close()
    return response.status, json.loads(body)["server"] if response.status == 200 else body[:80]


servers, bad, total = set(), [], 0
end = time.time() + 60
while len(servers) < 2:
    if time.time() > end:
        sys.exit(f"FAIL  only these servers answered: {servers}")
    try:
        status, server = ask()
        if status == 200:
            servers.add(server)
    except (OSError, http.client.HTTPException):
        pass
    time.sleep(0.1)
print("ready", flush=True)

while not os.path.exists("/test/stop"):
    total += 1
    try:
        status, seen = ask()
        if status != 200:
            bad.append(f"{status} {seen}")
    except (OSError, http.client.HTTPException) as error:
        bad.append(repr(error))
    time.sleep(0.02)
print(f"{'FAIL' if bad else 'ok  '}  users notice nothing while one server after the other stops ({total} requests, {len(bad)} failed) {bad[:3]}")
sys.exit(1 if bad else 0)
