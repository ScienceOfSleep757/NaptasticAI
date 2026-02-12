#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------
# text_gen_v2_transparent_blocks.sh
#
# One PNG per line in TEXT_LINES:
# - FINAL canvas is TRANSPARENT (FINAL_W x FINAL_H)
# - ONLY the rounded rectangle behind the text is drawn (now RED)
# - Text is centered, wrapped to a controllable wrap width, with outline stroke
#
# Output: OUTPUT_DIR/<slugified_text>.png
# ------------------------------------------------------------

# ============================
# SETTINGS (EDIT THESE)
# ============================

FINAL_W=1280
FINAL_H=720

# Transparent margin around the rendered block (% of final canvas)
SAFE_MARGIN_PCT=15

# --- Wrapping controls ---
# Old behavior (commented): wrap width was basically the safe width, so many lines never wrapped.
# MAX_WIDTH=900
# New behavior: wrap width is a PERCENT of safe width (forces multi-line for readability),
# capped by MAX_WRAP_PX if you want.
WRAP_WIDTH_PCT=60        # 60% of safe width (smaller = more wrapping)
MAX_WRAP_PX=900          # hard cap; set very large to effectively disable

# Font sizing (auto-shrinks to fit safe area once padding/bg is applied)
POINTSIZE=140
MIN_POINTSIZE=18

# Font selection
FONT_PATTERN="Poppins:style=ExtraBold Italic"
# FONT_PATTERN="Playwrite NZ Basic"  # commented out as requested
FONT_FILE=""                         # optional: set to exact .ttf/.otf path to force

# Text styling
TEXT_COLOR="white"
TEXT_STROKE_COLOR="black"
TEXT_STROKE_WIDTH=3   # set 0 to disable

# --- Style settings (OLD) commented out, per your request ---
# BG_COLOR="#000000"
# BG_OPACITY="0.30"
# CORNER_RADIUS=32

# --- Style settings (NEW): RED text-block background using your sampled hex ---
BG_COLOR="#F51218"     # sampled red: #F51218
BG_OPACITY="1.00"      # solid red block behind text
CORNER_RADIUS=32       # px
PAD_PCT=15             # padding inside block (per side, % of trimmed text)

OUTPUT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/out"

# ============================
# PASTE LINES HERE (one image per line)
# No quotes needed. Empty lines ignored.
# ============================
TEXT_LINES=$(cat <<'EOF'
Put Text Here

EOF
)

# ============================
# END SETTINGS
# ============================

mkdir -p "$OUTPUT_DIR"

# ----------------------------
# ImageMagick command selection
# ----------------------------
convert_cmd=()
identify_cmd=()
if command -v magick >/dev/null 2>&1; then
  convert_cmd=(magick)
  identify_cmd=(magick identify)
else
  command -v convert >/dev/null 2>&1 || { echo "[error] Missing ImageMagick (convert)" >&2; exit 1; }
  command -v identify >/dev/null 2>&1 || { echo "[error] Missing ImageMagick (identify)" >&2; exit 1; }
  convert_cmd=(convert)
  identify_cmd=(identify)
fi

# ----------------------------
# Helpers
# ----------------------------
trim_ws_only() {
  local s="$1"
  s="${s//[[:space:]]/}"
  printf "%s" "$s"
}

slugify() {
  local s="$1"
  s="$(printf "%s" "$s" | tr '[:upper:]' '[:lower:]')"
  s="$(printf "%s" "$s" | sed -E 's/[[:space:]]+/_/g; s/[^a-z0-9_#]+//g; s/^_+|_+$//g')"
  [[ -n "$s" ]] || s="text"
  printf "%s" "$s"
}

pct_of() {
  local value="$1"
  local pct="$2"
  echo $(( (value * pct + 50) / 100 ))
}

normalize_opacity() {
  local s
  s="$(printf "%s" "$1" | tr -d '[:space:]')"
  s="${s%\"}"; s="${s#\"}"
  awk -v v="$s" 'BEGIN{
    if(v=="" || v !~ /^[0-9]*\.?[0-9]+$/) v=1.00;
    if(v<0) v=0;
    if(v>1) v=1;
    printf "%.4f", v
  }'
}

resolve_font_arg() {
  local fallback="DejaVu-Sans-Bold-Oblique"

  if [[ -n "${FONT_FILE:-}" ]]; then
    if [[ -f "$FONT_FILE" ]]; then
      echo "$FONT_FILE"
      return 0
    else
      echo "[warn] FONT_FILE set but not found: $FONT_FILE" >&2
    fi
  fi

  if command -v fc-match >/dev/null 2>&1; then
    local fam file
    fam="$(fc-match -f '%{family}\n' "$FONT_PATTERN" 2>/dev/null | head -n 1 || true)"
    file="$(fc-match -f '%{file}\n' "$FONT_PATTERN" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$file" && -f "$file" ]]; then
      echo "[info] fc-match family: ${fam:-<unknown>}" >&2
      echo "[info] fc-match file:   $file" >&2
      echo "$file"
      return 0
    fi
  fi

  echo "[warn] Could not resolve \"$FONT_PATTERN\". Falling back to \"$fallback\"." >&2
  echo "$fallback"
}

render_text_trimmed() {
  local text="$1" font_arg="$2" pointsize="$3" wrap_w="$4" out_png="$5"

  # This is what actually WRAPS: caption:"$text" with -size "${wrap_w}x"
  if [[ "$TEXT_STROKE_WIDTH" -gt 0 ]]; then
    "${convert_cmd[@]}" \
      -background none \
      -fill "$TEXT_COLOR" \
      -stroke "$TEXT_STROKE_COLOR" \
      -strokewidth "$TEXT_STROKE_WIDTH" \
      -font "$font_arg" \
      -pointsize "$pointsize" \
      -size "${wrap_w}x" \
      -gravity center \
      caption:"$text" \
      -trim +repage \
      "$out_png"
  else
    "${convert_cmd[@]}" \
      -background none \
      -fill "$TEXT_COLOR" \
      -stroke none \
      -strokewidth 0 \
      -font "$font_arg" \
      -pointsize "$pointsize" \
      -size "${wrap_w}x" \
      -gravity center \
      caption:"$text" \
      -trim +repage \
      "$out_png"
  fi
}

# Logs to stderr; ONLY final integer goes to stdout
auto_fit_pointsize() {
  local text="$1" font_arg="$2" safe_w="$3" safe_h="$4" wrap_w="$5" tmpdir="$6"
  local ps="$POINTSIZE"
  local trimmed="$tmpdir/trimmed.png"

  while :; do
    render_text_trimmed "$text" "$font_arg" "$ps" "$wrap_w" "$trimmed"
    local tw th
    tw="$("${identify_cmd[@]}" -format "%w" "$trimmed")"
    th="$("${identify_cmd[@]}" -format "%h" "$trimmed")"

    local pad_x pad_y min_pad bw bh
    pad_x="$(pct_of "$tw" "$PAD_PCT")"
    pad_y="$(pct_of "$th" "$PAD_PCT")"
    min_pad=$(( (TEXT_STROKE_WIDTH > 0 ? TEXT_STROKE_WIDTH : 0) + 10 ))
    [[ "$pad_x" -lt "$min_pad" ]] && pad_x="$min_pad"
    [[ "$pad_y" -lt "$min_pad" ]] && pad_y="$min_pad"
    bw=$(( tw + pad_x * 2 ))
    bh=$(( th + pad_y * 2 ))

    echo "[info] Trying pointsize=$ps -> text ${tw}x${th}, block ${bw}x${bh}, safe ${safe_w}x${safe_h}, wrap_w=${wrap_w}" >&2

    if [[ "$bw" -le "$safe_w" && "$bh" -le "$safe_h" ]]; then
      printf "%s" "$ps"
      return 0
    fi

    if [[ "$ps" -le "$MIN_POINTSIZE" ]]; then
      echo "[warn] Hit MIN_POINTSIZE=$MIN_POINTSIZE; using it anyway." >&2
      printf "%s" "$ps"
      return 0
    fi

    local next=$(( ps * 90 / 100 ))
    if [[ "$next" -ge "$ps" ]]; then next=$((ps-2)); fi
    if [[ "$next" -lt "$MIN_POINTSIZE" ]]; then next="$MIN_POINTSIZE"; fi
    ps="$next"
  done
}

compute_wrap_w() {
  local safe_w="$1"
  local w

  w=$(( safe_w * WRAP_WIDTH_PCT / 100 ))
  if [[ "$w" -lt 100 ]]; then w=100; fi

  if [[ "$MAX_WRAP_PX" -gt 0 && "$w" -gt "$MAX_WRAP_PX" ]]; then
    w="$MAX_WRAP_PX"
  fi

  # Never exceed safe width
  if [[ "$w" -gt "$safe_w" ]]; then
    w="$safe_w"
  fi

  echo "$w"
}

make_one() {
  local text="$1"
  local base out_file
  base="$(slugify "$text")"
  out_file="$OUTPUT_DIR/${base}.png"

  local bg_op
  bg_op="$(normalize_opacity "$BG_OPACITY")"

  local margin_x margin_y safe_w safe_h
  margin_x="$(pct_of "$FINAL_W" "$SAFE_MARGIN_PCT")"
  margin_y="$(pct_of "$FINAL_H" "$SAFE_MARGIN_PCT")"
  safe_w=$(( FINAL_W - 2 * margin_x ))
  safe_h=$(( FINAL_H - 2 * margin_y ))
  [[ "$safe_w" -lt 1 ]] && safe_w=1
  [[ "$safe_h" -lt 1 ]] && safe_h=1

  local wrap_w
  wrap_w="$(compute_wrap_w "$safe_w")"

  local tmpdir
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' RETURN

  local font_arg
  font_arg="$(resolve_font_arg)"

  echo "----------------------------------------"
  echo "[info] Text: $text"
  echo "[info] Output: $out_file"
  echo "[info] Font pattern: $FONT_PATTERN"
  echo "[info] Font arg:     $font_arg"
  echo "[info] Final canvas: ${FINAL_W}x${FINAL_H} (TRANSPARENT)"
  echo "[info] Safe area:    ${safe_w}x${safe_h} (margins ${margin_x}px/${margin_y}px)"
  echo "[info] Wrap width:   ${wrap_w}px  (WRAP_WIDTH_PCT=${WRAP_WIDTH_PCT}%, MAX_WRAP_PX=${MAX_WRAP_PX})"
  echo "[info] BG block:     color=$BG_COLOR opacity=$bg_op radius=$CORNER_RADIUS"
  echo "[info] Stroke:       ${TEXT_STROKE_COLOR} ${TEXT_STROKE_WIDTH}px"

  local fit_ps
  fit_ps="$(auto_fit_pointsize "$text" "$font_arg" "$safe_w" "$safe_h" "$wrap_w" "$tmpdir")"
  echo "[info] Using pointsize: $fit_ps"

  local text_png="$tmpdir/text.png"
  render_text_trimmed "$text" "$font_arg" "$fit_ps" "$wrap_w" "$text_png"

  local tw th
  tw="$("${identify_cmd[@]}" -format "%w" "$text_png")"
  th="$("${identify_cmd[@]}" -format "%h" "$text_png")"
  echo "[info] Final trimmed text: ${tw}x${th}"

  local pad_x pad_y min_pad bw bh
  pad_x="$(pct_of "$tw" "$PAD_PCT")"
  pad_y="$(pct_of "$th" "$PAD_PCT")"
  min_pad=$(( (TEXT_STROKE_WIDTH > 0 ? TEXT_STROKE_WIDTH : 0) + 10 ))
  [[ "$pad_x" -lt "$min_pad" ]] && pad_x="$min_pad"
  [[ "$pad_y" -lt "$min_pad" ]] && pad_y="$min_pad"
  bw=$(( tw + pad_x * 2 ))
  bh=$(( th + pad_y * 2 ))
  echo "[info] Padding: ${pad_x}px/${pad_y}px -> block ${bw}x${bh}"

  # Rounded rectangle (transparent outside)
  local bg_png="$tmpdir/bg.png"
  "${convert_cmd[@]}" \
    -size "${bw}x${bh}" xc:none \
    -fill "rgba(0,0,0,0)" \
    -draw "roundrectangle 0,0 $((bw-1)),$((bh-1)) ${CORNER_RADIUS},${CORNER_RADIUS}" \
    -fill "rgba(245,18,24,${bg_op})" \
    -draw "roundrectangle 0,0 $((bw-1)),$((bh-1)) ${CORNER_RADIUS},${CORNER_RADIUS}" \
    "$bg_png"

  # Composite text onto bg block
  local block_png="$tmpdir/block.png"
  "${convert_cmd[@]}" \
    "$bg_png" "$text_png" \
    -gravity center -compose Over -composite \
    "$block_png"

  # Composite block onto final transparent canvas
  "${convert_cmd[@]}" \
    -size "${FINAL_W}x${FINAL_H}" xc:none \
    "$block_png" -gravity center -compose Over -composite \
    "$out_file"

  echo "[ok] Saved: $out_file"
}

# ----------------------------
# Batch
# ----------------------------
echo "[info] Batch start. Output dir: $OUTPUT_DIR"
echo "[info] Lines to process:"
printf "%s\n" "$TEXT_LINES" | sed 's/^/[line] /'

while IFS= read -r line; do
  [[ -z "$(trim_ws_only "$line")" ]] && continue
  make_one "$line"
done <<< "$TEXT_LINES"

echo "[info] Done."
