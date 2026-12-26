#!/usr/bin/env bash
# Draws the Settings screens in German. `swift test` has no German strings to load, so this runs the
# test helper from a folder that holds the compiled catalog. Light appearance only.
# Usage: scripts/render-german.sh <output-dir>
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?usage: scripts/render-german.sh <output-dir>}"
swift build --jobs 4 --build-tests
products="$(swift build --show-bin-path)"
developer="$(xcode-select -p)"
runner=.build/render-german
mkdir -p "$runner"
cp "$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper" "$runner/runner"
xcrun xcstringstool compile packaging/Localizable.xcstrings --output-directory "$runner"
tests="$products/DilatedUITests.xctest/Contents/MacOS/DilatedUITests"
DILATED_SETTINGS_PREVIEWS="$output" \
  DYLD_FRAMEWORK_PATH="$developer/Platforms/MacOSX.platform/Developer/Library/Frameworks:$products/PackageFrameworks:$products" \
  DYLD_LIBRARY_PATH="$developer/Platforms/MacOSX.platform/Developer/usr/lib" \
  "$runner/runner" --test-bundle-path "$tests" --filter ReadabilityRenderTests "$tests" \
  --testing-library swift-testing -AppleLanguages '(de)'
