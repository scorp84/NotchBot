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

<p align="center">
  <img src="docs/media/tray.gif" width="720" alt="The notch tray open on plan usage: Claude at 81% of the weekly window, Codex at 36%, with live sessions underneath">
</p>

## New in [1.1.1](https://github.com/scorp84/NotchBot/releases/tag/v1.1.1)

- **Automatic updates.** NotchBot checks GitHub Releases daily and installs the latest stable build when the queue is empty. A paused queue, running jobs, waiting jobs and an open setup window postpone the restart.
- **Fewer agent calls.** Codex, Claude Code and Cursor can wait locally for up to 50 seconds per MCP request. Reordering still works while they wait.
- **Clearer setup.** The new Resource Queue window shows which agents have hooks installed. Select agents to connect or refresh their setup. The ellipsis menu holds the disconnect action.

Already on 1.1.0? [Install 1.1.1](#install) once, then open **Set Up Agent Queue… → Apply Queue Settings** and restart the selected agents to enable long polling.

## One queue for your Mac

A Blender render is next in line, but you need the Android UI tests to sign off a release.
Open **Resources** and drag the tests above the render, or click **Move to front**.
Both agents get their new positions on the next queue check. Anything already running keeps going.

<p align="center">
  <img src="docs/media/resource-queue.png" width="488" alt="NotchBot Resources with release tests moved from second to first, ahead of the Blender render">
</p>

- **See what’s busy.** Check CPU, GPU, memory pressure and temperature, alongside running jobs and the reason each waiting job is held.
- **Keep coding.** Edits, Git, lint and small tests stay outside the queue. Two builds can overlap, and a build can run alongside a render or device test when there’s room.
- **Protect shared memory.** NotchBot checks macOS memory pressure and estimates available unified memory before starting work. Renders and simulator or emulator tests take turns.
- **Pause new starts.** Reorder the waiting list while current jobs finish. Resume when you’re ready.
- **Choose your agents.** [Set up the queue](#set-up-the-resource-queue) for one or more agents on first launch or from the gear menu. The installer backs up existing settings.
- **Move the tray.** Drag it along the top edge of the screen. Release near the center to snap it back to the notch.

## What you get

**While they work.** A mark for each agent on the left wing of the notch. Claude hops, Codex turns, Cursor tilts, and a light sweeps the bottom edge for as long as something is busy. The right wing shows a live wave and, when more than one agent is going, the count.

**When one needs you.** An amber bell, a pulsing ring, and a banner that stays up. This is the whole point. Permission prompts and questions stop being something you discover later.

**When one finishes.** The notch drops a small banner — *Claude finished · 4m 12s* — and plays a soft sound. Click it to jump straight back into that app, or the terminal running it.

**How much plan is left.** Hover and the meters sit above the sessions. Claude shows the weekly window and the 5-hour window. Codex shows its window, the plan name, and any credit balance the app already recorded. The bar keeps the agent’s color, turns amber past 75%, and red past 90%. Once a limit is that hot and nothing more urgent is going on, the percentage shows in the notch itself.

**When you hover.** Every session under those meters: title, project, the live step (`$ swift test`, `Editing Login.swift`, `Thinking…`), elapsed time, Codex sub-agents, and today’s finished count. Click a row to focus that session.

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

The meters are read from the snapshots Claude and Codex already keep locally (`~/.claude.json`, Codex `rate_limits` events). Cursor has no local usage file, so it doesn’t get a meter. Nothing here calls their APIs.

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
