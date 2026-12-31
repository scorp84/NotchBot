# NotchBot Resource Queue (MVP)

One local queue for CLI agents on the same macOS user account. Hover over the
notch and select **Resources**, or choose **Show Resources** in the menu bar.
Select **Agents** to return to sessions and plan usage in the same tray.

## Agent workflow

Run heavy, non-interactive commands through the wrapper, preserving the
original shell permissions, current directory, environment, stdout/stderr,
and command exit code. The wrapper prints its job UUID, wait reason, and start
event. It blocks **before** launching the heavy command.

```sh
notchbot-resource run --class build --agent Codex --title "Swift build" -- swift build
notchbot-resource run --class simulator --agent Claude --title "iOS tests" -- xcodebuild test -scheme MyApp
notchbot-resource run --class emulator --agent Codex --title "Android tests" -- ./gradlew connectedDebugAndroidTest
notchbot-resource run --class render --agent Cursor --title "Blender render" -- /Applications/Blender.app/Contents/MacOS/Blender -b scene.blend -a
```

Wrap the **entire workload**, including setup and cleanup of a dedicated
emulator/simulator if appropriate. Do not start a detached GPU render outside
the wrapper. Do not use the wrapper for interactive TTY programs or daemons
whose children intentionally outlive the command. Do not shut down other
agents' devices. Use a shell session/timeout long enough for queue wait and
execution; `--wait-timeout` defaults to 3600 seconds. A timeout while waiting
cancels the job rather than bypassing scheduling.

```sh
notchbot-resource status
notchbot-resource job UUID
notchbot-resource pause
notchbot-resource resume
notchbot-resource move UUID 1
notchbot-resource cancel UUID
# Manual recovery AFTER verifying the disconnected native workload ended:
notchbot-resource release-orphan UUID
```

Queue pause stops **new admission**, not running processes. Cancel of a running
job asks its wrapper to terminate its own process group. If the wrapper is
killed while descendants remain, the reservation is kept until the group
exits. Detached or system-managed processes are not automatically stopped.

## Manual priority

In **Resources → Waiting**, click **Move to front** (up arrow to line), use the
step arrows, or drag a job onto another row. Use **Pause queue** first if you
want to arrange several jobs before they start. Only waiting jobs can move.
Running work continues. Reordering cannot override a pause or memory pressure.
The wrapper reports a manual change on stderr, even when the very next claim
succeeds. The MCP client sees the last change in `priorityNotice` and
`job.priorityChange` and the current one-based `queuePosition` while waiting.
The current position can advance normally after a move. These are updates to
active clients on their next read, without any out-of-band message or wakeup.

## MCP integration

Run `notchbot-resource mcp` as a local stdio MCP server. Its status and
instruction tools never execute arbitrary commands. For native tools (e.g.
XcodeBuildMCP), request a cooperative reservation with `request_slot`, call
`poll_slot` with `{"id":"<UUID>","waitSeconds":50}` until `granted: true`,
run the existing approved native tool, and
call `release_slot` after the workload really ends (including cleanup). Do not
also use the queued CLI wrapper for that same task. Check status and release
even on errors. If the MCP client disconnects with a granted slot, the slot
remains reserved until you verify the workload ended and release it from the UI.
A cooperative stop is a request to the agent, not a process kill.

The server waits locally while accepting other requests. Only repeat the same
UUID on `timeout: true`. A timeout retains the queue position. Explicit MCP
cancellation of a pending wait and EOF withdraw ungranted reservations. To
abandon a timed-out job, call `release_slot` with `success: false`. Use a smaller
window if your client times out sooner. Omitting `waitSeconds` or setting it to
zero preserves the original immediate response. Long polls return a compact
`id`, `state` and `granted`, plus any priority change, position or reason.
The existing post-tool hook recognizes both response formats.

Example configuration (adapt path to your actual install):

```json
{
  "mcpServers": {
    "notchbot-resource": {
      "command": "/Users/yourname/.local/bin/notchbot-resource",
      "args": ["mcp"]
    }
  }
}
```

## Agent integration

Use **Set Up Agent Queue…** in the gear menu, or build the release binaries
and run `/usr/bin/python3 -IS scripts/install-resource-guards.py Codex Claude Cursor`.
Only include the clients you want to configure. To disconnect, add `--remove`
before the names. The installer uses the default per-user config directories.
It checks existing files, merges its own entries and leaves Codex hook trust
to the user. Originals go to `~/.notchbot/backups/`.
Review the new Codex entries in `/hooks` and start fresh agent sessions.
Already-running MCP processes retain the version they started with.

The pre-execution hooks reject recognized direct heavy commands and point
agents to the wrapper. They do not execute or approve commands. The native
XcodeBuildMCP guard uses the successful post-poll response to associate a
session with its live reservation, then checks the local queue again. The
receipt contains a job UUID, with a session digest as the filename. A missing
receipt requires another successful poll or releasing the unused slot before
switching to CLI. Hooks cannot see every dynamic shell command, script body,
unhooked client or direct GUI action. The global instructions cover these cases.
Reads, edits, Git, lint, small tests and remote work stay outside the queue.

## Admission

* Both MCP and CLI use the same locked admission decision. At most two managed
  jobs can run. Render, simulator and emulator jobs never overlap one another.
  Generic heavy jobs run alone.
* New admissions require normal macOS memory pressure and known VM headroom.
  Pressure, temperature, CPU, GPU and memory are sampled again on each attempt.
  Serious or critical thermal state, CPU above 80% or GPU above 85% for a GPU
  job prevent new starts. Busy unmanaged Blender, FFmpeg, emulator, simulator
  or Xcode processes also delay peak jobs. Detection is best effort.
* Two builds can overlap after a two-second ramp-up at nominal temperature and
  at most 65% CPU. Pairing a build with a render or device job requires six
  seconds, nominal temperature, at most 40% CPU and known GPU at most 50%.
* Estimated reservations must fit the physical RAM budget. An additional
  check uses free pages plus file-backed pages, discounting speculative overlap.
  On a 64 GiB Mac it requires 4 GiB plus half of the combined estimates. These
  initial thresholds allow for job growth without counting the entire running
  workload twice. Cache recovery and future demand are estimates. This is a
  start decision, with no automatic termination or memory cap.
* The first ready job wins. During the first 30 seconds of a blocked peak job,
  one build at a time may use spare capacity. Explicitly reordered jobs have
  priority over opportunistic starts.

The scheduler is headless and independent of the UI; the MVP uses file-lock
transactions and durable state under `~/.notchbot/resources` instead of a
privileged daemon or server. Waiting CLI processes perform admission checks.
Job history is bounded. No prompts, command arguments, or full directory paths
are stored by the scheduler; use non-sensitive job titles. Nothing leaves the
Mac. The app can be closed while managed jobs run.

## Build and verification

```sh
swift build --jobs 2
swift test --jobs 2
python3 scripts/test-resource-manager.py
python3 scripts/test-resource-priority.py
python3 scripts/test-mcp-wait.py
python3 -B scripts/test_resource_guard.py
bash build-app.sh
python3 scripts/test-queue-setup.py
.build/debug/notchbot-resource status
.build/debug/NotchBot --resource-preview
```

The explicit `--resource-preview` flag opens the Resources tab in the notch
without starting the session monitor. By default its controls affect live jobs.
For a disposable debug preview, set `NOTCHBOT_RESOURCE_DIR` to an empty temporary
directory for both the CLI and the preview process.
