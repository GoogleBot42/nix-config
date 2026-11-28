# Steam library artwork for a non-Steam shortcut, drawn from one app icon:
# portrait and landscape capsules, a hero banner and a logo, in the sizes
# Steam's grid expects, plus a plain PNG icon for the shortcut itself. The
# background is the icon's own average colour, darkened.
{ pkgs, lib }:

name: icon:

let
  font = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans-Bold.ttf";
in
pkgs.runCommand "steam-tv-artwork-${lib.strings.sanitizeDerivationName name}"
{
  nativeBuildInputs = [ pkgs.imagemagick pkgs.librsvg ];
  inherit name icon;
} ''
  mkdir -p "$out"
  case "$icon" in
    *.svg) rsvg-convert -w 512 -h 512 "$icon" > "$out/icon.png" ;;
    *) magick "$icon" -resize 512x512 -background none -gravity center -extent 512x512 "$out/icon.png" ;;
  esac
  icon="$out/icon.png"

  bg=$(magick "$icon" -background '#1b2838' -flatten -scale '1x1!' -modulate 35,70 -format '%[pixel:u.p{0,0}]' info:)

  magick -size 600x900 "xc:$bg" \
    \( "$icon" -resize 340x340 \) -gravity center -geometry +0-90 -composite \
    -gravity south -font "${font}" -pointsize 60 -fill white -annotate +0+110 "$name" \
    "$out/portrait.png"

  magick -size 920x430 "xc:$bg" \
    \( "$icon" -resize 240x240 \) -gravity west -geometry +120+0 -composite \
    -gravity west -font "${font}" -pointsize 72 -fill white -annotate +420+0 "$name" \
    "$out/landscape.png"

  magick -size 1920x620 "gradient:$bg-#0b0e13" "$out/hero.png"

  magick -size 1200x300 xc:none \
    \( "$icon" -resize 240x240 \) -gravity west -composite \
    -gravity west -font "${font}" -pointsize 110 -fill white -annotate +290+0 "$name" \
    -trim +repage "$out/logo.png"
''
