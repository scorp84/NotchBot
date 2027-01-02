---
name: notchbot-resource
description: Coordinate resource-intensive local Mac work through the shared NotchBot queue before launching emulator or simulator tests, large builds, Blender/FFmpeg/video rendering or other intensive CPU, GPU or RAM tasks. Use for both CLI commands and native MCP testing/rendering tools on this Mac, not for ordinary edits or lightweight checks.
---

# NotchBot Resource Queue

Use the shared queue before heavy local work so other Claude Code, Codex and Grok Build
sessions do not collide. Normal lightweight development continues without a slot. Reads, edits, Git,
lint, focused small unit tests, single screenshots, device queries and remote
jobs stay outside the queue. Submit heavy jobs as soon as ready and let the
shared scheduler decide concurrency from current Mac load and memory pressure.
Keep project build-directory and device locks. Continue light work while waiting.

## Shell commands

Prefer the installed CLI wrapper (never wrap an additional MCP reservation around
the same job):

```sh
~/.local/bin/notchbot-resource run --class simulator --agent Codex --project MyProject --title "iOS tests" -- xcodebuild test -scheme MyScheme
```

Use `build` for substantial builds and CPU test suites, `simulator` for iOS
simulator tests, `emulator` for Android device tests, `render` for Blender or
sustained video encoding, and `heavy` for other very demanding jobs. Submit one
workload per slot. Do not hide competing jobs inside a single wrapper.
Use the correct class and a short non-sensitive title with your actual agent name.
Wrap the whole workload, including cleanup of resources your job owns.
The CLI waits before starting, streams output and preserves the command exit
status. Use a shell session/timeout long enough to finish; report the
job UUID and wait reason if deferred. Do not retry directly or bypass the queue.
Do not start a second copy if a wait is still active.

### Profile and lock hints

When the installed helper advertises these flags in `help`, use `--tool` for
a known underlying wrapper tool and `--task` for a known task (build, test,
archive, verify, capture, render, install, export or benchmark). For a device
job with known, independently locked targets, supply both `--device-key` and
`--build-key`. Use existing stable lock IDs consistently across agents,
never paths, job-specific IDs or guesses. Keep the actual locks in the command.
If unsure, omit the fields. The queue stays conservative. Commands are
noninteractive. Pipe input explicitly when needed.

## Native MCP tools (for example XcodeBuildMCP)

Use the local `notchbot-resource` MCP:
1. `request_slot` with class, title, agent and project. Save UUID. When the
   server advertises `tool`, include the known executable family (e.g.
   `xcodebuild` for an Xcode build) and use the exact project folder name for
   `project`. Omit unknown tool names. Do not send arguments or paths. If advertised, use
   `task`, `deviceKey` and `buildKey` following the same rules as the CLI.
2. Call `poll_slot` once with `id` and `waitSeconds: 50` (shorter only for a
   shorter client timeout). The local server waits. Do not query status or
   run a model loop while it waits. On `timeout: true`, repeat with the same
   UUID. Start only on `granted: true`. Never start after cancellation or
   disconnection. To abandon a timed-out wait, release it with success=false.
3. Run only the already authorized native workload. Retain the reservation while
   any associated test/render is still running. If the server offers
   `track_process` and the tool returns a new dedicated process group leader
   PID, you may pass it with the slot UUID for memory sampling. Never infer
   a PID. A tracking failure does not release the slot.
4. Call `release_slot` with UUID and success boolean after the actual work and
   cleanup end, even on failure. Only if the server advertises these fields and
   the native tool provides a measured job-specific RAM peak and at least three
   one-second samples, include `peakBytes` and `sampleCount`. Never estimate these
   values or use system-wide memory. If status shows stop requested, stop your own
   workload safely and release. A disconnected reservation may need manual release.

Do not reserve a slot and then call the CLI wrapper for the same job; this
deadlocks. A reservation is coordination, not permission to bypass tool
approvals, alter unrelated processes, or kill other agents' emulators.

Respect manual queue order. Read the wrapper's stderr and the MCP
`queuePosition`, `priorityNotice` and `reason` fields while waiting. A manual
change reports the two positions at the time of the move. The current position
can change again as jobs leave the queue. Continue waiting on the same UUID and
mention priority changes in the next relevant update. Do not change another
job's priority or stop it without the user's request.

Check the queue with `queue_status` or `notchbot-resource status`.
If the service is unavailable, report the blocker instead of launching a heavy
job blindly. For long waits, return a pending status with job ID and continue
only when the tool reports admission. Do not claim automatic wake/resumption
of closed agent sessions.
