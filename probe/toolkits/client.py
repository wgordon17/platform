"""Minimal MCP client over a command's stdin and stdout. Usage: client.py MODE COMMAND..."""

import json
import subprocess
import sys
import time
from typing import Any

mode, cmd = sys.argv[1], sys.argv[2:]
t0 = time.monotonic()
p = subprocess.Popen(
    cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1
)
assert p.stdin and p.stdout
stdin, stdout = p.stdin, p.stdout
n = 0


def send(message: dict[str, Any]) -> None:
    stdin.write(json.dumps(message) + "\n")
    stdin.flush()


def rpc(method: str, params: dict[str, Any]) -> dict[str, Any]:
    global n
    n += 1
    send({"jsonrpc": "2.0", "id": n, "method": method, "params": params})
    line = stdout.readline()
    if not line:
        sys.exit(f"connection closed, exit {p.wait()}")
    return json.loads(line)


def read(path: str) -> dict[str, Any]:
    return rpc("tools/call", {"name": "read_file", "arguments": {"path": path}})


info = {"name": "probe", "version": "0"}
r = rpc(
    "initialize",
    {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": info},
)
assert "result" in r, r
send({"jsonrpc": "2.0", "method": "notifications/initialized"})
tools = [t["name"] for t in rpc("tools/list", {})["result"]["tools"]]
print(f"ready after {time.monotonic() - t0:.2f}s, tools {tools}", flush=True)
if mode == "calls":
    times = []
    for _ in range(100):
        s = time.monotonic()
        r = read("small.txt")
        assert "hello" in json.dumps(r), r
        times.append((time.monotonic() - s) * 1000)
    times.sort()
    print(f"100 calls: median {times[50]:.0f} ms, max {times[-1]:.0f} ms")
    s = time.monotonic()
    r = json.dumps(read("big.txt"))
    assert r.count("x") > 1_000_000, r[:300]
    print(f"1 MiB result: {(time.monotonic() - s) * 1000:.0f} ms")
elif mode == "link":
    r = read("link")
    print("link leaving the workspace:", json.dumps(r["result"])[:200])
    sys.exit("MARKER" in json.dumps(r) or not r["result"].get("isError"))
elif mode == "hold":
    for i in range(40):
        s = time.monotonic()
        read("small.txt")
        print(f"call {i} {(time.monotonic() - s) * 1000:.0f} ms", flush=True)
        time.sleep(1)
stdin.close()
p.wait(20)
