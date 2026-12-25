#!/bin/zsh
# Generate only from the exact DMG that will be uploaded to GitHub Releases.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sdk=$("$root/scripts/sparkle.sh")
account=com.spp.audio-studio.sparkle
image="${1:?Usage: macos_appcast.sh DMG [release-notes.html]}"
name="${image:t}"
version="${name#SPP-Audio-Studio-}"
version="${version%.dmg}"
[[ "$name" == "SPP-Audio-Studio-$version.dmg" && "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 2
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
cp "$image" "$tmp/$name"
if [[ -n "${2:-}" ]]; then cp "$2" "$tmp/${name:r}.html"; fi
"$sdk/bin/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v$version/" \
  -o "$tmp/macos.xml" "$tmp"
swift "$root/scripts/verify_macos_update.swift" "${image:h}/SPP Audio Studio.app" "$tmp/macos.xml" "$image"
mkdir -p "$root/updates"
cp "$tmp/macos.xml" "$root/updates/macos.xml"
