# Releasing Dilated

How a build goes from version bump to a verified public download. Run the steps in order.

## 1. Bump version and notes

`packaging/Version.plist` holds the release metadata. `DilatedDisplayVersion` carries the prerelease label (`1.0.0-beta.1`). `CFBundleShortVersionString` stays numeric (`1.0.0`). `CFBundleVersion` is a positive integer that goes up for every distributed build.

Update `packaging/ReleaseNotes.txt` in the same change. It's embedded in the Sparkle appcast, so keep it to a few lines. Update the README and website copy if the version or status changed.

## 2. Tag the reviewed revision

Land the work on `main` through a dev-branch PR. Tag the reviewed `main` revision `v<display version>`, for example `v1.0.0-beta.1`, and push the tag straight away. With `fetch.pruneTags` on, the next `git fetch` deletes a tag that is not on GitHub yet. The release scripts refuse a dirty tree or a HEAD that isn't that tag.

## 3. Package

From the exact tag:

```sh
python3 scripts/package-release.py --output-dir /absolute/path/to/release-output
```

This builds, signs and notarizes the app, makes the ZIP, then builds, signs and notarizes the DMG. Each is stapled and checked with Gatekeeper. Notarization uses the App Store Connect key in `~/.appstoreconnect` (`config.env` plus `private_keys/AuthKey_<ASC_KEY_ID>.p8`). The script never prints the key, key ID or issuer. Pass `--notary-profile <name>` to use a Keychain profile instead. If Apple rejects a submission, read the saved log. Don't force it.

Releases sign by the SHA-1 of the Developer ID Application certificate (`DEVELOPER_ID` in `scripts/package-release.py`, shared by `build-dmg.py`), not by name, because the login Keychain holds two certificates with the same name and `codesign -s "<name>"` fails as ambiguous. When the current certificate expires (2028-01-13) or a new one is made, update that constant.

## 4. Write the acceptance record

For a GA release, skip this step. Dilated carries a standing owner waiver (decided 2026-11-29): direct releases ship without the hardware acceptance checks. When `--acceptance` is omitted, the stage script builds the record from the release manifest. All 14 checks are `notRun`, the `ownerWaiver` block names Scott Benson and today's date, and the record is saved as `acceptance.json` in the release directory next to the artifacts (staging regenerates its own waiver record on a retry, but refuses to overwrite any other existing `acceptance.json`). The public manifest and `latest.json` still list the checks as unverified, and `acceptanceVerified` stays `false`. A prerelease has no standing waiver, so it always needs an explicit record.

Before a GA release with real runs, check the admin prompt and cancelling it, sudo rule integrity and revocation, CLI linking without overwriting files, upgrading from a helper build, an actual older-to-newer Sparkle update, uninstall and normal sleep. Closed-lid checks also cover macOS 26 and 27, app crash, heartbeat loss, reboot, guard transitions and power/display changes. Power-setting experiments need bounded execution and independent cleanup. Releases are checked on the maintainer's Mac only, with no second-machine install check. Keep failed and unavailable checks open in the record rather than substituting them.

To record real runs instead, pass an explicit `--acceptance` file. It overrides the standing waiver. The file is a JSON record tied to the exact artifacts:

```json
{
  "version": "1.0.0-beta.1",
  "build": "6",
  "sourceRevision": "<40-character commit>",
  "archiveSHA256": "<ZIP digest from release-manifest.json>",
  "dmgSHA256": "<DMG digest from release-manifest.json>",
  "checks": {
    "macOS26ClosedLid": {
      "status": "passed",
      "machine": "<machine name>",
      "macOS": "26.x",
      "evidence": "<what was run and what happened>"
    }
  }
}
```

`checks` needs an entry for every name in `ACCEPTANCE_CHECKS` in `scripts/stage-public-release.py`: `macOS26ClosedLid`, `macOS27ClosedLid`, `sudoRuleRevoked`, `appCrashRecovery`, `heartbeatExpiry`, `stopResume`, `guardTransitions`, `rebootRecovery`, `adminPromptCancelled`, `helperMigration`, `sudoRuleIntegrity`, `sparkleUpgrade`, `uninstallNormalSleep` and `nativeUI`. Each has `status`, `machine`, `macOS` and `evidence`.

For GA releases, every check in `ACCEPTANCE_CHECKS` must be `passed`. For an alpha, beta or rc, `appCrashRecovery`, `heartbeatExpiry` and `stopResume` must be `passed`, and so must at least one of `macOS26ClosedLid` or `macOS27ClosedLid`, on any supported macOS. The others can be `failed` or `notRun`, with evidence saying why. Staging lists those, including whichever closed-lid check wasn't passed, as unverified in the manifest and `latest.json`. Fixtures and mock runs aren't hardware evidence.

A GA can ship with unrun checks only through an explicit owner waiver in the same record:

```json
"ownerWaiver": {
  "by": "<name>",
  "date": "YYYY-MM-DD",
  "reason": "<why the checks are being skipped>",
  "checks": ["rebootRecovery", "nativeUI"]
}
```

`by`, `date` (`YYYY-MM-DD`) and `reason` must be non-empty, and `checks` must name only real `ACCEPTANCE_CHECKS` entries. It has to list every check that isn't `passed` (`notRun` or `failed`) and none that is. A passed check still needs its machine, macOS and evidence on this exact artifact. Staging then treats the waived checks like a prerelease's unverified ones (manifest and `latest.json`) and also writes `acceptanceVerified: false` and the `ownerWaiver` block into `release-manifest.json`. A waiver never loosens a prerelease's rules, and a GA without one still needs every check `passed`. A waiver records a decision. It never turns an unrun check into a passed one.

`freshInstallVerified` in the public manifest is `true` only when the record has a `freshInstall` entry with status `passed`, plus machine, macOS and evidence. Otherwise it is `false`.

The generated cask removes the closed-lid sudo rule (`/private/etc/sudoers.d/dilated`) with a `zap` stanza only. It is never in `uninstall`, because Homebrew runs uninstall during an upgrade and that would strip the rule from every upgraded install.

## 5. Stage the public release

```sh
PUBLIC_DIR="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/build/public-release-assets"
python3 scripts/stage-public-release.py /absolute/path/to/release-output/<version> \
  --public-dir "$PUBLIC_DIR"
```

Add `--acceptance /absolute/path/to/acceptance.json` for a prerelease, or for a GA with a real recorded run.

`--public-dir` is always the retained `build/public-release-assets` in the main checkout, never a per-worktree or per-release path. The `git rev-parse` line resolves to the main checkout from any worktree, and it is also the default when `--public-dir` is omitted. A Vercel deploy replaces the whole site, so publishing from a fresh directory drops every earlier release; the stage script warns on stderr when the directory has no history but https://dilated.app already has a release.

It re-checks the tag, digests, notarization and the extracted app, builds the source tarball from the tag, generates and verifies the signed appcast, writes `latest.json` and `dilated.rb`, and adds the release to `build/public-release-assets`. Keep that directory between releases. Published versioned files are immutable and only the feed and `latest.json` get replaced.

## 6. Publish the website

```sh
python3 scripts/publish-website.py --public-dir "$PUBLIC_DIR"
python3 scripts/publish-website.py --public-dir "$PUBLIC_DIR" --production
```

The first run only validates. Before deploying, `--production` fetches the live `latest.json` and appcast and refuses if the directory lacks any release they reference (a directory holding only the new release gets its own error). If dilated.app can't be fetched it refuses too, unless you pass `--allow-offline`. It then deploys the committed `website/dist` plus the retained `releases/` and `updates/` to the Vercel project. The checkout has to be clean, and `/download/file` and `/source` in `website/vercel.json` have to point at the staged release. Update them in the version bump if they don't.

## 7. Homebrew and GitHub

Copy the staged `dilated.rb` from `releases/<version>/` into `Casks/dilated.rb` on a branch in `CodesWhat/homebrew-tap` and open a pull request. Its `main` only takes pull requests. Attach the DMG, ZIP, their `.sha256` files, `release-manifest.json` and the staged appcast (`updates/appcast.xml` in `$PUBLIC_DIR`) to the GitHub release for `v<display version>`, marked as a prerelease for alpha, beta and rc.

Publishing the release triggers `.github/workflows/release-sign.yml`. It downloads the DMG, ZIP and appcast, signs each with keyless cosign, attaches the `*.sigstore.json` bundles and an SPDX SBOM to the release, and records build provenance and SBOM attestations. It never changes or re-uploads the original assets. To sign an existing release or re-run it, dispatch the workflow from the tag itself, for example `gh workflow run release-sign.yml --ref v1.0.1 -f tag=v1.0.1`. The run fails before attesting provenance if its commit isn't the tag's commit, so a dispatch from `main` is refused. Tags that aren't `v<semver>`, such as `mas/*`, are refused.

Verify a downloaded asset with its bundle:

```
cosign verify-blob --bundle Dilated-1.0.1-macos-arm64.dmg.sigstore.json \
  --certificate-identity-regexp '^https://github.com/CodesWhat/dilated/\.github/workflows/release-sign\.yml@' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  Dilated-1.0.1-macos-arm64.dmg
gh attestation verify Dilated-1.0.1-macos-arm64.dmg --repo CodesWhat/dilated
```

## 8. Verify after publishing

Fetch these without any authentication and compare checksums against the manifest:

- `https://dilated.app/updates/appcast.xml`
- `https://dilated.app/releases/latest.json`
- `https://dilated.app/download/file`, the full DMG, then its SHA-256
- `https://dilated.app/source`

Check the downloaded DMG with `codesign`, `stapler validate` and `spctl`. A 200 or a signed feed doesn't prove an update installs over an older build, so test that separately.

## Signing

The Sparkle signing key lives in the Keychain under account `com.codeswhat.dilated`. Never export it into source, deployment files or logs.
