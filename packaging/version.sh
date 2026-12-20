#!/bin/sh
# Both package managers use the release version verbatim, including in metadata.
set -eu
version=${1:-$(awk '/^## / {print $2; exit}' CHANGELOG.md)}
case "$version" in
  ''|*[!0-9.]*|.*|*.|*..*) echo 'expected a numeric release version, e.g. 2.4.2' >&2; exit 1 ;;
esac
printf '%s\n' "$version"
