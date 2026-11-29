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
- Never commit `config.json` (Bark key) or anything under `site/`.
