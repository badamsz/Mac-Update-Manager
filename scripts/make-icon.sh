#!/bin/bash
# Renders Design/AppIcon.svg into the app's asset catalog at every macOS
# icon size. Needs rsvg-convert (brew install librsvg).
set -euo pipefail
cd "$(dirname "$0")/.."
out=MacUpdateManager/Assets.xcassets/AppIcon.appiconset
mkdir -p "$out"
for size in 16 32 64 128 256 512 1024; do
  rsvg-convert -w "$size" -h "$size" Design/AppIcon.svg -o "$out/icon_${size}.png"
done
echo "Wrote $out"
