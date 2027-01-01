"""Run without calling any agent or starting a real workload."""
import json
import os
from pathlib import Path
import tempfile
import unittest
import uuid

import resource_guard as guard


class GuardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        guard.ROOT = Path(temp.name)

    def test_shell(self):
        for command, kind in [
            ("cd ios && xcodebuild test -scheme Demo", "simulator"),
            ("xcrun simctl boot 123", "simulator"),
            ("FOO=1 ./ios/xcodebuild_shared.sh -scheme Demo archive", "build"),
            ("env ANDROID_SERIAL=e ./gradlew :app:connectedDebugAndroidTest", "emulator"),
            ("./tools/verify.sh --platform android --instrumented --android-tests P", "emulator"),
            ("adb -s e shell am instrument -w example", "emulator"),
            ("emulator -avd Pixel", "emulator"),
            ("'/Applications/Blender.app/Contents/MacOS/Blender' -b A.blend -a", "render"),
            ("bash -lc 'blender -b foo -f 1'", "render"),
            ("npx remotion render X", "render"),
            ("ffmpeg -i src.mov -c:a copy -t 60 long.mp4", "render"),
            ("swift test", "build"), ("swift build -c release", "build"),
            ("./gradlew assembleDebug", "build"), ("git status\nnpm run build", "build"),
            ("notchbot-resource run --class build -- blender -b X -a", "render"),
            ("notchbot-resource run --class build -- swift build && blender -b X -a", "render")
        ]:
            with self.subTest(command=command):
                self.assertEqual(list(guard.shell_jobs(command))[0][0], kind)
                for agent in ("Codex", "Claude", "Grok Build"):
                    data = (dict(command=command, hook_event_name="beforeShellExecution") if agent == "Grok Build"
                            else dict(tool_name="Bash", tool_input=dict(command=command)))
                    result = guard.evaluate(agent, data)
                    self.assertIn("deny", json.dumps(result))
                    self.assertIn("--class " + kind, json.dumps(result))

    def test_light_and_queued(self):
        for command in [
            "git status", "rg 'blender -b' .", "echo 'xcodebuild test'", "swift test --filter Foo",
            "xcodebuild -list", "xcodebuild -scheme Foo -showBuildSettings", "emulator -list-avds",
            "xcrun simctl list devices", "adb devices -l", "adb shell screencap -p", "swift build --show-bin-path",
            "npm run lint", "pytest -q", "ffmpeg -i a.mp4 -t 4 tmp.mp4", "ffmpeg -i a.mov -c copy b.mp4",
            "./gradlew lint", "./gradlew testDebugUnitTest --tests Foo", "blender --version",
            "cat <<'EOF'\nblender -b X -a\nEOF\n", "ssh host 'blender -b X -a'",
            "~/.local/bin/notchbot-resource run --class render --agent Codex -- blender -b X -a",
            "notchbot-resource run --class emulator -- sh -c 'cd android && ./gradlew connectedCheck'",
            "notchbot-resource run --class build -- swift test --jobs 3 | tail",
        ]:
            with self.subTest(command=command):
                self.assertEqual(list(guard.shell_jobs(command)), [])

    def test_session_binding(self):
        for agent in ("Codex", "Claude", "Grok Build"):
            uid = str(uuid.uuid4()).upper()
            job = dict(mode="reservation", state="running", kind="simulator", id=uid,
                       owner=dict(pid=os.getpid()), cancelRequested=False)
            queue = guard.ROOT / "queue.json"
            queue.write_text(json.dumps(dict(jobs=[job])))
            grok_build = agent == "Grok Build"
            session = {"conversation_id" if grok_build else "session_id": "ABC"}
            pre = dict(session, tool_name="mcp__XcodeBuildMCP__test_sim")
            if grok_build:
                pre.update(hook_event_name="beforeMCPExecution", mcp_server_name="XcodeBuildMCP", tool_name="test_sim")
            self.assertTrue(guard.evaluate(agent, pre))
            payload = dict(content=[dict(type="text", text=json.dumps(dict(job=job, granted=True)))])
            post = dict(session, tool_name="mcp__notchbot_resource__poll_slot", hook_event_name="PostToolUse",
                        tool_response=payload, tool_input={"id":uid})
            if grok_build:
                post = dict(session, tool_name="poll_slot", mcp_server_name="notchbot-resource",
                            hook_event_name="afterMCPExecution", result_json=json.dumps(payload))
            guard.evaluate(agent, post)
            self.assertFalse(guard.evaluate(agent, pre))
            for receipt in guard.ROOT.glob("grant-*"):
                receipt.unlink()
            compact = dict(content=[dict(type="text", text=json.dumps(dict(id=uid, granted=True, state="running")))])
            if grok_build:
                post.update(result_json=json.dumps(compact))
            else:
                post.update(tool_response=compact)
            guard.evaluate(agent, post)
            self.assertFalse(guard.evaluate(agent, pre))
            self.assertTrue(guard.evaluate(agent, dict(pre, session_id="OTHER", conversation_id="OTHER")))
            for k, v in [("cancelRequested", True), ("state", "waiting"), ("state", "completed"),
                         ("kind", "build"), ("mode", "managedCommand")]:
                queue.write_text(json.dumps(dict(jobs=[{**job, k:v}])))
                self.assertTrue(guard.evaluate(agent, pre))
            queue.write_text(json.dumps(dict(jobs=[job])))
            post.update(tool_name=post["tool_name"].replace("poll_slot", "release_slot"), tool_input={"id":uid})
            guard.evaluate(agent, post)
            self.assertTrue(guard.evaluate(agent, pre))


if __name__ == "__main__":
    unittest.main()
