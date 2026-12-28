# Dilated website

Gas Station is the main landing page: yellow and red packaging, Barlow Condensed
headings, and the selected pixel-eyes app icon. Barlow Condensed is fixed for the
selected direction. The masthead wordmark uses the same Barlow Condensed ExtraBold
Italic font file as the native app. The earlier sketchbook disclosure and footer link have been
removed; alternate layout source and icon assets remain local references.

This is buildless HTML, CSS, and JavaScript. Serve `dist/` from any static HTTP
server; it is the complete publication artifact. Assets and release-data paths
are relative, so the page can also be served from a subdirectory. Hosting and
domain setup are handled separately.

The site is deployed to the Vercel project `dilated-website` at
https://dilated.app with `scripts/publish-website.py`. For local
review, serve `dist/` from any static server, for example on
`http://127.0.0.1:5173/`.

## Analytics

The site sends cookieless PostHog page analytics through `e.codeswhat.com`, only
when served from `dilated.app`. Localhost, previews and test runs send nothing.
The code is `dist/analytics/` (`contract.mjs` is the allowlist every event is
rebuilt from). PostHog and web-vitals are vendored unchanged under
`dist/assets/vendor/`, with versions and hashes in its README. The app has no
analytics.

Add `?utm_source=codeswhat-test` to the address when you check the live site, so
the visit stays out of the traffic counts. Add it to every page you open: nothing
is stored in the browser, so following a link to another page drops it. It's the
only query value the contract passes on.

## Release availability

The checked-in page has no app download. The published site gets one from the
release metadata for the stable 2.6.0 release (not a prerelease).
The interactive timer is an illustration and doesn't change Mac power settings.

`app.mjs` fetches `./releases/latest.json` without caching. That file isn't checked in. The
publish step adds it from the accepted release record. Missing, unreadable, or
invalid metadata shows a message with a link to the latest GitHub release and
the Homebrew command. The hidden app
download has no `href` in the HTML.

The release pipeline owns this metadata. An accepted record must contain:

- `released: true`
- A semantic `version` and a positive integer `build` (string or number)
- `downloadURL`, a page-relative path or an HTTPS URL without embedded credentials
- `sha256`, the download's 64-character hexadecimal SHA-256 checksum
- `minimumMacOS`, a dotted version of 26.0 or later
- `architecture: "arm64"`
- Optional `prerelease` (boolean, default false) and `unverified` (array of strings, default empty). A prerelease relabels the download as a beta. `unverified` is accepted in `latest.json` (the publish script validates it) but the frontend doesn't show it.

Relative download paths resolve against the page URL, not the metadata file.
For example, `./releases/Dilated.dmg` works when the site is hosted at `/` or
`/dilated/`. Successful validation reveals the Mac download links, version,
build, system requirements, and a collapsible checksum. The publication pipeline
must verify the actual release artifact before publishing the record; the
frontend validates metadata and displays the checksum.

## Studies and assets

Direct study links remain available:

- `?concept=gas-station`: the selected yellow and red packaging direction
- `?concept=night`: a dark desktop and shift ledger, defaulting to Fraunces
- `?concept=field`: an editorial specimen plate, defaulting to Instrument Serif

Each layout keeps its chosen display face. The typeface picker has been removed;
old font query parameters and saved choices no longer override the design. The fonts are
self-hosted under the SIL Open Font License, with notices beside the files.
Barlow Condensed and Fraunces come from the official Google Fonts repository;
Instrument Sans, Instrument Serif, and JetBrains Mono use the Mouthtype site's
licensed assets.

- [Barlow Condensed source and license](https://github.com/google/fonts/tree/main/ofl/barlowcondensed)
- [Fraunces source and license](https://github.com/google/fonts/tree/main/ofl/fraunces)
- Font notices: `dist/assets/fonts/OFL-*.txt`

The original pixel eyes preserve the awake-frame geometry from
`design/menubar/glyphs.json`. The selected icon's canonical artwork is
`design/app-icon/gas-station.svg`; `swift design/app-icon/generate.swift`
regenerates the native icon and synchronizes its website SVG. The other SVGs
remain browser-only icon studies. Static hosting needs no app source or private
planning files.

## Verification

Run all behavior checks with `node --test website/tests/*.test.mjs` from the repo
root. Syntax checks are `node --check website/dist/app.mjs`,
`node --check website/dist/state.mjs`, and `node --check website/dist/release.mjs`.

Browser checks run the page in Chromium, Firefox and WebKit with Playwright. Run
`bash scripts/verify-website-browsers.sh` from the repo root. It installs the pinned
dependencies and browsers, serves `dist/` with the CSP from `vercel.json`, and fails on
console errors, CSP violations, layout overflow or menu regressions. It runs in the
required `verify` CI job, and the tooling lives in `website/` outside `dist/`, so it
isn't published.

The earlier page passed CUA Chrome checks on desktop and at 390px. All nine
layout/typeface combinations fit at 390px without horizontal overflow. Timer
start/stop, CLI copy feedback, expandable notes, study controls, and the icon SVG
target were exercised. In-memory HTTP fixtures verified that accepted release
data reveals all three download links, version, build, requirements, and checksum;
bad data preserves the testing state. No release metadata fixture is stored in
`dist/`, and no actual app download was tested in this pass.
Reduced motion disables transitions and the tilted package hover.


## Current local review

The utility/hero labels, section numbers, sketchbook and its footer link were
removed. The phrase strip scrolls a seamless repeated group, pauses on hover or
focus, has an explicit pause/resume control, and stays still with reduced motion.
The release section presents the yellow icon on a dark Dock tray. The interactive
preview uses the exact lidded menu bar frame while stopped, and open eyes while
awake. Its closed/open state was exercised in local Chrome; seven Node checks
and JavaScript syntax checks pass. The replacement menu was checked at 390×844 and 320×844 in local Chrome. Current progress and outstanding work are in the private roadmap.

The preview menu now copies the app's real menu (`AwakeMenu.make`) instead of a
branded card: a status header, "Automation paused" when it applies, Keep Awake or
Stop all & pause automation (⌘ D), Resume automation while paused, and "Keep awake for", "Awake reasons"
and "Extend" submenus. "Allow display sleep for" and "Work with lid closed for"
checkboxes follow the newest hold, followed by "When holds finish". The last group
is "Why is my Mac awake?", Settings…, "Check for Updates…", About, the "Support
Dilated" submenu (GitHub Sponsors and Donate) and Quit. It uses the system font and follows the light or dark appearance.

Where the preview is at least 556px wide inside its border, room for the widest
menu beside the widest submenu, submenus fly out to the left and open on hover,
click or ArrowRight. In a narrower preview (a container query, whatever the window
width) they list inside the menu, which scrolls within the preview. Hover only
highlights there: a list opens or closes by click or Enter and opens with
ArrowRight. With focus in a submenu, Escape or ArrowLeft closes it. From the main
menu, Escape closes the menu and ArrowLeft does nothing.

The menu is built from data. `dist/demo-state.mjs` holds the hold list and
`menuModel`, and `dist/demo.mjs` only renders it, so the labels are covered by
Node tests without a DOM. Stop ends all preview holds and pauses automation. A new
timer keeps that pause until Resume. Awake reasons lists up to six holds, each
of which can be stopped on its own, and counts any others. Extend adds 15 minutes or an hour. Custom durations, end times and download watchers are labeled
“App only” and leave the menu open. "Why is my Mac awake?", Settings…,
"Check for Updates…", About and the two support choices close the menu without
opening anything. The lid checkbox only flips its mark. Display preference and Quit
are simulated locally. Outside click, Escape, arrow keys and focus return are
supported. Verification is `node --test website/tests/*.test.mjs` plus
`bash scripts/verify.sh`.
Awake Facts is white, and the command example is a dark terminal panel.
