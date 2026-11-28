#!/bin/sh
# Install or update the Apple release watcher on an OpenWrt / iStoreOS router (BusyBox sh).
# Run it on the router from a copy of this repository:
#   sh install.sh [--bark-key <key>] [--no-luci] [--no-cron]
# An existing config.json, state.json and history.log are kept. Without --bark-key on a new
# install the key can be set later on the LuCI page (服务 → Apple 更新监控).
set -eu
SRC=$(cd "$(dirname "$0")" && pwd)
ROOT=${APPLE_WATCH_ROOT:-/root/apple-release-watch}
PREFIX=${APPLE_WATCH_PREFIX:-}        # test hook: install the LuCI files under another root
KEY= LUCI=1 CRON=1
while [ $# -gt 0 ]; do
  case "$1" in
    --bark-key) KEY=${2:?--bark-key needs a value}; shift 2;;
    --no-luci) LUCI=0; shift;;
    --no-cron) CRON=0; shift;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
done
say() { printf '%s\n' "$*"; }
die() { say "ABORT: $*"; exit 1; }
command -v lua >/dev/null || die 'lua is not installed (opkg/apk: lua)'
command -v curl >/dev/null || die 'curl is not installed'
lua -e 'require("luci.jsonc")' 2>/dev/null || die 'the Lua module luci.jsonc is missing (package luci-lib-jsonc)'
curl --help all 2>/dev/null | grep -q -- '--parallel' || die 'curl is too old: --parallel is required (curl 7.66+)'
case "$KEY" in ''|*[!A-Za-z0-9_-]*) [ -z "$KEY" ] || die 'the Bark key may only contain letters, digits, - and _';; esac

umask 077
mkdir -p "$ROOT"
for f in watch.lua run.sh apple-root.pem; do cp "$SRC/$f" "$ROOT/$f.new"; mv "$ROOT/$f.new" "$ROOT/$f"; done
chmod 700 "$ROOT/run.sh"
[ -f "$ROOT/audiences.json" ] || cp "$SRC/audiences.json" "$ROOT/audiences.json"
if [ -n "$KEY" ]; then printf '{"bark_key":"%s"}\n' "$KEY" > "$ROOT/config.json"; fi
"$ROOT/run.sh" --self-test || die 'self-test failed'

if [ "$LUCI" = 1 ]; then
  [ -d "$PREFIX/usr/share/luci/menu.d" ] || [ -n "$PREFIX" ] || die 'LuCI is not installed here; rerun with --no-luci'
  mkdir -p "$PREFIX/usr/share/luci/menu.d" "$PREFIX/usr/share/rpcd/acl.d" "$PREFIX/www/luci-static/resources/view"
  (umask 022
   cp "$SRC/luci/menu.json" "$PREFIX/usr/share/luci/menu.d/luci-app-apple-release-watch.json"
   cp "$SRC/luci/acl.json" "$PREFIX/usr/share/rpcd/acl.d/luci-app-apple-release-watch.json"
   cp "$SRC/luci/apple-release-watch.js" "$PREFIX/www/luci-static/resources/view/apple-release-watch.js")
  if [ -z "$PREFIX" ]; then
    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
    /etc/init.d/rpcd reload >/dev/null 2>&1 || /etc/init.d/rpcd restart >/dev/null 2>&1 || :
  fi
  say 'LuCI page installed: 服务 → Apple 更新监控 (sign in to LuCI again to see it)'
fi

if [ "$CRON" = 1 ]; then
  line="* * * * * $ROOT/run.sh --scheduled >/tmp/apple-release-watch-last.log 2>&1"
  if ! crontab -l 2>/dev/null | grep -qF "$ROOT/run.sh --scheduled"; then
    (crontab -l 2>/dev/null; echo "$line") | crontab -
    /etc/init.d/cron enable >/dev/null 2>&1 || :
    /etc/init.d/cron restart >/dev/null 2>&1 || :
    say 'cron entry added (every minute; run.sh decides when to check)'
  fi
fi

if [ -f "$ROOT/config.json" ]; then
  # The first run records what is current without notifying; later runs notify only about new builds.
  "$ROOT/run.sh" || say 'the first check reported errors; they are retried on the next run'
else
  say "No Bark key yet: set it on the LuCI page, or rerun with --bark-key <key>."
fi
say "Installed in $ROOT."
