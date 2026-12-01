#!/usr/bin/env bash
# Builds routing tiles of a small country with the same Valhalla core as the app's package (3.9.1), as gzip files.
# Data: OpenStreetMap extract from Geofabrik, (c) OpenStreetMap contributors, ODbL 1.0. Never committed, never released.
#   ci/build-region.sh OUTPUT_FOLDER
set -euo pipefail
OUT="$1"
WORK="$(mktemp -d)"
python3 -m venv "$WORK/venv"
"$WORK/venv/bin/pip" install --quiet "pyvalhalla==3.9.1"
curl -fsSL -o "$WORK/region.osm.pbf" https://download.geofabrik.de/europe/luxembourg/luxembourg-latest.osm.pbf
ls -la "$WORK/region.osm.pbf"
mkdir -p "$WORK/tiles" "$OUT"
export PATH="$WORK/venv/bin:$PATH"
valhalla_build_config --mjolnir-tile-dir "$WORK/tiles" --mjolnir-concurrency 4 > "$WORK/valhalla.json"
python -m valhalla valhalla_build_tiles -c "$WORK/valhalla.json" -j 4 "$WORK/region.osm.pbf" 2>&1 | tail -n 5
( cd "$WORK/tiles" && find . -name '*.gph' | while read -r tile; do
    mkdir -p "$OUT/$(dirname "$tile")"
    gzip -9 -n -c "$tile" > "$OUT/$tile.gz"
  done )
echo "raw: $(du -sk "$WORK/tiles" | cut -f1) KB, gzip: $(du -sk "$OUT" | cut -f1) KB, tiles: $(find "$OUT" -name '*.gz' | wc -l)"
