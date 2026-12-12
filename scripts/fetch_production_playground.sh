#!/usr/bin/env bash
# Download the browser (wasm) builds of the firmware each watch gets on the
# production track, as eng-dash reports it, into OUT/<tag>/<platform>/, and
# write OUT/version.json ({"emery": "v4.48.2", ...}) for the pages that embed
# them (repebble.com/watch). OUT/production.json records what production
# asked for, published or not, so watch-pebbleos.yml doesn't rebuild hourly
# for a release that has no wasm build. A tag's directory never changes, so it caches
# forever. Anything missing is skipped with a warning: the embedding page
# falls back to the main playground builds.
#
# Usage: scripts/fetch_production_playground.sh OUT   (needs curl, jq, gh, unzip)
set -euo pipefail

out=$1
warn() { echo "::warning::production playground: $*"; }

url=${PRODUCTION_VERSIONS_URL:-https://dash.repebble.com/api/ota/production}
if ! versions=$(curl -fsS --retry 3 --max-time 30 "$url") || ! jq -e 'type == "object"' <<<"$versions" >/dev/null 2>&1; then
  warn "no versions from $url; skipping"
  exit 0
fi

manifest='{}' requested='{}'
for pair in emery:obelix gabbro:getafix flint:asterix; do
  platform=${pair%%:*} model=${pair#*:}
  tag=$(jq -r --arg m "$model" '.[$m] | strings' <<<"$versions")
  if [[ ! $tag =~ ^v[0-9]+(\.[0-9]+){2,3}$ ]]; then
    warn "no valid production version for $model"
    continue
  fi
  asset="wasm_${platform}_${tag}.zip"
  # A failed lookup is left out of production.json, so the hourly check retries.
  if ! assets=$(gh release view "$tag" -R coredevices/pebbleos --json assets --jq '.assets[].name'); then
    warn "could not read release $tag"
    continue
  fi
  if ! grep -qxF "$asset" <<<"$assets"; then
    warn "release $tag has no $asset"
    requested=$(jq -c --arg p "$platform" --arg t "$tag" '.[$p] = $t' <<<"$requested")
    continue
  fi
  tmp=$(mktemp -d)
  if ! gh release download "$tag" -R coredevices/pebbleos -p "$asset" -D "$tmp" || ! unzip -q "$tmp/$asset" -d "$tmp/x"; then
    warn "could not download or unpack $asset"
    continue
  fi
  rm -rf "$out/$tag/$platform"
  mkdir -p "$out/$tag"
  mv "$tmp/x" "$out/$tag/$platform"
  requested=$(jq -c --arg p "$platform" --arg t "$tag" '.[$p] = $t' <<<"$requested")
  manifest=$(jq -c --arg p "$platform" --arg t "$tag" '.[$p] = $t' <<<"$manifest")
  echo "production playground: $platform $tag"
done

mkdir -p "$out"
echo "$requested" > "$out/production.json"
if [ "$manifest" != '{}' ]; then
  echo "$manifest" > "$out/version.json"
fi
