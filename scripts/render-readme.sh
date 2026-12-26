#!/usr/bin/env bash
# Draws the README pictures at 2x from the version in packaging/Version.plist, without showing a
# window or launching the app. Like render-german.sh, it runs the test helper from a folder that
# holds the compiled catalog, with an empty home folder.
# Usage: scripts/render-readme.sh <output-dir>   (scripts/render-readme.sh docs/screenshots)
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?usage: scripts/render-readme.sh <output-dir>}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
swift build --jobs 4 --build-tests
products="$(swift build --show-bin-path)"
developer="$(xcode-select -p)"
runner=.build/render-readme
mkdir -p "$runner/home"
cp "$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper" "$runner/runner"
xcrun xcstringstool compile packaging/Localizable.xcstrings --output-directory "$runner"
tests="$products/DilatedUITests.xctest/Contents/MacOS/DilatedUITests"
DILATED_README_PICTURES_DIR="$output" CFFIXED_USER_HOME="$PWD/$runner/home" \
  DYLD_FRAMEWORK_PATH="$developer/Platforms/MacOSX.platform/Developer/Library/Frameworks:$products/PackageFrameworks:$products" \
  DYLD_LIBRARY_PATH="$developer/Platforms/MacOSX.platform/Developer/usr/lib" \
  "$runner/runner" --test-bundle-path "$tests" --filter ReadmeRenderTests "$tests" \
  --testing-library swift-testing -AppleLanguages '(en)' -AppleLocale en_US \
  -NSRequiresAquaSystemAppearance YES -AppleShowScrollBars WhenScrolling
if command -v oxipng >/dev/null; then
  for name in awake triggers agents history battery-and-safety keep-awake; do
    oxipng -o 4 --strip safe -q "$output/$name.png"
  done
fi
