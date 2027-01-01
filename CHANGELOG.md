# Changelog

All notable changes to Dilated are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- The website now counts clicks on all three Mac download links. It missed the two at the top of the page.
- Closed lid for agents stays on when an update or removal gives up while Dilated is still removing its old background helper. It could turn itself off with an error.
- Dilated uses the latest agent report to decide when to stop renewing a hold. Out-of-order reports could end an Antigravity hold early. Moving the Mac’s clock back could keep it going too long after the next report.

## [2.6.1] - 2026-12-30

### Fixed

- A shortcut macOS refused because another app had it is tried again when you switch back to Dilated or that app quits, so you don't have to relaunch.
- An agent that's still running when you switch users no longer loses its hold after 10 minutes, so it's still held when you return.
- Closed-lid triggers and the agents switch stay on when an update or package preparation fails and Dilated stays open.
- Running Dilated from its disk image no longer creates agent hooks, an OpenCode plugin or a `dilated` link that break when the image is ejected. It asks you to move it to Applications first.
- Claude Code keeps your Mac awake while its background agents or workflows are still running.
- A Claude Code or Codex turn that another tool's Stop hook continues is held again.
- Pressing Esc in Claude Code 2.1.335 or later releases the hold. An agent still running in the background starts it again at its next tool result.
- Click Repair on the Agents page to get the Esc fix. You need Claude Code 2.1.101 or later, because older versions ignore their whole settings file over the new entry.
- Bluetooth device conditions keep updating after Bluetooth is turned off and straight back on.
- Network, gateway and DNS conditions for a link-local IPv6 address now match when macOS reports it with its interface.
- The Closed lid page now says normal sleep comes back when Dilated quits, and within seconds if it crashes.
- Commands and agents keep their holds, and can finish them, while an update or removal is being prepared and can still be cancelled. An update being installed from inside the app still refuses renewals.
- Grok Build stays awake when another tool's Stop hook keeps the same turn going, and late events from an earlier Grok turn no longer change the new one.
- Agent runs keep their waiting time and finish notice when you switch users and come back, and every agent's hold is renewed when you return.
- Repair no longer makes Dilated run twice for a hook entry that starts with Dilated's command and has yours after it.
- Starting, renewing or ending a hold gets an answer even with many long-named holds active.
- Resetting settings cancels closed lid that an automation asked for and that hasn't turned on yet.
- `dilated agent end` ends the rest of an Antigravity turn too.
- An Antigravity hold you stopped stays stopped after many other stops.
- An agent can hold again later in the same turn after a finish where turning normal sleep back on failed.
- Closed lid you turn on yourself for an agent's hold stays on when you turn off the agents switch or the run goes quiet.
- Closed lid can't be turned on while an update or removal is waiting to start, which would have turned it straight off again.
- A new USB trigger condition no longer describes how it matches before you choose a device.
- Adding time to a timer that Low Power Mode, the battery limit or the heat limit just ended now names the limit, not that the hold doesn't exist.
- Minimizing a window no longer drops the Dock icon when it's set to show while a window is open.
- Cancelling the removal of the closed lid permission says closed lid went off, instead of "Nothing changed".
- A failed closed lid permission change no longer shows the error from an earlier attempt.
- Clicking Restore normal sleep while closed lid is turning on no longer leaves sleep off with nothing to turn it back on.
- `dilated run` no longer stops keeping your Mac awake because Dilated is quitting or installing an update.
- Closed lid for agents and triggers no longer stays off after `dilated prepare-update` or `prepare-uninstall` is refused or cancelled.
- "While an app runs" now ends when an app that hid its Dock icon quits.
- When an update can't restart Dilated, timers and triggers work again instead of staying blocked until you quit.
- A trigger whose pause or schedule time passed during a failed quit, update or removal now starts.
- Ending a trigger during its grace period no longer stops it from starting at the next match.
- On a 12-hour Mac, a time such as 10:30 typed into the menu now asks for am or pm instead of being read as 24-hour time.
- The menu no longer offers to extend agent and `dilated run` holds, whose next renewal reset the added time.
- Exporting diagnostics leaves out the file and app names in download and "While an app runs" holds, and quoted file names in error messages.
- A timer that's restarted with a new length warns again before it ends.
- Turning notifications on still works if your last hold ends or a feedback setting changes while macOS is asking.
- `dilated run` keeps your Mac awake again when you return from switching users, with Resume when you return on.
- Closed lid for agents and triggers no longer stays off when an in-app update can't go ahead.
- Interrupting or killing `dilated run`, or closing its terminal, now reaches the command instead of crashing `dilated` or leaving the command running.
- A command started with `dilated run` can read from the terminal instead of hanging.
- The **Resume when you return** setting now says download holds and While an app runs aren't restored.
- `dilated --help` lists the display and Low Power Mode options for `run`.
- German text: a trigger set for every day reads correctly, help texts name the right page and command, and several features no longer go by two names.
- Install and Remove for the command line tool work again when moving Dilated has left the old link broken.
- When macOS refuses a saved shortcut, the others keep working and the message names the refused one.
- The desktop widget shows the day a hold ends when that isn't today.
- A custom menu bar icon with a thin transparent margin is no longer refused.

### Changed

- Updated Sparkle to 2.11.1, which hardens how it applies updates.
- Button, setting and error text is plainer, uses one casing per action and says "closed lid" as a noun. Copy version no longer adds "Direct".
- `dilated --help` lists `--json`, `release --label` and what `package-check` does, and the `hold` and duration errors show what to type.
- Dilated uses less CPU and memory during a hold, because the Settings page is only drawn while its window is open.

## [2.6.0] - 2026-12-28

### Added

- **Work with lid closed while agents work**, on the Agents page and in the Agent activity menu. Turn it on and hook-driven agent runs hold closed-lid mode, so you can shut the lid. It's off each time Dilated opens, and every closed-lid safety limit applies.
- When the last run finishes, Dilated waits 60 seconds for another turn, then turns closed-lid mode off. Your Mac sleeps then only if the lid is closed. An action set for when holds finish waits for those 60 seconds.
- A run gives up closed-lid mode, but keeps its hold, after 30 minutes with no hook event or 30 minutes of waiting for input, because not every agent reports an interrupted turn. It gets closed-lid mode back at its next event, unless it's still waiting. A single step longer than 30 minutes without an event loses closed-lid mode while it runs.
- Preparing an update or removal turns closed-lid mode off by itself when only agents hold it.
- Dilated can keep your Mac awake while Google Antigravity works, in the CLI, the desktop app and the IDE. Set it up on the Agents page and restart Antigravity. A cancelled turn isn't reported, so the hold can last up to 40 minutes after the last hook event, and there's no waiting state.

### Changed

- Turning on closed lid for a trigger or for agents asks for the battery warning even on the power adapter, so a later start on battery isn't refused. It doesn't ask when closed lid is limited to the adapter.

### Fixed

- With several timers running, picking a duration that ends no later than the last of them is no longer refused or asked about for the battery limit or Low Power Mode.
- Claude Code started from Grok Build's terminal keeps your Mac awake. Dilated took it for one of Grok's own turns and ignored it.
- Preparing an update or removal right after Dilated opens waits for its launch checks instead of refusing, and a refusal says why. Ctrl-C during that wait cancels the request.
- Agent activity, the agent finished event and releasing a waiting agent work with real agent hooks. They haven't since 2.4.0.
- A hook that gave up waiting for a busy app no longer leaves a hold running.
- Ctrl-C while an update or removal is being prepared now cancels it, as long as nothing has been removed yet.
- Timers saved for an update are no longer lost when something else happens while Dilated is quitting.
- If you edit a coding tool's settings while Dilated is changing its hooks, your edit is much less likely to be overwritten.
- Removing or repairing hooks keeps a command of yours that's joined to Dilated's with `&&`.
- Resetting all settings a second time no longer goes through while normal sleep still isn't turned back on.

## [2.5.1] - 2026-12-27

### Changed

- Picking a duration on the Awake page changes the running timer instead of starting a new one. It keeps its start time, display setting and closed-lid mode, and stays one entry in History. The expiry warning moves to the new time.
- With one timer running nothing ends, so there's no end sound, banner or action, and an action set for when holds finish stays set. Other timers you started from the menu or the Awake page stop.
- A longer pick is checked like a new timer, so it asks again if the battery is below the limit you set.
- The wait choices for releasing an agent that's waiting for you show hours for whole hours.
- The Awake page says "Ready when you are" when Dilated isn't keeping your Mac awake.

### Removed

- The separate Dilated Closed-Lid Setup app is retired. Dilated sets up closed-lid mode itself. The [installation guide](docs/INSTALLATION.md#remove-the-old-closed-lid-setup-app) says how to remove it.

### Fixed

- The menu, the menu bar countdown and the desktop widget no longer show an agent's or `dilated run`'s next renewal as the time your Mac will stop staying awake.
- When the Control Center control or the widget can't be updated, Dilated tries again a few times.
- A start or longer pick that Low Power Mode, the battery limit or heat refuses no longer says "Stopped". That word is now only for holds Dilated actually ended.

## [2.5.0] - 2026-12-26

### Added

- Settings is searchable. Type what you're looking for and open the page it's on.
- The Awake page shows a large countdown, one-click durations, everything that's keeping your Mac awake, and today's totals.
- History has a chart of the last seven days and lists sessions by day.

### Changed

- Dilated's window has a new look with larger text, fewer borders and five main pages: Awake, Triggers, Agents, Closed lid and History. Everything else is in Settings.
- Settings are worded more plainly. "Override Low Power Mode" is now "Low Power Mode is on" under "Let the Mac sleep when", so its switch reads the other way round. Your choice is kept.
- Deleting a trigger asks first.
- Picking a duration on the Awake page replaces your current timer. Triggers, agents and other holds keep running.
- `dilated run` checks in with the app less often, and the Settings window stops redrawing while it's minimized or covered. Opening an app runs one trigger check instead of several.

### Fixed

- The list of other apps keeping your Mac awake names system processes such as `powerd` instead of calling them unknown.
- When Dilated can't open its control socket, the error gives the real reason.

## [2.4.2] - 2026-12-25

### Added

- Dilated is available in German, including its menu, Settings, notifications, widget, Shortcuts actions and permission prompts. It follows your Mac's language, or you can choose one for Dilated in System Settings → General → Language & Region. The command line tool stays in English.

### Changed

- The installer window is easier to read and shows what to do.

### Fixed

- When Dilated can't open its command-line connection at launch, it no longer risks removing the connection of another copy that is just starting.
- Quit now works on Macs where the sleep setting was never changed. If an older version won't quit and you can't update, choose Restore Normal Sleep first.
- Quit works while an alert or a sheet is open, and from the shortcut recorder. If Dilated can't restore sleep, it asks whether to stay open or quit anyway. That includes quitting from the Dock or a script.
- Grok Build CLI refused to run Dilated's hooks, so its turns never kept your Mac awake. Open Settings → Automation, choose Repair hooks for Grok Build CLI, then restart Grok Build; cancelled turns then release their hold too.

## [2.4.1] - 2026-12-25

### Fixed

- Closed-lid mode's power commands keep their time limits when your Mac is busy, and Dilated checks the sleep setting once more before it reports that a change didn't apply.
- Dilated no longer sometimes refuses to reopen right after you quit it.
- The process that restores sleep after a crash no longer holds on to Dilated's other connections, which could leave the app waiting on a finished command.

### Changed

- The documentation covers restoring sleep at login, which files Dilated reads and changes, and what to do if the Keep Awake widget isn't in the gallery.

## [2.4.0] - 2026-12-24

### Added

- An optional heat stop in Settings → Battery & Safety, off by default. It ends every hold when macOS reports serious thermal pressure, refuses new ones until the Mac cools and records Mac too hot in History. Closed-lid keeps its own limit.
- A Keep Awake desktop widget in small and medium. It shows whether your Mac is awake and counts down to the end time. It can start a 15-minute hold, or stop all holds and pause automation.
- Run a Shortcut or your own script when a hold starts or ends, closed-lid mode stops or, in the direct download, an agent finishes. Add actions in Settings → Automation → When something happens.
- "When holds finish" can now turn off the display, start the screen saver or, in the direct download, lock the screen, as well as sleep. From the command line, use `dilated leaving --action`.
- The direct download can keep your Mac awake during Gemini CLI, Copilot CLI, Cursor and Grok Build CLI turns. Install hooks in Settings → Automation and restart the tool.
- History can record when your Mac slept and woke, the reasons macOS provided and the holds Dilated had at the time. Turn on Record sleep and wake in Settings → History.
- The direct download shows when Claude Code, Codex and OpenCode are working, waiting for input or finished. Turn on banners for state changes or set a time limit for waiting holds in Settings.
- The direct download can restore normal sleep at login after an interrupted closed-lid session, even when Launch at login is off.
- In Shortcuts, pick a timed hold to extend it. Set closed-lid mode now accepts a hold from the picker or its existing ID and requires authentication.
- Turn on expiry warnings in Settings → Notifications to extend or end a timed hold from its banner. The default warning comes five minutes before the hold ends.
- The direct download has an optional Mouse jiggler in Settings → Keep Awake. It turns off when the last hold ends.
- The direct download can start the screen saver when you close the lid in closed-lid mode. It's off by default, and Settings → Closed Lid shows how long your Mac stays unlocked afterwards.
- Triggers have a Remote session condition. It matches while someone's connected to your Mac over SSH or Screen Sharing.
- Triggers have a Calendar event condition. It matches during events on your Mac's calendars and needs full Calendar access.
- Triggers have an Audio is playing condition. It matches while another app has sound output open, which some apps keep while paused or silent.
- Every trigger condition has a Match when this isn't true toggle. If Dilated can't check the condition, the trigger doesn't match.

### Changed

- Dilated's Claude Code hooks now ignore turns from Cursor and Grok Build, so install the hooks for those tools.
- The menu's Sleep when holds finish item is now the Sleep choice under When holds finish.
- The website points to GitHub when release details fail to load. The preview marks options that require the app.
- Stop instructions now distinguish app-managed holds from standalone commands. The removal guide explains which edition removes each closed-lid component and when to check for normal sleep.

### Fixed

- The Control Center control can start a hold while automation is paused. Automation stays paused.
- Triggers that watch the camera, microphone or audio output no longer leave system listeners behind, which built up the longer Dilated ran.
- The microphone condition now listens for another app to start recording, instead of waiting up to 30 seconds for the next check.
- Minute settings say "1 minute", and the idle condition no longer shows "5.0 minutes".

## [2.3.2] - 2026-12-21

### Changed

- Clarified when a command can outlast its hold and how pressing On again in Control Center keeps the same deadline.
- The companion page now points people who downloaded Dilated directly to Settings → Closed Lid. CLI help explains that `prepare-uninstall` tries to remove Dilated's Claude Code, Codex and OpenCode integrations and asks users to check for any that remain.

## [2.3.1] - 2026-12-20

### Changed

- Clarified how to choose a duration in the menu bar and Shortcuts, install the
  CLI and set up closed-lid mode for the direct download.
- CLI help now tells you to turn off closed-lid mode before an upgrade or removal.
- Homebrew instructions explain when to upgrade. Run `brew upgrade --cask dilated`
  within ten minutes of `dilated prepare-update`. Reopen Dilated after the upgrade
  to restore unexpired timers with their original deadlines.

## [2.3.0] - 2026-12-18

### Changed

- Settings groups the 15 panes by task. Find stop conditions in Battery & Safety and recent holds in History.
- End releases one hold. Stop all & pause automation ends every hold. The paused state explains which links can still end a timer.
- Choose a condition when creating a trigger. Keep Drives Awake groups system mounts under Other volumes.
- Preview menu bar icons and timer choices, refresh Why Awake, copy CLI examples and version details, and reveal exported diagnostics in Finder.

### Fixed

- Overview shows the current closed-lid permission when no hold is armed. First-run instructions apply to every icon.

## [2.2.1] - 2026-12-18

### Fixed

- Screen-lock and battery stop settings now take effect if the change happens during a quit or update that fails.
- Camera and microphone triggers can end a hold even when macOS misses a change notification.

## [2.2.0] - 2026-12-16

### Added

- Add a trigger condition, "Camera or microphone in use", so a call keeps your Mac awake without naming the app. Pick camera, microphone or either. It reads which apps are capturing audio and whether each camera is running, so it needs no permission, and playing audio doesn't count as a microphone.
- Add two end conditions in Settings. "Stop when the screen locks" and "Stop when switching to battery" end all holds and pause automation, like "Stop when the Mac sleeps". Both are off by default. The battery one only fires when the Mac moves from AC to battery, not when Dilated starts on battery.

### Fixed

- Session history no longer fails to load after a crash left two unfinished entries with the same ID.

## [2.1.2] - 2026-12-14

### Changed

- Dilated uses less energy while it keeps your Mac awake. A hold with no end time now checks in every 20 seconds instead of every second, and the menu bar animation only wakes up when its frame changes and pauses while the screen is asleep.

### Fixed

- Closed-lid setup and administrator commands that ignore a timeout are now stopped instead of leaving Dilated waiting on them.
- Removing the closed-lid permission while closed-lid mode is still starting now cancels the start instead of letting it finish without the permission.
- Removing Closed-Lid Setup no longer deletes the shared sudoers rule while a closed-lid session from the direct download is still running.
- An AppleScript `start` that fails now keeps your previous script hold instead of dropping it and starting the failed one later.
- Dilated no longer hangs at launch if its saved history file has been replaced by something other than a regular file.

### Security

- Updated Sparkle to 2.11.0 and turned on its new update checks: the app only accepts an update feed that names Dilated's bundle ID, and refuses installer-package updates and key rotation before extraction.
- Updates now always require a signed update feed. Sparkle no longer falls back to an unsigned feed after 20 days of failed checks.

## [2.1.1] - 2026-12-10

### Fixed

- If Reset all settings fails, the message now says your settings weren't reset, and says so if closed-lid mode was turned off along the way. It also tries to remove the backup copy it made instead of leaving it behind.
- The launch at login switch on the first-run card goes back to off when macOS refuses to register Dilated, instead of showing on.
- After the Mac wakes from sleep, the idle screen saver option starts the screen saver again on the next idle period instead of staying stuck from before sleep.

## [2.1.0] - 2026-12-03

### Added

- Keep Awake settings can start the screen saver once after 1 to 60 minutes of idle time while a hold keeps the display awake (off by default). The Mac locks when the screen saver starts if "Require password after screen saver begins or display is turned off" is on and set to Immediately in System Settings > Lock Screen.
- Advanced > Export now writes one diagnostics file for bug reports: version, build and channel, macOS version, the current holds, your settings profile, trigger names and status, closed-lid permission and readback state, the last 200 history records, and this session's log lines. Home folders are shortened to `~`, agent holds keep only the agent name, and hook commands are never included.
- Advanced > Reset all settings saves a private copy of your current settings and restores defaults. Running holds, triggers and history are kept, and nothing new starts.
- The log now records closed-lid enable, disable and stop reasons, trigger hold starts and stops, safety-driven hold endings and launch restore decisions.
- The menu's Keep awake for submenu now has "While an app runs", which lists your running apps (frontmost first, up to 12) and starts a hold, labelled "While <App> runs", that ends when that app quits. If the app has already quit, the hold ends right away. It goes through the same low battery prompt as any other start.
- The menu has a Triggers submenu with a checkbox for each saved rule, showing its status or paused-until time, plus "Pause all for 1 hour", "Pause all until tomorrow", "Resume triggers", the master switch and "Edit Triggers…". It shows 8 rules and then "N more in Settings…", and it's hidden when you have no rules.
- When a scheduled check finds an update, the menu item reads "Update Available…" and moves above Settings. It stays that way until the update cycle ends instead of clearing when you click it (direct build only).

### Changed

- The first-run card on Overview now lets you pick the menu bar icon and click behavior, turn on launch at login, install agent hooks for the coding tools it finds (direct build only) and jump to closed-lid setup, all skippable and nothing prompts until you act. Get started dismisses it.

### Fixed

- App-running triggers now notice menu bar and background apps launching or quitting. Before, a rule that only checked for a running app stayed stale until something else refreshed it.
- "Keep awake after wake" no longer stacks a new indefinite hold on every wake, and "At launch" and "After wake" starts no longer merge with a command line hold that uses the same label. Repeated automatic starts refresh the one existing hold.
- The Default duration picker no longer goes blank when the default isn't one of the presets, for example after importing a profile. It shows the custom value.
- `dilated run` without an app now respects "Ignore battery floor on AC" being off.
- Overview shows the same hold source names as Statistics, and automatic holds no longer read as "cli".
- The enable toggle and Pause menu on Settings trigger rows now change only that rule, so a Focus change that lands while the page is open isn't overwritten.
- The closed-lid helper no longer stops `off`, `finish-removal` or `repair` when an obsolete session sidecar file can't be deleted. Turning closed-lid on stops before it changes anything if that file can't be removed.
- The closed-lid helper's session check retries if a repeat `on` replaces the session while it's reading, and `on` refuses to pair two different processes if a process ID is reused during its checks. A repeat `on` that fails to apply keeps the earlier session, so `repair` can still restore sleep.

## [2.0.1] - 2026-11-30

### Fixed

- The closed-lid helper's lock is now an OS lock that is released when its holder exits, so a crashed or killed helper can't leave other current helpers waiting on it, and a lock is never stolen by age between them. A helper that is still running from an older version keeps its own `lock.d` lock with its 60-second age rule, which current helpers still respect: an older helper's lock that is more than a minute old is treated as abandoned.
- The closed-lid helper writes its session record in the one-line format builds 18 and 1.1.0 read, with the UTC start in a separate `session.utc.*` file, so an older repair running during an install no longer rejects a live session because of a `v2` tag. An older repair reads local time, so one running in a different time zone than the writer can still misjudge a session.

### Security

- CI pins every GitHub Action to a full commit SHA.

## [2.0.0] - 2026-11-27

This is a major version because the AppleScript dictionary changed incompatibly. If you script Dilated, open each script, switch to the new command names below and compile it again. Nothing else about Dilated's behavior changes.

### Changed

- The AppleScript dictionary now uses Dilated's own codes (suite and event class `DilA`) instead of codes borrowed from another app, with no aliases for the old ones. Scripts that call commands by raw code need updating, and compiled scripts that use Dilated's commands keep the old codes, so open them, switch to the new command names and compile them again. The `closed display mode` commands are now `closed lid mode enabled`, `enable closed lid mode` and `disable closed lid mode`.
- Drive Alive is now called Keep Drives Awake in Settings, the README and the docs.

## [1.1.0] - 2026-11-27

### Changed

- When your automation rules can't be loaded, including a file saved by a newer version of Dilated, the Triggers page now offers to restore the last good backup after you confirm. The unreadable file is kept beside it. Dilated keeps the three most recent backups.
- A hold you stopped is now remembered across app restarts for a day (the newest 64 released holds are kept), so `dilated run` reports it as released instead of starting a new one.
- Direct builds now ask on the second launch whether to check for updates automatically, so new releases can reach you. No automatic checks happen until you say yes. Check for Updates still works any time.

### Fixed

- A download watch whose folder scan stops responding now ends after 60 seconds with "Download watch ended: scan stalled" instead of keeping your Mac awake indefinitely.
- `--until` now requires a two-digit hour (`05:30`), so `5:30` is rejected instead of silently meaning 05:30. A start that fails to apply its power assertion no longer leaves the hold running.
- `dilated run` no longer re-registers a hold you released by ID, and keeps its `--lid` request if it has to register again after the app restarts.
- The Mac App Store build's Automation settings no longer show command line examples for
  a tool that build doesn't ship.
- Preparing Dilated for uninstall now removes the hooks and plugin it added to Claude Code, Codex and OpenCode, so they no longer point at an app that's gone.

## [1.0.1] - 2026-11-26

### Added

- A Focus filter for automation rules, so a rule can require a Focus mode.
- Leaving mode. `dilated leaving [--cancel]` and the menu let the Mac sleep once
  existing holds finish.

### Fixed

- A closed-lid arm request is now cancelled when you stop or resume automation while
  closed-lid setup is still in progress, so it can't arm after the fact.
- The Homebrew cask now reports the latest GitHub release as the current version
  instead of the Mac App Store build tag.
- Closed-lid mode offers Restore Normal Sleep when a live session can't revert sleep.
- Closed-lid setup only treats the pmset sudo rule as ready when it runs without a
  password and the effective and stored sleep values agree.
- Helper and CLI process waits no longer hang when Foundation misses an exit.

### Security

- Published release assets are signed with keyless cosign and ship with build
  provenance and an SPDX SBOM.

## [1.0.0] - 2026-11-21

First stable release. It includes everything from the 1.0.0 betas plus the fixes below.

### Added

- A Control Center toggle for keeping your Mac awake.
- Cookieless page analytics on the website that honor Do Not Track and Global Privacy
  Control.

### Fixed

- Closed-lid mode in the Mac App Store build no longer arms without its repair agent
  installed, and removing the companion setup during a live session no longer leaves sleep
  disabled.
- Closed-lid mode restores normal sleep when enabling fails after the power setting was
  applied, leaves sleep state set by other apps alone, and no longer runs power commands
  repeatedly when closed-lid was never set up.
- A pending sleep request no longer force-sleeps your Mac later, and another app disabling
  sleep no longer blocks quitting or updating Dilated.
- Triggers stopped by Low Power Mode or the battery floor restart when conditions clear,
  and "Resume when you return" resumes automation after trigger holds.
- `dilated run` stays awake across sleep and supervises its child process.
- The control socket lives in a per-user temporary directory and checks the connecting
  peer, so another local account can't block Dilated from launching.
- Trigger rules are kept when an older settings projection is missing, and downgrades
  preserve your data.

[Unreleased]: https://github.com/CodesWhat/dilated/compare/v2.6.1...HEAD
[2.6.1]: https://github.com/CodesWhat/dilated/compare/v2.6.0...v2.6.1
[2.6.0]: https://github.com/CodesWhat/dilated/compare/v2.5.1...v2.6.0
[2.5.1]: https://github.com/CodesWhat/dilated/compare/v2.5.0...v2.5.1
[2.5.0]: https://github.com/CodesWhat/dilated/compare/v2.4.2...v2.5.0
[2.4.2]: https://github.com/CodesWhat/dilated/compare/v2.4.1...v2.4.2
[2.4.1]: https://github.com/CodesWhat/dilated/compare/v2.4.0...v2.4.1
[2.4.0]: https://github.com/CodesWhat/dilated/compare/v2.3.2...v2.4.0
[2.3.2]: https://github.com/CodesWhat/dilated/compare/v2.3.1...v2.3.2
[2.3.1]: https://github.com/CodesWhat/dilated/compare/v2.3.0...v2.3.1
[2.3.0]: https://github.com/CodesWhat/dilated/compare/v2.2.1...v2.3.0
[2.2.1]: https://github.com/CodesWhat/dilated/compare/v2.2.0...v2.2.1
[2.2.0]: https://github.com/CodesWhat/dilated/compare/v2.1.2...v2.2.0
[2.1.2]: https://github.com/CodesWhat/dilated/compare/v2.1.1...v2.1.2
[2.1.1]: https://github.com/CodesWhat/dilated/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/CodesWhat/dilated/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/CodesWhat/dilated/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/CodesWhat/dilated/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/CodesWhat/dilated/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/CodesWhat/dilated/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/CodesWhat/dilated/releases/tag/v1.0.0
