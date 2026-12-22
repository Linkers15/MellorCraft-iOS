#!/bin/sh
# Builds the Swift engine and serves the game at http://127.0.0.1:8080/ (macOS or Linux).
set -e
cd "$(dirname "$0")/.."
mkdir -p .build-dev
${SWIFTC:-swiftc} -O -wmo MellorCraft/Engine/*.swift Tools/DevServer/main.swift -o .build-dev/server
exec .build-dev/server MellorCraft/Web "${1:-8080}" .build-dev/data
