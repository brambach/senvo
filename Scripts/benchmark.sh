#!/bin/sh
# Developer-only synthetic benchmark. No accounts, credentials or network.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/bench
swiftc --version
swiftc -swift-version 5 -O -whole-module-optimization -I Sources/CSQLite \
  Sources/SenvoCore/Mail.swift Sources/SenvoCore/Style.swift \
  Sources/SenvoCore/Rules.swift Sources/SenvoCore/Storage.swift \
  Scripts/Bench.swift -lsqlite3 -o .build/bench/senvo-benchmark
exec .build/bench/senvo-benchmark
