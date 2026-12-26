#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --arch arm64 --jobs 4
# Mounted views render synchronously on the main actor; keep deadline tests in a separate run.
# A test that pumps RunLoop.main belongs here too: RunLoopAlertTests fails if its alert runs inside another test's task.
# MainActorBlockingTests block the main thread on purpose, so they run here too, apart from the parallel suites.
process_suites='AgentRenewerProcessTests|ClaudeHookProcessTests|AgentAdapterProcessTests|CLI(Run)?CommandProcessTests'
mounted_suites='AboutSettingsTests|DirectChannelSurfaceTests|AwakeInspectorTests|Settings(ContentInteraction|GroupLayout|Render|Scroll|Search|Window)Tests|MountedSettingsTests|ReadabilityRenderTests|FirstRunCardTests|TriggerEditorInteractionTests|PackageSheetDismissalTests|MainActorBlockingTests'
# DILATED_COVERAGE=1 (set by CI) instruments all three runs and exports Sources/ coverage to .build/coverage/lcov.info.
coverage_args=()
if [ -n "${DILATED_COVERAGE:-}" ]; then
  coverage_args=(--enable-code-coverage)
  rm -rf .build/coverage
fi
bash scripts/swift-test.sh --jobs 4 ${coverage_args[@]+"${coverage_args[@]}"} --skip "$mounted_suites|$process_suites"
[ -z "${DILATED_COVERAGE:-}" ] || bash scripts/coverage-lcov.sh save
# The real CLI/socket fixture needs cooperative-pool capacity for its server handler.
# Run it outside the parallel app suites instead of extending the production socket timeout.
bash scripts/swift-test.sh --jobs 4 ${coverage_args[@]+"${coverage_args[@]}"} --filter "$process_suites"
[ -z "${DILATED_COVERAGE:-}" ] || bash scripts/coverage-lcov.sh save
bash scripts/swift-test.sh --jobs 4 ${coverage_args[@]+"${coverage_args[@]}"} --filter "$mounted_suites"
if [ -n "${DILATED_COVERAGE:-}" ]; then
  bash scripts/coverage-lcov.sh save
  bash scripts/coverage-lcov.sh export
  python3 -I scripts/coverage-floor.py .build/coverage/lcov.info
fi
python3 -m unittest discover -s Tests/ReleaseTests
python3 -I scripts/check-strings.py
node --test website/tests/*.test.mjs
for module in website/dist/*.mjs website/dist/analytics/*.mjs; do node --check "$module"; done
swift format lint --strict --recursive Sources Tests Package.swift design/menubar/generate.swift design/app-icon/generate.swift scripts/dmg/background.swift scripts/dmg/volume-icon.swift
for script in scripts/build-app.sh scripts/swift-test.sh scripts/verify.sh scripts/verify-website-browsers.sh scripts/coverage-lcov.sh scripts/check-commit-msg.sh; do bash -n "$script"; done
bash -n packaging/mas/dilated-power
bash -n scripts/build-mas.sh
bash -n scripts/build-lib.sh
python3 -m unittest Tests/ReleaseTests/test_check_mas_bundle.py
plutil -lint packaging/mas/Info-MAS.plist
plutil -lint packaging/mas/Dilated-MAS.entitlements
bash -n scripts/mas-check-lib.sh
bash -n scripts/mas-repair-agent-check.sh
bash -n scripts/mas-crash-revert-check.sh
bash -n scripts/closed-lid-setup-check.sh
plutil -lint packaging/mas/com.codeswhat.dilated.closed-lid-repair.plist
python3 -c 'import ast; from pathlib import Path; [ast.parse(file.read_text(), filename=str(file)) for file in Path("scripts").rglob("*.py")]'
plutil -lint packaging/Info.plist
plutil -lint packaging/Dilated.entitlements
plutil -lint packaging/com.codeswhat.dilated.helper.plist
plutil -lint packaging/com.codeswhat.dilated.login-recovery.plist
plutil -lint packaging/Version.plist
plutil -lint packaging/PrivacyInfo.xcprivacy
