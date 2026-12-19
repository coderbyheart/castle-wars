#!/usr/bin/env bash
##
## build.sh — compile Pixel Blaster into a standalone Linux binary, or a
##             browser build (WebAssembly) for static hosting such as
##             GitHub Pages.
##
## Usage:
##   ./build.sh                   # detect (or download) Godot's Linux release
##                                # template, then export build/pixel-blaster
##   ./build.sh --web             # export a browser build to build/web/
##                                # (threads disabled, so it also runs on hosts
##                                # that cannot send the COOP/COEP headers)
##   ./build.sh --no-fetch        # never download; fail if no template found
##   ./build.sh --template PATH   # use this export template explicitly
##                                # (linux_release.x86_64 or
##                                #  web_nothreads_release.zip)
##   GODOT=/path/to/godot ./build.sh ...
##
## The downloaded template is cached in ~/.cache/pixel-blaster/<version>/
## and reused by later builds. The game window scales to full screen
## (F11 / Alt+Enter toggles windowed mode).

set -euo pipefail

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="linux"
CACHE_BASE="$HOME/.cache/pixel-blaster"
NO_FETCH=0
TEMPLATE_OVERRIDE=""

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -e 's/^## \{0,1\}//' -e 's/##$//' -e '3,21p;d' "$0"; }

while [[ $# -gt 0 ]]; do
	case "$1" in
		--no-fetch) NO_FETCH=1; shift ;;
		--web)      TARGET="web"; shift ;;
		--template)
			TEMPLATE_OVERRIDE="${2:-}"
			[[ -n "$TEMPLATE_OVERRIDE" ]] || die "--template needs a path"
			[[ -f "$TEMPLATE_OVERRIDE" ]] || die "template '$TEMPLATE_OVERRIDE' does not exist"
			shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) die "Unknown argument: $1 (see --help)" ;;
	esac
done

case "$TARGET" in
	linux) PRESET="Linux"; OUT="$PROJECT/build/pixel-blaster";   TPL_FILE="linux_release.x86_64" ;;
	# variant/thread_support=false (needed for GitHub Pages) means Godot
	# expects the *no-threads* engine build, not the standard web_release.zip
	# (both are ~10 MB zips in 4.8 — each fully self-contained).
	web)   PRESET="Web";   OUT="$PROJECT/build/web/index.html";  TPL_FILE="web_nothreads_release.zip" ;;
esac

GODOT="${GODOT:-$(command -v godot || true)}"
[[ -n "$GODOT" && -x "$GODOT" ]] || die "godot not found — install it or set GODOT=/path/to/godot"
VER_FULL="$("$GODOT" --version 2>/dev/null | tail -n1)"
VER_BASE="$(sed -En 's/^([0-9]+(\.[0-9]+)*\.(alpha[0-9]*|beta[0-9]*|dev[0-9]*|rc[0-9]*|stable)).*/\1/p' <<<"$VER_FULL")"
[[ -n "$VER_BASE" ]] || die "could not parse a Godot release out of '$VER_FULL'"
say "Godot: $GODOT ($VER_FULL)"

## ---------------------------------------------------------------- template --
is_elf()    { [[ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" == "7f454c46" ]]; }
is_zip()    { [[ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" == "504b0304" ]]; }
# describe a file for error messages (magic bytes + size)
diag() {
	local magic="missing" size="—"
	[[ -f "$1" ]] && {
		magic="$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
		size="$(stat -c%s "$1" 2>/dev/null) bytes"
	}
	printf "magic=%s size=%s" "${magic:-none}" "$size"
}
is_usable() {
	case "$TARGET" in
		linux) is_elf "$1" && [[ "$(stat -c%s "$1")" -gt 40000000 ]] ;;
		web)   is_zip "$1" && [[ "$(stat -c%s "$1")" -gt 5000000  ]] ;;
	esac
}

find_system_template() {
	local dir f
	for dir in "$HOME/.local/share/godot/export_templates" \
	           /usr/share/godot/templates /usr/share/godot/export_templates /usr/share/godot; do
		[[ -d "$dir" ]] || continue
		for f in "$dir"/*/"$TPL_FILE"; do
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
	TEMPLATE="$CACHE/$TPL_FILE"
	if ! is_usable "$TEMPLATE"; then
		[[ $NO_FETCH -eq 0 ]] || die "no usable export template (install one or drop --no-fetch)"
		VER_TAG="${VER_BASE%.*}-${VER_BASE##*.}"   # 4.8.stable -> 4.8-stable
		URL="https://github.com/godotengine/godot/releases/download/${VER_TAG}/Godot_v${VER_TAG}_export_templates.tpz"
		say "No export template installed — fetching $URL"
		mkdir -p "$CACHE"
		rm -f "$TEMPLATE"
		# preferred: stream the package and pull out only the file we need
		# (skipped where bsdtar is unavailable — then we download fully below)
		if command -v bsdtar >/dev/null 2>&1; then
			curl -fsSL "$URL" | bsdtar -xOf - "templates/$TPL_FILE" >"$TEMPLATE" || true
		fi
		if ! is_usable "$TEMPLATE"; then
			# fallback: download the whole package, extract, delete it again
			rm -f "$TEMPLATE"
			TPZ="$CACHE/templates.tpz"
			warn "streamed extraction not available — downloading the full package instead"
			curl -fL "$URL" -o "$TPZ"
			unzip -o "$TPZ" "templates/$TPL_FILE" -d "$CACHE" >/dev/null
			mv "$CACHE/templates/$TPL_FILE" "$TEMPLATE"
			rm -f "$TPZ"
		fi
		is_usable "$TEMPLATE" || die "downloaded template is not usable ($(diag "$TEMPLATE"))"
		[[ "$TARGET" == linux ]] && chmod +x "$TEMPLATE"
		say "Template cached in $CACHE (reused by future builds)"
	fi
fi
is_usable "$TEMPLATE" || die "template '$TEMPLATE' is not usable for the '$PRESET' export ($(diag "$TEMPLATE"))"
say "Export template: $TEMPLATE"

## ------------------------------------------------------------------ export --
mkdir -p "$PROJECT/build"
LOG="$PROJECT/build/build.log"

# Only the preset being built needs a valid custom_template path; the other
# one is written with an empty path so the editor falls back to installed
# templates when exporting it by hand.
LINUX_TPL="" WEB_TPL=""
case "$TARGET" in linux) LINUX_TPL="$TEMPLATE" ;; web) WEB_TPL="$TEMPLATE" ;; esac

say "Writing export_presets.cfg (Linux + Web presets, exporting '$PRESET')"
cat > "$PROJECT/export_presets.cfg" <<EOF
[preset.0]

name="Linux"
platform="Linux"
runnable=true
advanced_options=false
dedicated_server=false
custom_features=""
export_filter="all_resources"
export_path="$PROJECT/build/pixel-blaster"
include_filter=""
exclude_filter=""

[preset.0.options]

custom_template/debug=""
custom_template/release="$LINUX_TPL"
binary_format/embed_pck=true
texture_format/s3tc_bptc=true

[preset.1]

name="Web"
platform="Web"
runnable=true
advanced_options=false
dedicated_server=false
custom_features=""
export_filter="all_resources"
export_path="$PROJECT/build/web/index.html"
include_filter=""
exclude_filter=""

[preset.1.options]

custom_template/debug=""
custom_template/release="$WEB_TPL"
variant/thread_support=false
EOF

say "Importing project resources"
if ! "$GODOT" --headless --path "$PROJECT" --import >"$LOG" 2>&1; then
	tail -n 30 "$LOG" >&2
	die "godot --import failed"
fi

say "Exporting release ($PRESET)"
rm -f "$OUT"
if [[ "$TARGET" == web ]]; then
	rm -rf "$PROJECT/build/web"
	mkdir -p "$PROJECT/build/web"
fi
if ! "$GODOT" --headless --path "$PROJECT" --export-release "$PRESET" "$OUT" >>"$LOG" 2>&1; then
	tail -n 30 "$LOG" >&2
	die "export failed"
fi
[[ -s "$OUT" ]] || { tail -n 30 "$LOG" >&2; die "export produced no output"; }
[[ "$TARGET" == linux ]] && chmod +x "$OUT"

## ------------------------------------------------------------- smoke test --
if [[ "$TARGET" == linux ]]; then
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
else
	say "Checking the exported web files"
	for f in index.html index.js index.wasm index.pck; do
		[[ -s "$PROJECT/build/web/$f" ]] || { tail -n 30 "$LOG" >&2; die "export produced no $f"; }
	done
fi

say "Done: $OUT ($(du -h "$OUT" | cut -f1))"
echo
case "$TARGET" in
	linux)
		echo "    Run it:        $OUT"
		echo "    (F11 or Alt+Enter toggles fullscreen; Esc quits)"
		;;
	web)
		echo "    Serve it:     (cd build/web && python3 -m http.server)"
		echo "    then open     http://localhost:8000/  (browsers cannot run it from file://)"
		;;
esac
