#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
#
# Render the iOS app icon, the in-app mark, and the tvOS 3-layer parallax
# AppIcon.brandassets (Home Screen icon, App Store icon, Top Shelf standard
# and wide banners) deterministically from Resources/Dish.svg using rsvg-convert.
# Run after Resources/Dish.svg changes.
#
# Requires rsvg-convert (Homebrew librsvg).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SVG="${ROOT}/Resources/Dish.svg"
PNG="${ROOT}/App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
MARKS="${ROOT}/Sources/DishSharedUI/Resources/Media.xcassets/DishMark.imageset"
TV_ASSETS="${ROOT}/AppTV/Resources/Assets.xcassets"
BRAND="${TV_ASSETS}/AppIcon.brandassets"

command -v rsvg-convert >/dev/null || { echo "rsvg-convert is missing: brew install librsvg" >&2; exit 1; }

# 1. iOS 1024 px icon (mark at 72 % of canvas, centred on Deep-Space #060818).
canvas=1024
mark=736
inset=$(( (canvas - mark) / 2 ))
rsvg-convert \
  --width "${mark}" --height "${mark}" --keep-aspect-ratio \
  --page-width "${canvas}" --page-height "${canvas}" \
  --left "${inset}" --top "${inset}" \
  --background-color '#060818' \
  "${SVG}" -o "${PNG}"
echo "Rendered ${PNG} from ${SVG}"

# 2. In-app mark at 160 pt in 1x, 2x, 3x.
for scale in 1 2 3; do
  suffix=""
  [ "${scale}" -gt 1 ] && suffix="@${scale}x"
  rsvg-convert --width $(( 160 * scale )) --height $(( 160 * scale )) --keep-aspect-ratio \
    "${SVG}" -o "${MARKS}/DishMark${suffix}.png"
done
echo "Rendered ${MARKS}/DishMark{,@2x,@3x}.png from ${SVG}"

# 3. tvOS AppIcon.brandassets (3-layer parallax .imagestack + Top Shelf banners).
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

write_tv_back_svg() {
  local w="$1" h="$2" out="$3"
  cat > "${out}" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">
  <defs>
    <radialGradient id="space" cx="50%" cy="46%" r="68%">
      <stop offset="0%" stop-color="#131A3A"/>
      <stop offset="55%" stop-color="#0B1028"/>
      <stop offset="100%" stop-color="#060818"/>
    </radialGradient>
  </defs>
  <rect width="${w}" height="${h}" fill="url(#space)"/>
</svg>
EOF
}

write_tv_middle_svg() {
  local w="$1" h="$2" out="$3"
  local cx=$(( w / 2 )) cy=$(( h / 2 ))
  local r1=$(( h * 30 / 100 )) r2=$(( h * 44 / 100 )) r3=$(( h * 60 / 100 ))
  local sw=$(( h / 120 ))
  [ "${sw}" -lt 2 ] && sw=2
  cat > "${out}" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">
  <circle cx="${cx}" cy="${cy}" r="${r1}" fill="none" stroke="#4FE3FF" stroke-opacity="0.16" stroke-width="${sw}"/>
  <circle cx="${cx}" cy="${cy}" r="${r2}" fill="none" stroke="#4FE3FF" stroke-opacity="0.11" stroke-width="${sw}"/>
  <circle cx="${cx}" cy="${cy}" r="${r3}" fill="none" stroke="#4FE3FF" stroke-opacity="0.06" stroke-width="${sw}"/>
</svg>
EOF
}

render_front_mark() {
  local w="$1" h="$2" mark_pct="$3" out="$4"
  local mark_size=$(( h * mark_pct / 100 ))
  local left=$(( (w - mark_size) / 2 ))
  local top=$(( (h - mark_size) / 2 ))
  rsvg-convert \
    --width "${mark_size}" --height "${mark_size}" --keep-aspect-ratio \
    --page-width "${w}" --page-height "${h}" \
    --left "${left}" --top "${top}" \
    "${SVG}" -o "${out}"
}

render_top_shelf_banner() {
  local w="$1" h="$2" out="$3"
  local cx=$(( w / 2 )) cy=$(( h / 2 ))
  local r1=$(( h * 38 / 100 )) r2=$(( h * 56 / 100 )) r3=$(( h * 76 / 100 ))
  local mark_size=$(( h * 52 / 100 ))
  local left=$(( (w - mark_size) / 2 ))
  local top=$(( (h - mark_size) / 2 ))
  local bg_svg="${scratch}/topshelf-${w}x${h}.svg"
  local mark_png="${scratch}/topshelf-mark-${w}x${h}.png"
  rsvg-convert --width "${mark_size}" --height "${mark_size}" --keep-aspect-ratio "${SVG}" -o "${mark_png}"
  local mark_b64
  mark_b64="$(base64 < "${mark_png}" | tr -d '\n')"
  cat > "${bg_svg}" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">
  <defs>
    <radialGradient id="shelf" cx="50%" cy="50%" r="65%">
      <stop offset="0%" stop-color="#131A3A"/>
      <stop offset="60%" stop-color="#0A0E24"/>
      <stop offset="100%" stop-color="#060818"/>
    </radialGradient>
  </defs>
  <rect width="${w}" height="${h}" fill="url(#shelf)"/>
  <circle cx="${cx}" cy="${cy}" r="${r1}" fill="none" stroke="#4FE3FF" stroke-opacity="0.16" stroke-width="3"/>
  <circle cx="${cx}" cy="${cy}" r="${r2}" fill="none" stroke="#4FE3FF" stroke-opacity="0.10" stroke-width="2"/>
  <circle cx="${cx}" cy="${cy}" r="${r3}" fill="none" stroke="#4FE3FF" stroke-opacity="0.05" stroke-width="2"/>
  <image x="${left}" y="${top}" width="${mark_size}" height="${mark_size}" href="data:image/png;base64,${mark_b64}"/>
</svg>
EOF
  rsvg-convert --width "${w}" --height "${h}" "${bg_svg}" -o "${out}"
}

mkdir -p \
  "${TV_ASSETS}/AccentColor.colorset" \
  "${BRAND}/App Icon.imagestack/Back.imagestacklayer/Content.imageset" \
  "${BRAND}/App Icon.imagestack/Middle.imagestacklayer/Content.imageset" \
  "${BRAND}/App Icon.imagestack/Front.imagestacklayer/Content.imageset" \
  "${BRAND}/App Icon - App Store.imagestack/Back.imagestacklayer/Content.imageset" \
  "${BRAND}/App Icon - App Store.imagestack/Middle.imagestacklayer/Content.imageset" \
  "${BRAND}/App Icon - App Store.imagestack/Front.imagestacklayer/Content.imageset" \
  "${BRAND}/Top Shelf Image.imageset" \
  "${BRAND}/Top Shelf Image Wide.imageset"

cp "${ROOT}/App/Resources/Assets.xcassets/Contents.json" "${TV_ASSETS}/Contents.json"
cp "${ROOT}/App/Resources/Assets.xcassets/AccentColor.colorset/Contents.json" "${TV_ASSETS}/AccentColor.colorset/Contents.json"

cat > "${BRAND}/Contents.json" <<'JSON'
{
  "assets" : [
    {
      "filename" : "App Icon - App Store.imagestack",
      "idiom" : "tv",
      "role" : "primary-app-icon",
      "size" : "1280x768"
    },
    {
      "filename" : "App Icon.imagestack",
      "idiom" : "tv",
      "role" : "primary-app-icon",
      "size" : "400x240"
    },
    {
      "filename" : "Top Shelf Image Wide.imageset",
      "idiom" : "tv",
      "role" : "top-shelf-image-wide",
      "size" : "2320x720"
    },
    {
      "filename" : "Top Shelf Image.imageset",
      "idiom" : "tv",
      "role" : "top-shelf-image",
      "size" : "1920x720"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

write_imagestack_metadata() {
  local stack_dir="$1"
  cat > "${stack_dir}/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "layers" : [
    { "filename" : "Front.imagestacklayer" },
    { "filename" : "Middle.imagestacklayer" },
    { "filename" : "Back.imagestacklayer" }
  ]
}
JSON
  for layer in Front Middle Back; do
    cat > "${stack_dir}/${layer}.imagestacklayer/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
  done
}

write_imagestack_metadata "${BRAND}/App Icon.imagestack"
write_imagestack_metadata "${BRAND}/App Icon - App Store.imagestack"

for layer in Back Middle Front; do
  cat > "${BRAND}/App Icon.imagestack/${layer}.imagestacklayer/Content.imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "${layer}@1x.png",
      "idiom" : "tv",
      "scale" : "1x"
    },
    {
      "filename" : "${layer}@2x.png",
      "idiom" : "tv",
      "scale" : "2x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
  cat > "${BRAND}/App Icon - App Store.imagestack/${layer}.imagestacklayer/Content.imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "${layer}.png",
      "idiom" : "tv",
      "scale" : "1x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
done

cat > "${BRAND}/Top Shelf Image.imageset/Contents.json" <<'JSON'
{
  "images" : [
    { "filename" : "TopShelf@1x.png", "idiom" : "tv", "scale" : "1x" },
    { "filename" : "TopShelf@2x.png", "idiom" : "tv", "scale" : "2x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON

cat > "${BRAND}/Top Shelf Image Wide.imageset/Contents.json" <<'JSON'
{
  "images" : [
    { "filename" : "TopShelfWide@1x.png", "idiom" : "tv", "scale" : "1x" },
    { "filename" : "TopShelfWide@2x.png", "idiom" : "tv", "scale" : "2x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON

# Home Screen 3-layer icon: 400x240 @1x and 800x480 @2x
for scale in 1 2; do
  w=$(( 400 * scale ))
  h=$(( 240 * scale ))
  write_tv_back_svg "${w}" "${h}" "${scratch}/back-${scale}x.svg"
  rsvg-convert --width "${w}" --height "${h}" "${scratch}/back-${scale}x.svg" \
    -o "${BRAND}/App Icon.imagestack/Back.imagestacklayer/Content.imageset/Back@${scale}x.png"
  write_tv_middle_svg "${w}" "${h}" "${scratch}/middle-${scale}x.svg"
  rsvg-convert --width "${w}" --height "${h}" "${scratch}/middle-${scale}x.svg" \
    -o "${BRAND}/App Icon.imagestack/Middle.imagestacklayer/Content.imageset/Middle@${scale}x.png"
  render_front_mark "${w}" "${h}" 68 \
    "${BRAND}/App Icon.imagestack/Front.imagestacklayer/Content.imageset/Front@${scale}x.png"
done

# App Store 3-layer icon: 1280x768 @1x
write_tv_back_svg 1280 768 "${scratch}/back-store.svg"
rsvg-convert --width 1280 --height 768 "${scratch}/back-store.svg" \
  -o "${BRAND}/App Icon - App Store.imagestack/Back.imagestacklayer/Content.imageset/Back.png"
write_tv_middle_svg 1280 768 "${scratch}/middle-store.svg"
rsvg-convert --width 1280 --height 768 "${scratch}/middle-store.svg" \
  -o "${BRAND}/App Icon - App Store.imagestack/Middle.imagestacklayer/Content.imageset/Middle.png"
render_front_mark 1280 768 68 \
  "${BRAND}/App Icon - App Store.imagestack/Front.imagestacklayer/Content.imageset/Front.png"

# Top Shelf standard (1920x720 @1x, 3840x1440 @2x) and Wide (2320x720 @1x, 4640x1440 @2x)
render_top_shelf_banner 1920 720 "${BRAND}/Top Shelf Image.imageset/TopShelf@1x.png"
render_top_shelf_banner 3840 1440 "${BRAND}/Top Shelf Image.imageset/TopShelf@2x.png"
render_top_shelf_banner 2320 720 "${BRAND}/Top Shelf Image Wide.imageset/TopShelfWide@1x.png"
render_top_shelf_banner 4640 1440 "${BRAND}/Top Shelf Image Wide.imageset/TopShelfWide@2x.png"

echo "Rendered tvOS 3-layer AppIcon.brandassets + Top Shelf banners at ${BRAND}"
