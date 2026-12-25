#!/usr/bin/env bash
# Keep build output under ~/.builds (override with BUILDS_ROOT) behind a symlink.
# Usage: builds-dir.sh prepare|clean KIND PATH   (e.g. prepare cargo-target target)
set -euo pipefail

mode="$1" kind="$2" output="$3"
cd "$(dirname "$0")/.."
project="$(pwd -P)"
slug="$(basename "$project" | tr -c 'A-Za-z0-9._\n-' '-')"

if command -v sha256sum >/dev/null 2>&1; then
  digest="$(printf %s "$project" | sha256sum | cut -c1-16)"
else
  digest="$(printf %s "$project" | shasum -a 256 | cut -c1-16)"
fi
suffix=""
case "$output" in
  target | .build) ;;
  *) suffix="-$(printf %s "${output#.}" | tr '/' '-')" ;;
esac
destination="${BUILDS_ROOT:-$HOME/.builds}/$kind/$slug$suffix-$digest"

case "$mode" in
  prepare)
    if [ -d "$output" ] && [ ! -L "$output" ]; then
      echo "warning: $output is a local directory; move it to $destination to use the shared build root" >&2
      exit 0
    fi
    # Fails when ~/.builds points to an unmounted volume, instead of filling the local disk.
    if ! mkdir -p "$destination"; then
      echo "error: cannot create $destination; is the build volume mounted?" >&2
      exit 1
    fi
    # Lets builds-gc recognize output whose checkout was removed.
    printf '%s\n' "$project" > "$destination.source"
    if [ ! -L "$output" ]; then
      mkdir -p "$(dirname "$output")"
      ln -sn "$destination" "$output" 2>/dev/null || true
    fi
    if [ ! "$output" -ef "$destination" ]; then
      echo "error: $output does not point to $destination" >&2
      exit 1
    fi
    ;;
  clean)
    # Only delete the directory derived for this checkout, never an arbitrary link target.
    if [ -L "$output" ] && [ "$output" -ef "$destination" ]; then
      rm -rf "$destination" "$destination.source"
    fi
    rm -rf "$output"
    ;;
  *)
    echo "usage: $0 prepare|clean KIND PATH" >&2
    exit 2
    ;;
esac
