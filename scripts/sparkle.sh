#!/bin/zsh
# Verified SDK shared by the build and release tools, outside the repository.
set -euo pipefail
version=2.11.1
digest=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
cache="$HOME/Library/Caches/com.spp.audio-studio/Build"
sdk="$cache/Sparkle-$version"
if [[ ! -f "$sdk/Sparkle.framework/Sparkle" || ! -x "$sdk/bin/generate_appcast" ]]; then
    mkdir -p "$cache"
    tmp=$(mktemp -d "$cache/.sparkle.XXXXXX")
    trap 'rm -r "$tmp"' EXIT
    curl --fail --silent --show-error --location --proto '=https' --retry 2 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$tmp/sdk.tar.xz"
    (cd "$tmp" && echo "$digest  sdk.tar.xz" | shasum -a 256 -c - >&2)
    mkdir "$tmp/sdk"
    tar -xf "$tmp/sdk.tar.xz" -C "$tmp/sdk" ./Sparkle.framework ./bin ./LICENSE
    mv "$tmp/sdk" "$sdk"
fi
echo "$sdk"
