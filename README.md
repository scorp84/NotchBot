<p align="center">
  <picture>
    <source media="(max-width: 700px)" srcset="docs/media/notchbot-mobile.webp">
    <img src="docs/media/notchbot-hero.webp" width="100%" alt="NotchBot — Your agents. One smart queue. The MacBook notch shows Codex running iOS tests, with Claude’s Android tests and Grok Build’s Blender render queued.">
  </picture>
</p>

<p align="center">
  <strong>Queue builds, tests and renders right from your Mac’s notch.</strong><br>
  NotchBot checks what your Mac can handle before your agents start a heavy job.
</p>

<p align="center">
  <a href="https://github.com/scorp84/NotchBot/releases/download/v1.4.0/NotchBot-1.4.0.dmg"><img src="docs/media/download.png" alt="Download NotchBot 1.4.0 for Mac" height="42"></a>
  &nbsp;
  <a href="https://www.buymeacoffee.com/floriankall"><img src="docs/media/coffee.png" alt="Buy Me a Coffee" height="42"></a>
</p>

<p align="center">
  <strong>Notarized by Apple</strong> · Apple&nbsp;silicon&nbsp;·&nbsp;macOS&nbsp;14+<br>
  <a href="#install">Install</a> · <a href="#dashboard-tour">Dashboard</a> · <a href="#cleanup">Cleanup</a> · <a href="https://github.com/scorp84/NotchBot/releases/tag/v1.4.0">v1.4.0</a> · <a href="LICENSE">MIT</a>
</p>

## What runs next?

Codex is running iOS tests when Grok Build requests a Blender render. Claude Code needs the Android emulator. NotchBot queues both jobs so they don’t compete with the simulator.

**Shipping today?** Hover over the notch, click **2 queued** and drag the Android tests ahead of the render. The iOS tests keep running. Both waiting agents get their new positions on the next queue check.

<p align="center">
  <img src="docs/media/notchbot-queue.webp" width="780" alt="Example queue in the notch after reordering. Android release tests are first in line, ahead of the Blender render. The iOS simulator is still running.">
</p>

**Leave it on Automatic.** NotchBot checks CPU, GPU, memory pressure and temperature. Two builds can overlap when there’s room. Device tests start out sequentially. With independent device and build locks, clean measurements and a successful sequential trial, two tests can share the Mac. Renders remain exclusive with device tests. Edits, Git, lint and small tests keep moving outside the queue.

**Learn from each run.** NotchBot keeps bounded local profiles for project, job class, tool and task. A large RAM peak raises the next budget immediately. Lower estimates need three well-covered runs. Predictions include CPU, GPU when the driver exposes it, and duration. Usage compares the original budget with the measured peak and shows median and P90 wait times. [How scheduling works](docs/resource-manager.md#learning-and-warnings)

**Step away from the terminal.** The closed notch shows a live activity count, CPU use and memory pressure. An approval request takes priority. Click a finish banner to jump back to the app or terminal.

## Dashboard tour

Open **Dashboard** from the notch or menu bar. Follow a simulator test from **Activity** into **Queue**, check plan limits in **Usage**, then review old Git worktrees in **Cleanup**.

<p align="center">
<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/notchbot-dashboard.webp">
  <img src="docs/media/dashboard-tour.gif" width="100%" alt="NotchBot dashboard tour with sample data. Activity shows three agents. Queue expands an iOS test’s process tree. Usage shows RAM estimates and plan resets. Cleanup selects two eligible worktrees for review.">
</picture>
</p>

Press <kbd>⌘ F</kbd> to filter the current view. Click a tab name below for a still image.

| Shortcut | View | What you can check |
| --- | --- | --- |
| ⌘1 | [**Activity**](docs/media/notchbot-dashboard.webp) | See five minutes of CPU, GPU and RAM readings alongside each project’s jobs. |
| ⌘2 | [**Queue**](docs/media/dashboard-queue.webp) | Expand a running job to inspect its processes. Reorder waiting jobs or pause new starts. |
| ⌘3 | [**Usage**](docs/media/dashboard-usage.webp) | Check plan limits, reset times, recent memory peaks and RAM estimates. |
| ⌘4 | [**Cleanup**](docs/media/dashboard-cleanup.webp) | Compare disk usage by project and see which Git worktrees qualify for removal. |

## Cleanup

Cleanup also shows memory used by running simulators, emulators and build services. After ten quiet minutes, the notch can suggest a device review. You decide whether to keep it running or confirm shutdown. [See the safety checks](docs/resource-manager.md#devices-and-build-services).

Finished a feature and merged the branch? Its Git worktree can still take up gigabytes. Open **Cleanup** with <kbd>⌘ 4</kbd> to see where that space went. Scans are read-only.

![Cleanup showing six sample worktrees grouped by project. Two are eligible, two need review and two are protected.](docs/media/dashboard-cleanup.webp)

1. **Find a project.** Click a chart segment or a bar to filter the list. Choose **Why?** on a worktree to see the checks behind its status.
2. **Review the paths.** Select eligible worktrees and click **Review**. Check ignored files carefully. Git can’t restore them.
3. **Choose whether to back up.** ZIP backups are off by default. If enabled, NotchBot verifies each archive before removing its worktree. A failed backup leaves that worktree in place.

Nothing is removed until you confirm. The branch and commits stay in Git. [Read the eligibility checks and recovery steps](docs/resource-manager.md#manual-cleanup).

## Install

[Download the signed and notarized DMG](https://github.com/scorp84/NotchBot/releases/latest) and drag **NotchBot** into **Applications**, or install the same Apple silicon build with Homebrew.

```bash
brew tap scorp84/notchbot https://github.com/scorp84/NotchBot
brew install --cask scorp84/notchbot/notchbot
```

Requires macOS 14 or later. On a display without a notch, NotchBot sits in the menu bar. Drag it along the top edge to move it, or release near the center to snap it back.

<details>
<summary><strong>Build from source, including on Intel Macs</strong></summary>

Install Xcode or the Command Line Tools, then run

```bash
git clone https://github.com/scorp84/NotchBot.git
cd NotchBot
bash build-app.sh
open dist/NotchBot.app
```

Local builds are ad-hoc signed. If macOS asks for confirmation, right-click the app and choose **Open**.

</details>

<details>
<summary><strong>Upgrade to 1.4.0 and manage automatic updates</strong></summary>

On 1.1.1 or later, choose **Check and Install Updates** in the gear menu or let the app update when the queue is idle. Earlier versions can upgrade via Homebrew or the DMG. To refresh existing integrations, open **Set Up Agent Queue…**, select your agents, choose **Apply Queue Settings** and restart those agents.

Automatic updates default to on for Apple silicon installations at `/Applications/NotchBot.app` or `~/Applications/NotchBot.app`. The app needs write access to its installation folder. Turn off **Automatic Updates** in the gear menu at any time.

NotchBot checks the DMG digest against GitHub, verifies the Developer ID of the image and app, and checks the bundle ID, version, macOS requirement and Gatekeeper assessment. It swaps app bundles atomically and restores the previous version if macOS refuses to launch the new one. Agent configuration stays separate. The updater stops when you quit NotchBot.

</details>

## Set up the resource queue

**Built-in integrations** cover Claude Code, Codex and Grok Build Desktop.

1. Choose **Connect Agents** on first launch, or open **Set Up Agent Queue…** from the gear menu.
2. Select the agents that should share the queue. NotchBot backs up their settings before installing hooks, instructions, a skill and a local MCP server.
3. Restart the selected agents. In Codex, review the two new entries in `/hooks`.

**Using another agent?** It can submit jobs through the [CLI wrapper](docs/resource-manager.md#agent-workflow) or reserve a slot through [local MCP](docs/resource-manager.md#mcp-integration). You’ll see its jobs in the queue. Automatic session tracking and approval alerts require a built-in integration.

Queue setup requires Python 3.9 or later from Xcode or the Command Line Tools. You can use the activity monitor without setting up the queue.

<details>
<summary><strong>Connection settings, custom scripts and disconnecting</strong></summary>

<p align="center">
  <img src="docs/media/queue-setup.png" width="468" alt="Resource Queue settings with hooks installed for Codex, Claude Code and Grok Build">
</p>

Hooks catch common commands. For custom scripts, wrap the whole job with `~/.local/bin/notchbot-resource run`. Native tools can reserve a slot over MCP. [CLI examples and MCP setup](docs/resource-manager.md#agent-workflow)

Before uninstalling, select the connected agents and choose **Disconnect Selected…** from the ellipsis menu. The shared helper and queue history remain.

</details>

## Private by default

NotchBot keeps session data, prompts, commands and queue history on your Mac. **No account, no telemetry.** Update checks contact GitHub for public release metadata and downloads.

<details>
<summary><strong>What NotchBot reads and stores</strong></summary>

| Agent | Local activity source | Setup for monitoring |
| --- | --- | --- |
| Claude Code, CLI and desktop Code tab | `~/.claude/sessions` and the transcript tail | None |
| Claude approvals | Notification hook in `~/.claude/settings.json` | Choose **Show Claude approvals** |
| Codex, desktop and CLI | `~/.codex/sessions` rollout files and `session_index.jsonl` | None |
| Grok Build Desktop | Desktop hooks → `~/.notchbot/notchbot-hook` → `~/.notchbot/events.jsonl` | Choose **Connect Grok Build** once |

Monitoring connections preserve your existing hooks and settings and leave a `.notchbot-backup` beside the edited file. The menu-bar ✦ controls sounds, finish banners and launch at login.

Usage comes from local Claude and Codex snapshots. When available, the local CodexBar display snapshot also supplies plan windows, including Grok Build. NotchBot doesn’t call provider APIs.

NotchBot rotates its local event log at 5 MB. Optional queue setup installs `~/.local/bin/notchbot-resource` and stores its guard, backups and job history in `~/.notchbot/`. Backups in `~/.notchbot/backups/` can contain private agent settings. Keep them private.

</details>

<details>
<summary><strong>Development and release commands</strong></summary>

```bash
swift build -c release
.build/release/NotchBot --dump          # print every session the monitors can see
open dist/NotchBot.app --args --show    # open the tray
open dist/NotchBot.app --args --dashboard
open dist/NotchBot.app --args --peek    # play the finish banner
bash scripts/make-dmg.sh                # pack dist/NotchBot.app into a disk image
bash scripts/release-notarized.sh 1.4.0 # Developer ID signature, notarize, staple
```

`release-notarized.sh` needs `NOTCHBOT_NOTARY_PROFILE`, a `notarytool` keychain profile for the Developer ID. Publishing the stapled image moves the Homebrew cask on `main` to that build.

```bash
gh release create v1.4.0 \
  dist/NotchBot-1.4.0.dmg \
  dist/NotchBot-1.4.0.dmg.sha256 \
  --title "NotchBot 1.4.0" \
  --generate-notes
```

The notch silhouette follows the same language as [NotchKit](https://github.com/aishwaryaashok14/notch-kit) (MIT).

</details>

---

<p align="center">
  <a href="LICENSE">MIT</a> · Made by <a href="https://github.com/scorp84">Florian Kall</a> · <a href="https://github.com/scorp84/NotchBot/stargazers">Star NotchBot</a> · <a href="https://www.buymeacoffee.com/floriankall">Buy me a coffee</a>
</p>
