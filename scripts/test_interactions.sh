#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/studio-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
SPARKLE=$("$ROOT/scripts/sparkle.sh")
swiftc -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" -D STUDIO_TESTS -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  "$ROOT"/app/*.swift "$ROOT/resolve_audio/Audio.swift" "$ROOT/tests/StudioInteractionTests.swift" -o "$TMP/check"
cp "$ROOT/assets/interval/interval-wave.cjs" "$TMP/interval-wave.cjs"
# Exercise the real Process + pipe + UI path, without user data or models.
mkdir -p "$TMP/runtime/python/bin" "$TMP/worker" "$TMP/resolve"
printf '%s\n' '#!/bin/sh' 'exec /usr/bin/python3 "$@"' > "$TMP/runtime/python/bin/python3.11"
chmod +x "$TMP/runtime/python/bin/python3.11"
cat > "$TMP/worker/spp_worker.py" <<'PY'
import json, sys
if sys.argv[1] == 'runtime-install':
    print(json.dumps(dict(event='runtime_install_start')))
    print('Permission denied: /Volumes/Secret Drive/private', file=sys.stderr)
    sys.exit(9)
print(json.dumps(dict(ok=False, error='Error opening output file: No space left on device')))
print('fixture stderr ' + sys.argv[-1], file=sys.stderr)
sys.exit(4)
PY
cat > "$TMP/resolve/bridge.py" <<'PY'
import json, sys
req = json.load(sys.stdin)
if req['action'] == 'refresh':
    print('Error opening input file /Volumes/Secret Disk/file.wav: Permission denied', file=sys.stderr)
    print(req['text'], file=sys.stderr)
    sys.exit(5)
print('warning only', file=sys.stderr)
print(json.dumps(dict(voices=[], timeline='t', placements=[], uid='isolated', project='Secret',
                      base='', ref='', transcript='', note='', rows=[], tracks=[], seconds=0, peaks=[])))
PY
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
