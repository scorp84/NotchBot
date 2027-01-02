# NotchBot Resource Queue (MVP)

One local queue for CLI agents on the same macOS user account. Hover over the
notch and click the queue count or any waiting job, or choose **Show Queue in
Notch** in the menu bar. **Activity** returns to the agent list. **Dashboard**
opens a separate window with Activity, Queue, Usage and Cleanup tabs.

## Local measurements

The tray and dashboard use one shared sampler. Five minutes of CPU, GPU and
RAM history stay in memory. A managed job is tracked via its process group
and process start times. Expand a running row in the dashboard to inspect its
process tree. CPU is normalized across logical processors. RAM is the summed
process footprint, falling back to resident memory when needed. Shared memory
and processes that exit between samples can affect totals.

Job GPU activity uses the change in macOS driver GPU-time counters over
successive comparable samples. Idle, Low, Medium and High describe recent
activity. The display bands do not control admission. Profile predictions use
comparable driver counters when available. A dash means no reliable
reading, including during warmup or after counters reset. Native MCP reservations
do not by themselves identify a process group. Only uniquely matched active
sessions receive a job's totals. Dedicated session processes can also contribute
CPU and RAM when their identities are available.

For a directly launched app executable the queue records its bundle identifier.
Running processes can also reveal an enclosing app, including in headless mode.
NotchBot loads icons locally from macOS. It does not store executable paths or
arguments for icon lookup. A shell wrapper may only reveal the app after launch.

## Reading the charts

CPU, GPU, plan limits and the ratio of peak RAM to a job estimate use mint
below 50%, yellow from 50%, orange from 70% and red from 90%. Each historical
CPU and GPU peak keeps its own colors. RAM height tracks memory in use while
its color follows macOS pressure at each sample (normal, warning or critical).
Unknown readings are neutral. These display bands do not control admission.

## Learning and warnings

The CLI samples the owned process group about once a second with the dashboard closed.
It also follows verifiable children that still have a parent in the tree after
changing groups. This adds measurement coverage only. Signals and the slot
lifetime still belong to the original group. Shared daemons, reparented
workers, guest processes and bursts shorter than the interval can escape
attribution. A missing counter stays unknown.

**History.** The 100 most recent terminal queue entries are for inspection.
A separate local file, `~/.notchbot/resources/learning-v1.json`, retains up to
128 recently active profiles. Each profile keeps up to 16 CLI runs, 16 observed
MCP runs, twelve partial or legacy readings, eight reported peaks and four
adverse outcomes, ordered by finish
time. The same lock protects both files. The archive is rebuilt incrementally
from available completed jobs and contains no titles, PIDs, arguments, lock
keys or command paths. Older clients may drop new fields in the queue, so
upgrade the dashboard and helper together and restart MCP clients when idle.
Unreadable profile data holds parallel starts and leaves the original file alone.

**Profile selection.** Use a consistent project folder name. The class, tool
family and optional task further separate jobs. The CLI recognizes direct
tools and common Swift, Gradle and Xcode actions. For wrappers, provide
`--tool` and `--task` when known. The supported tasks are `build`, `test`,
`archive`, `verify`, `capture`, `render`, `install`, `export` and `benchmark`.
Supported tool families are `xcodebuild`, `swift`, `gradlew`, `gradle`, `blender`,
`ffmpeg`, `emulator` and `simulator`. Unrecognized commands use `other`.
An unlabelled profile can protect new task-specific profiles during warmup.

**Predictions.** A valid peak needs three samples. High peaks protect immediately
with 25% margin, rounded up to GiB. Three reliable local runs in the past
30 days are required to lower a known tool's default, with a floor of half
the default. Reliability requires at least 80% complete samples. Old records
without coverage, partial observations and external reports can raise the budget.
Unknown tools retain the default floor. Small Gradle and Xcode launcher readings
also retain it. Simulator and emulator floors remain 12 and 16 GiB.
The last three comparable peaks keep their full run weight, then each additional
reliable run discounts an older peak by 12%. After seven days, time weight
halves every 21 days. CPU, GPU and duration forecasts weight up to twelve
recent reliable measurements, with a factor of 0.8 per older run. The GPU
forecast uses attributable driver time when available. Host GPU is recorded
separately as a conservative check for device pairs.

Repeated underestimates add margin. Memory warnings, serious thermal conditions,
at least 1 GiB of swap growth during a job, failed overlaps and substantial
slowdowns during overlap trigger a solo period. Three trusted clean runs
restore overlap eligibility, or the adverse observation ages out after 30 days.
An ordinary failed solo command does not lower a budget.

Usage shows median and P90 waits for started jobs, wait timeouts, stress events,
successful overlapping jobs and measured peaks above their launch forecasts.
Hover a measurement for the original CPU, GPU and duration predictions and the
observed values. Wait reasons are grouped locally on transitions. A trial means
the eligibility gates were met while observing a sequential device pair.
Observed overlap is not an estimate of time saved.

### Adaptive MCP reservations

For example, send `request_slot` with
`{"class":"build","agent":"Codex","title":"Build iOS","project":"DuneTraq","tool":"xcodebuild"}`.
Use the project folder name, not a path. Omit `tool` when the actual executable
family is unknown. The accepted families are listed by `tools/list`. After a
grant, `admittedGiB` is in the long-poll response or the immediate response's
`job`. This is an estimate, not a memory limit.

The local server samples once a second during the reservation. Automatic
attribution requires a single new, dedicated process group under the same
MCP client, a matching executable name and a matching project directory in
its working path. Another competing reservation, conflicting process groups
or a changed leader invalidates automatic attribution. This is best effort.
Detached apps, shared daemons and launchers that change names or directories
may not qualify. NotchBot does not take control of these processes.

If an adapter returns the PID of a newly launched dedicated group leader,
it can call `track_process` with `id` and `pid` after the grant. This skips
the working-directory match only. The server verifies the process identity,
client ancestry, executable and start time. Never use a shared worker PID.
PID tracking is optional and does not change the release obligation.

If a tool independently measures the job, it can supply optional `peakBytes`
and `sampleCount` on `release_slot`. Never substitute host RAM changes.
Only completed, successful runs with at least three samples contribute.
Invalid telemetry does not block release. Local measurements take precedence.
Usage distinguishes observed and reported peaks. Reports can raise the budget
but cannot lower it below the locally measured estimate. MCP samples cannot
lower an independently learned CLI budget. Unknown CPU and GPU counters
stay unknown. Optional `task`, `deviceKey` and `buildKey` use the same semantics
as the CLI fields. Omit keys that are unknown or unavailable.

Activity warns about sessions or individual jobs above 24 GiB for one minute,
over 50% of machine CPU for two minutes with waiting work, over 100 processes
for 30 seconds, or six nested processes of the same name within a job. It also
shows sustained memory pressure, swap growth of at least 1 GiB in a minute and
home-volume capacity below 50 GB. Below 25 GB the scheduler holds new starts.
Warnings never stop or reprioritize work. Cleanup lists observed job processes
and direct session children that outlive their original owner, plus disconnected
native reservations. Coverage depends on available process identities and
sampling. Investigate survivors in Activity Monitor before taking action.

## Devices and build services

Cleanup lists Apple simulators, Android emulators, Gradle and Kotlin daemons
and Xcode build services. The app samples these processes every 30 seconds.
RAM is the observed physical footprint, including discoverable child processes
of a simulator. It can include compressed memory and is only an estimate of
what shutting down the device would free. The local scan reads arguments for
launchd_sim, QEMU, adb and Java to identify tools. It never saves them.

After ten minutes of low activity without a matching queue job or detected
tool client, the notch offers a review. Sleep or a missed scan lasting over
75 seconds restarts the observation period. Choose Keep running to silence
suggestions for that process until it exits or NotchBot restarts. Unidentified
devices, mirrored Android devices and build services are review-only.
A suggestion is a heuristic. Check other tools before confirming.

Shutdown requires confirmation. NotchBot checks the device identity, queue
and clients again. It waits for running jobs to finish and refuses shutdown
if jobs for the same device class are queued. New grants are held during
the operation. For Android, the default SDK's adb also verifies the AVD
name and recent input before addressing the exact emulator serial. Tools
outside the queue may start between checks. No process group is killed.

The separate Claude usage probe run from CodexBar's ClaudeProbe directory
is excluded from agent sessions, sounds and completion counts. Usage data
and Claude Code sessions in other folders remain available.

## Manual cleanup

Opening Cleanup (⌘4) starts a read-only scan of repositories directly below
~/DEV once per dashboard window. Rescan refreshes it. Add repository remembers
additional roots locally. The donut and ranked bars group allocated bytes by
primary checkout. Select a segment or row to filter by project. Status buttons
narrow the list further, and ≥ marks a partial sum with unmeasured checkouts.
Percentages use measured bytes. Review includes all explicitly selected rows
across filters. Why? shows each completed check, the local Git reference and
commit used for ancestry, the last observed change and any ignored entries.
Ignored directories count as single entries. Eligibility is a scan result.
The queue and open files are checked again during manual removal. Linked checkouts can
live anywhere. The primary checkout is excluded. Keep protects an entry by path.
A scan never selects, archives or removes a checkout. Sizes are allocated file
blocks, not a promise of net savings after APFS sharing and backups.

Only a clean named branch merged into the local origin/HEAD (fallback main)
with at least six hours of inactivity is eligible. No network fetch is made.
Detached, unverified, locked, busy or modified checkouts need separate review.
NotchBot also checks Git operations, index flags, nested repositories, active
sessions, matching queue projects and observable open files. These checks are
best effort. Close tools using the checkout before confirming.

Select all eligible marks only visible candidates, excluding kept entries.
Review the selected paths and expand ignored directories or files before
confirming. ZIP backups are off by default for each batch. Remove without
backup discards ignored files with the checkout. Git cannot recover them.
The branch and commits stay in Git. Removal always uses git worktree remove
without force and requires a fresh check against the preview.

After confirmation, the sheet stays open while each worktree is checked and
removed. The dashboard updates once at the end. Review any skipped paths and
their reasons before choosing Done.

With the backup switch enabled, NotchBot creates a private directory under
~/.notchbot/backups for each checkout, writes manifest.json and checkout.zip
including ignored files, tests the archive and repeats the checks. A failed
backup prevents removal and may leave a partial archive. Archives can contain
secrets and remain locally until you manage them yourself.

To recover, read the manifest and use git worktree add from the original
repository with a free destination and the recorded branch (or --detach and
the recorded commit). Extract checkout.zip separately. Copy back the files
you need, excluding the archived .git pointer, which belongs to the old checkout.

## Agent workflow

Run heavy, non-interactive commands through the wrapper, preserving the
original shell permissions, current directory, environment, stdout/stderr,
and command exit code. The wrapper prints its job UUID, wait reason, and start
event. It blocks **before** launching the heavy command.

```sh
notchbot-resource run --class build --agent Codex --title "Swift build" -- swift build
notchbot-resource run --class simulator --agent Claude --title "iOS tests" -- xcodebuild test -scheme MyApp
notchbot-resource run --class emulator --agent Codex --title "Android tests" -- ./gradlew connectedDebugAndroidTest
notchbot-resource run --class render --agent "Grok Build" --title "Blender render" -- /Applications/Blender.app/Contents/MacOS/Blender -b scene.blend -a
```

Wrap the **entire workload**, including setup and cleanup of a dedicated
emulator/simulator if appropriate. Do not start a detached GPU render outside
the wrapper. Do not use the wrapper for interactive TTY programs or daemons
whose children intentionally outlive the command. Terminal stdin is opened on /dev/null to prevent background
reads from stopping the job. Pipes and file redirection still work. A suspended
process is flagged and the slot remains held until the job exits. Do not shut down other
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

In **Queue → Waiting**, click **Move to top**, use the
step arrows, or drag a job onto another row. Use **Pause queue** first if you
want to arrange several jobs before they start. Only waiting jobs can move.
Running work continues. **Undo** restores the last order while the waiting list is unchanged. Reordering cannot override a pause or memory pressure.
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

Built-in setup covers Claude Code, Codex and Grok Build Desktop. Desktop still
uses `~/.cursor/` for hooks, rules and MCP settings. The standalone Grok Build
TUI uses separate configuration. For that client or another agent, use the
[CLI wrapper](#agent-workflow) or configure the [MCP server](#mcp-integration)
manually. Job labels can be arbitrary strings. Quote names containing spaces.

Use **Set Up Agent Queue…** in the gear menu, or build the release binaries
and run `/usr/bin/python3 -IS scripts/install-resource-guards.py Codex Claude "Grok Build"`.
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

## Independent device jobs

A pair needs two distinct device locks **and** two distinct build-root locks.
Supply stable, non-sensitive identifiers for the locks actually held by the
project commands. Use the same ID for the same resource across all tools and
agents. IDs are case-insensitive, 1–80 ASCII letters, digits, dots, underscores
or hyphens. Never invent unique keys per invocation or send a path. Missing
keys keep device jobs sequential. The keys do not acquire a lock themselves.

```sh
notchbot-resource run --class simulator --project Maps --tool xcodebuild --task test \
  --device-key sim-a --build-key maps-ios-a -- ./run-locked-ios-tests.sh
notchbot-resource run --class emulator --project Maps --tool gradlew --task test \
  --device-key avd-b --build-key maps-android-b -- ./run-locked-android-tests.sh
```

The first eligible pairing stays sequential. Both profiles need three recent
reliable measurements, CPU, host GPU and duration estimates. The running job
needs a fresh reading (within eight seconds), at least 20 seconds of runtime,
and elapsed time below double the forecast. CPU/GPU must be at most 30%/35%
live and 70%/65% combined with forecasts. Nominal temperature, known disk and
swap, normal pressure and the full RAM budget are required. The scheduler
observes at least 12 seconds of stable headroom. A gap over four seconds,
a changed running job, a failed safety check or 256 MiB of swap growth resets
the observation. After both sequential jobs succeed with adequate coverage,
the same ordered profile pair may overlap for 14 days subject to a fresh
stability check. This applies to mixed or same-platform device jobs.
Manual priority changes never bypass a safety check.

## Admission

* Both MCP and CLI use the same locked admission decision. At most two managed
  jobs can run. Render jobs cannot overlap other renders or device jobs.
  Generic heavy jobs run alone. Device jobs follow the rules above.
* New admissions require normal macOS memory pressure and known VM headroom.
  After warning or critical pressure, new grants require 90 seconds of normal
  readings. CLI, MCP and dashboard share the recovery state. Another warning
  or an unknown reading restarts recovery. A delayed pre-warning sample cannot
  start the recovery clock. Live readings older than three seconds are rejected.
  CPU utilization uses per-core tick
  deltas to avoid repeated cached host counters. The queue checks all metrics
  again on each attempt.
  Serious or critical thermal state, CPU above 80% or GPU above 85% for a GPU
  job prevent new starts. Busy unmanaged Blender, FFmpeg, emulator, simulator
  or Xcode processes also delay peak jobs. Detection is best effort.
* Two builds can overlap after a two-second ramp-up at nominal temperature and
  at most 65% CPU. Pairing a build with a render or device job requires six
  seconds, nominal temperature, at most 40% CPU and known GPU at most 50%.
  At fair temperature, a build of at most 8 GiB may join a render or device
  job after a minute if CPU stays at or below 30% and GPU at or below 35%
  at admission. This requires another 2 GiB of estimated headroom.
* Parallel reservations count both full estimates, including additional observed
  growth. They must fit physical RAM minus the larger of 4 GiB or one quarter
  of physical RAM. A solo estimate is capped at half physical memory. An additional
  check uses free pages plus file-backed pages, discounting speculative overlap.
  On a 64 GiB Mac it requires 8 GiB plus half of the combined estimates. These
  thresholds always apply to parallel work. For a single job at the front
  of an idle queue the RAM estimate can delay a start only during the first
  30 seconds after submission. Time spent waiting behind other jobs counts.
  A normal pressure reading, recovery after warnings, known VM data and all
  other safety and priority checks remain required. Running jobs are never
  terminated automatically or capped.
* The first ready job wins. While a running peak job keeps another peak from
  starting, the first waiting build can use the second slot if all limits pass.
  With no running job, ordinary bypass is limited to the first 30 seconds.
  One short, learned build (up to 30 seconds and 8 GiB) may also use spare
  capacity behind a head blocked by GPU load, an external workload or mixed
  CPU/GPU limits. This exception is limited to one build per blocked head.
  A build cannot bypass a manual priority change or a ready head.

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
python3 scripts/test-engine.py
python3 scripts/test-resource-priority.py
python3 scripts/test-mcp-wait.py
python3 scripts/test-mcp-memory.py  # needs ffmpeg
python3 -B scripts/test_resource_guard.py
bash build-app.sh
python3 scripts/test-queue-setup.py
.build/debug/notchbot-resource status
.build/debug/NotchBot --resource-preview
```

The explicit `--resource-preview` flag opens the queue in the notch
without starting the session monitor. By default its controls affect live jobs.
For a disposable debug preview, set `NOTCHBOT_RESOURCE_DIR` to an empty temporary
directory for both the CLI and the preview process.

### Checking the queue helper’s memory use

Run `python3 scripts/test-wait-memory.py` after a release build to measure one
paused client for a minute using an isolated queue. This check samples the
physical footprint, including compressed memory. It never pauses the shared
queue or starts a build. Use a freshly launched helper for comparisons since
existing clients keep the binary they launched with until they exit.
