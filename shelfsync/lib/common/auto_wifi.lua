---@diagnostic disable: redundant-parameter
local SETTING = require("shelfsync/lib/common/constants/settings")

local Device = require("device")
local _ = require("gettext")
local logger = require("shelfsync/lib/common/safe_logger")

local ConfirmBox = require("ui/widget/confirmbox")
local NetworkMgr = require("ui/network/manager")
local StatusMessage = require("shelfsync/lib/common/ui/status_message")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")

local AutoWifi = {}
AutoWifi.__index = AutoWifi

function AutoWifi:new(o)
  return setmetatable(o, self)
end

-- NetworkMgr is shared by all providers, so the restore and the period during
-- which the plugin owns Wi-Fi must also be shared. Keep a lease for each
-- operation until its callback has actually returned. In particular, Trapper
-- callbacks can yield while an HTTP subprocess is still running.
local active_wifi_session = nil
local CONNECTIVITY_TIMEOUT = 46 -- KOReader gives up after roughly 45 seconds.
local ONLINE_CHECK_INTERVAL = 1
-- How long to wait for a connection KOReader still says is being made.
local PENDING_CONNECTION_TIMEOUT = 180

local function cancelConnectTimeout(session)
  if session.connect_timeout then
    UIManager:unschedule(session.connect_timeout)
    session.connect_timeout = nil
  end
end

local function cancelOnlineCheck(session)
  if session.online_check then
    UIManager:unschedule(session.online_check)
    session.online_check = nil
  end
end

local function finishSessionIfIdle(session)
  if active_wifi_session ~= session
      or session.pending
      or session.dispatching
      or session.active_operations > 0
      or session.closing then
    return
  end

  session.closing = true
  if session.keep_on then
    -- The user asked for something while Wi-Fi was on (see whenConnected), so
    -- it's left on, as if they'd turned it on themselves. Nothing waits in
    -- after_close: requests only queue there while the radio's shutting down.
    active_wifi_session = nil
    NetworkMgr.wifi_was_on = true
    G_reader_settings:saveSetting("wifi_was_on", true)
    logger.info(session.owner.label .. ": withWifi - done, leaving Wi-Fi on")
    return
  end
  -- Turned on for something the user asked for, so say it's going off too.
  if session.force then StatusMessage.turningWifiOff() end
  session.owner:wifiDisableSilent(function()
    if session.force then StatusMessage.wifiOff(session.keep_menu) end
    if active_wifi_session ~= session then return end
    active_wifi_session = nil

    -- A request that arrived while the radio was being shut down starts a
    -- fresh restore after the shutdown callback completes.
    local queued = session.after_close or {}
    for _, request in ipairs(queued) do
      request.owner:withWifi(request.callback, request.force_restore)
    end
  end)
end

local function invokeWithWifi(callback, wifi_enabled, session, wifi_error)
  if session then
    session.active_operations = session.active_operations + 1
  end

  local released = false
  local function release()
    if released then return end
    released = true
    if session then
      session.active_operations = session.active_operations - 1
      finishSessionIfIdle(session)
    end
  end

  local function runCallback()
    -- Trapper:wrap already catches and logs errors. The inner xpcall makes
    -- sure the Wi-Fi lease is released before that error is rethrown.
    local ok, err = xpcall(function()
      callback(wifi_enabled, wifi_error)
    end, debug.traceback)
    release()
    if not ok then error(err) end
  end

  if Trapper.isWrapped and Trapper:isWrapped() then
    runCallback()
  else
    Trapper:wrap(runCallback)
  end
end

local function dispatchQueued(session, wifi_enabled)
  local callbacks = session.callbacks
  session.callbacks = {}
  session.dispatching = true
  for _, request in ipairs(callbacks) do
    invokeWithWifi(request.callback, wifi_enabled, session)
  end
  session.dispatching = false
  finishSessionIfIdle(session)
end

local function failRestore(session, reason)
  if active_wifi_session ~= session or session.connected then return end
  cancelConnectTimeout(session)
  cancelOnlineCheck(session)
  session.pending = false
  session.closing = true
  local callbacks = session.callbacks
  session.callbacks = {}

  logger.warn(session.owner.label .. ": withWifi - connectivity restore failed: " .. tostring(reason)
    .. " associated=" .. tostring(session.associated))
  for _, request in ipairs(callbacks) do
    invokeWithWifi(request.callback, false, nil, reason)
  end

  -- A restore that never becomes usable should not leave the radio on. Keep
  -- this session active until shutdown finishes so new callers queue instead
  -- of mistaking the half-connected interface for a usable connection. That
  -- goes for keep_on too: there was no usable Wi-Fi to leave on, and with the
  -- radio still on, trying again wouldn't restore the connection.
  if session.force then StatusMessage.turningWifiOff() end
  session.owner:wifiDisableSilent(function()
    if session.force then StatusMessage.wifiOff() end
    if active_wifi_session ~= session then return end
    active_wifi_session = nil

    local queued = session.after_close or {}
    for _, request in ipairs(queued) do
      request.owner:withWifi(request.callback, request.force_restore)
    end
  end)
end

local function isOnline()
  -- isConnected() only establishes that the interface has an address. The
  -- on-demand restore can reach that point before DHCP/DNS is ready, so wait
  -- for KOReader's online check when it is available.
  if type(NetworkMgr.isOnline) == "function" then
    local ok, online = pcall(NetworkMgr.isOnline, NetworkMgr)
    return ok and online or false
  end
  return NetworkMgr:isConnected()
end

local function finishRestore(session)
  if active_wifi_session ~= session or session.connected or session.closing then return end
  cancelConnectTimeout(session)
  cancelOnlineCheck(session)
  session.pending = false
  session.connected = true

  -- Restore the original "was on" state to prevent Wi-Fi being restored
  -- automatically after suspend.
  NetworkMgr.wifi_was_on = session.original_on
  G_reader_settings:saveSetting("wifi_was_on", session.original_on)

  local msg = session.owner.label .. ": withWifi - online check finished, wifi_on=" .. tostring(NetworkMgr:isWifiOn())
    .. " queued_callbacks=" .. #session.callbacks
  if session.force then logger.info(msg) else session.owner.settings:debugLog(msg) end
  dispatchQueued(session, true)
end

local function checkOnline(session)
  if active_wifi_session ~= session or session.closing or session.connected then return end
  if isOnline() then
    finishRestore(session)
    return
  end

  session.online_check = function()
    session.online_check = nil
    checkOnline(session)
  end
  UIManager:scheduleIn(ONLINE_CHECK_INTERVAL, session.online_check)
end

-- Whether withWifi can turn Wi-Fi on by itself, and off again afterwards.
-- `force` is for something the user asked for (see whenConnected), which
-- does so even without "Enable wifi on demand".
function AutoWifi:canRestoreWifi(force)
  return (force or self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI))
    and not NetworkMgr.pending_connection
    and Device:hasWifiRestore()
    and G_reader_settings:nilOrFalse("airplanemode")
end

-- `force_restore`: see canRestoreWifi.
function AutoWifi:withWifi(callback, force_restore)
  -- Something the user asked for is always logged, to tell why it did nothing.
  local settings = self.settings
  local log = force_restore and function(msg) logger.info(msg) end
    or function(msg) settings:debugLog(msg) end
  local session = active_wifi_session
  if session then
    if session.closing then
      log(self.label .. ": withWifi - wifi shutdown in progress, queuing")
      session.after_close = session.after_close or {}
      table.insert(session.after_close, { owner = self, callback = callback, force_restore = force_restore })
    elseif session.connected then
      log(self.label .. ": withWifi - reusing active wifi session")
      invokeWithWifi(callback, true, session)
    else
      log(self.label .. ": withWifi - restore already in flight, queuing")
      table.insert(session.callbacks, { owner = self, callback = callback })
    end
    return
  end

  if NetworkMgr:isWifiOn() then
    log(self.label .. ": withWifi - wifi already on, calling back immediately")
    invokeWithWifi(callback, false, nil)
    return
  end

  if self:canRestoreWifi(force_restore) then

    log(self.label .. ": withWifi - wifi off, restoring automatically")
    session = {
      owner = self,
      callbacks = { { owner = self, callback = callback } },
      after_close = {},
      active_operations = 0,
      original_on = NetworkMgr.wifi_was_on,
      pending = true,
      connected = false,
      associated = false,
      dispatching = false,
      closing = false,
      force = force_restore == true,
    }
    active_wifi_session = session

    session.connect_timeout = function()
      failRestore(session, "timed out")
    end
    UIManager:scheduleIn(CONNECTIVITY_TIMEOUT, session.connect_timeout)

    NetworkMgr:restoreWifiAsync()
    NetworkMgr:scheduleConnectivityCheck(function()
      if active_wifi_session ~= session or session.associated or session.closing then return end
      session.associated = true
      log(self.label .. ": withWifi - interface connected, waiting for network readiness")
      checkOnline(session)
    end)
  else
    -- Auto-connect is unavailable or disabled: don't leave callers hanging,
    -- let them handle the "still not connected" case themselves (e.g. retry).
    log(self.label .. ": withWifi - wifi off, not auto-restoring - enable_wifi_setting="
      .. tostring(self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI))
      .. " force=" .. tostring(force_restore == true)
      .. " pending_connection=" .. tostring(NetworkMgr.pending_connection)
      .. " has_wifi_restore=" .. tostring(Device:hasWifiRestore())
      .. " not_airplane_mode=" .. tostring(G_reader_settings:nilOrFalse("airplanemode")))
    invokeWithWifi(callback, false, nil)
  end
end

-- Whether Wi-Fi is on because withWifi turned it on, until it's turned off
-- again, so NetworkConnected is from that rather than the user.
function AutoWifi:turnedWifiOn()
  return active_wifi_session ~= nil
end

-- What the user asked for is done, and its result shown. That goes by itself
-- now (see StatusMessage.done, also for `keep_menu`), unless Wi-Fi was turned
-- on for it: then turning it off again is still to be shown, and `keep_menu`
-- applies to that.
function AutoWifi:requestDone(keep_menu)
  if active_wifi_session and active_wifi_session.force then
    active_wifi_session.keep_menu = keep_menu
    return
  end
  StatusMessage.done(keep_menu)
end

function AutoWifi:wifiDisableSilent(callback)
  NetworkMgr:turnOffWifi(function()
    -- explicitly disable wifi was on
    NetworkMgr.wifi_was_on = false
    G_reader_settings:saveSetting("wifi_was_on", false)
    if callback then callback() end
  end)
end

function AutoWifi:wifiPrompt(callback)
  if NetworkMgr:isWifiOn() then
    if callback then
      callback(false)
    end

    return
  end

  if G_reader_settings:isTrue("airplanemode") then
    return
  end

  local network_callback = callback and function() callback(true) end or nil

  if self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI) then
    NetworkMgr:turnOnWifiAndWaitForConnection(network_callback)
  else
    NetworkMgr:promptWifiOn(network_callback)
  end
end

-- Turns Wi-Fi on once the user's agreed to it, then calls `callback` once:
-- when it's connected, or with an error if that fails. KOReader only calls
-- back when it connects, and not at all if it was already connecting.
local function connectOrFail(callback)
  local done = false
  local function finish(err)
    if done then return end
    done = true
    callback(err)
  end

  local waited = 0
  local function check()
    if done then return end
    waited = waited + ONLINE_CHECK_INTERVAL
    -- Set until KOReader connects or gives up, so a slow connection isn't
    -- taken for a failed one.
    local pending = NetworkMgr.pending_connection
    if not pending and NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then
      return finish(nil)
    elseif waited >= (pending and PENDING_CONNECTION_TIMEOUT or CONNECTIVITY_TIMEOUT) then
      return finish(_("Wi-Fi didn't connect"))
    end
    UIManager:scheduleIn(ONLINE_CHECK_INTERVAL, check)
  end

  if NetworkMgr:turnOnWifiAndWaitForConnection(function() finish(nil) end) == false then
    return finish(_("Wi-Fi didn't connect"))
  end
  if not done then UIManager:scheduleIn(ONLINE_CHECK_INTERVAL, check) end
end

-- For something the user asked for from a menu (e.g. setting a book's
-- status), where failing because Wi-Fi happens to be off would be
-- confusing. Calls `callback(wifi_error)` once the request can be attempted:
-- straight away when Wi-Fi is on, or when the device lets withWifi(cb, true)
-- turn it on, wait for the connection, and turn it off again when done;
-- otherwise after asking to turn Wi-Fi on and waiting for the connection.
-- `wifi_error` is set if the user declines, it doesn't connect, or airplane
-- mode is on, so the caller can report that instead of trying.
function AutoWifi:whenConnected(callback)
  local wifi_on = NetworkMgr:isWifiOn()
  local can_restore = not wifi_on and self:canRestoreWifi(true)
  logger.info(self.label .. ": whenConnected - wifi_on=" .. tostring(wifi_on)
    .. " can_restore=" .. tostring(can_restore)
    .. " has_wifi_restore=" .. tostring(Device:hasWifiRestore())
    .. " pending_connection=" .. tostring(NetworkMgr.pending_connection))
  if wifi_on or can_restore then
    -- Wi-Fi that's on because withWifi turned it on in the background, e.g.
    -- for "Enable wifi on demand", looks no different from Wi-Fi the user
    -- turned on, so don't turn it off afterwards. Unless it's on for an earlier
    -- request of theirs, which turned it on and so turns it off again.
    local session = active_wifi_session
    if wifi_on and session and not session.force and not session.closing then
      logger.info(self.label .. ": whenConnected - Wi-Fi on for a background update, leaving it on afterwards")
      session.keep_on = true
    end
    if can_restore then
      -- Restoring takes a while (about 10 seconds on a Kindle), so say
      -- something's happening rather than leave the tap looking ignored.
      logger.info(self.label .. ": turning Wi-Fi on for a requested update")
      StatusMessage.step(self.label, _("Turning on Wi-Fi…"))
    end
    callback(nil)
    return
  end

  if G_reader_settings:isTrue("airplanemode") then
    callback(_("Airplane mode is on"))
    return
  end

  logger.info(self.label .. ": whenConnected - asking to turn Wi-Fi on")
  UIManager:show(ConfirmBox:new {
    text = _("Wi-Fi is off. Turn it on to update ") .. self.label .. "?",
    ok_text = _("Turn on"),
    ok_callback = function() connectOrFail(callback) end,
    cancel_callback = function()
      callback(_("Wi-Fi is off"))
    end,
  })
end

function AutoWifi:wifiDisablePrompt()
  if self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI) and Device:hasWifiRestore() then
    self:wifiDisableSilent()
  else
    NetworkMgr:toggleWifiOff()
  end
end

return AutoWifi
