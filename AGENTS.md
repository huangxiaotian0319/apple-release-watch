# Apple release watcher

Lua 5.1 script + cron for OpenWrt that pushes Bark notifications for new iOS/macOS builds; LuCI page in `luci/`.
User-facing description: README.md.

- `watch.lua` single file, only dependency `luci.jsonc`; `run.sh` cron wrapper (schedule gate, pause file, lock).
- `install.sh` / `uninstall.sh` run on the router (BusyBox sh). Existing config/state/history are never replaced.
- `luci/`: `menu.json`, `acl.json`, `apple-release-watch.js` (LuCI JS view using fs + poll; it reads and writes
  `config.json` (Bark links) and `settings.json` (systems)). Documentation screenshots must show a made-up link.
- Tests: `bash tests/run.sh` (Lua 5.1 via `LUA=`, default /tmp/arw-lua/src/lua; python3, curl; `SKIP_NETWORK=1`). Fixtures under
  `tests/fixtures/live/` are real captures; do not edit them. Tests never push; the last case does read-only
  requests to Apple.
- The release feed is a list with history: an entry is announced only while it is recent (`MAX_AGE`), and a burst
  (`MAX_BURST`) becomes one summary. `tests/fixtures/feed-rebuilt/` and `state-before-feed-rebuild.json` are the real
  feed and state of 2026-12-01, when Apple republished the feed and 112 old releases were pushed; keep that case passing.
  The tests set the watcher's clock with `APPLE_WATCH_NOW` (the captures are from November 2026).
- Never commit `config.json` (Bark key) or anything under `site/`.
