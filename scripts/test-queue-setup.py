"""Exercise the shipped setup entry point under an isolated home, never the real configs."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1] if len(sys.argv) > 1 else "dist/NotchBot.app").resolve()
installer = app / "Contents/Resources/Queue/install-resource-guards.py"
helper = app / "Contents/Helpers/notchbot-resource"
with tempfile.TemporaryDirectory(prefix="NotchBot test ") as temp:
    home = Path(temp)
    env = {"HOME": temp, "PATH": "/usr/bin:/bin", "TMPDIR": temp, "NOTCHBOT_RESOURCE_DIR": temp + "/queue"}
    # Refuse to touch anything unless Python resolves the isolated home.
    assert subprocess.check_output(["/usr/bin/python3", "-IS", "-c", "import pathlib;print(pathlib.Path.home())"],
                                   env=env, text=True).strip() == temp

    def setup(*agents, ok=True):
        result = subprocess.run(["/usr/bin/python3", "-IS", str(installer), *agents],
                                capture_output=True, env=env, text=True)
        assert (result.returncode == 0) == ok, (result.stderr, result.stdout)
        return result.stdout

    clients = ("Codex", "Claude", "Grok Build")
    for folder in (".codex", ".claude", ".cursor"):
        (home / folder).mkdir()
    codex = home / ".codex/config.toml"
    original = '# Keep comments\n[features]\nhooks = true\n[mcp_servers.other]\ncommand = "a"\n'
    codex.write_text(original)
    (home / ".codex/AGENTS.md").write_text("Existing instructions\n")
    (home / ".claude.json").write_text('{"other":42,"mcpServers":{"other":{"command":"abc"}}}')
    other = {"type":"command","command":"echo 1"}
    claude = home / ".claude/settings.json"
    claude.write_text(json.dumps({"hooks":{"PreToolUse":[{"hooks":[other]}]}, "other":True}))
    cursor = home / ".cursor/hooks.json"
    cursor.write_text('{"version":1,"hooks":{"beforeShellExecution":[{"command":"echo original"}]}}')
    setup("Codex")
    assert not (home / ".cursor/mcp.json").exists() and not (home / ".claude/CLAUDE.md").exists()
    assert codex.read_text().startswith(original)
    setup(*clients)
    assert "Already up to date" in setup(*clients)
    rule = home / ".cursor/rules/notchbot-resource.mdc"
    assert "--agent 'Grok Build'" in rule.read_text()
    hooks = cursor.read_text()
    assert hooks.count("'Grok Build'") == 4
    cursor.write_text(hooks.replace("'Grok Build'", "Cursor"))
    setup("Cursor")
    assert cursor.read_text() == hooks
    assert "Already up to date" in setup("Cursor", "Grok Build")
    assert codex.read_text().count("[mcp_servers.notchbot-resource]") == 1
    assert (home / ".agents/skills/notchbot-resource/SKILL.md").exists()
    assert (home / ".local/bin/notchbot-resource").read_bytes() == helper.read_bytes()
    assert list((home / ".notchbot/backups").glob("*/.codex/config.toml"))
    for name in (".claude.json", ".cursor/mcp.json"):
        server = json.loads((home / name).read_text())["mcpServers"]["notchbot-resource"]
        assert server["args"] == ["mcp"]
        assert os.access(server["command"], os.X_OK)
        assert "metrics" in json.loads(subprocess.check_output([server["command"], "status"], env=env))
    assert json.loads(claude.read_text())["hooks"]["PreToolUse"][0]["hooks"] == [other]
    assert json.loads((home / ".claude.json").read_text())["other"] == 42
    for name, event in ((".codex/hooks.json","PreToolUse"),(".claude/settings.json","PreToolUse"),
                        (".cursor/hooks.json","beforeShellExecution")):
        entry = json.loads((home / name).read_text())["hooks"][event][-1]
        command = (entry if "command" in entry else entry["hooks"][0])["command"]
        for cmd, blocked in [("blender -b foo -a", True), ("git status", False)]:
            data = dict(hook_event_name=event, command=cmd, tool_name="Bash", tool_input={"command":cmd})
            out = subprocess.check_output(["/bin/sh","-c",command], input=json.dumps(data), env=env, text=True)
            assert ("deny" in out) == blocked
            if blocked and event == "beforeShellExecution":
                assert "--agent 'Grok Build'" in json.loads(out)["agent_message"]
    setup("--remove", *clients)
    assert "notchbot-resource" not in codex.read_text()
    assert (home / ".codex/AGENTS.md").read_text() == "Existing instructions\n"
    assert not (home / ".cursor/rules/notchbot-resource.mdc").exists()
    assert json.loads(cursor.read_text())["hooks"]["beforeShellExecution"] == [{"command":"echo original"}]
    assert json.loads(claude.read_text())["hooks"] == {"PreToolUse":[{"hooks":[other]}]}
    assert json.loads((home / ".claude.json").read_text())["mcpServers"] == {"other":{"command":"abc"}}
    claude.write_text("{bad")
    setup(*clients, ok=False)
    assert "notchbot-resource" not in codex.read_text() and claude.read_text() == "{bad"
    claude.unlink()
    claude.symlink_to(cursor)
    setup("Claude", ok=False)
    assert claude.is_symlink()
    print("PASS: bundle install, client selection, upgrade, rules, MCP, hooks, backups, disconnect, malformed config and symlink protection.")
