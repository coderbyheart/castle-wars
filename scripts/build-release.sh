#!/usr/bin/env bash
##
## build-release.sh — build the artifacts attached to a GitHub release.
##
## Runs from semantic-release's publish step, after set-version.sh has written
## the release version into project.godot. Produces:
##   build/pixel-blaster           Linux x86_64 executable
##   build/pixel-blaster-web.zip   zipped browser export

set -euo pipefail

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT"

./build.sh --web

rm -f build/pixel-blaster-web.zip
(cd build/web && zip -qr ../pixel-blaster-web.zip .)

./build.sh
