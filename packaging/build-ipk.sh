#!/bin/sh
# Build apple-release-watch_<version>_all.ipk (no SDK needed: scripts only, architecture "all").
# Usage: sh packaging/build-ipk.sh [version]   — run from the repository root; the version
# defaults to the newest heading in CHANGELOG.md. The package lands in dist/.
set -eu
cd "$(dirname "$0")/.."
VERSION=$(sh packaging/version.sh "${1:-}")
OUT=dist/apple-release-watch_${VERSION}_all.ipk
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# data.tar.gz: the files where the traditional installer puts them, so both ways of
# installing converge on the same layout.
mkdir -p "$WORK/data/root/apple-release-watch" \
  "$WORK/data/usr/share/luci/menu.d" "$WORK/data/usr/share/rpcd/acl.d" \
  "$WORK/data/www/luci-static/resources/view"
for f in watch.lua run.sh audiences.json apple-root.pem; do cp "$f" "$WORK/data/root/apple-release-watch/$f"; done
chmod 700 "$WORK/data/root/apple-release-watch/run.sh"
chmod 600 "$WORK/data/root/apple-release-watch/watch.lua" "$WORK/data/root/apple-release-watch/audiences.json" "$WORK/data/root/apple-release-watch/apple-root.pem" 2>/dev/null || :
cp luci/menu.json "$WORK/data/usr/share/luci/menu.d/luci-app-apple-release-watch.json"
cp luci/acl.json "$WORK/data/usr/share/rpcd/acl.d/luci-app-apple-release-watch.json"
cp luci/apple-release-watch.js "$WORK/data/www/luci-static/resources/view/apple-release-watch.js"

# control.tar.gz
mkdir -p "$WORK/control"
SIZE=$(du -sk "$WORK/data" | cut -f1)
cat > "$WORK/control/control" <<EOC
Package: apple-release-watch
Version: $VERSION
Depends: lua, luci-lib-jsonc, curl
License: MIT
Section: net
Architecture: all
Installed-Size: $SIZE
Maintainer: huangxiaotian0319
Description: Watches Apple's release sources for new iOS/iPadOS/macOS/watchOS/tvOS/
 visionOS/audioOS builds and pushes them to Bark, with per-key system
 subscriptions. LuCI page under Services. Config, state and history in
 /root/apple-release-watch survive install, upgrade and removal.
EOC
cp packaging/postinst packaging/prerm "$WORK/control/"
chmod 755 "$WORK/control/postinst" "$WORK/control/prerm"

# In particular the mode-0700 cron wrapper must belong to root, not the CI user.
case "$(tar --version 2>/dev/null)" in
  *bsdtar*) set -- --uid 0 --gid 0 --uname root --gname root ;;
  *GNU*) set -- --owner=0 --group=0 --numeric-owner ;;
  *) [ "$(id -u):$(id -g)" = 0:0 ] || { echo 'build as root or use GNU tar or bsdtar' >&2; exit 1; }; set -- ;;
esac
export COPYFILE_DISABLE=1
tar "$@" -C "$WORK/data" -czf "$WORK/data.tar.gz" .
tar "$@" -C "$WORK/control" -czf "$WORK/control.tar.gz" ./control ./postinst ./prerm
echo '2.0' > "$WORK/debian-binary"
mkdir -p dist
tar "$@" -C "$WORK" -czf "$OUT" ./debian-binary ./data.tar.gz ./control.tar.gz
echo "$OUT"
