# Apple release watcher

Lua 5.1 script + cron for OpenWrt that pushes Bark notifications for new iOS/macOS builds; LuCI page in `luci/`.
User-facing description: README.md.

- `watch.lua` single file, only dependency `luci.jsonc`; `run.sh` cron wrapper (schedule gate, pause file, lock).
- `install.sh` / `uninstall.sh` run on the router (BusyBox sh). Existing config/state/history are never replaced.
- `luci/`: `menu.json`, `acl.json`, `apple-release-watch.js` (LuCI JS view using fs + poll; the Bark key is
  write-only in the ACL on purpose).
- Tests: `bash tests/run.sh` (needs Lua 5.1 at /tmp/arw-lua/src/lua, python3, curl). Fixtures under
  `tests/fixtures/live/` are real captures; do not edit them. Tests never push; the last case does read-only
  requests to Apple.
- Never commit `config.json` (Bark key) or anything under `site/`.
