"""Install the local Mac queue rules and hooks, preserving unrelated entries and backups."""
import json
import os
from pathlib import Path
import re
import shlex
import sys
import tempfile
import time

HOME = Path.home()
SOURCE = Path(__file__).resolve().parent
SCRIPT = HOME / ".notchbot/resource_guard.py"
CLI = HOME / ".local/bin/notchbot-resource"
RULE = """## NotchBot resource queue on this Mac (required)

- Keep coding, Git, reads, lint, small focused unit tests, device queries, screenshots and remote tasks concurrent, without a slot. Submit substantial local work promptly. NotchBot decides when it fits. Continue independent light work while waiting.
- For shell commands use `~/.local/bin/notchbot-resource run --class KIND --agent AGENT --project PROJECT --title 'short title' -- COMMAND ARGS`. Use `build` for significant builds and CPU test suites, `render` for Blender renders and sustained video encoding, `simulator` for iOS simulator runs, `emulator` for Android emulator or instrumented tests, `heavy` for other unusually demanding work. Include project wrappers, scripts, setup and owned cleanup. Keep existing device and build-root locks. Avoid detached workloads. When supported, include --tool and --task for known wrappers. Only with known independent locks, pass stable --device-key and --build-key IDs. Never invent keys or send paths.
- For native tools use the notchbot-resource MCP instead. Call request_slot with the project folder name and, when supported and known, the tool family for adaptive RAM budgets. Call poll_slot with waitSeconds=50. Wait locally without status checks. Only on timeout repeat with the same UUID. Start only when granted. Call release_slot after completion and cleanup, including failures. Never double-book, nest wrappers, retry outside the queue, or bypass a pause. If unavailable, report the blocker. Follow the notchbot-resource skill.
- Respect manual priority changes. Read CLI stderr or MCP queuePosition and priorityNotice on each poll. Keep the same waiting job. Do not reorder, pause, cancel or preempt other work unless the user asks. Report changed priority on the next relevant progress update."""
START = "<!-- notchbot-resource:start -->"
END = "<!-- notchbot-resource:end -->"


CLIENTS = {
    "Codex": (".codex/AGENTS.md", ".codex/hooks.json", ".codex/config.toml"),
    "Claude": (".claude/CLAUDE.md", ".claude/settings.json", ".claude.json"),
    "Grok Build": (".cursor/rules/notchbot-resource.mdc", ".cursor/hooks.json", ".cursor/mcp.json"),
}
HEADER = "---\ndescription: Shared Mac resource scheduling\nalwaysApply: true\n---\n"
SERVER = {"command": str(CLI), "args": ["mcp"]}


def rules(text, agent, remove):
    block = START + "\n" + RULE.replace("--agent AGENT", "--agent " + shlex.quote(agent)) + "\n" + END
    if START in text or END in text:
        if text.count(START) != 1 or text.count(END) != 1 or text.index(START) > text.index(END):
            raise ValueError(f"Check the NotchBot rule markers for {agent}.")
        prefix, suffix = text[:text.index(START)], text[text.index(END)+len(END):]
        if remove:
            return prefix.removesuffix("\n\n") + suffix.removeprefix("\n")
        return prefix + block + suffix
    if remove:
        return text
    if agent == "Grok Build":
        if text:
            raise ValueError("A custom Grok Build rule already uses the name notchbot-resource.mdc.")
        text = HEADER
    return text + "\n\n" + block + "\n"


def hook_config(config, agent, remove):
    hooks = config.setdefault("hooks", {})
    command = f'/usr/bin/python3 -IS "$HOME/.notchbot/resource_guard.py" {shlex.quote(agent)}'
    if agent == "Grok Build":
        entries = {event: {"command": command, "timeout": 5} for event in
                   ("beforeShellExecution", "beforeMCPExecution", "afterMCPExecution", "sessionStart")}
    else:
        entries = {event: {"matcher": matcher, "hooks": [{"type":"command", "command":command, "timeout":5}]}
                   for event, matcher in [
                       ("PreToolUse", "^(Bash|mcp__.*[Xx][Cc]ode[Bb]uild[Mm][Cc][Pp]__.*)$"),
                       ("PostToolUse", "^mcp__notchbot[-_]resource__(poll_slot|release_slot)$")]}
    for event, item in entries.items():
        group = hooks.get(event, [])
        if not isinstance(group, list):
            raise ValueError(f"Unexpected {event} hooks for {agent}.")
        if agent == "Grok Build":
            # Migrate only the exact command installed by previous builds.
            legacy = dict(item, command=command.removesuffix("'Grok Build'") + "Cursor")
            if legacy in group:
                if remove or item in group:
                    group.remove(legacy)
                    if not group:
                        del hooks[event]
                else:
                    group[group.index(legacy)] = item
        if remove:
            if item in group:
                group.remove(item)
                if not group:
                    del hooks[event]
        elif item not in group:
            hooks.setdefault(event, []).append(item)


def mcp_toml(text, remove):
    # Preserve comments, ordering, and the user's hook trust choices verbatim.
    block = ('[mcp_servers.notchbot-resource]\ncommand = ' +
             json.dumps(str(CLI), ensure_ascii=False) + '\nargs = ["mcp"]\n')
    if block in text:
        if remove:
            # Do not detach custom fields from their table.
            rest = text.split(block, 1)[1].lstrip()
            if rest and not rest.startswith("["):
                raise ValueError("Review custom NotchBot settings in ~/.codex/config.toml.")
            return text.replace(block, "", 1)
        return text
    if re.search(r'(?m)^\s*\[?\s*mcp_servers\s*\.\s*["\x27]?notchbot-resource\b', text):
        raise ValueError("A custom NotchBot server exists in ~/.codex/config.toml. Review it before setup.")
    if not remove and re.search(r"(?m)^\s*mcp_servers\s*=", text):
        raise ValueError("Review inline mcp_servers in ~/.codex/config.toml before setup.")
    return text if remove else text + "\n\n" + block


def mcp_json(config, agent, remove):
    servers = config.setdefault("mcpServers", {})
    key = "notchbot-resource"
    if key in servers:
        existing = servers[key]
        if existing.get("command") != str(CLI) or existing.get("args") != ["mcp"]:
            raise ValueError(f"A different NotchBot MCP server already exists for {agent}.")
        if remove:
            if any(k not in ("type", "command", "args", "env") for k in existing) or existing.get("env"):
                raise ValueError(f"Review custom NotchBot MCP settings for {agent} before disconnecting.")
            del servers[key]
    elif not remove:
        servers[key] = dict(SERVER, type="stdio") if agent == "Claude" else SERVER


def read(path):
    if path.is_symlink() or any(p.is_symlink() for p in path.parents if p != HOME and HOME in p.parents):
        raise ValueError(f"Review symlink before changing {path}")
    return path.read_bytes() if path.exists() else None


def replace(path, data, mode):
    if data is None:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.fchmod(f.fileno(), mode)
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def apply(changes):
    backup = HOME / ".notchbot/backups" / (time.strftime("%Y%m%d-%H%M%S") + "-" + str(os.getpid()))
    done = []
    try:
        for path, (old, new) in changes.items():
            if old == new:
                continue
            if read(path) != old:
                raise RuntimeError(f"{path} changed during setup. Please retry.")
            mode = path.stat().st_mode & 0o777 if old is not None else 0o600
            if old is not None:
                replace(backup / path.relative_to(HOME), old, 0o600)
            replace(path, new, 0o755 if path == CLI else mode & 0o644)
            done.append((path, old, new, mode))
    except Exception:
        for path, old, new, mode in reversed(done):
            if read(path) == new:
                replace(path, old, mode)
        raise
    print(f"Updated {len(done)} files." if done else "Already up to date.")
    if backup.exists():
        print(f"Previous files saved in {backup}")


def install(agents, remove=False):
    bundled = SOURCE / "SKILL.md"
    skill = (bundled if bundled.exists() else SOURCE.parent / "skills/notchbot-resource/SKILL.md").read_bytes()
    changes = {}
    if not remove:
        binary = (SOURCE.parent.parent / "Helpers/notchbot-resource" if bundled.exists()
                  else SOURCE.parent / ".build/release/notchbot-resource")
        current = read(CLI)
        if current and b"NotchBot Resource Manager" not in current:
            raise ValueError(f"Another executable already exists at {CLI}.")
        guard = read(SCRIPT)
        if guard and not guard.startswith(b'"""Local coordination guard.'):
            raise ValueError(f"Another script already exists at {SCRIPT}.")
        changes[CLI] = (current, binary.read_bytes())
        changes[SCRIPT] = (guard, (SOURCE / "resource_guard.py").read_bytes())
    for agent in agents:
        instructions, settings, server = (HOME / f for f in CLIENTS[agent])
        base = HOME / ".agents" if agent == "Codex" else settings.parent
        skill_path = base / "skills/notchbot-resource/SKILL.md"
        # Development installs link the skill to a checkout. Never write through it.
        if not skill_path.parent.is_symlink():
            old = read(skill_path)
            if old and not remove and not old.startswith(b"---\nname: notchbot-resource\n"):
                raise ValueError(f"Custom skill at {skill_path}.")
            if not remove or old == skill:
                changes[skill_path] = (old, None if remove else skill)
        old = read(instructions)
        if old is not None or not remove:
            text = rules((old or b"").decode(), agent, remove)
            if remove and agent == "Grok Build" and text == HEADER:
                text = ""
            changes[instructions] = (old, text.encode() if text else None)
        for path in (server, settings):
            raw = read(path)
            if raw is None and remove:
                continue
            if path.suffix == ".toml":
                new = mcp_toml((raw or b"").decode(), remove).encode()
            else:
                config = json.loads(raw) if raw is not None else {}
                if path == settings and agent == "Grok Build":
                    config.setdefault("version", 1)
                before = json.dumps(config)
                if remove and ("hooks" if path == settings else "mcpServers") not in config:
                    continue
                if path == settings:
                    hook_config(config, agent, remove)
                else:
                    mcp_json(config, agent, remove)
                if before == json.dumps(config):
                    continue
                new = (json.dumps(config, indent=2, ensure_ascii=False) + "\n").encode()
            changes[path] = (raw, new)
    apply(changes)


if __name__ == "__main__":
    os.umask(0o077)
    if sys.version_info < (3, 9):
        sys.exit("Install a recent Xcode Command Line Tools version with Python 3.9 or later.")
    args = sys.argv[1:]
    remove = args[:1] == ["--remove"]
    agents = args[1:] if remove else args
    agents = list(dict.fromkeys("Grok Build" if name == "Cursor" else name for name in agents))
    if not agents or not set(agents).issubset(CLIENTS):
        sys.exit("Choose one or more agents: Codex, Claude, Grok Build")
    try:
        install(agents, remove)
    except (OSError, ValueError, RuntimeError, TypeError, AttributeError) as error:
        sys.exit(f"Queue setup failed. {error}")
