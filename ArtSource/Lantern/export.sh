#!/bin/sh
# From the repository root, build the three catalog images from the selected PNGs.
set -eu
export_lantern_asset() {
    source_name="$1"
    asset_key="$2"
    width="$3"
    height="$4"
    folder="SpaceTrader/Assets.xcassets/$asset_key.imageset"
    filename="$(printf '%s' "$asset_key" | tr '.-' '__').png"
    mkdir -p "$folder"
    sips -z "$height" "$width" "ArtSource/Lantern/$source_name.png" --out "$folder/$filename"
    cat > "$folder/Contents.json" <<JSON
{
  "images": [
    { "filename": "$filename", "idiom": "universal", "scale": "1x" }
  ],
  "info": { "author": "xcode", "version": 1 }
}
JSON
}
export_lantern_asset cutter port.ceres.lantern.background 1536 864
export_lantern_asset nika character.ceres.shift-boss 256 256
export_lantern_asset claim body.lantern.surface 64 64
