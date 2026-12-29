# Automation

The app tracks holds from the menu, CLI and URL scheme. Each app-managed hold has a unique
ID; labels are descriptive and do not merge ownership.

## Control Center

On macOS 26 or later, add Dilated's **Keep Awake** control through Control Center's
Edit Controls gallery. Turning it on starts a 15-minute hold if none is active.
Repeated On requests keep the existing deadline. Turning it off stops every
app-managed hold and pauses automation. Turning it on again works while paused: a
tap counts as a manual start. Automation stays paused until you choose **Resume
automation** in Dilated. The hold follows your display sleep setting and counts as a
manual hold for history and notifications. The control uses the same power guards as
a manual start, without the battery override, and never enables closed-lid mode.
It shows Paused after Stop. The app must be running for an awake state to be valid;
the control checks the host and deadline when it reloads. It doesn't add a background
polling timer.

## Desktop widget

Add Dilated's **Keep Awake** widget from the widget gallery, in small or medium. It
shows Awake with a countdown to the end time, Awake with Indefinitely, Awake with
While it's needed or Off. It says While it's needed when there's no end to count
down to, as for an agent or `dilated run` that keeps renewing. Off
reads **Automation paused** underneath while automation is paused. It shows Off when
Dilated isn't running.

The **Start 15 min** button starts a 15-minute hold labeled Widget if none is active.
**Stop** does what turning the control off does: it ends every app-managed hold and
pauses automation. **Start 15 min** works while paused and leaves automation paused,
the same as the control. Clicking anywhere else opens Dilated.

The widget checks again at least every 15 minutes while it shows Awake or Paused.
macOS decides when the check runs, so it can lag after a crash.

If the widget isn't in the gallery, open Dilated once and look again. Still missing?
Delete any older copies of Dilated on your Mac, such as one in Downloads. macOS can
take the widget list from a copy that's too old to have it.

## Command line tool

Choose **Install** next to **Command line tool** in Settings → Advanced to link the bundled
command into `~/.local/bin`. Keep that directory on your PATH. You can also run
`build/Dilated.app/Contents/MacOS/dilated` directly from a local build.
The Homebrew cask already links `dilated`, so **Install** there only adds a second
link in `~/.local/bin`.
The button changes to **Remove** when this copy owns the link.
Removal preserves other commands and the executable inside the app bundle.

| Command | Behavior |
|---|---|
| `dilated status --json` | Current holds, deadlines, pause state and error status |
| `dilated status --assertions [--json]` | Read-only list of every process's power assertions (type, name, PID, process name), with Dilated's own marked |
| `dilated on` | Keep the system awake indefinitely, allowing display sleep |
| `dilated on --for 90m --label build` | Start a timed hold and print its ID |
| `dilated on --until 17:00` | Keep awake until the next local 17:00 |
| `dilated on --for 1h --display-awake` | Keep the display awake too |
| `dilated on --for 1h --lid` | Request closed-lid for this hold using the closed-lid sudo rule |
| `dilated off` | Stop all app-managed holds and pause automation |
| `dilated off --id ID` | Stop only that hold |
| `dilated off --label build` | Stop matching automated holds without affecting manual holds |
| `dilated hold --label agent --ttl 10m` | Create a renewable hold and print its ID |
| `dilated hold --id ID --ttl 10m` | Renew that hold from now |
| `dilated release --id ID` | End the identified hold |
| `dilated leaving [--action NAME]` | Sleep, lock, turn off the display or start the screen saver [when holds finish](#when-holds-finish) |
| `dilated leaving --cancel` | Cancel that request |
| `dilated run -- make test` | Keep the Mac awake while the command runs and return its exit status. Terminal input and signals reach the command. Ending the hold early leaves the command running. Before `--`, it takes `--label`, `--display-awake` or `--display-sleep`, `--override-low-power` and `--lid`. |
| `dilated lid-permission status --json` | Report the sudo rule state: `ready`, `notInstalled`, `needsRepair`, `blocked`, `notAdmin` or `allowedByOtherRule` |
| `dilated lid-permission install` | Install or repair the sudo rule, asking for an administrator password |
| `dilated lid-permission remove` | Confirm normal sleep, then remove the sudo rule (asks for a password) |

`dilated helper status|setup|remove` still work as deprecated aliases and go away in a later release.

`on --for` and `hold --ttl` (also `hold --for`) accept `90m`, `2h30`,
`for 1 hour 30 minutes` or `until 5pm`. The menu's duration field and the
Shortcuts action's Duration phrase input accept the same phrases. Choose either
minutes or a phrase in Shortcuts, not both. Ambiguous times such as `until 5`
are rejected. On a Mac set to 12-hour time, clock times from 1:00 to 12:59 in a
phrase need am or pm, such as `until 5:30pm`. New phrases are limited to seven
days; existing single-unit numeric input keeps its ten-year limit. `--until`
always takes 24-hour local time, such as `--until 09:00`. A past time means
tomorrow. `--override-low-power` permits a
new hold in Low Power Mode. The configured battery limit still applies. New
requests also respect **Low Power Mode is on** in Settings → Battery and safety.
On means the Mac may sleep, so turning it off is the override.
`--lid` requires the app and the closed-lid sudo rule, even for `run`, and never bypasses
closed-lid safety limits or the first battery-use warning. Renewals preserve an
active lid request but cannot re-enable one that stopped. See
[installation and removal](INSTALLATION.md) for setup.

`status --assertions` reads the system's power assertions and never releases or
changes any of them. It asks the running app for its PID so Dilated's own
assertions are marked (`*` in text, `"ours": true` in JSON). Without the app it
still lists system assertions and marks none. JSON has `appPID` (null when the
app isn't reachable), `assertions` (each with `pid`, `process`, `type`, `name`
and `ours`; `process` and `name` are null when unavailable) and `summary`
(assertion type to system-wide holder count).

Normal commands connect to the app and launch the bundled/installed app if
needed. Status only queries the app without launching it.

### Standalone runs

If `dilated run` starts without the app, it can keep the Mac awake on its own.
Stop ends all app-managed holds and pauses automation. A standalone runner
can keep the Mac awake until its next refresh. It releases its local hold
when it sees the pause or hits a power limit. The command keeps running and
`dilated run` returns its exit status.

Ctrl-C reaches the command from the terminal itself. If another program needs to
interrupt a `dilated run` in the foreground of a terminal, have it signal the whole
process group or send SIGTERM. A SIGINT or SIGQUIT sent only to `dilated` there
isn't passed on, because the command could then be interrupted twice.

When the app is available, the runner registers a renewable hold. If the app
crashes, quits or installs an update, the runner can stay awake locally and
register again after relaunch. It checks saved state while offline and respects
Stop and individual releases.
With **You switch users** and **Resume when you return** both on, `dilated run`
lets the Mac sleep while you're away and picks keep-awake back up when you
return in the same app run. Closed lid isn't restored, and a Stop while you're
away ends keep-awake for that run.
Renewable agent holds must obtain a new ID after their previous hold ends.
Expired IDs are not resurrected.

## Mouse jiggler

Start a hold and turn on **Settings → Keep awake → Mouse jiggler**.
If macOS asks for permission, allow Dilated in **System Settings → Privacy & Security → Accessibility**,
then turn the switch on again. Ordinary holds work without this permission.

After at least a minute of inactivity, Dilated moves the pointer one pixel and back.
It skips movement while you hold a mouse button down. It never clicks or types.
Pointer movement can delay the screen saver and automatic locking.

Turn the switch off to stop moving the pointer without ending your hold.
The switch turns off when the last hold ends, the screen locks, the display or Mac
sleeps, you switch users or you quit Dilated. A new hold doesn't turn it back on.

## Screen saver on lid close

Turn on **Start screen saver when the lid closes** on the Closed lid page.
It's off by default and only works while closed lid is on. Your Mac keeps working, and holds
and closed-lid limits don't change. If the lid is already closed when you turn closed lid on, nothing
happens until you open it and close it again.

Starting the screen saver is what locks your Mac, after the password delay set in
**System Settings → Lock Screen**. Dilated shows that delay but doesn't change it.
If **The screen locks** is on in Settings → Battery and safety, locking ends your holds and your Mac
can sleep. Turn it off to keep working.

## Keyboard shortcuts

Settings → Shortcuts assigns global shortcuts for start/stop, default duration,
15 minutes, one hour, ending all app-managed holds, toggling display sleep for current holds,
and opening the menu bar menu. The original Control-Option-Command-D toggle is
the only default assignment. Extra actions stay unassigned until configured.

Record a combination containing Control or Command, release the keys, then Save.
Escape cancels; Clear removes the assignment. Dilated suspends its global keys
while the recorder sheet is open so recording an existing key won't start/stop
work. Recording uses local app events and requires no Accessibility permission.
Conflicting Dilated assignments are rejected. If macOS refuses a shortcut you're
assigning, the previously working bindings are restored. If it refuses a saved one
when Dilated applies them, such as at launch, the others still work and a message
names the refused one. A failed save doesn't activate an unsaved binding.
Shortcuts are stored locally with the other preferences.

Use Dilated → Open menu bar menu to open the same native menu from the keyboard
or while the Dilated window is visible. A display-sleep shortcut changes current holds;
it reports when there are no active holds. Starts use manual hold semantics and
remain available during the durable automation pause.

## Preferences file

**Export** under Preferences file in Settings → General saves a JSON file for moving timer and appearance
choices to another Mac. It includes the default duration, presets, display-sleep
default, screen saver choice and its idle time, built-in menu bar icon, motion,
countdown choices, menu clicks, idle opacity and Dock mode. Import shows the current and proposed values before
**Apply preferences** saves them. Cancel leaves preferences as they were.

Safety limits, startup behavior, triggers, hotkeys, permissions, local PNGs and
sounds, drive choices and history stay local. Current holds and the durable
Stop/pause state are preserved. Custom icon files aren't exported; the file uses
the selected built-in icon. Imports are limited to regular files up to 64 KB and
reject unsupported versions, invalid choices and inconsistent duration presets.

## Expiry warnings

In **Settings → Notifications**, turn on **Show notifications** and **Warn before
a timed hold ends**. Set **Warning lead time** to 1–1,440 minutes. The default
is 5 minutes. Timers shorter than the lead time skip the warning.

Expand the banner for **+15m**, **+1h** or **End**. The extra time starts at
the original deadline. Each action affects only the hold named in the banner.
If you extend a timer before its first warning, the warning follows the new
deadline. Extending it after the warning clears the banner without another warning. **Remind me while awake** still controls recurring reminders separately.

Picking a duration on the Awake page changes the running timer and moves the
warning with it, even if that timer was already warned. The new length counts from
when you picked it, and Until I stop it cancels the warning.

For timers started by scripts or shortcuts, turn on **Include agent and script
activity** too. Renewable leases and runner holds stay quiet.

## When holds finish

Choose **When holds finish** in the menu, then pick what Dilated should do once
the last hold ends. From the command line, run `dilated leaving [--action NAME]`.

| Menu | `--action` | What happens |
|---|---|---|
| Sleep | `sleep` (default) | Requests system sleep |
| Lock screen | `lock` | Locks the screen |
| Turn off display | `display-off` | Turns the display off. Whether that locks the Mac follows your Lock Screen settings |
| Start screen saver | `screen-saver` | Starts the screen saver, unless it's already running |

Existing holds continue, including agent renewals. Once the last hold ends,
Dilated waits five seconds and runs the action once. If that was an agent run
with [closed lid on for agents](#agent-activity), it waits 60 seconds instead. An
indefinite hold keeps it waiting. The menu and `dilated status` name the armed action.

New holds, Stop, quitting and any system sleep cancel the request. Use the menu's
cancel item (**Cancel sleep when idle**, or the one naming your action) or
`dilated leaving --cancel` to cancel it explicitly. It doesn't survive relaunch.
Closed-lid cleanup keeps its existing sleep path; the system sleep notification
cancels the request so waking won't run it a second time. A refused action is
reported without automatic retries. Nothing here schedules a wake.

If an older Dilated is still running, it ignores `--action` and would sleep. The
command line tool cancels the request and asks you to restart Dilated.

## Event actions

In **Settings → Advanced → When something happens**, add up to 20 actions. Each
one runs a Shortcut or a script when:

| Event | Script's first argument | When |
|---|---|---|
| A hold starts | `hold-started` | Any new hold, including one that resumes when you switch back to your account. Extending or renewing one doesn't count, and neither do holds restored at launch |
| A hold ends | `hold-ended` | A hold ends for any reason except quitting, updating or removing Dilated |
| Closed-lid mode stops | `closed-lid-stopped` | A closed-lid session is ended for you, for example by a safety limit |
| An agent finishes | `agent-finished` | A hooked coding agent finishes, whatever your notification settings are |

**Scripts** must be executable files in Dilated's scripts folder. Choose **Open
scripts folder** to create it and show it in Finder. Settings store only the file
name, and `dilated-power`, a name kept for closed-lid mode, can't be chosen.
Scripts run as you, so only add ones you trust. Each gets three
arguments, passed as they are with no shell in between:

1. `$1`: the event, from the table above
2. `$2`: the hold's label, the agent's name for `agent-finished`, or empty
3. `$3`: why a hold ended (`stopped`, `expired`, `lowBattery` and so on), the
   closed-lid stop message, or empty

The closed-lid stop message follows the app's language, so have a script check
`$1` rather than that text.

```sh
#!/bin/sh
# Save as an executable file in the scripts folder.
echo "$(date) $1 '$2' $3" >> "$HOME/dilated-events.log"
```

**Shortcuts** are run by name with `shortcuts run` and get no input, so a failure
is reported.

One action handles its events in order, one at a time, with at most eight
waiting; further ones are skipped. A script or Shortcut still running after five
minutes frees its place. A running Shortcut is stopped; a
script is left to finish. The last failure shows under the list. A failing action
never changes your holds. **Run now** runs one with `$2` and `$3` empty.

Don't start a hold from an action that runs when a hold starts, or end one from an
action that runs when a hold ends. Each run would set off the next. The same goes
for a pair of actions that start and end holds in turn.

Actions stay on this Mac: they aren't in the preferences file, and diagnostics
leave out their names.

## Shortcuts actions

In Shortcuts, search for **Dilated** and choose an action.

| Action | Result |
|---|---|
| Start keeping awake | Choose either **Duration in minutes** or **Duration phrase**. Leave both blank for an indefinite hold. **Allow display sleep** defaults to on. Returns the hold’s UUID as text. |
| Stop keeping awake | Ends every app-managed hold, confirms closed-lid is off and durably pauses automation |
| Get awake status | Text containing active IDs/deadlines, pause state, requested closed-lid and last observed closed-lid state |
| Extend awake hold | Choose a timed hold and set **Minutes to add** (default 15). The time is added to its current deadline. Command and agent holds renew through their own tools. |
| Set closed-lid mode | Choose an active **Hold** and set **Enable closed lid**. macOS requires authentication for this action, including when you turn closed-lid mode off. |

To use a hold created earlier in the same shortcut, pass the result of **Start
keeping awake** to **Hold ID** in **Set closed-lid mode**. Leave **Hold** blank
when passing an ID. If a hold ends before the shortcut runs, choose a new one.

Enabling closed-lid mode requires the sudo rule, battery warning review and
passing power checks. The action never opens setup prompts, changes the default
for future holds or resumes automation. You can disable closed-lid mode while
automation is paused.

### Focus filter

Create a rule in Dilated, then choose **Awake rule** in System Settings > Focus >
your Focus > Add Filter and select that rule. The filter enables the selected rule;
its normal conditions must still match. Changing Focus disables the previous
filter's rule, and leaving Focus disables its selected rule. Other rules and manual
holds keep their own settings. Use a dedicated rule if you only want it during Focus.

Stop, the master trigger switch and each rule's pause still apply. A Focus change
doesn't resume stopped automation, clear a rule's pause or turn closed-lid mode on.
After relaunch, a previously Focus-controlled rule stays off until macOS returns
the current Dilated filter. A failed lookup leaves it off and reports the error.
Dilated uses its own app filter configuration and doesn't read the user's global
Focus status. The filter adds no polling timer or permission request.

When Shortcuts launches a closed app, normal startup runs first: eligible timers
restore, and enabled launch/trigger rules evaluate. Get status reports that state;
Stop clears it and pauses automation. This preserves normal recovery policy.
Unlike the CLI's status query, the Shortcuts action can launch the app.

macOS supports these actions in user-built shortcuts. It doesn't expose the separate
App Shortcuts/Siri phrase surface described for other Apple platforms. On the tested
Mac, ad-hoc apps appear in the action library but macOS rejects execution without a
developer team identity. Use a developer-signed build for real runtime checks.

## AppleScript

The dictionary exposes these commands under Dilated's own `DilA` event class. Scripts
written against other apps need the target app and command names updated. The initial
surface excludes screen-saver and Keep Drives Awake commands.

| Commands | Behavior |
|---|---|
| `session is active`, `session is Trigger` | Any active hold; any active trigger hold |
| `start new session` | Replaces only prior AppleScript-owned holds, preserving unrelated work |
| `end session` | Global Stop with durable pause; triggers cannot immediately restart |
| `session time remaining` | Longest timed lifetime in seconds; -3 inactive, 0 indefinite non-trigger, -1 trigger |
| `display sleep allowed` | Aggregate current holds, or the session default when inactive |
| `allow display sleep`, `prevent display sleep` | Changes current holds without replacing their IDs/deadlines, or changes the idle session default |
| `closed lid mode enabled` | Confirmed sleep-disable state; unknown state is an error |
| `enable closed lid mode`, `disable closed lid mode` | Targets its own AppleScript hold, otherwise requires exactly one active hold |
| `Triggers are enabled`, `enable Triggers`, `disable Triggers` | Persistent master switch, independent of each rule and the automation pause |

For example, `tell application "Dilated" to start new session with options
{duration:5, interval:minutes, displaySleepAllowed:false}` starts a five-minute
script-owned hold with the display awake. Omit options to use current duration/display
defaults. A record may override display alone. Duration and interval must be supplied
together; duration must be an integer and interval a finite number. Explicit
`{duration:0, interval:0}` means indefinite. Unknown fields, partial durations, Boolean
numbers, invalid types and durations beyond ten years are rejected before replacement.

For mixed holds, indefinite non-trigger work takes precedence over trigger, then
timed work in the remaining-time result. Until-time holds report seconds rather than
the -2 sentinel other apps use. Trigger display changes affect only the current run, and
the master switch never chooses Resume automation. Closed lid without an unambiguous
current target returns an error and never saves a future default. Start and closed-lid
enable respect Stop; manual timers from the app remain available during the pause.

Cold scripting launches use the same normal startup policy as Shortcuts. Caller-side
macOS Automation consent is separate from receiving commands in Dilated. Scripts
receive success only after state/assertion work and any closed-lid operation completes.

## Sleep and user switching

**Let the Mac sleep when**, in Settings → Battery and safety, can stop all app-managed holds
with **It goes to sleep**, **The screen locks**, **You switch users** and **It's unplugged**.
All four options start off. Each uses the same durable pause as
Stop, so waking or returning to the session cannot restart matching triggers
until Resume automation. The sleep option applies to all system sleep events.
Manual timers remain available while paused.

**Resume when you return** is a separate opt-in under **Exceptions**.
Within the same app run, it restores the holds that were running when you
switched away, with their original deadlines, and re-evaluates triggers from
current conditions instead of replaying them. Closed lid is never restored. Main
Stop, Quit, a sleep-policy stop or Resume automation while you're away cancels
it, and a pause that existed before you switched stays in place. Holds from
**While a file downloads…**, **While a folder downloads…** and **While an app runs**
don't come back, so start those again. An agent run that
comes back keeps its working or waiting state, including how long it has waited.
A prompt answered while you're away counts when the run comes back.
An agent's background renewer and `dilated run` keep renewing while you're away.
That keeps their holds from lapsing without keeping your Mac awake, so those
deadlines can move later. A hold whose time ran out while you were away stays ended.

## Conditions and triggers

The weekly schedule editor includes a seven-day hourly grid. Drag a block to
replace the schedule's days and hours, or focus the grid and use arrow keys and
Space to select an hour. Clear schedule removes the selected days. The weekday
buttons and precise From/Until fields edit the same schedule, including overnight
windows and minute-level times. The grid highlights any hour touched by that
window; selecting a grid block uses whole hours.

A trigger's saved **Work with the lid closed** choice requires **Turn on closed lid**
on the Triggers page for the current app run. Saving a rule or launching Dilated cannot
turn it on. Turning it on asks you to review the battery warning if you haven't, even on
the power adapter, unless closed lid is limited to the adapter. Stop, safety stops, rule edits, permission changes and relaunch revoke that
permission. CLI/AppleScript/Shortcuts closed-lid requests still target their
specified current holds through their existing gates; they don't turn closed lid on
for future triggers.

The Triggers page creates named rules. All conditions inside a rule must match;
each matching rule contributes its own awake reason. Rules can keep the display
awake and explicitly override Low Power Mode. Other battery and closed-lid safety
limits still apply. Closed lid follows the explicit opt-in and permission checks above.

Conditions include a running or frontmost app, an exact process name/path, a
specific process instance, weekly/overnight schedules, battery/power, display
counts and mirroring, and IPv4/IPv6 addresses, CIDR subnets, gateways or DNS servers.
Choose an app with the file picker or enter its bundle identifier. Process-instance
selection records both PID and start time; it won't follow a reused PID.

Each condition has a Match when this isn't true toggle, shown as "Not:" in the
rule list. If Dilated can't check a condition, it doesn't match, with or without
the toggle. That covers missing permission, a reading that hasn't arrived yet or
has failed, and a calendar cache that's too old to trust. Being offline is a real
reading, so a negated IP address, gateway or DNS server condition matches then.
A negated process condition waits for the first process scan, and after a wake or
a newly added process rule, for a fresh one. It also won't match while a process
with that name belongs to another user that Dilated can't inspect. A negated
Bluetooth condition needs at least one paired device. Rules with a negated
condition are kept out of the older-version compatibility file, and versions of
Dilated without the toggle won't load a rule set that has one.

A rule that's already keeping your Mac awake doesn't end just because a process
scan or calendar fetch is still running, such as right after a wake. If nothing
else about the rule is false or unreadable, it keeps its hold for up to 60
seconds while it waits. A scan or fetch that's still running never starts a rule.

Dwell delays a start until conditions remain true. Grace delays the end after
conditions stop matching. Schedule windows use local time, including overnight
windows beginning on the selected weekday. Equal start/end times mean the whole
selected day. Triggers cannot wake a sleeping Mac.

The trigger master switch enables or disables all rules without losing their choices.
Rules can also be disabled or paused for five minutes, an hour or until tomorrow.
An individual awake reason's **End** suppresses its rule until conditions become
false, or Resume this trigger is chosen. Main Stop blocks every trigger until
Resume automation, including after relaunch/reboot. Resuming an individual rule
never overrides the global pause. Process discovery checks every five seconds
and monitors matched process exits immediately. Global pause stops monitoring.

Mounted-volume conditions match the exact mount path, including mounted disk
images and network volumes. They observe mounts, unmounts and renames without
reading or writing files. A different volume mounted at the same path will match.

CPU load uses differences between system-wide CPU counters, including wraparound.
The first reading is a warm-up, not zero. The editor starts a new CPU condition
with 30 seconds of dwell when none is configured; adjust dwell/grace for noisy
workloads. Idle time reads Quartz's combined-session elapsed input time. It does
not record keys, move the pointer or promise another app's availability status.
Both CPU and idle conditions are checked every five seconds only while a matching
configured rule is enabled and unpaused. Unknown readings never match.

Network throughput adds **At least / At most N KB/s** using combined
received and sent bytes across active, non-loopback interfaces. One KB is 1,000
bytes. VPN traffic can appear on both tunnel and physical interfaces, so this is
an aggregate activity measure. The first read and a failed read need a fresh
baseline. New or reset interfaces contribute after two valid readings. Valid
idle readings are zero. Older saved rules load unchanged.

Disk throughput measures combined reads and writes across block
devices using IOKit's numeric statistics. It includes other apps and can count
virtual-device activity again on a backing physical drive. This is a global
activity measure; it doesn't select a file, process or volume. At least / At most
thresholds use the same KB/s units, warm-up, dwell and grace as network throughput.
Unavailable or malformed counters can't match an idle condition.

Both throughput conditions share the five-second trigger poller and use 64-bit counters for
fast links. Reads are cached for five seconds, and sampling ends when its last
enabled, unpaused rule is removed or automation is paused. New throughput
conditions default to 30 seconds of dwell. Adjust dwell and grace to keep short
bursts from repeatedly starting and ending a hold. Stop-pause still wins.

Wi-Fi conditions match the exact SSID bytes, including capitalization and spaces.
Enter a network name or choose Get current Wi-Fi network in its condition editor.
Only the explicit Allow Location access button requests macOS permission.
Dilated reads network names without requesting geographic coordinates or scanning
nearby networks. Denied or unavailable names don't match; IP, gateway and DNS
conditions still work without Location access. Network-change notifications
refresh matching, with the shared five-second coalesced timer covering SSID
changes that leave IP configuration unchanged. SSID polling runs only for an
enabled, unpaused rule with Location access. Network names contain at
most 32 bytes; an unusual non-text name selected from the current connection is
preserved as raw bytes and displayed in hexadecimal.

USB conditions select a connected device by vendor/product and serial number.
When the device supplies no serial number, the condition matches any connected
unit of that model. Selected sound-output conditions use the output's stable UID,
not its friendly name, and don't require playback. Both use native change events
without adding a polling timer.

Paired Bluetooth conditions select a device from the Mac's paired-device list,
identified by its address. Names alone don't identify a device. Allow Bluetooth
access explicitly in the condition editor, then choose a paired device. The
condition matches only while that device is connected. It doesn't scan, pair,
connect or disconnect accessories. Connection/disconnection notifications don't
add polling. Permission loss, Bluetooth off or a resetting service makes the
condition unavailable; matching resumes from current state when access and
Bluetooth return, subject to Stop's durable pause. Disabled/paused rules remove
their monitoring. Saved unavailable selections remain editable.

Camera or microphone in use conditions match while the system reports a camera,
a microphone or either as running, so a call in any app holds the Mac awake.
The microphone counts as in use only while some process is capturing audio input,
so playing music, even through a headset with a mic, doesn't match the microphone
option. Dilated reads per-process input state through CoreAudio and each camera's
on/off state through CoreMediaIO. It never opens a device or its data, so there is
no permission prompt. Device and running-state notifications drive re-evaluation, with a
check every 30 seconds as a fallback. Rules using this condition are kept out of the older-version
compatibility file.

Audio is playing conditions match while any other app has a running audio output
stream. Sounds Dilated plays itself don't count, but macOS alert and notification
sounds can match for a moment, so add a short dwell if that matters. Some apps keep
the stream open while paused or silent, so the condition can stay matched after you
stop listening. Add some grace to bridge the gap between songs. Dilated reads
per-process output state through CoreAudio, with the same 30-second fallback. It
never opens a device or reads audio, so there is no permission prompt. Rules using
this condition are kept out of the older-version compatibility file.

Remote session conditions match while someone is connected to this Mac over SSH,
Screen Sharing or either. SSH only counts once the session has signed in, and it
includes remote commands and file copies that don't open a terminal. A Screen
Sharing connection can match briefly before sign-in and for a few seconds after
it ends, so add some dwell if that matters. Dilated checks every five seconds.
It can't wake a Mac that's already asleep.
Rules using this condition are kept out of the older-version compatibility file.

Calendar event conditions match during events on this Mac's calendars, with
optional minutes before the start and after the end, up to 120 each. All-day
events only count if you turn them on. Cancelled events and events you've
declined don't count. Click Allow Calendar access in the condition editor, which
is the only thing that asks for permission. It needs full Calendar access because
macOS has no read-only times option. Dilated keeps only event times and the
all-day flag in memory and doesn't store anything beyond the match.
Without access the condition doesn't match. It can't wake a Mac that's already
asleep. Rules using this condition are kept out of the older-version
compatibility file.

Configuration survives app restarts, but matching holds are rebuilt from current
conditions. A saved process/app hold is never treated as evidence the work is
still running.

## Agent lifecycle commands

`dilated agent` wraps the renewable hold API so any hook can call one contract.
`--agent` is 1-32 and `--run` 1-64 letters, digits, `-` or `_`, because they become
file names. Each run keeps its hold ID and last renew time in
`agents/AGENT.RUN.json` under the app's state directory, written atomically and
guarded by a per-run lock so concurrent hooks can't race. The lease is 10 minutes.
No command makes a model or network call. `--json` prints the usual response.

| Command | Behavior |
|---|---|
| `dilated agent begin --agent NAME --run ID [--pid N]` | Start a 10-minute hold for the run and print its hold ID. A repeat for the same run renews and prints the same ID. If the saved hold already ended, starts a fresh one, unless automation is paused |
| `dilated agent renew --agent NAME --run ID` | Renew the run's hold for another 10 minutes. Never creates one: with no saved hold, an ended hold or paused automation it fails and creates nothing |
| `dilated agent end --agent NAME --run ID` | Release only this run's hold and delete its record (`antigravity` keeps it, marked ended, so the rest of the turn can't start another). Safe to repeat, and a run with no record succeeds |

Exit status is 0 on success, 4 when automation is paused and 1 for an ended hold or
any other error. An ended-ID reply deletes the run's record (`antigravity` keeps it),
so later renewals fail the same way. Only an explicit `begin` starts a new hold after that. If the app isn't
running, `begin` and `renew` launch it like `hold` does, while `end` doesn't.

### Keeping a quiet turn alive with `--pid`

A long model turn can go longer than the 10-minute lease without firing a hook. Pass the
agent's process ID to `begin` and it also starts a small detached renewer for that run:

```
dilated agent begin --agent claude --run "$SESSION" --pid $PPID
```

In a hook's shell, `$PPID` is the agent process. `--pid` is digits only, can't be 0 or 1,
and must be a running process you own. It is accepted by `begin` only. Without it nothing
changes and the lease runs out after its 10-minute TTL.

The renewer (`dilated agent _renew`, hidden from help) runs in its own session with output
discarded, and keeps its pid and start time in the run's record. At most one runs per
run: a repeat `begin` doesn't start a second while the recorded one is alive. Every 2
minutes, while the agent process is unchanged and the record still has the same hold, it
renews the hold for another 10 minutes. It never starts or recreates a hold. It exits when:

- the agent process exits (watched directly, so a killed agent stops it at once);
- the run's record is gone, which means `end` ran;
- a renew says the hold is not found, ended, or automation is paused;
- the app is unreachable on two renews in a row. It never launches the app.

Exiting doesn't release anything. The hold lapses within one 10-minute TTL, so a
killed agent can't keep the Mac awake, and an idle open session holds nothing because
`end` releases it at the end of each turn. `end` remains the only release.

## Manual agent hook pattern

For tools without a [built-in integration](#other-coding-agents), configure your workflow to capture the
ID from `dilated hold --label agent --ttl 10m` at the start of work, keep it in
that workflow's runtime state, and call `dilated hold --id ID --ttl 10m` while work
continues. Call `dilated release --id ID` when finished. Give concurrent agent
runs separate IDs, even when their labels match.

Run these commands from lifecycle hooks or a local workflow supervisor, outside
the model conversation. They use a local Unix socket and require no model or
network calls. Keep the ID in runtime state; don't inject heartbeat output into
the agent's prompt. A ten-minute TTL renewed every two minutes is a reasonable
starting configuration, not a measured performance guarantee. Renewal must
continue through quiet long turns without relying on tool-use events. The
supervisor must stop renewing when its associated work ends.

Release by ID when one run finishes. Don't use plain `dilated off` as an agent's
cleanup hook: it stops everyone and pauses automation. The app combines active
holds into one native assertion per system/display level, so each extra agent
doesn't add another system-awake assertion.

Renew often enough that the TTL doesn't expire during a long turn. A missing
renewal expires the hold automatically. An agent must treat a paused or ended
response as an ended hold, not create a replacement that undoes the user's Stop.
For a command whose lifetime is known, `dilated run -- command` avoids a separate
renewal loop.

## Stop and safety behavior

Main Stop pauses CLI, URL, AppleScript and Shortcuts starts and renewals until **Resume automation**
is chosen in the app. The pause survives app relaunch and Mac reboot. Local
manual holds still work. An individual reason's Stop ends only that reason.

While closed lid is on, or sleep is still disabled, the menu also shows **Sleep now**.
It ends every hold, pauses automation and puts the Mac to sleep. Choose
**Resume automation** afterward so triggers work again.

Intentional Quit ends app-managed holds and discards saved timers. Standalone
`run` work continues. After a crash or reboot, unexpired timers restore with
their original deadlines if guards permit; indefinite manual holds do not.
A planned in-app update also restores timed holds only, with their original
deadlines. Closed-lid requests are never restored from saved timers.
**It gets too hot**, in Settings → Battery and safety, is off by default. When on,
serious or critical thermal pressure ends every hold, including overridden ones,
with the History reason Mac too hot. Automation isn't paused, so matching triggers
start again once the Mac cools below serious; other holds don't. Until then new
starts and renewals fail, with `code: "tooHot"` over the control socket. Turn the
setting off to override it. Closed-lid has its own thermal limit, which is always
on.
Low Power Mode ends holds without an explicit override. Battery guard overrides
from the app's Start anyway prompt apply only to the approved hold.
The ordinary battery limit is off until you choose a level under **The battery gets low**. Once set,
it's ignored on AC by default. Turn off **Ignore the battery
limit on power** in Settings → Battery and safety to enforce it while connected to power too.
Changing this choice immediately checks existing holds. Closed-lid safety limits
remain separate, and Stop still requires explicit Resume automation.

CLI errors use stderr. Exit status 4 means automation is paused, and 1 means another
request or connection error. `run` returns its child command's status. If the hold
can't start, including while automation is paused, `run` exits 1 without starting
the command. With
`--json`, app responses include `ok`, optional `id`, `snapshot`, and optional
`code`/`message`; timestamps are Unix seconds. A false `ok` is a failure even when
the response also includes diagnostic state.

App messages are localized, including the ones in `message` and in AppleScript
errors. Scripts should check `ok` and `code`, not the text of `message`. CLI
usage and the text `dilated` writes itself stay English. When it passes on a
`message` from the app, that message is in the app's language.

Unreadable app settings block new holds and renewals with `code: "settingsRecovery"`.
Status and Stop remain available. Recover settings in the app before retrying;
resetting them keeps automation paused and doesn't restore saved timers.

## Local history

The History page shows the last 7 days, then each app-managed session with its duration
and end cause, with a source filter. Overlapping holds count once in **kept awake**. These totals describe
requests made through Dilated, rather than physical Mac uptime. A standalone
`dilated run` without the app isn't included. Automation links retain their own
source, separate from command line requests.

To include system sleep and wake events, turn on **Save awake history** and
**Record sleep and wake** on the History page. Sleep and wake recording
starts off. Dilated records events while it runs. It saves the time, up to 12
active hold labels and its own power assertions before applying sleep or wake
rules. On wake, it adds the reasons macOS reports for that wake and the preceding
sleep. A missing reason appears as **Cause unavailable**.

These events follow the same retention, export and clear settings as awake
history. They have a separate limit of 2,000 events and 2 MB. They don't add
time to the awake totals. JSON exports include them in `powerEvents`.

History stays on this Mac. Recording starts enabled with 30-day retention; choose
7, 30 or 90 days, turn off future recording, export JSON or clear records. Turning
recording back on during a hold begins a new segment. Clear keeps active work
running and starts its history again from that moment. Completed history is bounded
to 2,000 records and 2 MB; up to 1,024 concurrent active entries are recorded.

After a crash, interrupted entries end at their last saved checkpoint, rather
than claiming time while the app was unavailable. Checkpoints run every 20 seconds
while holds are active. A restored timer starts a new history segment with the same
hold ID and original expiry. Durations use wall-clock dates, so changing the system
clock can affect them. Failed writes are reported and retried; corrupt history is
preserved until Clear. No diagnostic/history files are uploaded.

## Closed-lid recovery at login

Dilated registers a background item the first time closed-lid
mode starts. At login, the bundled CLI checks for an interrupted session
without launching the app or restarting a hold. It uses the existing rule
without prompting. If restoration fails, the marker stays for the next app
launch. Preparing for uninstall removes the registration.

## Package preparation

`dilated prepare-update [--json]` prepares an external package upgrade and quits
the app, keeping only unexpired timed holds at their original deadlines.
`dilated prepare-uninstall [--remove-lid-permission] [--json]` removes both login
items, the owned CLI link and the hooks and plugin Dilated added to your coding tools, discards saved holds and quits. Removing the hooks is best effort, so an entry can be left behind if a settings file can't be read or written. It leaves the closed-lid
sudo rule alone unless you pass `--remove-lid-permission`, which asks for an
administrator password; `brew uninstall --zap` removes it too. Both require
closed-lid to be off, and turn it off themselves when it's on only for
[Work with lid closed while agents work](#agent-activity). They remain available while automation is paused
and do not resume it. Errors keep the app open and prevent package preparation.
While a preparation or quit is still under way, and can still be cancelled or
fail, renewing and releasing a hold by ID keep working. New holds and every other
request are refused. An update being installed from inside the app is different:
it still refuses renewals.

The CLI requests termination only from the app process that acknowledged the
preparation. Homebrew's read-only `dilated package-check` rejects a running app,
missing/expired preparation, unconfirmed off power readings, or a remaining
old helper job/process. Fixed read-only system checks are bounded; unknown state
refuses replacement. The cask invokes this check through declarative steps. Preparation lasts ten minutes
and is cleared at the next app start. Reopen Dilated after upgrading. See
[installation](INSTALLATION.md#updates) for the full sequence.

## Automation links

Links are enabled by default and can be disabled in Settings → Advanced.
Supported links are `dilated://awake?for=90m&display=allow`,
`dilated://awake?until=17:00&display=prevent`, `dilated://stop`, and
`dilated://toggle`. Duplicate, conflicting and unknown parameters are rejected.
The additional `lid=closed` option requires **Allow closed-lid automation links** on the
Closed lid page, which is off by default, plus the closed-lid sudo rule. Any website can
open these links, so this gate is separate from ordinary URL automation. Stop
still pauses link starts. With links enabled, stop and toggle can end a manual timer during a pause. Trigger and safety-setting changes aren't supported
by the URL interface.

## Local control protocol

The app listens on a user-only Unix socket inside a private 0700 directory under
the per-user temporary directory (`confstr(_CS_DARWIN_USER_TEMP_DIR)`, under
`/var/folders`), which other accounts can't write to. Its socket is 0600. The
directory name derives from the state directory. The app refuses to use a
directory that isn't owned by the current user with mode 0700, and the CLI
checks the same before connecting and sends nothing unless the listener runs as
the current user. An app lock prevents a second instance from replacing a live
socket. Messages are one JSON object per line, limited to 64 KiB, with bounded
socket reads/writes. A reply to a new hold, a renewal or a release that would be
longer leaves out the `snapshot` and keeps the rest. A minimal status request is `{"action":"status"}`.

`DILATED_STATE_DIR` selects an isolated state directory for development/testing.
Use an absolute path when running CLI commands from different directories.
Normal app state lives in `~/Library/Application Support/Dilated`. Tests do not
read local planning files. This is a single-user local app, not a network service.

## Why is my Mac awake?

Choose Why is my Mac awake? from the menu to open the Awake page. It shows
Dilated's holds under **What's keeping it awake**, then other processes' macOS power
assertions under **Other apps keeping it awake**. Each assertion lists its process,
PID, type and name. The page reads a fresh snapshot when opened or when you choose
**Refresh**, and doesn't poll or save other apps' history.
It can't change another process's assertions. Closed-lid settings and other macOS
behavior can also affect sleep without appearing in this list.

## Agent activity

Dilated shows hook-driven runs in **Agent activity** in the menu
bar. On the **Agents** page, use **Repair**
if you installed an earlier version. Restart the agent and review any new
Codex hooks before the next turn.

A new turn shows **working**. Claude Code prompt notifications, Codex
permission requests, Gemini CLI tool permission requests, Copilot CLI and Grok
Build CLI permission requests or questions and OpenCode questions or permission
requests switch the run to **waiting for input**. Tool activity or an OpenCode
reply can return it to **working**. OpenCode waits for the last open prompt to
close. A stop or end hook releases the hold. The menu shows up to three
**finished** runs for one minute. A late prompt notification can't restart a
finished turn.

For a banner when the state changes, enable **Show notifications** and
**Include agent and script activity** in **Settings → Notifications**.
Background renewals leave the state and waiting timer alone.

**Release while waiting for input** on the Agents page defaults to
**Off**. Choose 2 minutes to 24 hours to release just that run's hold after a
continuous wait. Other holds keep running. Answering after release won't
restore the hold. Start a new turn or use a manual timer to keep the Mac awake.
OpenCode reports the reply. With the others, a command you approve counts as
waiting until it finishes, so a limit shorter than the command releases the hold
while it runs.

**Work with lid closed while agents work** lets hook-driven runs hold closed lid,
so you can shut the lid and your Mac can sleep after the last run finishes. Choose
**Turn on closed lid** on the **Agents** page or, once a run is showing, check it in
the **Agent activity** menu. It needs the closed-lid permission and can be on with no agent
running. Turning it on asks you to review the battery warning if you haven't,
even on the power adapter, unless closed lid is limited to the adapter. It's off
each time Dilated opens. Stop, **Sleep now**, resetting preferences, changing a
closed-lid limit, turning closed lid off for one of its runs or a safety stop
turns it off. Every closed-lid safety limit applies. Turning triggers off leaves
it on.

If it can't turn closed lid on for a run, it turns itself off. Closed lid you
turned on by hand and your armed triggers stay, unless the closed-lid service
itself failed, which ends all of them.

Only runs reported by hooks get closed lid. When the last run that has it
finishes, Dilated waits 60 seconds before turning closed lid off, so a queued
turn can start. Your Mac then sleeps only if the lid is closed. **When holds
finish** waits for those 60 seconds too. A hold that ends another way, such as by
Stop or expiry, gets no wait. An agent that's killed reports nothing, so its
hold, and closed lid with it, can last up to 10 more minutes.

A run gives up closed lid, but keeps its hold, after 30 minutes with no hook
event, because not every agent reports an interrupted turn. The same happens
after 30 minutes of waiting for input without a break. It gets closed lid back at
its next hook event, unless it's still waiting. If nothing else has closed lid on
and the lid is shut, your Mac sleeps as soon as the run gives it up, with no
60-second wait. The cost is that a single step that runs longer than 30 minutes
without a hook event loses closed lid while it runs. OpenCode reports your reply.
With the others, a command you approve counts as waiting until it finishes.
Closed lid you turned on by hand isn't affected.

Preparing for an update or removal turns closed lid off by itself when only
agents hold it.

## Claude Code hooks

The Claude Code row on the Agents page sets up, checks,
repairs or removes Dilated's hooks in `~/.claude/settings.json`. You need Claude
Code 2.1.101 or later. Older versions ignore the whole settings file, your own
settings included, because they don't know the `Interrupt` entry. Existing settings
and unrelated hooks are preserved. Each edit of an existing file saves a private
`dilated-settings-<ID>.backup` beside it and keeps the newest five. Invalid JSON is refused without changing
the file. Restart existing Claude sessions after changing hooks.

The row reads Not set up, Ready or Needs repair. Needs repair includes partial
hooks, a changed app path, or Claude's `disableAllHooks` setting. Install and repair
refuse to write while hooks are disabled, with an explanation. Enable hooks in
Claude settings, then repair. Removal remains available and preserves that setting.

A prompt starts one ten-minute hold per Claude session, with a detached renewer
while the agent process lives, for up to one hour after the last prompt, tool or
waiting hook. Tool calls renew the hold and extend that window. Stop, StopFailure,
Interrupt and SessionEnd release it.

Stop keeps the hold while background agents or workflows are running, within the
same one-hour window. Other background work, such as a shell command or a dev
server, doesn't keep it. If another tool's Stop hook continues the turn, its next
tool result starts the hold again.

With Claude Code 2.1.335 or later, pressing Esc releases the hold. If an agent is
still running in the background, its next tool result starts the hold again. Older
versions report nothing for an interrupted turn, so it can keep the hold until
that one-hour renewal window ends and the remaining ten-minute lease expires. No
hook activity means at most 70 minutes of awake time; use Dilated's Stop to
release it immediately. Quiet turns longer than an hour need an explicit timed
hold. The menu
labels the hold `decided by: hook`. The Awake and History pages show the tool's name.
Dilated's Stop pauses automation, so later hooks cannot recreate an awake hold
until Resume automation. Hook errors stay quiet and never block Claude.

The hook protocol follows [Claude Code's hook reference](https://code.claude.com/docs/en/hooks).

## Other coding agents

On the Agents page, choose **Set up** for your tool, including
OpenCode. Restart the tool to load the changes. All adapters use separate run identities, stay quiet on errors and respect
Dilated's Stop pause. Automatic quiet-turn renewal is bounded to one hour since
actual hook activity, 30 minutes for Antigravity, followed by at most the
remaining ten-minute lease.

| Tool | Default file | Lifecycle and activation |
| --- | --- | --- |
| Codex | `~/.codex/hooks.json` | Prompt begins; tool hooks renew; Stop, Interrupt and SessionEnd release. If another tool's Stop hook keeps a turn going, its next tool result starts the hold again. Review and trust the new hooks in Codex `/hooks` or Settings > Hooks. Configured does not mean trusted or enabled by policy. |
| OpenCode | `~/.config/opencode/plugins/dilated.js` | Busy starts; tools renew; idle, error, deletion and plugin disposal release. Restart OpenCode after changing plugins. Other plugin files are untouched; an unrelated file at this exact path is never overwritten or removed. |
| [Gemini CLI](https://geminicli.com/docs/hooks/reference/) | `~/.gemini/settings.json` | BeforeAgent starts the hold. AfterTool renews it. AfterAgent or SessionEnd ends it. Gemini CLI skips all hooks, including your own, in folders you haven't trusted. |
| Antigravity (CLI, app and IDE) | `~/.gemini/config/hooks.json` | PreInvocation starts or renews the conversation's hold. PostInvocation and PostToolUse renew it. Stop ends it, unless background work is still running. See [Antigravity](#antigravity). |
| [Copilot CLI](https://docs.github.com/en/copilot/reference/hooks-reference) | `~/.copilot/hooks/dilated.json` | UserPromptSubmit starts the hold. PostToolUse renews it. Stop or SessionEnd ends it. |
| [Cursor desktop, now Grok Build](https://docs.grok.com/build/agents-window/hooks) | `~/.cursor/hooks.json` | beforeSubmitPrompt starts the hold for the conversation. postToolUse renews it. stop or sessionEnd ends it. Cursor hooks report no waiting state to Dilated. Dilated's Claude Code hooks ignore turns from Cursor and Grok Build, so install the hooks for those tools. |
| [Grok Build CLI](https://docs.grok.com/build/features/hooks) | `~/.grok/hooks/dilated.json` | UserPromptSubmit starts the hold. PostToolUse or PostToolUseFailure renews it. Stop, StopFailure, StopCancelled (Ctrl+C, a declined permission or the turn limit) or SessionEnd ends it, and so does the idle notification that follows about a minute after a session settles. Permission requests and questions report the run as waiting for input. A subagent's turn is covered by the main turn's hold. If another tool's Stop hook keeps a turn going, its next tool result starts the hold again. Late tool and notification events from an earlier turn are ignored. If you set `GROK_HOME`, copy this file into that folder's `hooks` directory yourself. Grok Build also runs Claude Code hooks, but Dilated's Claude Code hooks ignore its turns, so install these too. Claude Code started from Grok's terminal is counted as its own run. |

Install/repair preserves existing hooks and private backups. If you've joined your
own command to Dilated's in one hook entry, repair leaves that entry as it is. It
doesn't add a second one for that event when the entry starts with Dilated's
command and yours follows after `;`, a new line, `&&` or `||`. Otherwise it adds
Dilated's own beside yours, so Dilated may run twice. Removal deletes only
Dilated's entries or owned plugin. These controls target the default user paths;
custom configuration locations need the equivalent integration in that location.
They do not change Codex trust, managed policy or feature flags. Hooks require a
local runtime capable of executing the installed Dilated CLI.

Contracts: [Codex hooks](https://learn.chatgpt.com/docs/hooks),
[OpenCode plugins](https://opencode.ai/docs/plugins/) and the
[OpenCode 1.19.5 session status schema](https://github.com/anomalyco/opencode/blob/v1.19.5/packages/schema/src/session-status-event.ts).
Fixture configuration, actual CLI/socket isolation and generated plugin execution
are tested; these tests use recorded event shapes without running a live model turn.

### Antigravity

Antigravity setup works for the CLI (`agy`), the desktop app and the IDE, which
all read `~/.gemini/config/hooks.json`. The Gemini CLI setup doesn't cover
Antigravity, which doesn't read hooks from `~/.gemini/settings.json`. Dilated
adds one entry named `dilated` and keeps the file's other entries. If that entry
has `"enabled": false`, the row says it's off. Turn it back on in the file first.

Each conversation and each subagent has its own hold. A Stop that says
background work is still running keeps the hold, unless the turn was cancelled or
failed.

If you end the hold, pause automation, run `dilated agent end` or quit Dilated
during a turn, the rest of that turn leaves it ended and doesn't
reopen the app. A new subagent, or work
Antigravity picks up by itself after a background command finishes, counts as a
new turn. So does a turn that another tool's Stop hook keeps going. A hold that
ran out, because the Mac slept or no events arrived, starts again at the next
model call if Dilated is running.

A user switch that stops holds does not end the turn's hold when **Resume when
you return** is on. The hold comes back with you, and its renewer keeps the lease
while you're away. If the lease ran out anyway, such as across a sleep, the next
model call starts a new one.

A cancelled turn isn't reported. The hold can last up to 40 minutes after the
last hook event: Dilated stops renewing after 30 minutes without one, and the
last 10-minute lease can run on after that. Use Dilated's Stop to release it at
once. A finished turn whose background process keeps running, such as a dev
server, can hold for up to 40 minutes too. One tool call that runs longer than 30
minutes sends no events either, so the hold can end while the call is still
running, within 40 minutes of the event before it. The next model call starts a
new hold. Use a timer for commands that long.

Antigravity has no waiting state in Dilated, because it has no approval or input
event. Its event shapes come from Google's hook documentation and are tested with
fixtures, not with a running Antigravity.

### CPU fallback presets

In Triggers, Agent preset creates an editable rule for the Claude Code, Codex or
OpenCode CLI. It combines the exact process name with total Mac CPU at least
20%, using the existing process and CPU monitors. It adds no monitor or polling
loop. The reason includes `decided by: CPU`; the hold ends on the next trigger
evaluation when either condition stops matching. Stop-pause still wins.

CPU here is system-wide, not per-process. Other work can keep the condition true
while an agent is idle, so use lifecycle hooks when available. Review process
name and threshold before saving.

Older npm installations of Claude Code may run as `node`, so the `claude` CPU
preset will not match them. Matching `node` also matches other Node.js processes.
Install Dilated in Applications before installing hooks or the OpenCode plugin.
After moving the app, use Repair on the Agents page to update
the stored CLI path.
