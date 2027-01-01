"""Local coordination guard. Never execute, approve, or log the incoming command."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import sys
import uuid

ROOT = Path.home() / ".notchbot" / "resources"
QUEUE = "notchbot-resource"
RULE = """Use NotchBot on this Mac for substantial local work, including scripts. Leave edits, Git, reads, lint, small unit tests, device queries and remote work unqueued. Use ~/.local/bin/notchbot-resource run --class KIND --agent 'Grok Build' --title 'short title' -- COMMAND or a native MCP reservation. Wait locally via poll_slot with waitSeconds=50, repeating only on timeout with the same id. See the notchbot-resource skill. Only the scheduler decides when jobs start."""


def classify(argv):
    """Match executable positions and workload flags, not words found in prose."""
    if not argv:
        return None
    name = os.path.basename(argv[0]).lower()
    args = argv[1:]
    if set(args) & {"--help", "-h", "--version", "-version"} and name not in ("ffmpeg", "blender"):
        return None
    if name == "blender" and set(args) & {"-a", "-f", "--render-anim", "--render-frame", "-P", "--python", "--python-expr", "-b", "--background"}:
        return "render"
    if name in ("remotion", "hyperframes") and "render" in args:
        return "render"
    if name == "ffmpeg" and "-i" in args:
        # Keep probes, stills, short samples, audio-only jobs and stream copies free.
        if "-vn" in args or "-version" in args or any(
                (k in ("-c", "-codec", "-vcodec", "-c:v") and v == "copy") or
                (k in ("-frames:v", "-vframes", "-t", "-to") and re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", v) and float(v) <= 5)
                for k, v in zip(args, args[1:])):
            return None
        if any(re.search(r"\.(mp4|mov|mkv|webm|m4v|avi|gif)$", x, re.I) for x in args[args.index("-i")+2:]):
            return "render"
    if name == "emulator" and ("-avd" in args or any(x.startswith("@") for x in args)):
        return "emulator"
    if name == "adb" and "instrument" in args and "am" in args:
        return "emulator"
    if name == "simctl" and args[:1] == ["boot"]:
        return "simulator"
    if name in ("xcodebuild", "xcodebuild_shared.sh"):
        if set(args) & {"-showBuildSettings", "-list", "-showdestinations", "-showsdks", "-help", "-dry-run", "-resolvePackageDependencies"}:
            return None
        if set(args) & {"test", "test-without-building"}:
            return "build" if any("platform=macOS" in x for x in args) else "simulator"
        if set(args) & {"build", "build-for-testing", "archive", "-scheme", "-target", "-exportArchive"}:
            return "build"
    if name in ("gradle", "gradlew"):
        if "--dry-run" in args or "-m" in args:
            return None
        tasks = [x.split(":")[-1].lower() for x in args if not x.startswith("-")]
        if any(re.match(r"(connected.*(test|check)|devicecheck|.*device.*androidtest)$", t) for t in tasks):
            return "emulator"
        if "--tests" in args[:-1] and all(t.startswith("test") or "." in t or t == args[args.index("--tests")+1].lower() for t in tasks):
            return None
        if any(re.match(r"(assemble|bundle|install|build$|check$|compile|test)", t) for t in tasks):
            return "build"
    if argv[0].endswith("tools/verify.sh") and "--platform" in args:
        if "--preflight" in args:
            return None
        if "--full" in args and "both" in args:
            return "heavy"
        if "--instrumented" in args or ("--full" in args and "android" in args):
            return "emulator"
        if "ios" in args or "both" in args:
            return "simulator" if not any("TraqCoreTests" in a for a in args) else "build"
        return "build"
    if name == "swift" and args[:1] in (["build"], ["test"]) and not set(args) & {"--show-bin-path", "--skip-build", "--filter", "--list-tests", "list"}:
        return "build"
    if name in ("npm", "pnpm", "yarn", "bun") and args[:2] in (["run", "build"], ["run", "build:prod"]):
        return "build"
    if name == "cargo" and args[:1] in (["build"], ["test"]) and "--release" in args:
        return "build"
    return None


def segments(command):
    # Do not mistake sample commands in a here-document for execution.
    command = re.sub(r"""<<-?\s*['"]?(\w+)['"]?[^\n]*\n.*?^\t*\1[ \t]*$""", "\n", command, flags=re.M | re.S)
    lex = shlex.shlex(command, posix=True, punctuation_chars=";&|()\n")
    lex.whitespace = " \t\r"
    lex.whitespace_split = True
    args = []
    for token in lex:
        if token and all(c in ";&|()\n" for c in token):
            if args:
                yield args
            args = []
        else:
            args.append(token)
    if args:
        yield args


def shell_jobs(command, depth=0):
    if depth > 4:
        return
    for args in segments(command):
        while args:
            exe = os.path.basename(args[0]).lower()
            if exe in ("env", "command", "exec", "time", "nice", "nohup", "sudo", "xcrun", "bash", "sh", "zsh", "npx", "bunx", "if", "then", "do", "else", "{", "!") or re.match(r"^\w+=", args[0]):
                if exe in ("bash", "zsh", "sh") and len(args) > 2 and re.fullmatch("-[a-z]*c", args[1]):
                    yield from shell_jobs(args[2], depth + 1)
                    break
                args = args[1:]
                while args and args[0].startswith("-"):
                    args = args[2:] if args[0] in ("-n", "-sdk", "--sdk", "-u") else args[1:]
                continue
            if exe == QUEUE and args[1:2] == ["run"] and "--" in args:
                end = args.index("--")
                kind = args[args.index("--class")+1] if "--class" in args[:end] else "heavy"
                child = args[end+1:]
                if child and os.path.basename(child[0]) == QUEUE:
                    yield kind, True
                    break
                for need, wrapped in shell_jobs(shlex.join(child), depth+1):
                    if wrapped or (need != "build" and kind not in (need, "heavy")):
                        yield need, True
                break
            kind = classify(args)
            if kind:
                yield kind, False
            break


def decoded(value):
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            return {}
    return value


def granted_id(result):
    result = decoded(result)
    if isinstance(result, list):
        return next((uid for item in result if (uid := granted_id(item))), None)
    if not isinstance(result, dict) or result.get("isError"):
        return None
    if result.get("granted") is True:
        return result.get("id") or result.get("job", {}).get("id")
    for field in ("content", "text", "result", "structuredContent"):
        if field in result:
            uid = granted_id(result[field])
            if uid:
                return uid


def reservation(agent, data, tool, post):
    session = data.get("session_id") or data.get("conversation_id")
    if not session:
        return None
    # Bind the actual poll result to the caller. A slot held by another
    # conversation, a waiting job or a stale receipt never qualifies.
    digest = hashlib.sha256((agent + "/" + session).encode()).hexdigest()
    receipt = ROOT / ("grant-" + digest)
    if post:
        if tool.endswith("poll_slot"):
            uid = granted_id(data.get("tool_response", data.get("result_json", data.get("tool_output"))))
            if uid:
                args = decoded(data.get("tool_input"))
                if isinstance(args, dict) and "id" in args and uuid.UUID(args["id"]) != uuid.UUID(uid):
                    return
                receipt.write_text(str(uuid.UUID(uid)))
        elif tool.endswith("release_slot") and receipt.exists():
            args = decoded(data.get("tool_input"))
            if isinstance(args, dict) and receipt.read_text() == str(uuid.UUID(args["id"])):
                receipt.unlink(missing_ok=True)
        return None
    if receipt.exists():
        uid = receipt.read_text()
        for job in json.loads((ROOT / "queue.json").read_text())["jobs"]:
            if (job["id"].lower() == uid and job["mode"] == "reservation" and
                    job["state"] == "running" and not job["cancelRequested"]):
                os.kill(job["owner"]["pid"], 0)
                return job["kind"]
    return None


def evaluate(agent, data):
    # Older Desktop hooks and outstanding MCP receipts use the original key.
    if agent == "Grok Build":
        agent = "Cursor"
    agent_arg = shlex.quote("Grok Build" if agent == "Cursor" else agent)
    event = data.get("hook_event_name", "PreToolUse")
    if event == "sessionStart":
        return {"additional_context": RULE}
    tool = data.get("tool_name", "").lower()
    server = data.get("mcp_server_name", "").lower()
    key = (server + "__" + tool).replace("-", "_")
    if event in ("PostToolUse", "afterMCPExecution", "postToolUse"):
        if "notchbot_resource" in key:
            reservation(agent, data, tool, True)
        return {}
    needs = []
    if event == "beforeShellExecution" or tool in ("shell", "bash", "exec_command"):
        command = data.get("command") or data.get("tool_input", {}).get("command", "")
        if isinstance(command, list):
            command = shlex.join(command)
        try:
            needs.extend(shell_jobs(command))
        except ValueError:
            pass  # Unsupported shell syntax remains subject to the global rule.
    elif "xcodebuildmcp" in key:
        if key.endswith(("__test_sim", "__boot_sim", "__build_run_sim")):
            needs.append(("simulator", False))
        elif key.endswith(("__build_sim", "__build_device", "__build_run_device", "__build_macos", "__test_macos")):
            needs.append(("build", False))
    if not needs:
        return {}
    try:
        held = reservation(agent, data, tool, False)
    except (OSError, KeyError, ValueError, TypeError):
        held = None
    for kind, wrong in needs:
        if not wrong and (held in ("heavy", kind) or (held and kind == "build")):
            continue
        reason = (f"NotchBot requires class {kind}. Use ~/.local/bin/notchbot-resource run --class {kind} "
                  f"--agent {agent_arg} --title 'short title' -- COMMAND. For native tools request_slot, poll_slot with waitSeconds=50 "
                  "until granted in this session, then release_slot after cleanup. Never nest slots. "
                  "If the native receipt is unavailable, release the unused reservation and use the CLI wrapper.")
        if agent == "Cursor":
            return {"permission": "deny", "agent_message": reason, "user_message": "NotchBot queue required"}
        return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                       "permissionDecisionReason": reason}}
    return {}


if __name__ == "__main__":
    print(json.dumps(evaluate(sys.argv[1], json.load(sys.stdin))))
