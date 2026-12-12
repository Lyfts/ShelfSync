-- The steps of a status change the user asked for from a menu (turning Wi-Fi
-- on, updating, the result, turning Wi-Fi off), shown one at a time in the
-- same place. Each stays up until the next replaces it, and the last until
-- it's tapped, so the user isn't left wondering whether anything happened.
-- Shared by all providers, as there's only one screen to show them on.
local _ = require("gettext")

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")

local StatusMessage = {}

local shown = nil
-- The last result, kept above the Wi-Fi steps that follow it.
local result_text, result_icon = nil, nil

local function show(text, icon)
  if shown then
    UIManager:close(shown)
    shown = nil
  end
  local widget
  widget = InfoMessage:new {
    text = text,
    icon = icon,
    dismiss_callback = function()
      if shown == widget then shown = nil end
    end,
  }
  shown = widget
  UIManager:show(widget)
end

local function prefixed(label, text)
  return label and (label .. ": " .. text) or text
end

-- A step on the way, e.g. "Updating status…".
function StatusMessage.step(label, text)
  result_text, result_icon = nil, nil
  show(prefixed(label, text))
end

-- How it went. `failed` shows it as a warning.
function StatusMessage.result(label, text, failed)
  result_text = prefixed(label, text)
  result_icon = failed and "notice-warning" or nil
  show(result_text, result_icon)
end

-- A step that follows the result (e.g. sending the reading position once a
-- book's marked Currently Reading), shown under it.
function StatusMessage.stepAfter(label, text)
  show(result_text and (result_text .. "\n\n" .. text) or prefixed(label, text), result_icon)
end

-- Its result, kept under the first one, and above the Wi-Fi steps after it.
function StatusMessage.resultAfter(label, text, failed)
  result_text = result_text and (result_text .. "\n\n" .. text) or prefixed(label, text)
  if failed then result_icon = "notice-warning" end
  show(result_text, result_icon)
end

-- Wi-Fi being turned off again afterwards, under the result.
function StatusMessage.wifi(text)
  show(result_text and (result_text .. "\n\n" .. text) or text, result_icon)
end

function StatusMessage.turningWifiOff()
  StatusMessage.wifi(_("Turning off Wi-Fi…"))
end

function StatusMessage.wifiOff()
  StatusMessage.wifi(_("Wi-Fi turned off."))
end

return StatusMessage
