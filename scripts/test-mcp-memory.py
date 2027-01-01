"""Private stdio integration. Uses short silent FFmpeg probes with no output files."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile
import time

binary = sys.argv[1] if len(sys.argv) > 1 else ".build/debug/notchbot-resource"
with tempfile.TemporaryDirectory(prefix="notchbot-memory-") as root:
    project = Path(root, "Example")
    project.mkdir()
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        sys.exit("Install FFmpeg to run the process attribution test")
    probe = [ffmpeg, "-nostdin", "-v", "error", "-re", "-f", "lavfi", "-i", "anullsrc", "-t", "3.4", "-f", "null", "-"]
    env = dict(os.environ, NOTCHBOT_RESOURCE_DIR=root)
    with sp.Popen([binary, "mcp"], env=env, stdin=sp.PIPE, stdout=sp.PIPE, text=True) as server:
        def call(name, **args):
            req = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(name=name, arguments=args))
            print(json.dumps(req), file=server.stdin, flush=True)
            result = json.loads(server.stdout.readline())["result"]
            assert not result.get("isError"), result
            return json.loads(result["content"][0]["text"])

        def reserve(long=False):
            slot = call("request_slot", **{"title": "Build", "class": "build", "tool": "ffmpeg", "project": "Example"})
            uid = slot["job"]["id"]
            grant = call("poll_slot", id=uid, waitSeconds=50 if long else 0)
            if not grant["granted"]:
                grant = call("poll_slot", id=uid, waitSeconds=50)
            assert grant["granted"], grant
            return uid, call("job_status", id=uid)["admittedGiB"]

        for n in range(3):
            uid, budget = reserve(long=n == 1)
            assert budget == 8
            sp.run(probe, cwd=project, start_new_session=True, check=True)
            result = call("release_slot", id=uid, success=True)
            assert result.get("peakSource") == "observed" and result["peakBytes"] > 0, result
            assert "childGroup" not in result
        uid, learned = reserve()
        assert learned == 4, learned
        with ExitStack() as stack:
            for _ in range(2):
                stack.enter_context(sp.Popen(probe, cwd=project, start_new_session=True))
        assert "peakBytes" not in call("release_slot", id=uid, success=True)
        uid, _ = reserve()
        with sp.Popen(probe, cwd=root, start_new_session=True) as process:
            time.sleep(0.1)
            assert call("track_process", id=uid, pid=process.pid)["tracking"]
        result = call("release_slot", id=uid, success=True)
        assert result.get("peakSource") == "observed", result
        uid, _ = reserve()
        time.sleep(2.1)
        result = call("release_slot", id=uid, success=True, peakBytes=12 << 30, sampleCount=3)
        assert result["peakSource"] == "reported", result
        uid, budget = reserve(long=True)
        assert budget == 15, budget
        result = call("release_slot", id=uid, success=True, peakBytes=-1, sampleCount=3)
        assert result["state"] == "completed" and "peakBytes" not in result
        print("PASS: real process attribution, both poll modes, ambiguity, reported peak and subsequent admission")
