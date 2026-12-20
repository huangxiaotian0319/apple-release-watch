#!/bin/sh
# Install or update the Apple release watcher on an OpenWrt / iStoreOS router (BusyBox sh).
# Run it on the router from a copy of this repository:
#   sh install.sh [--bark-url <link>]... [--systems iOS,iPadOS,macOS,watchOS,tvOS,visionOS,audioOS] [--no-luci] [--no-cron]
# --bark-url  a Bark link such as https://api.day.app/<key> (repeat it for several devices);
#             --bark-key <key> is the short form for the official server.
# --systems   the systems to watch (default: all seven).
# An existing config.json, settings.json, state.json and history.log are kept unless the matching
# option is given. Both can also be set later on the LuCI page (服务 → Apple 更新监控).
set -eu
SRC=$(cd "$(dirname "$0")" && pwd)
ROOT=${APPLE_WATCH_ROOT:-/root/apple-release-watch}
PREFIX=${APPLE_WATCH_PREFIX:-}        # test hook: install the LuCI files under another root
URLS= WATCH= LUCI=1 CRON=1
say() { printf '%s\n' "$*"; }
die() { say "ABORT: $*"; exit 1; }
add_url() {
  case "$1" in
    http://*/*|https://*/*) ;;
    *) die "not a Bark link: it must look like https://api.day.app/<key>";;
  esac
  case "$1" in *[!A-Za-z0-9._:/-]*) die 'the Bark link contains characters that are not allowed';; esac
  URLS="${URLS:+$URLS,}\"$1\""
}
while [ $# -gt 0 ]; do
  case "$1" in
    --bark-url) add_url "${2:?--bark-url needs a value}"; shift 2;;
    --bark-key)
      case "${2:?--bark-key needs a value}" in *[!A-Za-z0-9_-]*) die 'the Bark key may only contain letters, digits, - and _';; esac
      add_url "https://api.day.app/$2"; shift 2;;
    --systems) WATCH=${2:?--systems needs a value}; shift 2;;
    --no-luci) LUCI=0; shift;;
    --no-cron) CRON=0; shift;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
done
command -v lua >/dev/null || die 'lua is not installed (opkg/apk: lua)'
command -v curl >/dev/null || die 'curl is not installed'
command -v sha256sum >/dev/null || die 'sha256sum is not installed'
lua -e 'require("luci.jsonc")' 2>/dev/null || die 'the Lua module luci.jsonc is missing (package luci-lib-jsonc)'
curl --help all 2>/dev/null | grep -q -- '--parallel' || die 'curl is too old: --parallel is required (curl 7.66+)'
if [ -n "$URLS" ]; then
  printf '[%s]\n' "$URLS" | lua "$SRC/watch.lua" --check-bark-urls || die 'invalid Bark link or key'
fi
SETTINGS=
if [ -n "$WATCH" ]; then
  case "$WATCH" in ,*|*,|*,,*|*[!A-Za-z0-9,]*) die 'invalid list of systems';; esac
  for name in $(printf '%s' "$WATCH" | tr ',' ' '); do
    case "$name" in iOS|iPadOS|macOS|watchOS|tvOS|visionOS|audioOS) ;; *) die "unknown system $name";; esac
  done
  for name in iOS iPadOS macOS watchOS tvOS visionOS audioOS; do
    case ",$WATCH," in *",$name,"*) v=true;; *) v=false;; esac
    SETTINGS="${SETTINGS:+$SETTINGS,}\"$name\":$v"
  done
fi

umask 077
mkdir -p "$ROOT"
for f in watch.lua run.sh apple-root.pem; do cp "$SRC/$f" "$ROOT/$f.new"; mv "$ROOT/$f.new" "$ROOT/$f"; done
chmod 700 "$ROOT/run.sh"
[ -f "$ROOT/audiences.json" ] || cp "$SRC/audiences.json" "$ROOT/audiences.json"
if [ -n "$URLS" ]; then printf '{"bark_urls":[%s]}\n' "$URLS" > "$ROOT/config.json"; fi
if [ -n "$SETTINGS" ]; then printf '{"systems":{%s}}\n' "$SETTINGS" > "$ROOT/settings.json"; fi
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
  if ! jobs=$(LC_ALL=C crontab -l 2>&1); then
    case "$jobs" in
      ''|*'no crontab for '*|*'No such file or directory'*) jobs= ;;
      *) die 'cannot read crontab' ;;
    esac
  fi
  if ! printf '%s\n' "$jobs" | grep -v '^[[:space:]]*#' | grep -qF "$ROOT/run.sh --scheduled"; then
    { [ -z "$jobs" ] || printf '%s\n' "$jobs"; printf '%s\n' "$line"; } | crontab -
    crontab -l 2>/dev/null | grep -qxF "$line" || die 'cron entry was not installed'
    "$PREFIX/etc/init.d/cron" enable >/dev/null 2>&1 || :
    "$PREFIX/etc/init.d/cron" restart >/dev/null 2>&1 || :
    say 'cron entry added (every minute; run.sh decides when to check)'
  fi
fi

if [ ! -f "$ROOT/config.json" ]; then
  say "No Bark link yet: set it on the LuCI page, or rerun with --bark-url <link>."
elif [ ! -f "$ROOT/state.json" ]; then
  # Never force a check (or send notifications) on upgrade, including a paused installation.
  "$ROOT/run.sh" || say 'the first check reported errors; they are retried on the next run'
fi
say "Installed in $ROOT."
