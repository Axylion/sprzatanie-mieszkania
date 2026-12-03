#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

if [[ -e dist || -L dist ]]; then
  printf '%s\n' 'Build output dist already exists. Move it before rebuilding.' >&2
  exit 1
fi

staging=$(mktemp -d .dist-ui8.XXXXXX)
trap 'rm -rf -- "$staging"' EXIT

git ls-files -z -- \
  _headers index.html sw.js pwa-install.js manifest.webmanifest favicon.svg \
  icon-192.png icon-512.png icon-maskable-512.png announcements.json \
  administracja dyskusje kalendarz media ogloszenia poradnik |
while IFS= read -r -d '' file; do
  if [[ ! -f $file || -L $file ]]; then
    printf 'Expected a regular site file: %s\n' "$file" >&2
    exit 1
  fi
  install -D -m 0644 -- "$file" "$staging/$file"
done

# Select browser metadata from the configuration actually packaged with this build.
python3 - "$staging" <<'PYTHON'
import json
from pathlib import Path
import sys

dist = Path(sys.argv[1])
config = (dist / "dyskusje/config.js").read_text(encoding="utf-8")
prefix = "window.goleszanDiscussionsConfig = Object.freeze("
if not config.startswith(prefix):
    sys.exit("Unrecognized site configuration")
settings, _ = json.JSONDecoder().raw_decode(config[len(prefix):])
target = settings.get("url")
if target == "https://pbsubdmuupwmtgzncxmh.supabase.co":
    index = dist / "index.html"
    html = index.read_text(encoding="utf-8")
    heading = "<title>Goleszan 19 – Harmonogram sprzątania</title>"
    if html.count(heading) != 1:
        sys.exit("Expected one site title")
    index.write_text(html.replace(heading, "<title>[TEST] Goleszan 19</title>"), encoding="utf-8")
elif target == "https://iinwifftthtkazcpinni.supabase.co":
    sw = dist / "sw.js"
    worker = sw.read_text(encoding="utf-8")
    cache = 'const CACHE_NAME = "goleszan19-shell-v13-11-0-f1-final-r1-ui06-r4-seasonal";'
    if worker.count(cache) != 1:
        sys.exit("Expected one UI-06-r4 seasonal cache name")
    sw.write_text(worker.replace(cache, cache.replace('";', '-prod";')), encoding="utf-8")
else:
    sys.exit("Unsupported site configuration")
PYTHON

test -s "$staging/index.html"
test -s "$staging/sw.js"
mv -T -- "$staging" dist
