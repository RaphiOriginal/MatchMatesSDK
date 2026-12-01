#!/usr/bin/env bash
# Regenerates Sources/MatchMatesAPI/GeneratedSources from openapi.yaml.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=Sources/MatchMatesAPI
swift run --package-path Scripts/Generator swift-openapi-generator generate \
  "$DIR/openapi.yaml" \
  --config "$DIR/openapi-generator-config.yaml" \
  --output-directory "$DIR/GeneratedSources"
echo "Generated into $DIR/GeneratedSources"
