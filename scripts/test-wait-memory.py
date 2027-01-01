"""Measure a paused CLI's physical footprint on macOS, using only private queue state."""

import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

# Darwin rusage_info_v0 includes compressed memory in ri_phys_footprint.
class Usage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64)
        for name in ("user", "system", "idle_wakeups", "interrupt_wakeups", "pageins",
                     "wired", "resident", "footprint", "start", "exit")
    ]


def footprint(pid):
    usage = Usage()
    if libproc.proc_pid_rusage(pid, 0, ctypes.byref(usage)) != 0:
        raise RuntimeError("Cannot sample queue client")
    return usage.footprint / (1 << 20)


libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
binary = sys.argv[1] if len(sys.argv) > 1 else ".build/release/notchbot-resource"
with tempfile.TemporaryDirectory(prefix="notchbot-memory-") as root:
    env = dict(os.environ, NOTCHBOT_RESOURCE_DIR=root)
    path = Path(root, "queue.json")
    path.write_text(json.dumps({"jobs": [], "paused": True}))
    command = [binary, "run", "--class", "build", "--wait-timeout", "90", "--", "/usr/bin/true"]
    with subprocess.Popen(command, env=env, text=True, stderr=subprocess.PIPE) as client:
        try:
            assert "Queued" in client.stderr.readline()
            assert "Queue paused" in client.stderr.readline()
            samples = []
            for _ in range(12):
                time.sleep(5)
                samples.append(footprint(client.pid))
            print("Footprint every 5 seconds (MiB):", " ".join(f"{size:.2f}" for size in samples))
            # Leave room for allocator warm-up and OS differences. The original
            # leak grew by about 11 MiB over this interval.
            assert max(samples[-3:]) - max(samples[:3]) < 4, "Paused client is accumulating memory"
        finally:
            if client.poll() is None:
                client.terminate()
                client.wait(timeout=5)
