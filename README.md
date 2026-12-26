<div align="center">

<img src="design/app-icon/gas-station.svg" alt="Dilated app icon" width="112">

<h1 id="dilated">Dilated</h1>

**Keeps your Mac awake. A native macOS 26 menu bar app for Apple Silicon.**

Timed holds, triggers, a CLI for agents, and an opt-in closed-lid mode.

</div>

<p align="center">
  <a href="https://dilated.app/download/file"><img src="https://img.shields.io/badge/version-2.5.0-2ea44f" alt="Version 2.5.0"></a>
  <a href="https://dilated.app/"><img src="https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&amp;logoColor=white" alt="macOS 26 or later"></a>
  <a href="https://dilated.app/"><img src="https://img.shields.io/badge/Apple_Silicon-arm64-000000?logo=apple&amp;logoColor=white" alt="Apple Silicon"></a>
  <a href="https://github.com/CodesWhat/dilated/releases"><img src="https://img.shields.io/github/v/release/CodesWhat/dilated?include_prereleases" alt="Latest release"></a>
  <a href="https://codecov.io/gh/CodesWhat/dilated/branch/main"><img src="https://codecov.io/gh/CodesWhat/dilated/branch/main/graph/badge.svg" alt="Coverage"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License MIT"></a>
</p>

<hr>

<h2 align="center">Contents</h2>

- [Documentation](#documentation)
- [Quick Start](#quick-start)
- [Why Dilated](#why-dilated)
- [Features](#features)
- [Privacy and Permissions](#privacy-and-permissions)
- [Build and Contribute](#build-and-contribute)
- [Support](#support)
- [Community and Support](#community-and-support)
- [Star History](#star-history)
- [CodesWhat Ecosystem](#codeswhat-ecosystem)
- [License](#license)

<hr>

<h2 align="center" id="documentation">Documentation</h2>

| Resource | Link |
| --- | --- |
| Website | [dilated.app](https://dilated.app/) |
| Download | [dilated.app/download/file](https://dilated.app/download/file) |
| Installation and removal | [docs/INSTALLATION.md](docs/INSTALLATION.md) |
| Automation (CLI, URLs, AppleScript, Shortcuts, triggers) | [docs/AUTOMATION.md](docs/AUTOMATION.md) |
| Architecture | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Release procedure | [docs/RELEASING.md](docs/RELEASING.md) |
| Third-party notices | [docs/THIRD-PARTY.md](docs/THIRD-PARTY.md) |
| Releases | [github.com/CodesWhat/dilated/releases](https://github.com/CodesWhat/dilated/releases) |

<hr>

<h2 align="center" id="quick-start">Quick Start</h2>

Dilated needs **macOS 26 or later on Apple Silicon**. The current release is 2.5.0.

1. Download the signed, notarized DMG from [dilated.app](https://dilated.app/download/file).
2. Open the DMG, drag Dilated to Applications and open it.
3. Click Dilated in the menu bar, open **Keep awake for** and select a duration.

<img src="docs/screenshots/menu.png" alt="Dilated menu with Keep Awake, Keep awake for, When holds finish and Why is my Mac awake?" width="217">

Prefer Homebrew? `brew install --cask codeswhat/tap/dilated` installs the same build.

A Mac App Store version isn't available yet. The direct download above is the current build.

Closed-lid mode needs a narrow sudo rule that you install once with an administrator password. The [installation guide](docs/INSTALLATION.md) covers setup, crash recovery, updates and removal.

> [!IMPORTANT]
> **AppleScript users:** the dictionary changed in 2.0.0, so recompile your scripts with the new command names (see the [changelog](CHANGELOG.md)).

<hr>

<h2 align="center" id="why-dilated">Why Dilated</h2>

Sometimes a Mac needs to stay awake: a long build, a download, a backup, an agent working through a task. Dilated does that from the menu bar, and the [website](https://dilated.app/) has an interactive preview of the menu. You can hold for a set time or until you stop it, let a trigger do it when a condition is true, or call it from a script.

Use **End** to release one hold. **Stop all & pause automation** ends all app-managed holds and pauses automation until you resume it. You can still start a new manual timer.
A [standalone `dilated run`](docs/AUTOMATION.md#standalone-runs) can keep your Mac awake until its next refresh. Stopping a hold leaves the command running.

In **Settings → Battery and safety**, choose whether to stop when the Mac sleeps, the screen locks, you switch users or you unplug the Mac. On the **Awake** page, choose **Refresh** to update the list of other apps asking macOS to stay awake, or open **History** to see why a hold ended.

![The Awake page during a two hour timer, with 1h 59m left, the duration buttons and the timer listed under what's keeping the Mac awake.](docs/screenshots/awake.png)

<details>
<summary>See Triggers, Agents, History, Battery and safety and Keep awake</summary>

The **Triggers** page lets you add rules that keep the Mac awake while their conditions match.

![The Triggers page with four example rules for a video export, studio hours, presenting and a nightly backup that's turned off.](docs/screenshots/triggers.png)

The **Agents** page sets up coding agents so the Mac stays awake while they work.

![The Agents page with Claude Code and Codex set up and the other agents showing Set up buttons.](docs/screenshots/agents.png)

**History** shows how long your Mac was kept awake and why each session ended.

![The History page with totals for the last 7 days, a bar for each day and today's sessions.](docs/screenshots/history.png)

**Settings → Battery and safety** sets when to let the Mac sleep: a low battery, the optional heat stop, Low Power Mode and the stop conditions. The **Low Power Mode is on** switch reads as the reverse of an override: on means the Mac may sleep.

![The Battery and safety settings, with a battery level menu and switches for heat, Low Power Mode, sleep, switching users, screen lock and unplugging.](docs/screenshots/battery-and-safety.png)

**Settings → Keep awake** sets the default duration and whether the display can sleep during a hold.

![The Keep awake settings, with the default duration, duration presets, mouse jiggler, display sleep and screen saver options.](docs/screenshots/keep-awake.png)

</details>

<hr>

<h2 align="center" id="features">Features</h2>

| Area | What it does |
| --- | --- |
| **Holds and timers** | Timed and indefinite awake holds from the menu. Type `2h30` or `until 5pm` in the menu, CLI or Shortcuts. Downloads can drive a hold too: choose **While a file downloads…** or **While a folder downloads…**, with 5 to 3600 seconds of inactivity before it ends. |
| **Display sleep** | Choose whether the display may sleep during a hold. |
| **Mouse jiggler** | Direct download only. During a hold, turn it on in **Settings → Keep awake** to move the pointer one pixel and back after a minute of inactivity. It can delay automatic screen locking. |
| **Guards** | A battery limit (ignored on AC by default, configurable in **Settings → Battery and safety**) and Low Power Mode guards. **Start Anyway** overrides the limit for one hold. An optional heat stop, off by default, ends every hold at serious thermal pressure and has no override. Closed-lid has its own safety limits. |
| **Menu bar** | Four bundled glyphs, or your own static PNG icons (up to 512 × 512 pixels and 2 MB, separate idle image optional). Optional compact, clock or end-time text, with seconds shown or hidden, 12/24-hour choice and small or standard size. Indefinite holds show ∞. |
| **Triggers** | Named rules that keep the Mac awake while all their conditions match. Conditions: running or frontmost apps, processes, schedules, power, displays, network identity, Wi-Fi SSIDs, mounted volumes, USB and paired Bluetooth devices, selected audio output, camera or microphone in use, audio playing, SSH or Screen Sharing sessions, events on your calendars, CPU load, idle time and aggregate network or disk throughput. Any condition can be flipped to match when it isn't true. Dwell and grace delays. Edit weekly schedules with the grid or precise time fields. |
| **Agent setup** | Set up, check and remove hooks for Claude Code, Codex, OpenCode, Gemini CLI, Copilot CLI, Cursor and Grok Build CLI on the Agents page. The direct download [shows when agents need input](docs/AUTOMATION.md#agent-activity) and can release a waiting agent’s hold. Stop pauses automation until Resume. Process-and-CPU presets for Claude Code, Codex and OpenCode are a fallback if you don't install their hooks. |
| **Preferences file** | Export timer and appearance choices, then preview them before applying on another Mac. Local safety policy, automation, files, active holds and Stop state stay unchanged. |
| **Why is my Mac awake?** | Shows Dilated’s awake reasons and the processes asking macOS to stay awake. Refreshes on open or when you choose Refresh. Other apps’ assertions are read-only. |
| **Automation** | URL scheme, AppleScript, [Shortcuts actions](docs/AUTOMATION.md#shortcuts-actions) to start, extend or stop holds, check status and set closed-lid mode and a `dilated` CLI. The CLI covers `on`, `off`, `status`, `run -- <command>` and renewable agent holds (`hold`, `release`). Configurable global shortcuts. |
| **When holds finish** | Once the last hold ends, sleep, turn off the display, start the screen saver or, in the direct download, [lock the screen](docs/AUTOMATION.md#when-holds-finish). |
| **Event actions** | [Run a Shortcut or your own script](docs/AUTOMATION.md#event-actions) when a hold starts or ends, closed-lid mode stops or, in the direct download, an agent finishes. |
| **Keep drives awake** | Opt-in, in **Settings → Drives**. Writes a small hidden file to selected volumes at an interval you choose (30 to 3600 seconds) so they don't idle. It doesn't wake a sleeping Mac. |
| **Closed-lid mode** | Keeps the Mac running with the lid closed, through a sudo rule that lets Dilated run only `pmset -a disablesleep 0` and `1`. Admin accounts only. The direct download checks for interrupted sessions at login. A closed-lid trigger has to be turned on again each app run. The direct download can also start the screen saver when the lid closes. |
| **Feedback** | Optional banners and sounds are off by default. [Expiry warnings](docs/AUTOMATION.md#expiry-warnings) let you add 15 minutes or an hour, or end the timer. Local history and statistics. Turn on **Record sleep and wake** on the History page to see what Dilated was keeping awake and why macOS slept or woke. |
| **Languages** | English and German. Dilated follows your Mac's language, or pick one for it in **System Settings → General → Language & Region**. The CLI and AppleScript descriptions are English only. |

The [automation reference](docs/AUTOMATION.md) has every command, trigger condition and safety rule.

Since beta.13, macOS 26 Control Center includes a **Keep Awake** toggle. On starts a
15-minute hold if none is active. Repeated On requests keep the existing deadline.
Off stops all app-managed holds and pauses automation. On still works while paused,
and automation stays paused until you choose **Resume automation** in Dilated.

There's also a **Keep Awake** desktop widget in small and medium. It counts down to
the end time, starts a 15-minute hold and stops the same way the control does.

<hr>

<h2 align="center" id="privacy-and-permissions">Privacy and Permissions</h2>

- **Location** is requested only to match the Wi-Fi network names you choose for triggers. Dilated doesn't request or record your geographic location.
- **Calendars** is used only for the calendar event trigger condition. It needs full access because macOS has no read-only times option. Dilated uses event times and skips events that are cancelled or that you declined. It doesn't store anything beyond whether a rule matches.
- **Accessibility** lets the direct build move the pointer. Dilated requests access only when you turn on **Mouse jiggler**. [How it works](docs/AUTOMATION.md#mouse-jiggler).
- **Bluetooth** is used only to match paired devices you choose for triggers. It doesn't scan for nearby devices or change their connections.
- **Closed-lid mode** needs the sudo rule at `/private/etc/sudoers.d/dilated`. Confirm normal sleep before removing it. Follow the [removal steps for your edition](docs/INSTALLATION.md#remove-dilated). If Dilated crashes, a watchdog restores sleep within seconds. If a restart interrupts that cleanup, a background item in the direct download checks for the leftover session at your next login and restores normal sleep. If you've disabled its background item, open Dilated to check sleep.
- **Notifications** are requested only when you enable banners.
- **Files** like a download watch or a Keep drives awake volume are accessed through your selection. Two things don't use a file picker. The direct download reads coding tools' hook and plugin files to show their status on the Agents page, and changes them only when you set up, repair or remove hooks, or prepare to uninstall. Event actions, in both editions, list and run files in Dilated's scripts folder.

History and statistics stay on your Mac. The only network use in the app code is Sparkle's update check against `dilated.app`. From 1.1.0, Sparkle asks on the second launch whether to check automatically, and until you say yes it only checks when you choose Check for Updates. Versions 1.0.1 and earlier have automatic checks off and don't show that prompt. There's no analytics code in it.

<hr>

<h2 align="center" id="build-and-contribute">Build and Contribute</h2>

Build the local app with `bash scripts/build-app.sh`, then open `build/Dilated.app`. This is a development build, not a notarized release. The script uses ad-hoc signing by default, and `DILATED_SIGN_IDENTITY` can select an installed signing identity. Xcode and XcodeGen are required. Real Shortcuts execution needs a developer-signed build on the tested Mac. An ad-hoc build can show up in the action catalog but fail to run.

`bash scripts/build-app.sh debug --verify` stops the running dev copy, rebuilds it, launches it and reports its PID. It refuses alternate output paths and waits for other Dilated copies to be quit first. Add `--logs` to stream app logs for five minutes after launch.

Set up the commit hooks once per clone:

```sh
brew install lefthook gitleaks && lefthook install
```

Run the checks with `bash scripts/verify.sh`. You need Xcode, XcodeGen, Python 3, Ruby and Node.js 26. It runs Swift tests, release packaging checks (including an isolated app build and launch), website tests, and formatting and syntax checks. CI uses the same entry point. After building the bundle, `python3 scripts/smoke-test.py` runs the bounded app and CLI integration check with disposable state.

The `UI Smoke` workflow builds the app and drives it with XCUITest (`UITests/`): the status item, its menu, the Settings window and Quit. It runs on `macos-26` for pull requests to `main` and `dev/m2` and for manual runs. When this repository promotes `dev/m2` to `main`, the workflow also builds and tests the app on `xcode-27`. UI smoke isn't a required check. The tests launch `build/Dilated.app` with a disposable `DILATED_STATE_DIR` and onboarding marked complete, so they don't reach the closed-lid permission, login-item or update prompts. They take over the menu bar, so they run in CI only. To run them by hand on a machine you aren't using, build the app, then:

```sh
xcodegen generate --spec UITests/project.yml --project /tmp/dilated-ui-smoke
xcodebuild test -project /tmp/dilated-ui-smoke/DilatedUITests.xcodeproj -scheme DilatedSmokeUITests \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
```

The package app product and internal executable are named `DilatedApp` so they don't collide with the `dilated` CLI on case-insensitive macOS filesystems. The app users see is Dilated.

<hr>

<h2 align="center" id="support">Support</h2>

Dilated is free and open source. If it saves you time, you can support it on [GitHub Sponsors](https://github.com/sponsors/CodesWhat) or [donate directly](https://codeswhat.com/support).

<hr>

<h2 align="center" id="community-and-support">Community and Support</h2>

Open an [issue](https://github.com/CodesWhat/dilated/issues) for bugs. Include the Dilated and macOS versions and steps to reproduce. Report security problems through GitHub's [private vulnerability reporting](https://github.com/CodesWhat/dilated/security/advisories/new), not in a public issue.

<hr>

<h2 align="center" id="star-history">Star History</h2>

<div align="center">
  <a href="https://www.star-history.com/#CodesWhat/dilated&Date">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=codeswhat/dilated&type=date&legend=top-left&theme=dark" />
      <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=codeswhat/dilated&type=date&legend=top-left" />
      <img src="https://api.star-history.com/chart?repos=codeswhat/dilated&type=date&legend=top-left" alt="Star history chart for CodesWhat/dilated" width="600" />
    </picture>
  </a>
</div>

<hr>

<h2 align="center" id="codeswhat-ecosystem">CodesWhat Ecosystem</h2>

<table>
  <tr><th>Tool</th><th>Role</th></tr>
  <tr><td><b>dilated</b></td><td>Keeps your Mac awake. Menu bar app with triggers and a CLI</td></tr>
  <tr><td><a href="https://github.com/CodesWhat/mouthtype"><b>mouthtype</b></a></td><td>Local dictation for Mac. Hold Fn, speak, release to paste</td></tr>
  <tr><td><a href="https://github.com/CodesWhat/drydock"><b>drydock</b></a></td><td>Container update monitoring, web UI and notification engine</td></tr>
  <tr><td><a href="https://github.com/CodesWhat/portwing"><b>portwing</b></a></td><td>Remote Docker agent, secure socket-level access from Drydock or standalone</td></tr>
  <tr><td><a href="https://github.com/CodesWhat/sockguard"><b>sockguard</b></a></td><td>Docker socket proxy, default-deny allowlist filter protecting the socket</td></tr>
</table>

Dilated and Mouthtype are the two desktop apps here. The other three tools are for Docker hosts.

<hr>

<h2 align="center" id="license">License</h2>

Dilated is licensed under [MIT](LICENSE). Dependencies have their own terms, recorded in [docs/THIRD-PARTY.md](docs/THIRD-PARTY.md).

[CodesWhat](https://codeswhat.com): small, sharp tools from one developer and a lot of agents.

<div align="center">
  <a href="#dilated">Back to top</a>
</div>
