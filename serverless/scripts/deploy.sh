#!/usr/bin/env bash
#
# Deploy the Pixel Blaster online backend + web client in one shot.
#
# Prerequisites:
#   - AWS credentials configured (aws-cli v2, or CDK env vars)
#   - Godot 4.2+ available as `godot` (or $GODOT) for the web build
#   - node/npm for the CDK app
#
# What it does:
#   1. npm install (if node_modules is missing)
#   2. cdk deploy            → API Gateway WS + Lambda + DynamoDB + S3/CloudFront
#   3. extracts the wss:// URL from the stack outputs
#   4. rebuilds the web export with that URL baked in
#   5. syncs it into the S3 bucket behind CloudFront + invalidates the cache
#
# Idempotent: run it again to update either the backend or the web build.

set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -d node_modules ]; then
  echo "==> Installing dependencies"
  npm install --no-fund --no-audit
fi

if ! command -v aws >/dev/null 2>&1; then
  echo "!! aws-cli is required to deploy (upload + invalidation). Install it first:" >&2
  echo "     https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html" >&2
  exit 1
fi

echo "==> Deploying the CDK stack (serverless backend)"
npx cdk deploy --require-approval never --outputs-file cdk-outputs.json

# parse the stack outputs with node (no jq dependency)
read -r WS_URL WEB_URL BUCKET DIST_ID < <(node -e '
const fs = require("fs")
const out = JSON.parse(fs.readFileSync("cdk-outputs.json", "utf8"))
const stack = Object.values(out)[0]
console.log(stack.WebSocketUrl, stack.WebUrl, stack.WebBucketName, stack.DistributionId)
')

echo
echo "    WebSocket URL: ${WS_URL}"
echo "    Web URL:       ${WEB_URL}"
echo

echo "==> Building the web game with the server URL baked in"
cd ..
if [ ! -d build/web ] || [ "${FORCE_WEB_BUILD:-1}" = "1" ]; then
  PIXELBLASTER_SERVER="${WS_URL}" ./build.sh --web
else
  echo "    (build/web already exists — delete it or set FORCE_WEB_BUILD=1 to rebuild)"
fi

echo "==> Uploading the web build to S3"
aws s3 sync build/web "s3://${BUCKET}" --delete --guess-content-type

echo "==> Invalidating the CloudFront cache"
aws cloudfront create-invalidation --distribution-id "${DIST_ID}" --paths "/*" >/dev/null

echo
echo "Deployment complete."
echo "  Play in a browser:  ${WEB_URL}"
echo "  Desktop clients:    start the game with --server=${WS_URL}"
echo "  (or bake it into releases by setting PIXELBLASTER_SERVER when building)"
