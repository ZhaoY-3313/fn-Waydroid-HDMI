#!/bin/bash
# Import the offline WayDroid-ATV images and restart the appliance.
# Run on the NAS:  sudo ./import-images.sh
#
# Expected input (either layout works):
#   ./downloads/*.zip     -> unzipped into ./images
#   ./images/*.zip        -> unzipped into ./images
# After this, ./images must contain system.img and vendor.img.
set -euo pipefail

cd "$(dirname "$0")"
IMAGES=./images
mkdir -p "$IMAGES"

shopt -s nullglob

for zip in ./downloads/*.zip "$IMAGES"/*.zip; do
  echo "==> unzip $(basename "$zip")"
  unzip -o -q "$zip" -d "$IMAGES"
done

# Some builds ship the images one level down; flatten if needed.
for img in system.img vendor.img; do
  if [ ! -f "$IMAGES/$img" ]; then
    found=$(find "$IMAGES" -maxdepth 3 -name "$img" -print -quit)
    [ -n "$found" ] && mv -f "$found" "$IMAGES/$img"
  fi
done

rm -f "$IMAGES"/*.zip

if [ ! -s "$IMAGES/system.img" ] || [ ! -s "$IMAGES/vendor.img" ]; then
  echo "ERROR: system.img / vendor.img not found in $IMAGES" >&2
  ls -l "$IMAGES" >&2
  exit 1
fi

ls -l "$IMAGES"

echo "==> restarting container so it initializes from the local images"
docker restart waydroid-hdmi
sleep 15
docker exec waydroid-hdmi /usr/local/sbin/kiosk-status.sh || true
