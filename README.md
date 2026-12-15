<div align="center">

<img src="design/app-icon/gas-station.svg" alt="Dilated app icon" width="112">

<h1 id="dilated">Dilated</h1>

**Keeps your Mac awake. A native macOS 26 menu bar app for Apple Silicon.**

Timed holds, triggers, a CLI for agents, and an opt-in closed-lid mode.

</div>

<p align="center">
  <a href="https://dilated.app/download/file"><img src="https://img.shields.io/badge/version-2.1.2-2ea44f" alt="Version 2.1.2"></a>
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

Dilated needs **macOS 26 or later on Apple Silicon**. The current release is 2.1.2.

1. Download the signed, notarized DMG from [dilated.app](https://dilated.app/download/file).
2. Open the DMG, drag Dilated to Applications and open it.
3. Pick **Keep awake for** from the menu bar item.

<img src="docs/screenshots/menu.png" alt="Dilated menu with Keep Awake, Keep awake for and Why is my Mac awake?" width="222">

Prefer Homebrew? `brew install --cask codeswhat/tap/dilated` installs the same build.

A Mac App Store version isn't available yet. The direct download above is the current build.

Closed-lid mode needs a narrow sudo rule that you install once with an administrator password. The [installation guide](docs/INSTALLATION.md) covers setup, crash recovery, updates and removal.

> [!IMPORTANT]
> **AppleScript users:** the dictionary changed in 2.0.0, so recompile your scripts with the new command names (see the [changelog](CHANGELOG.md)).

<hr>

<h2 align="center" id="why-dilated">Why Dilated</h2>

Sometimes a Mac needs to stay awake: a long build, a download, a backup, an agent working through a task. Dilated does that from the menu bar, and the [website](https://dilated.app/) has an interactive preview of the menu. You can hold for a set time or until you stop it, let a trigger do it when a condition is true, or call it from a script.

Battery floor and Low Power Mode guards can end a hold before it drains your battery, and Stop releases everything and pauses automation until you resume it.

![Overview shows that the Mac can sleep normally and automation is paused.](docs/screenshots/overview.png)

<details>
<summary>See Keep Awake, Triggers and Why Awake in Settings</summary>

**Keep Awake** sets the default duration and whether the display can sleep during a hold.

![Keep Awake settings with a 15-minute default and display sleep enabled.](docs/screenshots/keep-awake.jpg)

**Triggers** lets you add rules that keep the Mac awake while their conditions match.

![Triggers settings with controls to enable rules, resume automation and add a trigger.](docs/screenshots/triggers.jpg)

**Why Awake** shows which processes have asked macOS to stay awake.

![Why Awake lists power assertions, including a request from caffeinate.](docs/screenshots/why-awake.jpg)

</details>

<hr>

<h2 align="center" id="features">Features</h2>

| Area | What it does |
| --- | --- |
| **Holds and timers** | Timed and indefinite awake holds from the menu. Type `2h30` or `until 5pm` in the menu, CLI or Shortcuts. Downloads can drive a hold too: choose **While a file downloads…** or **While a folder downloads…**, with 5 to 3600 seconds of inactivity before it ends. |
| **Display sleep** | Choose whether the display may sleep during a hold. |
| **Guards** | A battery floor (ignored on AC by default, configurable in **Settings → Battery & Safety**) and Low Power Mode guards. **Start Anyway** overrides the floor for one hold. Closed-lid has its own safety limits. |
| **Menu bar** | Four bundled glyphs, or your own static PNG icons (up to 512 × 512 pixels and 2 MB, separate idle image optional). Optional compact, clock or end-time text, with seconds shown or hidden, 12/24-hour choice and small or standard size. Indefinite holds show ∞. |
| **Triggers** | Named rules that keep the Mac awake while all their conditions match. Conditions: running or frontmost apps, processes, schedules, power, displays, network identity, Wi-Fi SSIDs, mounted volumes, USB and paired Bluetooth devices, selected audio output, camera or microphone in use, CPU load, idle time and aggregate network or disk throughput. Dwell and grace delays. Edit weekly schedules with the grid or precise time fields. |
| **Agent setup** | Install, check and remove Claude Code, Codex and OpenCode hooks in Settings. Active turns use renewable holds; Stop pauses automation until Resume. Process-and-CPU presets cover tools without hooks. |
| **Preferences file** | Export timer and appearance choices, then preview them before applying on another Mac. Local safety policy, automation, files, active holds and Stop state stay unchanged. |
| **Why Awake** | Shows Dilated’s awake reasons and the processes asking macOS to stay awake. Refreshes when opened; other apps’ assertions are read-only. |
| **Automation** | URL scheme, AppleScript, four Shortcuts actions and a `dilated` CLI. The CLI covers `on`, `off`, `status`, `run -- <command>` and renewable agent holds (`hold`, `release`). Configurable global shortcuts. |
| **Keep Drives Awake** | Opt-in. Writes a small hidden file to selected volumes at an interval you choose (30 to 3600 seconds) so they don't idle. It doesn't wake a sleeping Mac. |
| **Closed-lid mode** | Keeps the Mac running with the lid closed, through a sudo rule that lets Dilated run only `pmset -a disablesleep 0` and `1`. Admin accounts only. A closed-lid trigger has to be armed each app run. |
| **Feedback** | Optional notification banners and sounds, both off by default. Local history and statistics. |

The [automation reference](docs/AUTOMATION.md) has every command, trigger condition and safety rule.

Since beta.13, a macOS 26 Control Center **Keep Awake** toggle is available. On starts a
15-minute hold; Off stops all holds and pauses automation. Choose **Resume
automation** in Dilated before using On again.

<hr>

<h2 align="center" id="privacy-and-permissions">Privacy and Permissions</h2>

- **Location** is requested only to match the Wi-Fi network names you choose for triggers. Dilated doesn't request or record your geographic location.
- **Bluetooth** is used only to match paired devices you choose for triggers. It doesn't scan for nearby devices or change their connections.
- **Closed-lid mode** needs the sudo rule at `/private/etc/sudoers.d/dilated`. Remove it any time with `dilated lid-permission remove` or `sudo rm /private/etc/sudoers.d/dilated`. If Dilated crashes, a watchdog restores sleep within seconds. A reboot without relaunching Dilated can leave sleep disabled until it next opens.
- **Notifications** are requested only when you enable banners.
- **Files** are accessed only through your selection, for example a download watch or a Keep Drives Awake volume.

History and statistics stay on your Mac. The only network use in the app code is Sparkle's update check against `dilated.app`. From 1.1.0, Sparkle asks on the second launch whether to check automatically, and until you say yes it only checks when you choose Check for Updates. Versions 1.0.1 and earlier have automatic checks off and don't show that prompt. There's no analytics code in it.

<hr>

<h2 align="center" id="build-and-contribute">Build and Contribute</h2>

Build the local app with `bash scripts/build-app.sh`, then open `build/Dilated.app`. This is a development build, not a notarized release. The script uses ad-hoc signing by default, and `DILATED_SIGN_IDENTITY` can select an installed signing identity. Xcode and XcodeGen are required. Real Shortcuts execution needs a developer-signed build on the tested Mac. An ad-hoc build can show up in the action catalog but fail to run.

`bash scripts/build-app.sh debug --verify` stops the running dev copy, rebuilds it, launches it and reports its PID. It refuses alternate output paths and waits for other Dilated copies to be quit first. Add `--logs` to stream app logs for five minutes after launch.

Set up the commit hooks once per clone:

```sh
brew install lefthook gitleaks && lefthook install
```

Run the checks with `bash scripts/verify.sh`. You need Xcode, XcodeGen, Python 3, Ruby and Node.js 24. It runs Swift tests, release packaging checks (including an isolated app build and launch), website tests, and formatting and syntax checks. CI uses the same entry point. After building the bundle, `python3 scripts/smoke-test.py` runs the bounded app and CLI integration check with disposable state.

The `UI Smoke` workflow builds the app and drives it with XCUITest (`UITests/`): the status item, its menu, the Settings window and Quit. It runs on pull requests to `main` and `dev/m2` and on manual dispatch, and isn't a required check. The tests launch `build/Dilated.app` with a disposable `DILATED_STATE_DIR` and onboarding marked complete, so they don't reach the closed-lid permission, login-item or update prompts. They take over the menu bar, so they run in CI only. To run them by hand on a machine you aren't using, build the app, then:

```sh
xcodegen generate --spec UITests/project.yml --project /tmp/dilated-ui-smoke
xcodebuild test -project /tmp/dilated-ui-smoke/DilatedUITests.xcodeproj -scheme DilatedSmokeUITests \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
```

`Fuzz/` is a standalone SwiftPM package of libFuzzer harnesses over the decoders that read untrusted bytes: control socket requests, `dilated` command line arguments, `dilated://` links, duration phrases, session history, saved holds, trigger rules, the closed-lid session marker, heartbeat and watchdog arguments, agent hook settings and hook input, the package handoff file, and the run safety settings. Its `Sources/DilatedCore` and `Sources/DilatedControl` are symlinks to the app's real sources, so the harnesses compile exactly what ships. Each one must never trap on bad input and checks the invariants the decoder promises, such as a decoded value surviving encode and decode. Xcode's Swift can't link `-sanitize=fuzzer` on macOS, so the harnesses build with the swift.org toolchain pinned in `Fuzz/toolchain.pin`. Run `./scripts/install-swift-toolchain.sh` once (no sudo, checks the pinned sha256), then `./scripts/run-fuzz.sh ControlRequest 60` or `./scripts/run-fuzz.sh all 120`. Findings land in `Fuzz/.build/artifacts`, seed inputs live in `Fuzz/Corpus/<Target>/`, and grown corpora stay in the ignored `Fuzz/.build/corpus`. The `Fuzz` workflow runs every target nightly (300 seconds each) and on demand (1 to 360 seconds each), and runs a 30 second smoke on pull requests that touch `Fuzz/`. It isn't a required check. `SettingsProfile` lives in `DilatedUI`, which needs SwiftUI and resource bundles, so it has no harness.

### Mutation testing

[Muter](https://github.com/muter-mutation-testing/muter) mutates `Sources/DilatedCore` and `Sources/DilatedControl` and reruns their test targets once per mutant, so it is slow. The `Mutation Testing` workflow runs it weekly and on demand in eight shards, writes the score and a per-file survivor list to the run summary, and uploads each shard's JSON report. The score is advisory and gates nothing. The pinned version and sha256 live in `.github/workflows/mutation.yml`.

To try it locally on one file, install the pinned release and run it from the repository root:

```sh
./scripts/install-muter.sh 17 77d8fd147fadb25d838e8673cfc78747bf6f17c1b73727197b77c20e3ab54210 "$HOME/.local/bin"
mkdir -p .muter
"$HOME/.local/bin/muter" run --skip-update-check --format json --output .muter/report.json \
  --files-to-mutate Sources/DilatedCore/DurationPhrase.swift
python3 -I scripts/muter_shards.py summary .muter/report.json
```

`muter.conf.yml` holds the `swift test` command. It runs only `DilatedCoreTests` and `DilatedControlTests` and skips the process suites, which spawn the real CLI and hook binaries. Muter works in a copy of the package next to the checkout, so delete that copy when you're done. `--files-to-mutate` skips the config's `exclude` list; `scripts/muter_shards.py` applies the same exclusions for the CI shards.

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
