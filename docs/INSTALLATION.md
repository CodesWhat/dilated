# Installation and removal

Dilated targets macOS 26 or later on Apple Silicon. Download the current
release as a signed, notarized DMG from
https://dilated.app/download/file, or run
`brew install --cask codeswhat/tap/dilated`. The fully qualified name trusts that
cask. Running `brew info` or `brew fetch` on the bare tap may ask for
`brew trust --cask codeswhat/tap/dilated`. The GitHub release at
https://github.com/CodesWhat/dilated/releases carries the DMG,
ZIP, their sha256 files and `release-manifest.json`. The source tarball is at
https://dilated.app/source.

## Local builds and first launch

Run `bash scripts/build-app.sh` from the repository. The resulting
`build/Dilated.app` is ad-hoc signed by default. An installed Developer ID identity
can be selected with `DILATED_SIGN_IDENTITY`; signing alone does not notarize it.
Local builds have updates disabled.

Open the app bundle to review ordinary keep-awake behavior. The first Keep Awake
starts an indefinite system hold, allows display sleep and leaves closed-lid off.
**End** releases one hold. **Stop all & pause automation** ends all app-managed holds and keeps automation paused until you choose **Resume automation**. [Standalone runs](AUTOMATION.md#standalone-runs) can continue to keep your Mac awake.
That pause survives relaunch and reboot. A manual hold remains available while
automation is paused.

If saved settings can't be read, Dilated restores no timers and keeps automation
paused. Open Dilated and choose Reset unreadable settings to recover. Reset
saves the original file privately under Application Support/Dilated/recovery,
persists the pause, then writes defaults. Review Settings → Battery and safety before starting
another hold. Automation still requires an explicit Resume automation afterward.

For closed-lid setup, use a signed, notarized copy of Dilated installed at
`/Applications/Dilated.app`. Launch that copy rather than the app on a mounted
disk image.

## Command line tool

The Homebrew cask already links `dilated`, so you can skip this if you installed
that way. The button only checks `~/.local/bin`, so it still says Install.
Choosing it adds a second link there, and Remove leaves Homebrew's link alone.

Before you install it, move Dilated to Applications, or at least off its disk
image. Install refuses while the app is on a read-only volume.

Settings → Advanced → Command line tool → Install creates
`~/.local/bin/dilated`, pointing at the CLI in the current app bundle. The
installer refuses to replace another file or a link owned by another app. The
exception is a broken link to a `Dilated.app` that's no longer there, for example
after you move the app. Install replaces that one.
Once installed, the same button becomes Remove. Removal
unlinks the command pointing into this copy of the app, including a broken link
to that exact path, or a broken link to a `Dilated.app` that's no longer there.
It preserves the bundled CLI and unrelated commands.
Keep `~/.local/bin` on PATH. The bundled CLI also works directly, for example
`/Applications/Dilated.app/Contents/MacOS/dilated status --json`.

`dilated status --json` queries the running app without launching it. See
[automation](AUTOMATION.md) for holds, command runners, exit statuses and pause
behavior.

## Closed-lid permission

Ordinary awake holds need no special permission. Closed-lid mode needs one
thing: a narrow sudo rule that lets Dilated turn macOS's sleep-disable setting
on and off without a password. Dilated has no root helper. Its only
background item is the login recovery check described below.

The rule is the file `/private/etc/sudoers.d/dilated`, owned by root:wheel with
mode 0440. It lets members of the `admin` group run exactly two commands as root
without a password: `/usr/bin/pmset -a disablesleep 0` and
`/usr/bin/pmset -a disablesleep 1`. Nothing else. Any process running as an admin
user can use it to toggle sleep, and you accept that when you install it.

If you used the separate Closed-Lid Setup app, see
[how to remove it](#remove-the-old-closed-lid-setup-app).

To set it up, open Closed lid and choose Set up in the Permission group, or run `dilated lid-permission install`. macOS asks for an
administrator password once. Dilated writes the file, checks it with `visudo -c`
and removes it again if the check fails. An installed rule isn't a lid session:
closed-lid still has to be enabled explicitly for an awake hold.

`dilated lid-permission status [--json]` prints one of these states:

- `ready`: the rule is installed, matches exactly and works.
- `notInstalled`: no rule, and no other rule that allows the command.
- `needsRepair`: the file exists but its contents, owner or mode differ. Run
  `dilated lid-permission install` to rewrite it.
- `blocked`: the file is right but sudo doesn't honor it, for example because
  sudoers no longer includes `/private/etc/sudoers.d`.
- `notAdmin`: your account isn't an administrator, so the rule can't cover it.
- `allowedByOtherRule`: another rule already lets you run the command without a
  password, such as the one Amphetamine installs. Closed-lid works, and Dilated
  leaves that rule alone.

Standard (non-admin) accounts can't use closed-lid mode. If sudo can't run the
command when you enable closed-lid, Dilated refuses and tells you to set the
permission up again. If it can't turn sleep back on, it keeps retrying, shows
an alert with Restore normal sleep (which asks for your password), and blocks
updates until sleep is confirmed normal. Quitting then asks whether to keep
Dilated open or quit anyway. If you quit anyway, your Mac may stay awake with
the lid closed until sleep is restored. Logging out, restarting or shutting down
doesn't wait for that question, so your Mac may stay awake with the lid closed
until sleep is restored, and Dilated tries again the next time it opens.

### If Dilated crashes

When a closed-lid session starts, Dilated writes a session marker and starts a
small detached watchdog process. If the app dies, the watchdog restores normal
sleep within seconds. If the watchdog can't, the next launch of Dilated sees the
marker and reverts sleep. While the app is running, a 90-second lease also ends
the session if the app stops responding.

Dilated registers a background item when you use closed-lid mode.
If a restart interrupts cleanup, the item checks for a leftover session at
your next login without opening Dilated. It uses the existing sudo rule to
restore normal sleep and checks both the current and saved settings before
clearing the marker. It leaves live sessions alone.

Keep Dilated enabled under **System Settings → General → Login Items & Extensions**
for this check. **Open at login** can stay off. If the background item is
disabled or the rule is missing, open Dilated to check sleep and follow any
restore instructions. To restore sleep manually, run `sudo pmset -a disablesleep 0`.

Closed lid stops at 20% battery and after eight hours on battery by default. Battery, thermal, Low Power Mode and optional AC-only guards run inside
the app.

### Upgrading from a helper build

Earlier betas used a privileged helper approved in Login Items. The first launch
after upgrading unregisters it, confirms its launchd job is gone and, if the
helper left sleep disabled, restores it. The Closed lid page shows the result, and tells
you if anything needs attention. Set up the sudo rule afterward to use
closed-lid again. If you'd rather clean up by hand, remove the Dilated entry
under System Settings → General → Login Items & Extensions.

## Updates

Builds you make yourself don't check for updates. Released builds, betas
included, use the Sparkle feed at
https://dilated.app/updates/appcast.xml with updates enabled. The feed
and update archives are signed. Builds from 1.1.0 ask on the second
launch whether to check for updates automatically (1.0.1 has automatic checks off
and doesn't ask). The choice lives in Settings → General
under Check automatically. Updates wait until closed-lid mode is off.

A planned in-app update restores only unexpired timed holds, preserving their
original deadlines and rechecking guards. Indefinite manual holds do not return.
Stop's automation pause remains in effect. An ordinary relaunch does not re-enable closed-lid.

Manual Quit ends app-managed holds and discards saved timers. Quitting and
replacing the app therefore does not preserve timers for an update.

The Homebrew cask is published at `codeswhat/tap/dilated`. Homebrew does not
expose upgrade versus uninstall to its preflight hook, so Dilated requires an
explicit preparation command instead of a generic Quit step:

1. For an upgrade, run `dilated prepare-update`. It requires closed-lid to be
   off, and turns it off itself when it's on only for
   [Work with lid closed while agents work](AUTOMATION.md#agent-activity). It
   saves only unexpired timers with their original
   deadlines and quits the app. Launch-at-login and the owned CLI link are kept.
2. Run the Homebrew upgrade within ten minutes of preparing, then reopen
   Dilated whenever you like. Timers that haven't expired come back with their
   original deadlines, subject to current guards. The sudo rule stays installed,
   so closed-lid keeps working after the upgrade.
3. For removal, turn off closed-lid mode, then run `dilated prepare-uninstall`
   before Homebrew uninstall. Closed lid that's on only for agents is turned off
   for you. This
   removes both login items, the owned CLI link and the hooks and plugin Dilated added to
   Claude Code, Codex, OpenCode, Gemini CLI, Antigravity, Copilot CLI, Cursor and
   Grok Build CLI, discards holds and quits. Removing the hooks is best effort:
   if a settings file can't be read or written, its entry can be left behind.
   Add `--remove-lid-permission` to delete the sudo rule too (asks for your
   password). Without it the rule stays, and `brew uninstall --zap` removes it.
   Preferences remain available for a later reinstall.

Versions 1.0.0-beta.1 and beta.2 can fail `dilated prepare-update` with
"Operation not permitted" when macOS reports the old helper as not found. Update
those installs with Check for Updates in Settings → General instead.

Preparation requires closed-lid to be off, and turns it off by itself only when
agents alone hold it. A failure
keeps the app open and blocks the package operation. Preparation expires after
ten minutes and is invalidated when the app starts again. The cask checks the
preparation, absence of the app, confirmed off power readings, absence of the
old helper job and absence of its process before allowing replacement or removal.
Unknown states block it. Run preparation again if the window expires or you
reopen Dilated before the package operation. `dilated package-check` is the
read-only CLI part of this preflight; it does not start the app.

## Remove Dilated

End closed-lid sessions before removal. Remove the permission while Dilated is
still in Applications:

1. In Settings → General, turn off Open at login if enabled.
2. On the Closed lid page, choose Remove in the Permission group, or run
   `dilated lid-permission remove`. Either asks for your administrator password
   and deletes `/private/etc/sudoers.d/dilated`. Dilated confirms normal sleep
   first. If it can't, leave the app installed and use the reported error.
3. Run `/Applications/Dilated.app/Contents/MacOS/dilated prepare-uninstall`.
   This removes the recovery item, the CLI link this copy owns and Dilated’s
   agent integrations. It ends app-managed holds, discards saved timers and
   quits Dilated. A standalone `dilated run` continues until its command finishes.
   Removing the hooks is best effort: if a settings file can't be read or
   written, its entry can be left behind.
4. Move Dilated.app to Trash.

### Remove the old Closed-Lid Setup app

Older releases offered a separate app called Dilated Closed-Lid Setup. Dilated
doesn't need it. To remove it:

1. End any closed-lid session in Dilated first. Otherwise your Mac could be left
   unable to sleep.
2. Open Dilated Closed-Lid Setup, choose **Remove**, then delete it.
3. If you're keeping Dilated, open Closed lid. If it asks for permission, choose
   **Set up**. The setup app also removes the sudo rule if it installed it.

### If you already deleted Dilated

Confirm normal sleep before manual cleanup.
Run both checks in Terminal.

```sh
pmset -g | grep SleepDisabled
plutil -extract SystemPowerSettings.SleepDisabled raw -expect bool -o - /Library/Preferences/com.apple.PowerManagement.plist
```

The first command must show `SleepDisabled 0` and the second must print `false`.
If either reading is missing or unreadable, leave the rule in place.
If Dilated left sleep disabled, run `sudo pmset -a disablesleep 0` and repeat both checks.
Only remove the rule with `sudo rm /private/etc/sudoers.d/dilated` if both checks
confirm normal sleep and Dilated installed the rule.

Normal removal preserves preferences in
`~/Library/Application Support/Dilated`. Removing those preferences is a
separate reset, after the app has stopped. Deleting the app first does not
verify that sleep-disable was cleared.

Keep the app installed if macOS cannot confirm normal sleep.

Each release's `dilated.rb` Homebrew cask, with its exact version and DMG digest,
is published at `https://dilated.app/releases/<version>/dilated.rb`. The Homebrew
tap is updated separately.

Before downgrading to an older beta, quit Dilated and back up the entire
`~/Library/Application Support/Dilated` folder, including both `triggers.json`
and `triggers-v2.json` when present. If you set `DILATED_STATE_DIR`, back up that
directory instead. Export preferences does not include trigger rules. Quit
Dilated before restoring the folder from your backup.

Versioned trigger storage keeps all rules in `triggers-v2.json` and writes a
beta.11-compatible subset to `triggers.json`. Network and disk throughput rules
stay in the versioned file while an older build runs. On returning, edits,
additions and deletions made in the older build are reconciled with the preserved
rules. Keep both files together. An unreadable file, an unsupported schema or
conflicting edits after an interrupted save block further trigger saves and keep
the original files. Restore the full backup before editing in that case.

A build with versioned storage migrates existing triggers on startup. This
protection starts after that migration succeeds.
It cannot recover rules already overwritten by an older build. Builds without
versioned storage can still replace rules they cannot read, so a full backup is
required before downgrading.
