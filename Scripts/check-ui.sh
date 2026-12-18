#!/bin/sh
# Use the isolated -SenvoUITest mailbox in Debug. No live sign-in.
set -eu
cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ]; then
    echo 'Native UI automation requires macOS with Xcode 26.' >&2
    exit 1
fi
case "${1:-simulator}" in
    mac) destination="platform=macOS" ;;
    simulator)
        phone=$(xcrun simctl list devices available --json | python3 -c '
import sys,json,re
for runtime, phones in sorted(json.load(sys.stdin)["devices"].items(),reverse=True):
    if re.search(r"iOS-26(-|$)", runtime):
        choices=[p for p in phones if p["name"].startswith("iPhone")]
        if choices:
            print(next((p for p in choices if p["state"]=="Booted"), choices[0])["udid"])
            break
else:
    sys.exit("No iPhone simulator running an iOS 26 runtime is available.")')
        destination="platform=iOS Simulator,id=$phone" ;;
    *) echo "Usage: $0 [mac|simulator]" >&2; exit 2 ;;
esac
xcodebuild -project Senvo.xcodeproj -scheme Senvo -configuration Debug \
    -destination "$destination" -parallel-testing-enabled NO \
    -only-testing:SenvoUITests -derivedDataPath "$PWD/.build/AppleUI" test
