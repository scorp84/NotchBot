"""Reorder two real queue clients with disposable workloads in a private directory."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

binary = sys.argv[1] if len(sys.argv) > 1 else str(Path(__file__).resolve().parents[1] / ".build/debug/notchbot-resource")
with tempfile.TemporaryDirectory(prefix="notchbot-priority-") as directory:
    env = {**os.environ, "NOTCHBOT_RESOURCE_DIR": directory}

    def cli(*args):
        return subprocess.check_output([binary, *args], env=env, text=True)

    def state():
        return json.loads(cli("status"))["queue"]

    assert not state()["jobs"] and (Path(directory) / "queue.lock").exists()
    cli("pause")
    marker = Path(directory) / "render-started"
    render = subprocess.Popen([binary, "run", "--class", "render", "--agent", "Grok Build", "--title", "Reel",
                               "--wait-timeout", "45", "--", "/usr/bin/touch", str(marker)],
                              stderr=subprocess.PIPE, text=True, env=env)
    server = subprocess.Popen([binary, "mcp"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        def call(name, **args):
            request = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(name=name, arguments=args))
            server.stdin.write(json.dumps(request) + "\n")
            server.stdin.flush()
            return json.loads(json.loads(server.stdout.readline())["result"]["content"][0]["text"])

        for _ in range(10):
            if state()["jobs"]:
                break
        assert state()["jobs"][0]["kind"] == "render"
        pending = call("request_slot", **{"class": "emulator", "agent": "Codex", "title": "Release tests"})
        assert pending["queuePosition"] == 2
        job_id = pending["job"]["id"]
        cli("move", job_id, "1")
        update = call("poll_slot", id=job_id)
        assert not update["granted"] and update["queuePosition"] == 1
        assert update["priorityNotice"] == "Manual priority change: #2 → #1"
        print("MCP:", update["priorityNotice"], update["reason"])
        cli("resume")
        for _ in range(35):
            if call("poll_slot", id=job_id)["granted"]:
                break
            time.sleep(0.3)
        else:
            raise AssertionError("Mac too busy to admit the test")
        time.sleep(1.5)
        assert not marker.exists() and state()["jobs"][1]["state"] == "waiting"
        call("release_slot", id=job_id, success=True)
        # A healthy render may wait 30 s for the solo headroom rule. Allow
        # the wrapper's 45 s deadline to report its last reason before timing out.
        try:
            _, output = render.communicate(timeout=50)
        except subprocess.TimeoutExpired as exc:
            raise AssertionError(f"Priority test stalled. Last notices: {exc.stderr!r}") from exc
        assert render.returncode == 0 and marker.exists(), output
        assert "Manual priority change: #1 → #2" in output, output
        print("CLI:", output.strip())
        test, reel = state()["jobs"]
        assert test["finishedAt"] <= reel["startedAt"]
        print("PASS: release test admitted first, both agents notified.")
    finally:
        server.stdin.close()
        server.wait(timeout=5)
        if render.poll() is None:
            render.terminate()
            render.wait(timeout=15)
