-- Kobo must finish network work before its power handler turns Wi-Fi off.
-- Keep this wrapper installed once: reader and file-manager plugin instances
-- can coexist, and the active reader changes as books are opened and closed.
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("shelfsync/lib/common/safe_logger")

local KoboSleepSync = {}
local apps = setmetatable({}, { __mode = "k" })
local installed = false
local pending
local TIMEOUT = 30

function KoboSleepSync.register(app)
  if not (Device.isKobo and Device:isKobo()) then return end
  apps[app] = true
  if installed then return end
  installed = true

  local original = Device.onPowerEvent
  Device.onPowerEvent = function(device, event, ...)
    if pending then
      -- A second press or opening the cover cancels the delayed sleep. The
      -- device is still awake, so do not feed a second Power event to KOReader.
      if event == "Power" or event == "Resume" then
        local waiting = pending
        pending = nil
        UIManager:unschedule(waiting.timeout)
        for _, engine in ipairs(waiting.engines) do engine:cancelPendingUpdates() end
        if event == "Resume" then return original(device, event, ...) end
      elseif event ~= "Suspend" then
        return original(device, event, ...)
      end
      return
    end

    if device.screen_saver_mode or (event ~= "Power" and event ~= "Suspend") then
      return original(device, event, ...)
    end

    local reader = require("apps/reader/readerui").instance
    local app
    for candidate in pairs(apps) do
      if candidate.ui == reader and reader.document then app = candidate; break end
    end
    if not app then return original(device, event, ...) end

    local engines = {}
    for _, engine in pairs(app.engines) do
      if engine.settings:syncOnSessionEnd() and engine:isActive() then
        engines[#engines + 1] = engine
      end
    end
    if #engines == 0 then return original(device, event, ...) end

    local args = { n = select("#", ...), ... }
    local waiting = { engines = engines, remaining = #engines }
    pending = waiting
    logger.info("ShelfSync: waiting for session-end sync before Kobo sleep")
    local function finish()
      if pending ~= waiting then return end
      pending = nil
      UIManager:unschedule(waiting.timeout)
      logger.info("ShelfSync: continuing Kobo sleep")
      -- The actual Suspend event is broadcast by the original power handler.
      -- Its engines should cancel outstanding work without sending twice.
      app._sleep_progress_attempted = true
      local ok, err = pcall(original, device, event, table.unpack(args, 1, args.n))
      app._sleep_progress_attempted = nil
      if not ok then error(err) end
    end
    waiting.timeout = function()
      logger.warn("ShelfSync: pre-sleep sync timed out; continuing to sleep")
      finish()
    end
    UIManager:scheduleIn(TIMEOUT, waiting.timeout)
    local function done()
      if pending ~= waiting then return end
      waiting.remaining = waiting.remaining - 1
      if waiting.remaining == 0 then UIManager:nextTick(finish) end
    end
    for _, engine in ipairs(engines) do
      local completed = false
      local function engineDone()
        if completed then return end
        completed = true
        done()
      end
      local ok, err = pcall(engine._recordSessionEndProgress, engine, engineDone)
      if not ok then
        logger.warn("ShelfSync: pre-sleep sync failed: " .. tostring(err))
        engineDone()
      end
    end
  end
end

return KoboSleepSync
