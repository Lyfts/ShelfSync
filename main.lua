local _ = require("gettext")
local DataStorage = require("datastorage")

-- Migration: merge the legacy storygraph_config.lua / hardcover_config.lua
-- files into a single shelfsync_config.lua. Very old installs (pre-Hardcover
-- support) stored StoryGraph's session cookie in hardcover_config.lua under
-- the same field names storygraph_config.lua uses now, so that file's
-- content is treated as StoryGraph's rather than Hardcover's in that case.
local plugin_dir = DataStorage:getDataDir() .. "/plugins/shelfsync.koplugin"
local new_config = plugin_dir .. "/shelfsync_config.lua"

local function loadLegacyConfig(path)
    local f = io.open(path, "r")
    if not f then return nil end
    f:close()
    local ok, result = pcall(dofile, path)
    if ok and type(result) == "table" then return result end
    return nil
end

if not io.open(new_config, "r") then
    local storygraph_path = plugin_dir .. "/storygraph_config.lua"
    local hardcover_path = plugin_dir .. "/hardcover_config.lua"

    local storygraph_legacy = loadLegacyConfig(storygraph_path)
    local hardcover_legacy = loadLegacyConfig(hardcover_path)

    if not storygraph_legacy and hardcover_legacy and hardcover_legacy.session_cookie ~= nil then
        storygraph_legacy, hardcover_legacy = hardcover_legacy, nil
    end

    if storygraph_legacy or hardcover_legacy then
        local f_out = io.open(new_config, "w")
        if f_out then
            f_out:write("return {\n")
            f_out:write(("  storygraph = {\n    session_cookie = %q,\n    remember_user_token = %q,\n  },\n"):format(
                (storygraph_legacy and storygraph_legacy.session_cookie) or '',
                (storygraph_legacy and storygraph_legacy.remember_user_token) or ''
            ))
            f_out:write(("  hardcover = {\n    token = %q,\n  },\n"):format(
                (hardcover_legacy and hardcover_legacy.token) or ''
            ))
            f_out:write("}\n")
            f_out:close()

            os.remove(storygraph_path)
            os.remove(hardcover_path)
        end
    end
end

local Dispatcher = require("dispatcher")
local math = require("math")

local UIManager = require("ui/uimanager")

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")

local WidgetContainer = require("ui/widget/container/widgetcontainer")

local AutoWifi = require("shelfsync/lib/common/auto_wifi")
local Cache = require("shelfsync/lib/common/cache")
local PageMapper = require("shelfsync/lib/common/page_mapper")
local SyncEngine = require("shelfsync/lib/common/sync_engine")
local KoboSleepSync = require("shelfsync/lib/common/kobo_sleep_sync")
local StatusMessage = require("shelfsync/lib/common/ui/status_message")
local User = require("shelfsync/lib/common/user")

local DialogManager = require("shelfsync/lib/common/ui/dialog_manager")
local Dashboard = require("shelfsync/lib/common/ui/dashboard")
local ManualLinkDialog = require("shelfsync/lib/common/manual_link_dialog")
local CommonMenu = require("shelfsync/lib/common/menu")
local ReviewMenu = require("shelfsync/lib/common/review_menu")

local SETTING = require("shelfsync/lib/common/constants/settings")
local PROVIDERS = require("shelfsync/lib/common/constants/providers")
local STATUS_CONSTANTS = require("shelfsync/lib/common/constants/status")

local COMMON_STATUS_IDS = {
  [STATUS_CONSTANTS.STATUS.TO_READ] = true,
  [STATUS_CONSTANTS.STATUS.READING] = true,
  [STATUS_CONSTANTS.STATUS.FINISHED] = true,
  [STATUS_CONSTANTS.STATUS.PAUSED] = true,
  [STATUS_CONSTANTS.STATUS.DNF] = true,
}

local MANDATORY_UPDATE_MESSAGE = _("A mandatory update is required due to StoryGraph/Goodreads API changes. Please update the plugin to continue.")

-- Per-provider dispatcher actions. Each becomes a KOReader dispatcher action
-- named "<key>_<snake>" broadcasting event "<Prefix><suffix>", which in turn
-- is wired below to `self.engines[key]:on<suffix>(...)`.
local ACTIONS = {
  { suffix = "Link", snake = "link", title = "Link book" },
  { suffix = "Track", snake = "track", title = "Track progress" },
  { suffix = "StopTrack", snake = "stop_track", title = "Stop tracking progress" },
  { suffix = "UpdateProgress", snake = "update_progress", title = "Update progress" },
}

-- Broadcast-only events (not exposed as dispatcher actions) that also get a
-- delegating `on<Prefix><suffix>` handler routed to the matching engine.
local BROADCAST_HANDLERS = { "Note", "PullPosition" }

local ShelfSyncApp = WidgetContainer:extend {
  name = "shelfsync",
  is_doc_only = false,
  state = nil,
  engines = nil,
  width = nil,
  enabled = true
}

function ShelfSyncApp:onDispatcherRegisterActions()
  Dispatcher:registerAction("shelfsync_open_dashboard", {
    category = "none",
    event = "ShelfSyncOpenDashboard",
    title = _("ShelfSync: Open dashboard"),
    general = true,
  })

  Dispatcher:registerAction("shelfsync_update_all_progress", {
    category = "none",
    event = "ShelfSyncUpdateAllProgress",
    title = _("ShelfSync: Update progress for all linked books"),
    general = true,
  })

  for _prov_idx, provider in ipairs(PROVIDERS) do
    for _action_idx, action in ipairs(ACTIONS) do
      -- Nothing to send for a provider without reading progress (LibraryThing).
      if action.suffix ~= "UpdateProgress" or provider.provider_class.tracks_progress ~= false then
        Dispatcher:registerAction(provider.key .. "_" .. action.snake, {
          category = "none",
          event = provider.prefix .. action.suffix,
          title = _(provider.label .. ": " .. action.title),
          general = true,
        })
      end
    end
  end
end

-- Delegate every dispatcher action and broadcast-only event to the matching
-- engine, e.g. ShelfSyncApp:onStoryGraphLink() -> self.engines.storygraph:onLink(),
-- ShelfSyncApp:onHardcoverNote(params) -> self.engines.hardcover:onNote(params).
for _, provider in ipairs(PROVIDERS) do
  local suffixes = {}
  for _, action in ipairs(ACTIONS) do
    table.insert(suffixes, action.suffix)
  end
  for _, suffix in ipairs(BROADCAST_HANDLERS) do
    table.insert(suffixes, suffix)
  end

  for _, suffix in ipairs(suffixes) do
    ShelfSyncApp["on" .. provider.prefix .. suffix] = function(self, ...)
      local engine = self.engines[provider.key]
      return engine["on" .. suffix](engine, ...)
    end
  end
end

-- Builds the full per-provider object graph (settings/user/cache/page_mapper/
-- wifi/dialog_manager/provider/menu) and wraps it in a SyncEngine. `settings`
-- and `plugin_settings` are constructed by the caller so the StoryGraph and
-- Hardcover engines can be pointed at the same plugin-wide settings instance
-- (see ShelfSyncApp:init).
function ShelfSyncApp:_buildEngine(provider, settings, plugin_settings)
  local state = {
    page = nil,
    pos = nil,
    search_results = {},
    book_status = {},
  }

  local user = User:new { api = provider.api, settings = settings }
  local wifi = AutoWifi:new { settings = settings, label = provider.label }
  local cache = Cache:new { api = provider.api, user = user, settings = settings, state = state, ui = self.ui, wifi = wifi }
  local page_mapper = PageMapper:new { state = state, ui = self.ui }
  local dialog_manager = DialogManager:new {
    api = provider.api,
    user = user,
    label = provider.label,
    page_mapper = page_mapper,
    settings = settings,
    state = state,
    ui = self.ui,
    wifi = wifi,
  }
  local provider_instance = provider.provider_class:new {
    label = provider.label,
    api = provider.api,
    user = user,
    cache = cache,
    dialog_manager = dialog_manager,
    page_mapper = page_mapper,
    settings = settings,
    state = state,
    ui = self.ui,
    wifi = wifi,
  }
  cache.provider = provider_instance

  local engine = SyncEngine:new {
    label = provider.label,
    constants = provider.constants,
    highlight_menu_name = provider.highlight_menu_name,
    auth_setting_key = provider.auth_setting_key,
    auth_setting_keys = provider.auth_setting_keys,
    api = provider.api,
    user = user,
    cache = cache,
    page_mapper = page_mapper,
    wifi = wifi,
    dialog_manager = dialog_manager,
    provider = provider_instance,
    settings = settings,
    plugin_settings = plugin_settings,
    ui = self.ui,
    view = self.view,
    state = state,
  }

  cache.on_reading = function(filename, report) return engine:sendProgressNow(filename, report) end

  settings:subscribe(function(field, change, original_value)
    engine:onSettingsChanged(field, change, original_value)
  end)

  -- Settings shared across providers (see base_settings.lua's SHARED_KEYS)
  -- are notified on `plugin_settings`, not on this engine's own `settings`
  -- instance, so subscribe to that too when they're not already the same
  -- object (true for the StoryGraph engine, whose settings IS plugin_settings).
  if settings ~= plugin_settings then
    plugin_settings:subscribe(function(field, change, original_value)
      engine:onSettingsChanged(field, change, original_value)
    end)
  end

  provider.api.settings = settings
  provider.api.on_error = function(err)
    if not err or not engine.enabled then
      return
    end

    if err == "Unauthorized" or (err.message and string.find(err.message, "login")) then
      engine:disable()
      UIManager:show(InfoMessage:new {
        text = provider.auth_help_text,
        icon = "notice-warning",
      })
    end
  end

  engine:initializePageUpdate()

  return engine
end

function ShelfSyncApp:init()
  self.state = { review_prompted = {} }
  self.engines = {}

  -- StoryGraph's settings double as the plugin-wide settings: version-check
  -- bookkeeping and the "ignore mandatory update" override apply to the
  -- whole plugin (both providers), not one provider at a time, so they only
  -- live in one place rather than being duplicated per engine.
  local storygraph_provider = PROVIDERS[1]
  local plugin_settings = storygraph_provider.settings_class:new(
    ("%s/%s"):format(DataStorage:getSettingsDir(), storygraph_provider.settings_filename),
    self.ui
  )
  self.storygraph_settings = plugin_settings

  for _, provider in ipairs(PROVIDERS) do
    local settings = (provider == storygraph_provider) and plugin_settings
      or provider.settings_class:new(
        ("%s/%s"):format(DataStorage:getSettingsDir(), provider.settings_filename),
        self.ui,
        plugin_settings
      )
    self.engines[provider.key] = self:_buildEngine(provider, settings, plugin_settings)
  end

  local hardcover = self.engines.hardcover
  hardcover.api:checkOAuthScopeRevision()
  if hardcover.settings:hasPendingOAuthScopeNotice() then
    UIManager:nextTick(function()
      if not hardcover.settings:hasPendingOAuthScopeNotice() then return end
      UIManager:show(InfoMessage:new {
        text = _([[Hardcover OAuth permissions changed. You have been signed out of OAuth; sign in again from ShelfSync > Connections > Accounts and sign in > Hardcover to authorize the current permissions. Your API token fallback is unchanged.]]),
        icon = "notice-warning",
      })
      hardcover.settings:clearPendingOAuthScopeNotice()
    end)
  end

  self.common_menu = CommonMenu:new { settings = plugin_settings, app = self }
  self.review_menu = ReviewMenu:new { settings = plugin_settings, app = self }
  self.manual_link_dialog = ManualLinkDialog:new {
    ui = self.ui, engines = self.engines, providers = PROVIDERS,
  }
  for _, provider in ipairs(PROVIDERS) do
    self.engines[provider.key].manual_link_dialog = self.manual_link_dialog
    self.engines[provider.key].provider_key = provider.key
  end
  self.dashboard = Dashboard:new { app = self }

  self:onDispatcherRegisterActions()
  self.ui.menu:registerToMainMenu(self)
  KoboSleepSync.register(self)
end

function ShelfSyncApp:startReadCache()
  for _, engine in pairs(self.engines) do
    engine:startReadCache()
  end
end

function ShelfSyncApp:cancelPendingUpdates()
  for _, engine in pairs(self.engines) do
    engine:cancelPendingUpdates()
  end
end

function ShelfSyncApp:initiateVersionCheck()
  if self.state.version_checked then return end

  local last_check = self.storygraph_settings:readSetting(SETTING.LAST_VERSION_CHECK) or 0
  local interval = self.storygraph_settings:readSetting(SETTING.VERSION_CHECK_INTERVAL) or 1
  local now = os.time()

  -- Always check on first startup of the session, otherwise respect interval
  if not self.state.session_checked or (now - last_check >= (interval * 24 * 3600)) then
    self.state.session_checked = true
    self:checkForUpdates()
  else
    -- Schedule it for when it's next due
    local next_check_in = math.max(1, (interval * 24 * 3600) - (now - last_check))
    UIManager:scheduleIn(next_check_in, self.checkForUpdates, self)
  end
end

function ShelfSyncApp:checkForUpdates()
  -- If we're already out of date and NOT ignoring, no need to keep checking
  if not self.enabled and not self.storygraph_settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) then
    return
  end

  self.engines.storygraph.wifi:withWifi(function(_wifi_enabled, wifi_error)
    if wifi_error then
      self.storygraph_settings:debugWarn("Update check skipped: network unavailable: " .. tostring(wifi_error))
      return
    end

    local Github = require("shelfsync/lib/common/github")
    local info = Github:fetchVersionInfo()
    if not info then return end

    self.state.version_checked = true
    self.storygraph_settings:updateSetting(SETTING.LAST_VERSION_CHECK, os.time())

    -- Check for mandatory update
    local plugin_path = self.path or (DataStorage:getPluginDir() .. "/shelfsync.koplugin")
    local Meta = dofile(plugin_path .. "/_meta.lua")

    if info.api_version and Meta.api_version < info.api_version then
      -- Always mark as disabled internally if version is outdated
      self.enabled = false
      for _, engine in pairs(self.engines) do
        engine:disable()
      end

      if self.storygraph_settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) then
        UIManager:show(Notification:new {
          text = _("StoryGraph: Mandatory update available (Ignored)"),
          timeout = 5
        })
      else
        self:cancelPendingUpdates()

        if self.storygraph_settings:readSetting(SETTING.SHOW_VERSION_DIALOG) ~= false then
          UIManager:show(Notification:new {
            text = MANDATORY_UPDATE_MESSAGE,
            timeout = 10
          })
        end
        return
      end
    else
      -- Up to date, schedule the next check
      local interval = self.storygraph_settings:readSetting(SETTING.VERSION_CHECK_INTERVAL) or 1
      UIManager:scheduleIn(interval * 24 * 3600, self.checkForUpdates, self)
    end
  end)
end

function ShelfSyncApp:onReaderReady()
  for _, engine in pairs(self.engines) do
    engine:onReaderReady()
  end
  UIManager:scheduleIn(1, self.initiateVersionCheck, self)
end

function ShelfSyncApp:onPosUpdate(pos, page)
  for _, engine in pairs(self.engines) do
    engine:onPosUpdate(pos, page)
  end
end

function ShelfSyncApp:onPageUpdate(page)
  for _, engine in pairs(self.engines) do
    engine:onPageUpdate(page)
  end
end

function ShelfSyncApp:onUpdatePos()
  for _, engine in pairs(self.engines) do
    engine:onUpdatePos()
  end
end

function ShelfSyncApp:onShelfSyncUpdateAllProgress(done_callback)
  if not self.ui.document then
    UIManager:show(InfoMessage:new {
      text = _("Unable to update reading progress: No book active"),
      icon = "notice-warning",
    })
    return true
  end

  local linked_engines = {}
  local has_linked_provider = false
  for _, provider in ipairs(PROVIDERS) do
    local engine = self.engines[provider.key]
    if engine.settings:bookLinked() then
      has_linked_provider = true
      -- LibraryThing keeps no reading progress, so it has none to update.
      if engine:isActive() and engine.provider.tracks_progress ~= false then
        table.insert(linked_engines, engine)
      end
    end
  end

  if #linked_engines == 0 then
    -- A book can remain linked to providers the user has disabled. In that
    -- case the gesture should quietly do nothing instead of claiming that
    -- the book has no links or surfacing per-provider failures.
    if has_linked_provider then
      return true
    end

    UIManager:show(InfoMessage:new {
      text = _("Unable to update reading progress: Book has not been linked to any provider"),
      icon = "notice-warning",
    })
    return true
  end

  local updated, failed = {}, {}
  local syncing_providers = {}
  for _, engine in ipairs(linked_engines) do
    table.insert(syncing_providers, engine.label)
  end

  UIManager:show(InfoMessage:new {
    text = _("Trying to sync progress to " .. table.concat(syncing_providers, ", ") .. "..."),
    timeout = 3,
  })

  local function showSummary()
    local messages = {}
    if #updated > 0 then
      table.insert(messages, _("Progress updated on " .. table.concat(updated, ", ")))
    end

    if #failed > 0 then
      local failed_providers = {}
      for _, failure in ipairs(failed) do
        table.insert(failed_providers, failure.reason
          and (failure.provider .. ": " .. failure.reason)
          or failure.provider)
      end
      table.insert(messages, _("Unable to update reading progress on " .. table.concat(failed_providers, "; ")))
    end

    if #messages == 0 then
      return
    end

    UIManager:show(InfoMessage:new {
      text = table.concat(messages, "\n"),
      icon = #failed > 0 and "notice-warning" or nil,
      timeout = #failed == 0 and 3 or nil,
    })
  end

  local function updateNext(index)
    local engine = linked_engines[index]
    if engine then
      engine:onUpdateProgress(function(result, reason)
        if result then
          table.insert(updated, engine.label)
        elseif engine:isActive() then
          table.insert(failed, {
            provider = engine.label,
            reason = reason and tostring(reason),
          })
        end
        updateNext(index + 1)
      end, true, true)
    else
      if type(done_callback) == "function" then done_callback() end
      showSummary()
    end
  end
  updateNext(1)

  return true
end

function ShelfSyncApp:onShelfSyncSetCommonStatus(status_id, done_callback, selected)
  if not COMMON_STATUS_IDS[status_id] then
    return true
  end
  if not self.ui.document then
    UIManager:show(InfoMessage:new { text = _("No book is open.") })
    return true
  end

  local filename = self.ui.document.file

  local linked, active, unsupported, book_ids = false, {}, {}, {}
  for _, provider in ipairs(PROVIDERS) do
    local engine = self.engines[provider.key]
    if (not selected or selected[provider.key]) and engine.settings:bookLinked() then
      linked = true
      local supported = (status_id ~= STATUS_CONSTANTS.STATUS.PAUSED and status_id ~= STATUS_CONSTANTS.STATUS.DNF)
        or (provider.key ~= "librarything" and (status_id ~= STATUS_CONSTANTS.STATUS.PAUSED or provider.key ~= "fable"))
      if engine:isActive() and supported then
        table.insert(active, engine)
        book_ids[engine] = engine.settings:readBookSetting(filename, "book_id")
      elseif engine:isActive() and not supported then
        table.insert(unsupported, engine.label)
      end
    end
  end

  if #active == 0 then
    UIManager:show(InfoMessage:new {
      text = #unsupported > 0
        and (_("This status is not supported on ") .. table.concat(unsupported, ", ") .. ".")
        or linked
        and _("No linked service is ready. Check provider enablement and sign-in.")
        or _("Select an active linked service first."),
      icon = "notice-warning",
    })
    return true
  end

  local labels = {}
  for _, engine in ipairs(active) do
    table.insert(labels, engine.label)
  end

  local function updateAll()
    local updated, failed = {}, {}
    local function updateNext(index)
      local engine = active[index]
      if not engine then
        local messages = {}
        if #updated > 0 then
          table.insert(messages, _("Status updated to ") .. _(STATUS_CONSTANTS.STATUS_NAME[status_id])
            .. _(" on ") .. table.concat(updated, ", ") .. ".")
        end
        if #failed > 0 then
          table.insert(messages, _("Status could not be updated on ") .. table.concat(failed, ", ") .. ".")
        end
        if #unsupported > 0 then
          table.insert(messages, _("Status is not supported on ") .. table.concat(unsupported, ", ") .. ".")
        end
        if done_callback then
          done_callback()
        end
        UIManager:show(InfoMessage:new {
          text = table.concat(messages, "\n"),
          icon = #failed > 0 and "notice-warning" or nil,
          timeout = #failed == 0 and 3 or nil,
        })
        return
      end

      if tostring(engine.settings:readBookSetting(filename, "book_id")) ~= tostring(book_ids[engine]) then
        table.insert(failed, engine.label)
        return updateNext(index + 1)
      end
      engine.cache:queueBookStatus(filename, status_id, function(saved, reason)
        StatusMessage.result(engine.label, saved and _("Status updated.") or (_("Status could not be updated")
          .. (reason and (" (" .. tostring(reason) .. ")") or "")), not saved)
        table.insert(saved and updated or failed, engine.label .. (not saved and reason and (" (" .. tostring(reason) .. ")") or ""))
        UIManager:nextTick(function() updateNext(index + 1) end)
      end, true)
    end
    updateNext(1)
  end

  self.engines.storygraph.dialog_manager:maybeConfirm({
    text = _("Set status to ") .. _(STATUS_CONSTANTS.STATUS_NAME[status_id])
      .. _(" on ") .. table.concat(labels, ", ") .. "?"
      .. (#unsupported > 0 and ("\n" .. _("Not supported on ") .. table.concat(unsupported, ", ") .. ".") or ""),
    ok_text = _("Set status"),
    ok_callback = updateAll,
  })
  return true
end

function ShelfSyncApp:onShelfSyncOpenDashboard()
  self.dashboard:show()
  return true
end

-- ReaderUI sends "CloseDocument" while the document is still open.
function ShelfSyncApp:onCloseDocument()
  for _, engine in pairs(self.engines) do
    engine:onDocumentClose()
  end
end

function ShelfSyncApp:onSuspend()
  for _, engine in pairs(self.engines) do
    engine:onSuspend(self._sleep_progress_attempted)
  end
end

function ShelfSyncApp:onResume()
  for _, engine in pairs(self.engines) do
    engine:onResume()
  end
end

function ShelfSyncApp:onNetworkDisconnecting()
  for _, engine in pairs(self.engines) do
    engine:onNetworkDisconnecting()
  end
end

function ShelfSyncApp:onNetworkConnected()
  for _, engine in pairs(self.engines) do
    engine:onNetworkConnected()
  end
end

function ShelfSyncApp:onEndOfBook()
  for _, engine in pairs(self.engines) do
    engine:onEndOfBook()
  end
end

function ShelfSyncApp:onDocSettingsItemsChanged(file, doc_settings)
  for _, engine in pairs(self.engines) do
    engine:onDocSettingsItemsChanged(file, doc_settings)
  end
end

-- Fired by BaseProvider:notifyBookFinished, broadcast independently by
-- whichever provider engine(s) transition a book to Finished (see
-- base_provider.lua). Guarded per-filename since up to 4 engines could each
-- reach Finished for the same book and would otherwise each trigger their
-- own popup.
function ShelfSyncApp:onShelfSyncBookFinished(filename)
  -- The Review menu is for the open book; a queued "finished" can be sent
  -- for another one (or from the file browser).
  if self.state.review_prompted[filename] or not (self.ui.document and self.ui.document.file == filename) then
    return
  end
  self.state.review_prompted[filename] = true

  if #self.review_menu:_eligibleEngines() == 0 then
    return
  end

  UIManager:show(ConfirmBox:new {
    text = _("You finished this book! Would you like to submit a review?"),
    ok_text = _("Review"),
    ok_callback = function()
      self.review_menu:show()
    end,
  })
end

function ShelfSyncApp:addToMainMenu(menu_items)
  -- A new ID bypasses saved KOReader orders that placed ShelfSync under More tools.
  menu_items.shelfsync_dashboard = {
    text = _("ShelfSync"),
    sorting_hint = "tools",
    callback = function()
      self.dashboard:show()
    end,
  }
end

return ShelfSyncApp
