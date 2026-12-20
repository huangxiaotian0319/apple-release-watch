#!/bin/sh
# Build apple-release-watch-<version>.apk for OpenWrt/iStoreOS versions that use apk v3.
# Needs apk-tools 3 with the mkpkg applet (alpine:edge, or an OpenWrt snapshot build host).
# Usage: sh packaging/build-apk.sh [version] — run from the repository root; lands in dist/.
set -eu
cd "$(dirname "$0")/.."
VERSION=$(sh packaging/version.sh "${1:-}")
apk mkpkg --help 2>&1 | grep -q 'Usage: apk mkpkg' || { echo "apk mkpkg is required (apk-tools 3)" >&2; exit 1; }
OUT=dist/apple-release-watch-${VERSION}.apk
WORK=$(mktemp -d)
trap 'rm -rf "$WORK" "$WORK-scr"' EXIT
mkdir -p "$WORK/root/apple-release-watch" \
  "$WORK/usr/share/luci/menu.d" "$WORK/usr/share/rpcd/acl.d" \
  "$WORK/www/luci-static/resources/view"
for f in watch.lua run.sh audiences.json apple-root.pem; do cp "$f" "$WORK/root/apple-release-watch/$f"; done
chmod 700 "$WORK/root/apple-release-watch/run.sh"
cp luci/menu.json "$WORK/usr/share/luci/menu.d/luci-app-apple-release-watch.json"
cp luci/acl.json "$WORK/usr/share/rpcd/acl.d/luci-app-apple-release-watch.json"
cp luci/apple-release-watch.js "$WORK/www/luci-static/resources/view/apple-release-watch.js"
mkdir -p "$WORK-scr"
cp packaging/postinst "$WORK-scr/post-install"
cp packaging/prerm "$WORK-scr/pre-deinstall"
mkdir -p dist
apk mkpkg \
  --info "name:apple-release-watch" \
  --info "version:${VERSION}" \
  --info "description:Watches Apple's release sources for new iOS/iPadOS/macOS/watchOS/tvOS/visionOS/audioOS builds and pushes them to Bark, with per-key system subscriptions." \
  --info "arch:noarch" \
  --info "depends:lua luci-lib-jsonc curl" \
  --script "post-install:$WORK-scr/post-install" \
  --script "post-upgrade:$WORK-scr/post-install" \
  --script "pre-deinstall:$WORK-scr/pre-deinstall" \
  --files "$WORK" \
  --output "$OUT"
apk verify --allow-untrusted "$OUT" >/dev/null
apk adbdump --allow-untrusted "$OUT" | awk -v v="$VERSION" '/^  version:/ {ok=($2==v)} END {exit !ok}'
echo "$OUT"
