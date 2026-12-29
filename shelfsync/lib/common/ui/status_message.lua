-- The steps of a status change the user asked for from a menu (turning Wi-Fi
-- on, updating, the result, turning Wi-Fi off), shown one at a time in the
-- same place. Each stays up until the next replaces it, and the last until
-- it's tapped, so the user isn't left wondering whether anything happened.
-- Except the last one when all went well: there's nothing left to wait for,
-- so that goes by itself, and the menu with it (see done and wifiOff).
-- Shared by all providers, as there's only one screen to show them on.
local _ = require("gettext")

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")

local StatusMessage = {}

-- In seconds. The result's been up for a while once Wi-Fi's off.
local RESULT_TIMEOUT = 3
local WIFI_OFF_TIMEOUT = 2

local shown = nil
-- Whether the reader menu's closed with the message that's shown.
local closes_menu = false
-- The last result, kept above the Wi-Fi steps that follow it.
local result_text, result_icon = nil, nil
-- Whether a step's been shown that has no result yet.
local awaiting_result = false

-- KOReader's reader menu, still open under the message, so the user's back
-- in the book. Does nothing if it isn't open.
local function closeReaderMenu()
  UIManager:broadcastEvent(Event:new("CloseReaderMenu"))
end

local function show(text, icon)
  closes_menu = false
  if shown then
    -- Cleared first, as closing it calls its dismiss_callback.
    local previous = shown
    shown = nil
    UIManager:close(previous)
  end
  local widget
  widget = InfoMessage:new {
    text = text,
    icon = icon,
    -- Tapped or closed by closeSoon, rather than replaced.
    dismiss_callback = function()
      if shown ~= widget then return end
      shown = nil
      if closes_menu then closeReaderMenu() end
    end,
  }
  shown = widget
  UIManager:show(widget)
end

-- Closes the message that's shown after `seconds`, or as soon as it's
-- tapped, and the reader menu with it unless `keep_menu` is set. Something
-- that failed, or never got a result, is left up until it's tapped, with the
-- menu still open to try again from.
local function closeSoon(seconds, keep_menu)
  if not shown or not result_text or result_icon or awaiting_result then return end
  local widget = shown
  closes_menu = not keep_menu
  UIManager:scheduleIn(seconds, function()
    if shown == widget then UIManager:close(widget) end
  end)
end

local function prefixed(label, text)
  return label and (label .. ": " .. text) or text
end

-- A step on the way, e.g. "Updating status…".
function StatusMessage.step(label, text)
  result_text, result_icon = nil, nil
  awaiting_result = true
  show(prefixed(label, text))
end

-- How it went. `failed` shows it as a warning.
function StatusMessage.result(label, text, failed)
  result_text = prefixed(label, text)
  result_icon = failed and "notice-warning" or nil
  awaiting_result = false
  show(result_text, result_icon)
end

-- A step that follows the result (e.g. sending the reading position once a
-- book's marked Currently Reading), shown under it.
function StatusMessage.stepAfter(label, text)
  awaiting_result = true
  show(result_text and (result_text .. "\n\n" .. text) or prefixed(label, text), result_icon)
end

-- Its result, kept under the first one, and above the Wi-Fi steps after it.
function StatusMessage.resultAfter(label, text, failed)
  result_text = result_text and (result_text .. "\n\n" .. text) or prefixed(label, text)
  if failed then result_icon = "notice-warning" end
  awaiting_result = false
  show(result_text, result_icon)
end

-- Nothing follows the result that's shown. See closeSoon for `keep_menu`.
function StatusMessage.done(keep_menu)
  closeSoon(RESULT_TIMEOUT, keep_menu)
end

-- Wi-Fi being turned off again afterwards, under the result.
local function wifi(text)
  show(result_text and (result_text .. "\n\n" .. text) or text, result_icon)
end

function StatusMessage.turningWifiOff()
  wifi(_("Turning off Wi-Fi…"))
end

-- The last step, when Wi-Fi was turned on for this. See closeSoon for
-- `keep_menu`.
function StatusMessage.wifiOff(keep_menu)
  wifi(_("Wi-Fi turned off."))
  closeSoon(WIFI_OFF_TIMEOUT, keep_menu)
end

return StatusMessage
