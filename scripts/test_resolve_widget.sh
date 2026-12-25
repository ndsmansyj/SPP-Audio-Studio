#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
if [[ $# == 0 ]]; then
    studio="$tmp/SPP Audio Studio.app"
    mkdir -p "$studio/Contents/Resources/resolve"
    cp resolve_audio/{bridge.py,synth.py,reference.py,"Resolve Tools.py"} "$studio/Contents/Resources/resolve/"
    set -- "$studio"
fi
xcrun swiftc -parse-as-library -target arm64-apple-macos14.0 app/ResolveWidget.swift tests/ResolveWidgetTests.swift -o "$tmp/check"
"$tmp/check" "$@"
