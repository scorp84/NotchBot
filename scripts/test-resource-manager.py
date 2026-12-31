#!/usr/bin/env python3
"""Low-impact CLI/MCP smoke test. Never touches the live resource queue."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

binary = str((Path(__file__).resolve().parents[1] / ".build/debug/notchbot-resource").resolve())
with tempfile.TemporaryDirectory(prefix="notchbot-integration-") as directory:
    env = {**os.environ, "NOTCHBOT_RESOURCE_DIR": directory}

    def cli(*args):
        return subprocess.check_output([binary, *args], env=env, text=True)

    def state():
        return json.loads(cli("status"))["queue"]

    def run(title, command):
        return subprocess.Popen(
            [binary, "run", "--class", "build", "--agent", "Integration", "--title", title,
             "--wait-timeout", "45", "--", *command],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def wait_for(pred, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            queue = state()
            if pred(queue):
                return queue
            time.sleep(0.2)
        raise AssertionError(f"Timed out (Mac may be too busy to admit jobs): {queue}")

    children = []
    try:
        cli("pause")
        for title, command in [("First", ["/bin/sleep", "3"]), ("Second", ["/bin/sleep", "3"]),
                               ("Third", ["/bin/sh", "-c", "echo passed; exit 7"])]:
            children.append(run(title, command))
            wait_for(lambda q: len(q["jobs"]) == len(children))
        queue = state()
        assert all(j["state"] == "waiting" for j in queue["jobs"])
        ids = {j["title"]: j["id"] for j in queue["jobs"]}
        cli("move", ids["Third"], "1")
        cli("cancel", ids["Second"])
        assert children[1].wait(timeout=5) == 130
        cli("resume")
        out, err = children[2].communicate(timeout=50)
        assert children[2].returncode == 7 and "passed" in out, err
        assert children[0].wait(timeout=50) == 0
        assert {j["title"]: j["state"] for j in state()["jobs"]} == {
            "First": "completed", "Second": "cancelled", "Third": "failed"}
        p = run("Cancel live", ["/bin/sleep", "30"])
        children.append(p)
        queue = wait_for(lambda q: any(j["title"] == "Cancel live" and j["state"] == "running"
                                      and j.get("childGroup") for j in q["jobs"]))
        job_id = next(j["id"] for j in queue["jobs"] if j["title"] == "Cancel live")
        cli("cancel", job_id)
        assert p.wait(timeout=14) == 130
        assert json.loads(cli("job", job_id))["state"] == "cancelled"
        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": {"name": "queue_status", "arguments": {}}}]
        result = subprocess.run([binary, "mcp"], env=env, input="\n".join(map(json.dumps, requests)) + "\n",
                                text=True, capture_output=True, check=True)
        replies = list(map(json.loads, result.stdout.splitlines()))
        assert len(replies) == 3 and not replies[2]["result"].get("isError")
        print("PASS: queue pause, priority reorder, waiting cancel, actual output and exit, run cancel, MCP status.")
    finally:
        for p in children:
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    print("Wrapper did not exit:", p.pid)
