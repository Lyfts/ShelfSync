local _ = require("gettext")
local math = require("math")
local os = require("os")
local T = require("ffi/util").template
local Device = require("device")
local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local QRMessage = require("ui/widget/qrmessage")
local Trapper = require("ui/trapper")

local OAuthClient = require("shelfsync/lib/hardcover/oauth_client")

local DeviceAuthDialog = {}
DeviceAuthDialog.__index = DeviceAuthDialog

local InlineAuthDialog

local function getInlineAuthDialogClass()
  if InlineAuthDialog then return InlineAuthDialog end

  local Blitbuffer = require("ffi/blitbuffer")
  local ButtonTable = require("ui/widget/buttontable")
  local CenterContainer = require("ui/widget/container/centercontainer")
  local FocusManager = require("ui/widget/focusmanager")
  local Font = require("ui/font")
  local FrameContainer = require("ui/widget/container/framecontainer")
  local Geom = require("ui/geometry")
  local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
  local Size = require("ui/size")
  local TextBoxWidget = require("ui/widget/textboxwidget")
  local TitleBar = require("ui/widget/titlebar")
  local VerticalGroup = require("ui/widget/verticalgroup")
  local VerticalSpan = require("ui/widget/verticalspan")

  InlineAuthDialog = FocusManager:extend {}

  function InlineAuthDialog:init()
    local Screen = Device.screen
    local screen_w = Screen:getWidth()
    local screen_h = Screen:getHeight()
    local max_frame_h = screen_h - 2 * Size.padding.large
    local frame_chrome = 2 * Size.padding.large + 2 * Size.border.window
    local default_qr_size = math.min(math.floor(math.min(screen_w, screen_h) * 0.45), Screen:scaleBySize(260))
    local dialog_width = math.floor(math.min(screen_w, screen_h) * 0.85)
    local content_width = math.max(default_qr_size, dialog_width - frame_chrome)

    local title_bar = TitleBar:new {
      width = content_width,
      align = "center",
      with_bottom_line = true,
      title = _("Sign in to Hardcover"),
      title_shrink_font_to_fit = true,
      show_parent = self,
    }

    local button_table = ButtonTable:new {
      width = content_width,
      buttons = {
        {
          {
            text = _("Cancel"),
            callback = function()
              if self.on_cancel then self.on_cancel() end
            end,
          },
        },
      },
      zero_sep = true,
      show_parent = self,
    }
    self.layout = {}
    self:mergeLayoutInVertical(button_table)

    local function buildInfoBox(width)
      return TextBoxWidget:new {
        text = self.info_text,
        face = Font:getFace("smallinfofont"),
        alignment = "center",
        width = width,
      }
    end

    local info_box = buildInfoBox(content_width)
    local non_qr_h = title_bar:getSize().h
      + info_box:getSize().h
      + button_table:getSize().h
      + 3 * Size.padding.large
      + frame_chrome
    local min_qr_size = math.min(default_qr_size, Screen:scaleBySize(100))
    local qr_size = math.max(min_qr_size, math.min(default_qr_size, max_frame_h - non_qr_h))

    local fixed_h = title_bar:getSize().h + button_table:getSize().h + 2 * Size.padding.large + frame_chrome
    local avail_body_h = math.max(Screen:scaleBySize(40), max_frame_h - fixed_h)
    local middle_h = qr_size + Size.padding.large + info_box:getSize().h

    local middle
    if middle_h > avail_body_h then
      info_box:free()
      local scroll_w = math.max(Screen:scaleBySize(80), content_width - ScrollableContainer:getScrollbarWidth())
      qr_size = math.min(qr_size, scroll_w)
      info_box = buildInfoBox(scroll_w)
      local qr_widget = self.qr_widget_class:new {
        text = self.qr_uri,
        width = qr_size,
        height = qr_size,
      }
      local middle_group = VerticalGroup:new {
        align = "center",
        qr_widget,
        VerticalSpan:new { width = Size.padding.large },
        info_box,
      }
      middle = ScrollableContainer:new {
        dimen = Geom:new { w = content_width, h = avail_body_h },
        show_parent = self,
        CenterContainer:new {
          dimen = Geom:new { w = scroll_w, h = middle_group:getSize().h },
          middle_group,
        },
      }
    else
      local qr_widget = self.qr_widget_class:new {
        text = self.qr_uri,
        width = qr_size,
        height = qr_size,
      }
      middle = VerticalGroup:new {
        align = "center",
        qr_widget,
        VerticalSpan:new { width = Size.padding.large },
        info_box,
      }
    end

    local frame = FrameContainer:new {
      radius = Size.radius.window,
      background = Blitbuffer.COLOR_WHITE,
      bordersize = Size.border.window,
      padding = Size.padding.large,
      VerticalGroup:new {
        align = "center",
        title_bar,
        VerticalSpan:new { width = Size.padding.large },
        middle,
        VerticalSpan:new { width = Size.padding.large },
        button_table,
      },
    }

    self[1] = CenterContainer:new {
      dimen = Geom:new { w = screen_w, h = screen_h },
      frame,
    }

    self.key_events.Close = { { "Back" } }
  end

  function InlineAuthDialog:onScreenResize()
    self:free()
    self:init()
    UIManager:setDirty(self, "full")
    return false
  end

  function InlineAuthDialog:onShow()
    UIManager:setDirty(self, "ui")
  end

  function InlineAuthDialog:onCloseWidget()
    UIManager:setDirty(nil, "ui")
  end

  function InlineAuthDialog:onClose()
    if self.on_cancel then self.on_cancel() end
    return true
  end

  return InlineAuthDialog
end

function DeviceAuthDialog:new()
  return setmetatable({}, self)
end

function DeviceAuthDialog:show(on_success, on_error)
  self.on_success = on_success
  self.on_error = on_error
  Trapper:wrap(function()
    self:_run()
  end)
end

function DeviceAuthDialog:_run()
  local device_auth, err = OAuthClient:requestDeviceCode()
  if not device_auth then
    if err ~= "cancelled" and self.on_error then
      self.on_error(err or _("Could not start sign-in"))
    end
    return
  end

  self.interval = math.max(1, tonumber(device_auth.interval) or 5)
  local expires_at = os.time() + (tonumber(device_auth.expires_in) or 600)
  self.cancelled = false
  self:_buildDialog(device_auth)
  UIManager:show(self.dialog)

  while not self.cancelled and os.time() < expires_at do
    local response, poll_error = OAuthClient:pollToken(
      device_auth.device_code,
      self.interval,
      self.dialog
    )

    if poll_error == "cancelled" then
      self.cancelled = true
      break
    elseif response and response.access_token then
      self:_close()
      if self.on_success then
        self.on_success(response)
      end
      return
    elseif response and response.error == "authorization_pending" then
      -- The user has not approved the device yet.
    elseif response and response.error == "slow_down" then
      self.interval = self.interval + 5
    elseif response and response.error == "access_denied" then
      self:_close()
      if self.on_error then
        self.on_error(_("Hardcover sign-in was denied"))
      end
      return
    elseif response and (response.error == "expired_token" or response.error == "expired_device_code") then
      break
    elseif response and response.error then
      self:_close()
      if self.on_error then
        self.on_error(response.error_description or response.error)
      end
      return
    else
      -- A short network interruption should not invalidate the user's code.
      self.interval = math.min(self.interval + 5, 30)
    end
  end

  self:_close()
  if not self.cancelled and self.on_error then
    self.on_error(_("Hardcover sign-in code expired"))
  end
end

function DeviceAuthDialog:_buildDialog(device_auth)
  local verification_uri = device_auth.verification_uri or "https://hardcover.app/link"
  local qr_uri = device_auth.verification_uri_complete or verification_uri
  local info_text = T(
    _("Go to:\n%1\n\nand enter this code:\n\n%2\n\nWaiting for approval…"),
    verification_uri,
    device_auth.user_code or ""
  )

  local function on_cancel()
    self.cancelled = true
    if self.dialog and self.dialog.dismiss_callback then
      self.dialog.dismiss_callback()
    elseif self.dialog then
      UIManager:close(self.dialog)
      self.dialog = nil
    end
  end

  local ok, QRWidget = pcall(require, "ui/widget/qrwidget")
  if ok and QRWidget then
    local dialog_ok, dialog = pcall(function()
      local DialogClass = getInlineAuthDialogClass()
      return DialogClass:new {
        qr_widget_class = QRWidget,
        qr_uri = qr_uri,
        info_text = info_text,
        on_cancel = on_cancel,
      }
    end)
    if dialog_ok and dialog then
      self.dialog = dialog
      return
    end
  end

  self.dialog = ButtonDialog:new {
    title = info_text,
    dismissable = false,
    buttons = {
      {
        {
          text = _("Show QR code"),
          callback = function()
            self.qr_widget = QRMessage:new {
              text = qr_uri,
              width = Device.screen:getWidth(),
              height = Device.screen:getHeight(),
              dismiss_callback = function()
                self.qr_widget = nil
              end,
            }
            UIManager:show(self.qr_widget)
          end,
        },
      },
      {
        {
          text = _("Cancel"),
          callback = on_cancel,
        },
      },
    },
  }
end

function DeviceAuthDialog:_close()
  if self.qr_widget then
    UIManager:close(self.qr_widget)
    self.qr_widget = nil
  end
  if self.dialog then
    UIManager:close(self.dialog)
    self.dialog = nil
  end
end

return DeviceAuthDialog
