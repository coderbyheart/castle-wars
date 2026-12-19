#!/usr/bin/env bash
##
## build.sh — compile Pixel Blaster into a standalone Linux binary.
##
## Usage:
##   ./build.sh                   # detect (or download) Godot's Linux release
##                                # template, then export build/pixel-blaster
##   ./build.sh --no-fetch        # never download; fail if no template found
##   ./build.sh --template PATH   # use this linux_release.x86_64 explicitly
##   GODOT=/path/to/godot ./build.sh ...
##
## The downloaded template is cached in ~/.cache/pixel-blaster/<version>/
## and reused by later builds. The game window scales to full screen
## (F11 / Alt+Enter toggles windowed mode).

set -euo pipefail

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$PROJECT/build/pixel-blaster"
PRESET="Linux"
CACHE_BASE="$HOME/.cache/pixel-blaster"
NO_FETCH=0
TEMPLATE_OVERRIDE=""

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -e 's/^## \{0,1\}//' -e 's/##$//' -e '3,15p;d' "$0"; }

while [[ $# -gt 0 ]]; do
	case "$1" in
		--no-fetch) NO_FETCH=1; shift ;;
		--template)
			TEMPLATE_OVERRIDE="${2:-}"
			[[ -n "$TEMPLATE_OVERRIDE" ]] || die "--template needs a path"
			[[ -f "$TEMPLATE_OVERRIDE" ]] || die "template '$TEMPLATE_OVERRIDE' does not exist"
			shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) die "Unknown argument: $1 (see --help)" ;;
	esac
done

GODOT="${GODOT:-$(command -v godot || true)}"
[[ -n "$GODOT" && -x "$GODOT" ]] || die "godot not found — install it or set GODOT=/path/to/godot"
VER_FULL="$("$GODOT" --version 2>/dev/null | tail -n1)"
VER_BASE="$(sed -En 's/^([0-9]+(\.[0-9]+)*\.(alpha[0-9]*|beta[0-9]*|dev[0-9]*|rc[0-9]*|stable)).*/\1/p' <<<"$VER_FULL")"
[[ -n "$VER_BASE" ]] || die "could not parse a Godot release out of '$VER_FULL'"
say "Godot: $GODOT ($VER_FULL)"

## ---------------------------------------------------------------- template --
is_elf()    { [[ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" == "7f454c46" ]]; }
is_usable() { is_elf "$1" && [[ "$(stat -c%s "$1")" -gt 40000000 ]]; }

find_system_template() {
	local dir f
	for dir in "$HOME/.local/share/godot/export_templates" \
	           /usr/share/godot/templates /usr/share/godot/export_templates /usr/share/godot; do
		[[ -d "$dir" ]] || continue
		for f in "$dir"/*/linux_release.x86_64; do
			[[ -f "$f" ]] || continue
			if [[ "$(basename "$(dirname "$f")")" == "$VER_BASE"* ]]; then
				echo "$f"; return 0
			fi
		done
	done
	return 1
}

TEMPLATE="$TEMPLATE_OVERRIDE"
[[ -n "$TEMPLATE" ]] || TEMPLATE="$(find_system_template || true)"

if [[ -z "$TEMPLATE" ]]; then
	CACHE="${CACHE_BASE}/${VER_BASE}"
	TEMPLATE="$CACHE/linux_release.x86_64"
	if ! is_usable "$TEMPLATE"; then
		[[ $NO_FETCH -eq 0 ]] || die "no usable export template (install one or drop --no-fetch)"
		VER_TAG="${VER_BASE%.*}-${VER_BASE##*.}"   # 4.8.stable -> 4.8-stable
		URL="https://github.com/godotengine/godot/releases/download/${VER_TAG}/Godot_v${VER_TAG}_export_templates.tpz"
		say "No export template installed — fetching $URL"
		mkdir -p "$CACHE"
		rm -f "$TEMPLATE"
		# preferred: stream the package and pull out only the file we need
		curl -fsSL "$URL" | bsdtar -xOf - templates/linux_release.x86_64 >"$TEMPLATE" || true
		if ! is_usable "$TEMPLATE"; then
			# fallback: download the whole package, extract, delete it again
			rm -f "$TEMPLATE"
			TPZ="$CACHE/templates.tpz"
			warn "streamed extraction failed — downloading the full package instead"
			curl -fL "$URL" -o "$TPZ"
			unzip -o "$TPZ" "templates/linux_release.x86_64" -d "$CACHE" >/dev/null
			mv "$CACHE/templates/linux_release.x86_64" "$TEMPLATE"
			rm -f "$TPZ"
		fi
		is_usable "$TEMPLATE" || die "downloaded template is not a usable Linux binary"
		chmod +x "$TEMPLATE"
		say "Template cached in $CACHE (reused by future builds)"
	fi
fi
is_usable "$TEMPLATE" || die "template '$TEMPLATE' is not a usable Linux binary"
say "Export template: $TEMPLATE"

## ------------------------------------------------------------------ export --
mkdir -p "$PROJECT/build"
LOG="$PROJECT/build/build.log"

say "Writing export_presets.cfg (preset '$PRESET', embedded PCK)"
cat > "$PROJECT/export_presets.cfg" <<EOF
[preset.0]

name="$PRESET"
platform="Linux"
runnable=true
advanced_options=false
dedicated_server=false
custom_features=""
export_filter="all_resources"
export_path="$OUT"
include_filter=""
exclude_filter=""

[preset.0.options]

custom_template/debug=""
custom_template/release="$TEMPLATE"
binary_format/embed_pck=true
texture_format/s3tc_bptc=true
EOF

say "Importing project resources"
if ! "$GODOT" --headless --path "$PROJECT" --import >"$LOG" 2>&1; then
	tail -n 30 "$LOG" >&2
	die "godot --import failed"
fi

say "Exporting release binary"
rm -f "$OUT"
if ! "$GODOT" --headless --path "$PROJECT" --export-release "$PRESET" "$OUT" >>"$LOG" 2>&1; then
	tail -n 30 "$LOG" >&2
	die "export failed"
fi
[[ -s "$OUT" ]] || { tail -n 30 "$LOG" >&2; die "export produced no binary"; }
chmod +x "$OUT"

## ------------------------------------------------------------- smoke test --
say "Smoke-testing the binary (headless boot)"
SMOKE="$PROJECT/build/smoke.log"
if ! "$OUT" --headless --quit-after 90 >"$SMOKE" 2>&1; then
	tail -n 30 "$SMOKE" >&2
	die "exported binary failed to start"
fi
if grep -qE "SCRIPT ERROR" "$SMOKE"; then
	warn "engine reported script errors during the smoke test:"
	grep -m5 -A1 "SCRIPT ERROR" "$SMOKE" >&2
fi

say "Done: $OUT ($(du -h "$OUT" | cut -f1))"
echo
echo "    Run it:        $OUT"
echo "    (F11 or Alt+Enter toggles fullscreen; Esc quits)"
