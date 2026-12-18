#!/bin/sh
# Offline checks against a clean, unconfigured source tree.
set -eu
cd "$(dirname "$0")/.."
python3 Scripts/validate-project.py
python3 Scripts/check-docs.py
swift --version
set --
if [ "$(uname -s)" = Linux ]; then
  set -- -Xswiftc -use-ld=lld
fi
(
for platform in arm64-apple-macosx26.0 arm64-apple-ios26.0; do
  if [ "$(uname -s)" = Darwin ]; then
    case "$platform" in
      *macosx*) SDKROOT=$(xcrun --sdk macosx --show-sdk-path) ;;
      *ios*) SDKROOT=$(xcrun --sdk iphoneos --show-sdk-path) ;;
    esac
    export SDKROOT
  fi
  swiftc -frontend -parse -D DEBUG -target "$platform" App/*.swift Sources/SenvoCore/*.swift UITests/*.swift
  swiftc -frontend -parse -target "$platform" App/*.swift Sources/SenvoCore/*.swift
done
)
swift test -j 4 -c debug "$@"
swift test -j 4 -c release "$@"
./Scripts/SessionChecks/run.sh
if [ "$(uname -s)" = Darwin ]; then
  ./Scripts/check-apple.sh
else
  printf '\nApple build checks require Xcode 26 on macOS. Only cross-platform checks completed.\n'
fi
