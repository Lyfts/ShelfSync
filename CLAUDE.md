# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

ShelfSync is a KOReader plugin (Lua, runs on LuaJIT inside KOReader) that syncs reading progress, notes, status and reviews to StoryGraph, Hardcover, Goodreads, Fable, Pagebound and LibraryThing. It installs as the `shelfsync.koplugin` folder in KOReader's `plugins/`.

## Commands

Run everything from the repo root: specs `require("spec.support.koreader_mocks")` and `shelfsync/lib/...` by path relative to it.

- All Lua specs: `busted` (default `spec/` root, `*_spec.lua`; CI uses `lunarmodules/busted@v2`, see `.github/workflows/test.yml`)
- One spec file: `busted spec/lib/sync_engine_jump_spec.lua`
- One test by name: `busted spec/lib/sync_engine_jump_spec.lua --filter "<part of the it() name>"`
- Release tooling tests: `python3 -m unittest discover -s tools/tests -p "test_*.py"` (`test_check_release` shells out to bash/curl/jq and fails with exit 127 on Windows Git Bash; that's the environment, not the code). On this Windows machine use `python`: `python3` is only the Microsoft Store shortcut and fails
- Build a local zip from the working tree: `tools/build.sh` (needs `7z`; output in `build/`)
- Build and install into a local KOReader: `tools/install-local.sh` (`KOREADER_DIR` defaults to `~/.config/koreader`; keeps the user's `shelfsync_config.lua`)

**On this Windows machine**, `busted` isn't installed on Windows itself; it's in WSL Ubuntu. Run specs from PowerShell with `wsl -d Ubuntu --cd /mnt/c/GitLab/ShelfSync -- busted --lua=luajit` (append a spec path or `--filter` as above). Always pass `--lua=luajit`: under the default Lua 5.1, 6 specs in `auto_wifi_spec` and `read_cache_cancel_spec` fail because they yield across `pcall`, which only LuaJIT (KOReader, CI) allows. Piping `wsl` output through Git Bash's `grep` shows nothing, so filter it with PowerShell's `Select-String` instead.

**Deploying to the user's Kindle.** When asked to deploy to the Kindle, copy the repo's `shelfsync/` folder to `Este Computador\<Kindle>\Internal Storage\koreader\plugins\shelfsync.koplugin\`. The Kindle is an MTP device with no drive letter, so use PowerShell `Shell.Application`:
1. Get `NameSpace(17)`, pick the item named `Kindle*`, and walk `.GetFolder` down the path.
2. `CopyHere` over existing files opens a replace dialog. To avoid it, first `MoveHere` the device's old `shelfsync` folder into a new `%TEMP%\shelfsync-kindle-backup-<timestamp>` folder, which also keeps a backup.
3. `CopyHere` the repo folder and poll until the file count on the device matches the local count.
4. To verify, copy the device folder back to a temp folder and compare file hashes.

If a plugin file in the repo root changed (`main.lua`, the entry point, or `_meta.lua`, which holds the version), replace the one in `shelfsync.koplugin\` the same way: move the old one into the backup folder, `CopyHere` the new one, and check its hash. Leave the user's `shelfsync_config.lua` on the device alone. KOReader must be restarted to load the new code.

There is no linter beyond `.luarc.json` (Lua LS, with `undefined-global`/`undefined-field` off because KOReader globals aren't visible).

## Architecture

**Entry point, `main.lua`.** `ShelfSyncApp` (a KOReader `WidgetContainer`) builds one `SyncEngine` per provider in `_buildEngine`, from the registry in `shelfsync/lib/common/constants/providers.lua`. Each registry entry gives the provider's `api`, `provider_class`, `settings_class`, `menu_class`, `constants`, settings filename, dispatcher prefix and auth help text. KOReader events and dispatcher actions are named `<Prefix><Suffix>` (e.g. `StoryGraphLink`) and routed generically to `self.engines[key]:on<Suffix>()`. To add a provider, add a `shelfsync/lib/<name>/` folder (`api`, `constants`, `menu`, `provider`, `settings`) and an entry in that registry.

**Per-engine object graph.** All instances for one provider share a `state` table (current page/pos, search results, book status) and are injected by `_buildEngine`. There are no globals:
- `SyncEngine` (`common/sync_engine.lua`) handles the reader lifecycle: page/pos updates, jumps vs. page turns, suspend/resume, document close, session-end sync, notes and pending updates. All provider-specific behaviour goes through `provider`. `state.synced_progress` is the last position sent, with what the site read back right after (`remote`). Sites may round it (e.g. to a page), so `sendProgressNow` compares with `remote` to tell a rounded position, which isn't sent again, from one set back on the site, which is. Providers with `has_remote_progress = false` (Goodreads, Fable) can't read a position back, so `remote` means nothing there: `sendProgressNow` compares with the last position sent instead, which is also kept as `sent_progress` in the book's settings for when it's reopened (`_rememberSentProgress`), until that book is finished, started again or removed (`Cache:forgetSentProgress`; one for another book the file was linked to is kept).
- Provider classes (`<name>/provider.lua`) extend `common/base_provider.lua` by metatable inheritance (`setmetatable({...}, { __index = BaseProvider })`). The base class handles linking and autolinking (identifier, then ISBN, then title+author). Each provider implements `linkBook`, `getRemoteProgress`, `getRemotePercent` and `pushProgress`. Capability flags such as `tracks_progress = false` (LibraryThing) gate dispatcher actions and menus.
- `<name>/api.lua` does HTTP. `api.on_error` set in `_buildEngine` disables the engine and shows the auth help text on `"Unauthorized"`/login errors.
- `common/cache.lua` serializes remote writes across reader instances (`serializeUpdate`). An `interactive` (menu-initiated) update turns Wi-Fi on through `AutoWifi:whenConnected`. If the user declines that or it doesn't connect, the update only reports the error, without going through `withWifi`, which could turn Wi-Fi on again.
- `common/ui/status_message.lua` is one shared on-screen slot for the steps of a status change requested from a menu: turning Wi-Fi on, checking or updating the status, the result, and turning Wi-Fi off. Each message replaces the previous one and has no timeout, except the last one when nothing failed: it closes after a few seconds, or when tapped, and closes KOReader's reader menu with it (`CloseReaderMenu` event). That's "Wi-Fi turned off." for sessions with `force` set, and otherwise the result, through `AutoWifi:requestDone`. Opening "Update status" on a book that's already Currently Reading keeps the menu open unless a position was sent, so another status can still be chosen. `AutoWifi` adds the Wi-Fi-off lines only for sessions with `force` set. `common/status_menu.lua` builds the shared "Update status" submenu, which marks a book with no status as Currently Reading through `Cache:queueReadingIfNoStatus`, after asking if "Confirm changes to book read status" is on.
- `common/auto_wifi.lua` keeps a single module-level Wi-Fi lease shared by all providers, so one engine can't turn Wi-Fi off under another.
- `common/pending_updates.lua` keeps one file per provider, holding the latest unsent progress/finished state per book for up to 4 weeks. Progress is queued through `SyncEngine:_queueProgress`, which adds the ID of the reading it's from (`read_id`) if known, so it's dropped rather than sent to a later reading. Only Hardcover and Pagebound have such IDs.

**Settings.** `common/base_settings.lua` is extended by each `<name>/settings.lua`. Book links live in each document's sidecar under a per-provider `sidecar_key`, so one book can be linked to several providers. Keys in `SHARED_KEYS` are redirected to one shared instance, the StoryGraph settings, passed as `plugin_settings`. That is why engines subscribe to both `settings` and `plugin_settings` for changes. Credentials live in the user's gitignored `shelfsync_config.lua` (see `shelfsync_config.example.lua`). `main.lua` migrates the old `storygraph_config.lua`/`hardcover_config.lua` files at load time.

**Logging.** Always use `shelfsync/lib/common/safe_logger`, not KOReader's `logger`. It redacts cookies, tokens, note text and similar values before they reach KOReader's crash log.

**Version gate.** `common/github.lua` fetches `_meta.lua` from `Lyfts/ShelfSync` main and greys out the plugin when a mandatory update is required. It parses fields line by line and never `load()`s the fetched file. `shelfsync_version.lua` reads the local version from `_meta.lua`.

**Vendored code.** `shelfsync/vendor/` holds copies of KOReader modules (`url_content` from Wikipedia, plus list/cover menus). Change them only when you have to.

## Tests

Specs run the real plugin source against `spec/support/koreader_mocks.lua`, which puts fake KOReader modules into `package.loaded`. It includes a fake clock and a `UIManager` task queue with real scheduling order (time-sorted, ties in insertion order, `nextTick == scheduleIn(0)`), plus `NetworkMgr`, `DocSettings` and `LuaSettings`. Require the mocks first in each spec and call `mocks.reset()` in `before_each`. Timing bugs, such as Wi-Fi restore races between engines, are tested by driving the fake clock.

## Changelog and releases

- Add every user-facing change to `CHANGELOG.md` under `## Unreleased`, prefixed `(feat)` or `(fix)`, with features before fixes. Entries are written for users, in plain sentences, and name the affected provider or say "(all providers)".
- Releases normally come from the manual `Releases` workflow (`.github/workflows/release.yml`). `tools/prepare_release.py <version>` moves Unreleased into `## <version>` and bumps `_meta.lua`. The workflow then commits `Release <version>`, tags the bare version (e.g. `1.8.6`, no `v`), and attaches `shelfsync.koplugin.zip` and `shelfsync-fetch-cookies.zip`. The plugin zip must contain a top-level `shelfsync.koplugin/` folder and leaves out `spec/`, `tools/`, dotfiles, README, CHANGELOG and LICENSE.
- Work directly on `main`: commit and push there, no feature branches.
- This checkout is a fork (`dliedke/ShelfSync`) of `Lyfts/ShelfSync`. The fork has no release-app secrets, so the workflow can't run here. Fork releases are made by hand to match it: commit, tag, push, build the zips with the same excludes, then `gh release create` on the fork.
