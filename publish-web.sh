#!/usr/bin/env bash
##
## publish-web.sh — upload the web build to S3 and refresh CloudFront.
##
## The heavy payloads (index.wasm / index.pck / index.js) are uploaded
## brotli-compressed (Content-Encoding: br): 39 MB of downloads shrink to
## ~7.7 MB, which is what makes the game boot quickly. Compression happens
## in a staging directory — build/web itself stays plain so LAN serving
## (python3 -m http.server) keeps working. index.html is marked no-cache so
## new deploys show up immediately even between invalidations.
##
##   ./publish-web.sh                    # publish + invalidate CloudFront
##   NO_INVALIDATE=1 ./publish-web.sh    # publish only
##
## Bucket and distribution come from the CDK stack; override with
## WEB_BUCKET / WEB_DISTRIBUTION, AWS profile with AWS_PROFILE.

set -euo pipefail

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="${AWS_PROFILE:-castlewars}"
BUCKET="${WEB_BUCKET:-pixelblasterstack-webbucket12880f5b-gj5fhoks5cd5}"
DIST="${WEB_DISTRIBUTION:-E31DRPSTD6I0LC}"
URL="${WEB_URL:-https://d3byi8jj6k3r4v.cloudfront.net/}"
SRC="$PROJECT/build/web"

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[[ -s "$SRC/index.wasm" && -s "$SRC/index.pck" ]] \
	|| die "build/web is missing its payloads — run ./build.sh --web first"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

say "Brotli-compressing the heavy payloads (wasm, pck, engine js)"
for f in index.wasm index.pck index.js; do
	brotli -q 11 -c "$SRC/$f" > "$STAGE/$f"
done

say "Uploading compressed payloads to s3://$BUCKET"
AWS_PROFILE="$PROFILE" aws s3 cp "$STAGE/index.wasm" "s3://$BUCKET/index.wasm" \
	--content-encoding br --content-type application/wasm \
	--cache-control "public, max-age=3600" --no-progress
AWS_PROFILE="$PROFILE" aws s3 cp "$STAGE/index.pck" "s3://$BUCKET/index.pck" \
	--content-encoding br --content-type application/octet-stream \
	--cache-control "public, max-age=3600" --no-progress
AWS_PROFILE="$PROFILE" aws s3 cp "$STAGE/index.js" "s3://$BUCKET/index.js" \
	--content-encoding br --content-type "text/javascript; charset=utf-8" \
	--cache-control "public, max-age=3600" --no-progress

say "Uploading the remaining files (html, icons, worklets)"
# everything else as-is, then index.html again with no-cache (so it is
# always revalidated and deploys appear without waiting for invalidation)
AWS_PROFILE="$PROFILE" aws s3 cp "$SRC" "s3://$BUCKET" --recursive --no-progress \
	--exclude "index.wasm" --exclude "index.pck" --exclude "index.js" \
	--cache-control "public, max-age=3600"
AWS_PROFILE="$PROFILE" aws s3 cp "$SRC/index.html" "s3://$BUCKET/index.html" \
	--cache-control "no-cache" --no-progress

if [[ "${NO_INVALIDATE:-0}" == "1" ]]; then
	say "Skipping CloudFront invalidation (NO_INVALIDATE=1)"
else
	say "Invalidating CloudFront distribution $DIST"
	AWS_PROFILE="$PROFILE" aws cloudfront create-invalidation \
		--distribution-id "$DIST" --paths "/*" \
		--query "Invalidation.Status" --output text
fi

say "Published: $URL"
