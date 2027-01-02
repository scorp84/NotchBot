"""Small end-to-end probes on a private queue. No devices or agent settings are touched."""
import json
import os
from pathlib import Path
import pty
import signal
import subprocess as sp
import sys
import tempfile
import time

if sys.argv[1:2] == ["child"]:
    memory = bytearray(48 << 20)
    for i in range(0, len(memory), 4096):
        memory[i] = 17
    time.sleep(3.4)
    sys.exit(0)
if sys.argv[1:2] == ["parent"]:
    sp.run([sys.executable, __file__, "child"], start_new_session=True, timeout=12, check=True)
    sys.exit(0)

binary = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/notchbot-resource")
with tempfile.TemporaryDirectory(prefix="notchbot-engine-") as root:
    env = dict(os.environ, NOTCHBOT_RESOURCE_DIR=root)
    path = Path(root, "queue.json")
    wrapper = [binary, "run", "--class", "build", "--project", "Example", "--title", "Probe", "--wait-timeout", "45"]

    def last():
        return json.loads(path.read_text())["jobs"][-1]

    def wait_for(predicate, timeout=50):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            if path.exists() and predicate(last()):
                return
            time.sleep(.1)
        raise AssertionError(last() if path.exists() else "no queue")

    def command(*args, **kwargs):
        return sp.run([binary, *args], env=env, capture_output=True, timeout=55, **kwargs)

    assert command("status", check=True).returncode == 0
    assert Path(root, "queue.lock").is_file()
    for flag in ["--task", "--tool", "--device-key", "--build-key"]:
        assert command(*wrapper[1:], flag, "/private/path", "--", "/usr/bin/true").returncode != 0
    assert not path.exists()
    with sp.Popen([binary, "mcp"], env=env, stdin=sp.PIPE, stdout=sp.PIPE, text=True) as server:
        def call(name, args):
            req = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(name=name, arguments=args))
            print(json.dumps(req), file=server.stdin, flush=True)
            return json.loads(server.stdout.readline())["result"]

        metadata = {"title": "Trial", "class": "emulator", "project": "Maps", "tool": "gradlew",
                    "task": "test", "deviceKey": "AVD_A", "buildKey": "android-a"}
        assert call("request_slot", dict(metadata, deviceKey="/not/a/key"))["isError"]
        assert call("request_slot", dict(metadata, task="anything"))["isError"]
        r = call("request_slot", metadata)
        waiting = json.loads(r["content"][0]["text"])["job"]
        assert waiting["deviceKey"] == "avd_a" and waiting["buildKey"] == "android-a" and waiting["task"] == "test"
        assert not call("release_slot", {"id": waiting["id"], "success": False}).get("isError")
        server.stdin.close()
        server.wait(timeout=5)
    # With a controlling terminal the child must see EOF, not a background read stop.
    pid, fd = pty.fork()
    if pid == 0:
        os.execve(binary, wrapper + ["--", "/bin/cat"], env)
    try:
        wait_for(lambda j: j["state"] == "completed" or j.get("suspended"))
        assert last()["state"] == "completed", last()
    finally:
        if path.exists() and last()["state"] in ("waiting", "running"):
            command("cancel", last()["id"])
        os.waitpid(pid, 0)
        os.close(fd)
    pipe = command(*wrapper[1:], "--", "/bin/cat", input=b"input survives\n", check=True)
    assert pipe.stdout == b"input survives\n"
    with sp.Popen(wrapper + ["--", "/bin/sh", "-c", "kill -STOP $$; exit 0"], env=env, stderr=sp.PIPE) as process:
        try:
            wait_for(lambda j: j["owner"]["pid"] == process.pid and j.get("suspended"))
            job = last()
            assert job["state"] == "running" and os.getpgid(job["childGroup"]) == job["childGroup"]
            os.kill(job["childGroup"], signal.SIGCONT)
            assert process.wait(timeout=5) == 0 and last()["state"] == "completed"
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=15)
    command("pause", check=True)
    result = command("run", "--class", "build", "--wait-timeout", "0.5", "--", "/usr/bin/true")
    assert result.returncode == 124 and last()["endReason"] == "Wait timeout", last()
    assert last()["waitHistory"]["seconds"]["Pause"] >= 0.4
    command("resume", check=True)
    command(*wrapper[1:], "--tool", "swift", "--task", "test", "--build-key", "Swift_A",
            "--", sys.executable, __file__, "parent", check=True)
    job = last()
    assert job["task"] == "test" and job["workload"] == "swift" and job["buildKey"] == "swift_a"
    assert job["peakBytes"] > 48 << 20 and job["observation"]["samples"] >= 3, job
    assert job["observation"]["cpu"] >= 0
    history = Path(root, "learning-v1.json")
    assert history.stat().st_mode & 0o777 == 0o600
    for private in ["Probe", "swift_a", "childGroup", sys.executable, "/private/"]:
        assert private not in history.read_text()
    print("PASS: terminal EOF, stdin pipe, stop/continue, wait timeout, validated metadata, private persisted learning")
    print("Cross-group peak %.1f MiB, %d samples" % (job["peakBytes"] / 2**20, job["observation"]["samples"]))
