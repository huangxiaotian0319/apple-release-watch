#!/bin/sh
# Remove the Apple release watcher from the router. State and history are kept unless --purge is given.
set -eu
ROOT=${APPLE_WATCH_ROOT:-/root/apple-release-watch}
if crontab -l 2>/dev/null | grep -qF "$ROOT/run.sh"; then
  crontab -l | grep -vF "$ROOT/run.sh" | crontab -
  /etc/init.d/cron restart >/dev/null 2>&1 || :
fi
rm -f /usr/share/luci/menu.d/luci-app-apple-release-watch.json /usr/share/rpcd/acl.d/luci-app-apple-release-watch.json \
  /www/luci-static/resources/view/apple-release-watch.js
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache /tmp/apple-release-watch /tmp/apple-release-watch-last.log
/etc/init.d/rpcd reload >/dev/null 2>&1 || :
if [ "${1:-}" = --purge ]; then rm -rf "$ROOT"; echo "removed, including $ROOT"
else rm -f "$ROOT/watch.lua" "$ROOT/run.sh"; echo "removed; config, state and history kept in $ROOT (use --purge to delete them)"; fi
