#!/bin/sh
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export TZ=CST-8
umask 077
ROOT=${APPLE_WATCH_ROOT:-/root/apple-release-watch}
TMP=${APPLE_WATCH_TMP:-/tmp/apple-release-watch}
export APPLE_WATCH_ROOT="$ROOT" APPLE_WATCH_TMP="$TMP"
mkdir -p "$TMP" || exit 1
if [ "${1:-}" = "--self-test" ]; then exec lua "$ROOT/watch.lua" "$@"; fi
if [ "${1:-}" = "--scheduled" ]; then
  # Paused from the LuCI page (or by hand): scheduled runs stop, manual runs still work.
  [ ! -f "$ROOT/disabled" ] || exit 0
  case "$(date +%H)" in
    00|01|02|03|04|05|06|07|08) ;;
    *) case "$(date +%M)" in *0|*5) ;; *) exit 0 ;; esac ;;
  esac
fi
LOCK="$TMP/lock"
if command -v flock >/dev/null 2>&1; then
  # The kernel releases this on exit, even after a crash. Respect an older
  # wrapper that was already running when the package was upgraded.
  exec 9>>"$TMP/run.lock"
  flock -n 9 || exit 0
  if [ ! -d "$LOCK" ]; then exec lua "$ROOT/watch.lua" "$@"; fi
fi
if ! mkdir "$LOCK" 2>/dev/null; then
  pid=$(cat "$LOCK/pid" 2>/dev/null)
  case "$pid" in
    ''|0|*[!0-9]*)
      # Leave time for the owner to write its PID, but recover if it died during mkdir.
      [ -n "$(find "$LOCK" -prune -mmin +1 -print 2>/dev/null)" ] || exit 0 ;;
    *) kill -0 "$pid" 2>/dev/null && exit 0 ;;
  esac
  [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$pid" ] || exit 0
  rm -f "$LOCK/pid" || exit 1
  rmdir "$LOCK" 2>/dev/null || exit 0
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid" || exit 1
trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null' EXIT
trap 'exit 1' HUP INT TERM
lua "$ROOT/watch.lua" "$@"
