#!/bin/sh
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export TZ=CST-8
umask 077
ROOT=${APPLE_WATCH_ROOT:-/root/apple-release-watch}
TMP=${APPLE_WATCH_TMP:-/tmp/apple-release-watch}
export APPLE_WATCH_ROOT="$ROOT" APPLE_WATCH_TMP="$TMP"
mkdir -p "$TMP"
if [ "${1:-}" = "--scheduled" ]; then
  # Paused from the LuCI page (or by hand): scheduled runs stop, manual runs still work.
  [ ! -f "$ROOT/disabled" ] || exit 0
  case "$(date +%H)" in
    00|01|02|03|04|05|06|07|08) ;;
    *) case "$(date +%M)" in *0|*5) ;; *) exit 0 ;; esac ;;
  esac
fi
LOCK="$TMP/lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  pid=$(cat "$LOCK/pid" 2>/dev/null)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && exit 0
  # Never remove a newly acquired lock whose PID file has not yet been written.
  [ -n "$pid" ] || exit 0
  rm -f "$LOCK/pid"
  rmdir "$LOCK" 2>/dev/null || exit 0
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid"
trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null' EXIT HUP INT TERM
lua "$ROOT/watch.lua" "$@"
