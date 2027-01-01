"""Private queue with real stdio clients. No workloads or live agent state."""
import json
import os
from pathlib import Path
import select
import subprocess as sp
import sys
import tempfile
import time

binary = sys.argv[1] if len(sys.argv) > 1 else ".build/debug/notchbot-resource"


class Client:
    def __init__(self):
        self.p = sp.Popen([binary, "mcp"], env=env, stdin=sp.PIPE, stdout=sp.PIPE, bufsize=0)

    def send(self, key, name, **args):
        data = dict(jsonrpc="2.0", id=key, method="tools/call", params=dict(name=name, arguments=args))
        if name == "cancel":
            data = dict(jsonrpc="2.0", method="notifications/cancelled", params=dict(requestId=key))
        self.p.stdin.write((json.dumps(data)+"\n").encode())

    def read(self, key, timeout=8):
        assert select.select([self.p.stdout], [], [], timeout)[0], f"timeout for {key}"
        response = json.loads(self.p.stdout.readline())
        assert response["id"] == key, response
        return json.loads(response["result"]["content"][0]["text"])

    def submit(self, agent, kind):
        self.send(1, "request_slot", **{"agent":agent, "class":kind, "title":"Test"})
        return self.read(1)["job"]["id"]

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=3)


with tempfile.TemporaryDirectory() as d:
    env = dict(os.environ, NOTCHBOT_RESOURCE_DIR=d)

    def cli(*args):
        return sp.check_output([binary, *args], env=env)

    def job(uid):
        return json.loads(cli("job", uid))

    assert not json.loads(cli("status"))["queue"]["jobs"] and Path(d,"queue.lock").exists()
    cli("pause")
    a, b, c = Client(), Client(), Client()
    try:
        render = a.submit("Claude", "render")
        ui = b.submit("Codex", "emulator")
        other = c.submit("Grok Build", "build")
        a.send("long", "poll_slot", id=render, waitSeconds=50)
        start = time.monotonic()
        b.send(2, "poll_slot", id=ui, waitSeconds=2)
        b.send(3, "job_status", id=ui)
        assert b.read(3, 1)["state"] == "waiting"
        cli("move", ui, "1")
        response = b.read(2)
        assert response["timeout"] and not response["granted"] and response["id"] == ui
        assert response["queuePosition"] == 1 and "#2 → #1" in response["priorityNotice"]
        assert 1.8 < time.monotonic()-start < 5
        c.send(4, "poll_slot", id=other, waitSeconds=50)
        c.send(4, "cancel")
        c.send(5, "job_status", id=other)
        assert c.read(5)["state"] == "cancelled"
        pending = c.submit("Grok Build", "build")
        c.send(6, "poll_slot", id=pending, waitSeconds=50)
        c.close()
        assert job(pending)["state"] == "cancelled"
        b.send(7, "poll_slot", id=ui, waitSeconds=50)
        cli("resume")
        result = b.read(7, 45)
        assert result["granted"] and result["id"] == ui and "job" not in result, result
        assert job(render)["state"] == "waiting"
        cli("cancel", render)
        stopped = a.read("long")
        assert stopped["state"] == "cancelled" and not stopped["granted"]
        b.send(8, "release_slot", id=ui, success=True)
        assert b.read(8)["state"] == "completed"
        assert all(j["state"] in ("completed", "cancelled") for j in json.loads(cli("status"))["queue"]["jobs"])
        print("PASS: three clients, concurrent reads, timeout/reuse, priority, grant, MCP cancel, UI cancel, EOF cleanup.")
    finally:
        for client in (a,b,c):
            if client.p.poll() is None:
                client.close()
