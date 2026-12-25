#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -application-extension -O \
  -D FINDER_CALLBACK_TEST FinderExtension/FinderSync.swift App/Sources/{ArchiveExtensions,FinderActionPayload}.swift \
  Scripts/FinderCallbackProbe.swift -o "$temp/probe"
"$temp/probe"
