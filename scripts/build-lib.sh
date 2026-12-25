# shellcheck shell=bash
# Steps shared by scripts/build-app.sh and scripts/build-mas.sh. Source it from the repository root.

# dilated_copy_shell_parts APP SHELL_APP: the automation shell's executable, intents metadata and plug-ins.
dilated_copy_shell_parts() {
    local app="$1" shell_app="$2"
    cp "$shell_app/Contents/MacOS/DilatedApp" "$app/Contents/MacOS/DilatedApp"
    ditto "$shell_app/Contents/Resources/Metadata.appintents" "$app/Contents/Resources/Metadata.appintents"
    ditto "$shell_app/Contents/PlugIns" "$app/Contents/PlugIns"
}

# dilated_copy_static_resources APP: icon, scripting definition, privacy manifest and licenses.
dilated_copy_static_resources() {
    local app="$1"
    cp packaging/Dilated.icns "$app/Contents/Resources/Dilated.icns"
    cp packaging/Dilated.sdef "$app/Contents/Resources/Dilated.sdef"
    cp packaging/PrivacyInfo.xcprivacy "$app/Contents/Resources/PrivacyInfo.xcprivacy"
    cp LICENSE "$app/Contents/Resources/LICENSE"
    cp docs/THIRD-PARTY.md "$app/Contents/Resources/THIRD-PARTY.md"
}

# dilated_add_string_catalog BUNDLE: compiles the string catalog into Contents/Resources/<language>.lproj of the app
# or the control extension, each of which reads its own main bundle, and declares those languages in its Info.plist.
dilated_add_string_catalog() {
    local app="$1"
    xcrun xcstringstool compile packaging/Localizable.xcstrings --output-directory "$app/Contents/Resources"
    python3 scripts/bundle-metadata.py localizations "$app/Contents/Info.plist" packaging/Localizable.xcstrings
}

# dilated_add_usage_descriptions APP: compiles the permission prompts into the app, which alone asks for them.
dilated_add_usage_descriptions() {
    local app="$1"
    xcrun xcstringstool compile packaging/InfoPlist.xcstrings --output-directory "$app/Contents/Resources"
}

# dilated_add_shortcut_phrases APP: compiles the App Shortcut phrases into the app, which alone offers shortcuts, and
# has Apple's processor check them against the app's intents metadata. Needs dilated_copy_shell_parts first.
dilated_add_shortcut_phrases() {
    local app="$1" table
    local resources="$app/Contents/Resources"
    xcrun xcstringstool compile packaging/AppShortcuts.xcstrings --output-directory "$resources"
    # The processor checks translations in the source catalog and English only in a compiled table. It reads
    # just the last --source-file it's given, so each one gets its own run.
    for table in packaging/AppShortcuts.xcstrings "$resources/"*.lproj/AppShortcuts.strings; do
        xcrun appshortcutstringsprocessor --source-file "$table" --input-data-path "$resources/Metadata.appintents" \
            --platform-family macOS --deployment-target 26.0
    done
}

# dilated_add_ui_bundle APP BIN_DIR [--mas-build]: the SwiftPM resource bundle, normalized and lint-checked.
dilated_add_ui_bundle() {
    local app="$1" bundle="$2/Dilated_DilatedUI.bundle"
    test -d "$bundle"
    ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
    python3 scripts/normalize-resource-bundle.py "$app/Contents/Resources/$(basename "$bundle")" ${3:+"$3"}
    plutil -lint "$app/Contents/Resources/$(basename "$bundle")/Contents/Info.plist"
}
