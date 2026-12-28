#!/usr/bin/env bash
# Prints "true" when the tag is newer than, or the same as, every version tag
# on stdin, else "false". A beta comes before the stable version of its name.
#
#   gh release list … | ./script/is_newest_release.sh v2.2.0
set -euo pipefail

TAG="${1:?usage: is_newest_release.sh <tag> < tags}"

sort_key() {
  [[ "$1" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)(-beta\.([0-9]+))?$ ]] || return 1
  printf '%06d%06d%06d%06d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))" \
    "$((10#${BASH_REMATCH[3]}))" "$((10#${BASH_REMATCH[5]:-999999}))"
}

own="$(sort_key "$TAG")" || { echo "error: unsupported tag $TAG" >&2; exit 1; }
newest=true
while IFS= read -r other || [[ -n "$other" ]]; do
  key="$(sort_key "$other")" || continue
  if [[ "$key" > "$own" ]]; then newest=false; fi
done
echo "$newest"
