#!/usr/bin/env bash
# Downloads the shared contract fixtures (every `externalValue` in openapi.yaml)
# into Tests/MatchMatesSDKTests/Fixtures. Both MatchMates and the SDK test against
# these files, so a field change turns a test red on both sides.
set -euo pipefail
cd "$(dirname "$0")/.."

BASE_URL="${FIXTURES_BASE_URL:-https://matchmates.ch/docs/api/v1}"
DEST="Tests/MatchMatesSDKTests/Fixtures"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

names=$(grep -oE 'externalValue: *fixtures/[A-Za-z0-9._-]+\.json' Sources/MatchMatesAPI/openapi.yaml \
  | sed -E 's/.*fixtures\///' | sort -u)

for name in $names; do
  curl -fsSL --proto '=https' --max-filesize 1048576 "$BASE_URL/fixtures/$name" -o "$TMP/$name"
  python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$TMP/$name" \
    || { echo "Not valid JSON: $name" >&2; exit 1; }
  echo "fetched $name"
done

mkdir -p "$DEST"
rm -f "$DEST"/*.json
cp "$TMP"/*.json "$DEST"/
echo "$(echo "$names" | wc -l | tr -d ' ') fixtures in $DEST"
