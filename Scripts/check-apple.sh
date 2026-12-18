#!/bin/sh
# Compile both app variants locally. This does not sign, install, run or upload Senvo.
set -eu
cd "$(dirname "$0")/.."

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

[ "$(uname -s)" = Darwin ] || fail "Apple build checks require macOS with Xcode 26 or newer."
version=$(xcodebuild -version) || fail "Select the full Xcode toolchain before running this check."
major=$(printf '%s\n' "$version" | awk '/^Xcode / { split($2,v,"."); print v[1]; exit }')
[ "${major:-0}" -ge 26 ] || fail "Senvo requires Xcode 26 or newer."
printf '%s\n' "$version"
for sdk in macosx iphonesimulator; do
    sdk_version=$(xcrun --sdk "$sdk" --show-sdk-version) || fail "Missing $sdk SDK in the selected Xcode."
    [ "${sdk_version%%.*}" -ge 26 ] || fail "The $sdk SDK must be version 26 or newer."
done
plutil -lint Config/Info.plist Config/Senvo.entitlements Senvo.xcodeproj/project.pbxproj
test -d App/Assets.xcassets || fail "Missing App/Assets.xcassets."

# Keep derived data out of the synchronized App and SenvoCore folders.
derived="$PWD/.build/AppleChecks"
verify_destination() {
    sdk=$1
    destination=$2
    bundle=$3
    printf '\nBuilding Senvo for %s\n' "$destination"
    xcodebuild -project Senvo.xcodeproj -scheme Senvo -configuration Debug \
        -sdk "$sdk" -destination "$destination" -derivedDataPath "$derived/$sdk" \
        -disableAutomaticPackageResolution -skipPackageUpdates \
        ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
        build
    info="$derived/$sdk/Build/Products/$bundle/Info.plist"
    plutil -lint "$info"
    for key in CFBundleIdentifier NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription \
        SenvoGoogleClientID CFBundleURLTypes.0.CFBundleURLSchemes.0; do
        value=$(plutil -extract "$key" raw -o - "$info") || fail "Missing $key in $sdk build."
        case "$value" in
            ''|*'$('*|*'${'*) fail "Empty or unexpanded $key in $sdk build." ;;
        esac
    done
    test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLName raw -o - "$info")" = Google \
        || fail "Missing Google callback registration in $sdk build."
}

verify_destination macosx "platform=macOS" "Debug/Senvo.app/Contents"
verify_destination iphonesimulator "generic/platform=iOS Simulator" "Debug-iphonesimulator/Senvo.app"
printf '\nBoth unsigned builds passed. Run signed device checks separately using Docs/DeviceChecks.md.\n'
