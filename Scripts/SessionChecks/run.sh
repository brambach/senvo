#!/bin/sh
# Compile the real app coordinator with the real mail core and closed test services.
# Run from any directory with a Swift 6.2 toolchain and SQLite headers available.
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/senvo-session.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
set --
case "$(uname -s)" in
  Linux) set -- -use-ld=lld ;;
  Darwin) export MACOSX_DEPLOYMENT_TARGET=26.0 ;;
esac
swiftc -parse-as-library -swift-version 5 "$@" -I Sources/CSQLite \
  Sources/SenvoCore/*.swift App/Session.swift Scripts/SessionChecks/*.swift \
  -lsqlite3 -o "$work/session-checks"
"$work/session-checks"
