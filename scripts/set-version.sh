#!/usr/bin/env bash
##
## set-version.sh — write the release version into project.godot.
##
## Usage: ./scripts/set-version.sh 1.2.3
##
## semantic-release calls this from its prepare step. When running in GitHub
## Actions it also exposes the release version as a step output so later jobs
## can tell whether a release was created.

set -euo pipefail

if [[ $# -ne 1 || -z "${1:-}" ]]; then
	echo "usage: $0 <version>" >&2
	exit 2
fi

VERSION="$1"
PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="$PROJECT/project.godot"

python3 - "$PROJECT_FILE" "$VERSION" <<'PY'
import re
import sys

path, version = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    text = f.read()

setting = f'config/version="{version}"'
if re.search(r"^config/version=.*$", text, flags=re.MULTILINE):
    text = re.sub(r"^config/version=.*$", lambda _: setting, text, flags=re.MULTILINE)
else:
    text, count = re.subn(
        r"^(config/description=.*)$",
        lambda match: match.group(1) + "\n" + setting,
        text,
        count=1,
        flags=re.MULTILINE,
    )
    if count == 0:
        text, count = re.subn(
            r"^(\[application\])$",
            lambda match: match.group(1) + "\n" + setting,
            text,
            count=1,
            flags=re.MULTILINE,
        )
    if count == 0:
        raise SystemExit("could not find [application] in project.godot")

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
	{
		echo "released=true"
		echo "version=$VERSION"
	} >> "$GITHUB_OUTPUT"
fi

echo "Set project version to $VERSION"
