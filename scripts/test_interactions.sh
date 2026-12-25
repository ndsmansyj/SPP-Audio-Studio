#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/studio-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
swiftc -D STUDIO_TESTS -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  "$ROOT"/app/*.swift "$ROOT/resolve_audio/Audio.swift" "$ROOT/tests/StudioInteractionTests.swift" -o "$TMP/check"
cp "$ROOT/assets/interval/interval-wave.cjs" "$TMP/interval-wave.cjs"
export HOME="$TMP" CFFIXED_USER_HOME="$TMP"
python3 - <<'PY'
import json
import wave
from pathlib import Path

root = Path.home()
for name in ("曲目 01.wav", "人声.wav"):
    with wave.open(str(root / name), "wb") as audio:
        audio.setparams((1, 2, 22050, 0, "NONE", "none"))
        audio.writeframes(bytes(44100))
(root / "test.NCM").touch()
history = root / "Library/Application Support/SPP Audio Studio/history.jsonl"
history.parent.mkdir(parents=True, exist_ok=True)
output = str(root / "曲目 01.wav")
rows = [
    dict(kind="convert", source="原声录音.ncm", output=output),
    dict(kind="separate", source="电台.wav", output=output,
         stems=dict(instrumental=output, vocals=str(root / "人声.wav"))),
]
history.write_text("".join(json.dumps(row) + "\n" for row in rows))
PY
"$TMP/check"
