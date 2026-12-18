#!/bin/sh
# Optional. Run sh Docs/Brand/render.sh to regenerate the checked-in PNGs
# from the vector masters using Inkscape and ImageMagick 7.
set -eu
cd "$(dirname "$0")"
out=../../App/Assets.xcassets/AppIcon.appiconset
tmp=$(mktemp -d)
trap 'rm -f "$tmp/mac.png" "$tmp/ios.png" && rmdir "$tmp"' EXIT
inkscape Senvo-Mac.svg --export-width=2048 --export-filename="$tmp/mac.png"
inkscape Senvo-iOS.svg --export-width=2048 --export-filename="$tmp/ios.png"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        px=$((size * scale))
        magick "$tmp/mac.png" -filter Lanczos -resize "${px}x${px}" -strip -depth 8 \
            PNG32:"$out/mac-${size}@${scale}x.png"
    done
done
magick "$tmp/ios.png" -resize 1024x1024 -alpha off -strip -depth 8 PNG24:"$out/ios-1024.png"
