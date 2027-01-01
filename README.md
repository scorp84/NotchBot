<p align="center">
  <img src="docs/media/notch.gif" width="760" alt="NotchBot in the MacBook notch while agents are working: Claude, Codex and Cursor on the left, a live wave and the count on the right">
</p>

<h1 align="center">NotchBot</h1>

<p align="center">
  <strong>Your coding agents, living in the notch.</strong><br>
  Track Claude Code, Codex and Cursor, and decide which heavy job goes next on your Mac.
</p>

<p align="center">
  <a href="https://github.com/scorp84/NotchBot/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/scorp84/NotchBot?style=flat&label=stars&color=black"></a>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-black">
  <img alt="Notarized" src="https://img.shields.io/badge/notarized-Developer%20ID-black">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

<p align="center">
  <a href="https://www.buymeacoffee.com/floriankall"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="44"></a>
</p>

You start three agents, switch back to your own work, and find out twenty minutes later that one of them has been sitting on an approval the whole time.

NotchBot watches the session files those tools already write, and puts the answer where your eyes already are.

## New in [1.2.0](https://github.com/scorp84/NotchBot/releases/tag/v1.2.0)

- **Manage the queue from the notch.** Hover to see agent activity and jobs by project. Click **Queue** or a waiting job to change the order. Click **Activity** to return.
- **See where your Mac’s resources go.** Open **Dashboard** to follow CPU, GPU and memory use, inspect a running job’s processes and check plan reset times.
- **Get better RAM estimates.** After three qualifying runs, the queue uses recent memory peaks for the same project, job class and tool to estimate what the next run needs.
- **Review old Git worktrees.** **Cleanup** shows disk usage and explains which worktrees qualify for removal. You choose what to remove and whether to make a ZIP backup. [Read the cleanup checks](docs/resource-manager.md#manual-cleanup).

**Upgrading?** Version 1.1.1 can update automatically when the queue is idle. On older versions, [install 1.2.0](#install). To refresh the queue helper and MCP instructions, open **Set Up Agent Queue…**, choose **Apply Queue Settings** and restart the selected agents.

## One queue for your Mac

A Blender render is next in line, but you need the Android UI tests to sign off a release.
Open **Queue** and drag the tests above the render, or click **Move to top**.
Both agents get their new positions on the next queue check. Anything already running keeps going.

<p align="center">
  <img src="docs/media/resource-queue.png" width="488" alt="NotchBot Resources with release tests moved from second to first, ahead of the Blender render">
</p>

- **See what’s busy.** Check CPU, GPU, RAM, memory pressure and thermal state, alongside running jobs and the reason each waiting job is held.
- **Keep coding.** Edits, Git, lint and small tests stay outside the queue. Two builds can overlap, and a build can run alongside a render or device test when there’s room.
- **Protect shared memory.** NotchBot checks macOS memory pressure and estimates available unified memory before starting work. Renders and simulator or emulator tests take turns.
- **Pause new starts.** Reorder the waiting list while current jobs finish. Resume when you’re ready.
- **Choose your agents.** [Set up the queue](#set-up-the-resource-queue) for one or more agents on first launch or from the gear menu. The installer backs up existing settings.
- **Move the tray.** Drag it along the top edge of the screen. Release near the center to snap it back to the notch.

## What you get

**While they work.** A coral wave and a count show active sessions. The other
side shows CPU use and a memory-pressure indicator. Approval requests and
recent completions take priority over the wave.

**When one finishes.** Click the banner to jump back to the app or terminal.
The menu lets you turn off finish banners and sounds.

**Dashboard.** Click **Dashboard** in the notch or **Show Dashboard** in the
menu bar. Switch between **Activity** (⌘1), **Queue** (⌘2), **Usage** (⌘3) and **Cleanup** (⌘4).
Use ⌘F to filter the current view. Click a running job in Activity to inspect
its process tree. Usage shows local plan windows, reset times and the age of
the latest reading.

The menu-bar ✦ icon turns sounds, the finish banner, and launch-at-login on or off.

## Install

macOS 14 or later. A notched MacBook is the home it was built for. On a display without a notch it sits as a pill in the menu bar.

The app stays MIT. The disk image and the Homebrew cask install that same notarized build. Both are Apple silicon. On an Intel Mac, build from source.

**Download.** Open the latest image on [GitHub Releases](https://github.com/scorp84/NotchBot/releases/latest) and drag NotchBot into Applications. Apple has notarized that image, so Gatekeeper opens it.

**Homebrew.**

```bash
brew tap scorp84/notchbot https://github.com/scorp84/NotchBot
brew install --cask scorp84/notchbot/notchbot
```

**From source.** Needs Xcode or the Swift command-line tools.

```bash
git clone https://github.com/scorp84/NotchBot.git
cd NotchBot
bash build-app.sh
open dist/NotchBot.app
```

A build from source is ad-hoc signed. The first launch of that copy needs a nudge from Gatekeeper. Right-click NotchBot, choose **Open**, then **Open** again.

```bash
xattr -dr com.apple.quarantine dist/NotchBot.app
```

## App updates

Automatic updates are on by default for Apple silicon installations at
`/Applications/NotchBot.app` or `~/Applications/NotchBot.app`. Use the gear
menu to turn off **Automatic Updates** or choose **Check and Install Updates**.
The app needs write access to its installation folder. No background service runs
when NotchBot is closed.

NotchBot checks the DMG digest against GitHub, verifies the Developer ID of the
image and app, and checks the bundle ID, version, macOS requirement and Gatekeeper
assessment. It exchanges the app bundles atomically and restores the previous
version if macOS refuses to launch the new one. Agent configuration stays separate.

## Set up the resource queue

Open NotchBot after installing or upgrading. If it detects an agent, the first
launch offers **Connect Agents**. Choose Codex, Claude Code or Cursor.
You can also open **Set Up Agent Queue…** from the gear menu at any time.

<p align="center">
  <img src="docs/media/queue-setup.png" width="468" alt="Resource Queue settings for Codex, Claude Code and Cursor with hooks installed">
</p>

The optional setup needs Python 3.9 or later from Xcode or Command Line Tools.
It adds queue hooks, global instructions, a skill and a local MCP server for each
selected agent. Existing files are backed up under `~/.notchbot/backups/`.
Restart the agents. In Codex, review the two new entries in `/hooks`.

Hooks catch common commands. For custom scripts, wrap the whole job with
`~/.local/bin/notchbot-resource run`. Native tools can reserve a slot over MCP.
With the project and tool specified, NotchBot uses matching CLI and MCP runs
to estimate RAM across agents. It learns from observed or tool-reported peaks
after three successful, measured runs.
See the [examples and scheduling rules](docs/resource-manager.md).

Before uninstalling, select the connected agents and choose **Disconnect Selected…**
from the ellipsis menu to remove their integrations. The shared helper and queue history remain.

## What it watches

| Agent | Where the signal comes from | Setup |
|---|---|---|
| Claude Code, CLI and the desktop Code tab | `~/.claude/sessions` for live busy / idle, plus the transcript tail for the current step | None |
| Claude approval prompts | A Notification hook in `~/.claude/settings.json` | **Show Claude approvals** in the tray or the menu |
| Codex, desktop and CLI | `~/.codex/sessions` rollout files and `session_index.jsonl` | None |
| Cursor, the IDE and cursor-agent | Cursor hooks → `~/.notchbot/notchbot-hook` → `~/.notchbot/events.jsonl` | **Connect Cursor** once |

Connecting only adds NotchBot’s own entries. Your existing hooks and settings stay, and the file it edits gets a `.notchbot-backup` beside it.

Usage comes from local Claude and Codex snapshots. When available, the local CodexBar display snapshot also supplies plan windows, including Cursor. NotchBot does not call provider APIs.

## Private by default

Sessions, prompts, commands and queue data stay on your Mac. NotchBot has no
account or telemetry. Update checks contact GitHub for public release metadata
and downloads. NotchBot rotates its local event log at 5 MB. Optional queue setup installs
`~/.local/bin/notchbot-resource` and stores its guard, backups and job history
in `~/.notchbot/`. Backups can contain private agent settings. Keep them private.

## Hacking on it

```bash
swift build -c release
.build/release/NotchBot --dump          # print every session the monitors can see
open dist/NotchBot.app --args --show    # open the tray
open dist/NotchBot.app --args --dashboard
open dist/NotchBot.app --args --peek    # play the finish banner
bash scripts/make-dmg.sh                # pack dist/NotchBot.app into a disk image
bash scripts/release-notarized.sh 1.2.0 # Developer ID signature, notarize, staple
```

`release-notarized.sh` needs `NOTCHBOT_NOTARY_PROFILE`, a `notarytool` keychain profile for the Developer ID. Publishing the stapled image moves the Homebrew cask on `main` to that build.

```bash
gh release create v1.2.0 \
  dist/NotchBot-1.2.0.dmg \
  dist/NotchBot-1.2.0.dmg.sha256 \
  --title "NotchBot 1.2.0" \
  --generate-notes
```

The notch silhouette follows the same language as [NotchKit](https://github.com/aishwaryaashok14/notch-kit) (MIT).

## License

[MIT](LICENSE) © 2026 [Florian Kall](https://github.com/scorp84)

<p align="center">
  If NotchBot catches one forgotten approval, star the repo.<br>
  If it catches ten, <a href="https://www.buymeacoffee.com/floriankall">buy me a coffee</a>.
</p>

<p align="center">
  <a href="https://www.buymeacoffee.com/floriankall"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="44"></a>
</p>
