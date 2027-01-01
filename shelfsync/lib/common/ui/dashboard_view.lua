local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local ProgressWidget = require("ui/widget/progresswidget")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local Screen = Device.screen
local View = FocusManager:extend {}

function View:init()
  local width, height = Screen:getWidth(), Screen:getHeight()
  local pad = Screen:scaleBySize(16)
  local title_opts = {
    width = width,
    title = _("ShelfSync"),
    with_bottom_line = true,
    close_callback = function() self:onClose() end,
    show_parent = self,
  }
  if self.about_callback then
    title_opts.left_icon = "notice-info"
    title_opts.left_icon_tap_callback = self.about_callback
  end
  local title = TitleBar:new(title_opts)

  local function getCover()
    if self.document and self.document.getCoverPageImage then
      local ok, image = pcall(self.document.getCoverPageImage, self.document)
      if ok then return image end
    end
  end

  local reading_rows = self.reading_buttons
  local management_rows = self.management_buttons
  if not reading_rows and not management_rows and self.buttons then
    reading_rows = {}
    for i = 1, math.min(3, #self.buttons) do
      table.insert(reading_rows, self.buttons[i])
    end
    management_rows = {}
    for i = 4, #self.buttons do
      table.insert(management_rows, self.buttons[i])
    end
  end

  if self.primary_button then
    self.primary_button.height = Screen:scaleBySize(54)
    self.primary_button.font_size = 20
    self.primary_button.font_bold = true
    self.primary_button.background = Blitbuffer.COLOR_WHITE
  end
  local function styleSecondaryRows(rows)
    for _index, row in ipairs(rows or {}) do
      for _button_index, button in ipairs(row) do
        button.height = Screen:scaleBySize(52)
        button.font_size = 18
        button.font_bold = false
      end
    end
  end
  styleSecondaryRows(reading_rows)
  styleSecondaryRows(management_rows)

  local function buildContent(avail_width)
    local cover = getCover()
    local card_width = avail_width - 2 * pad
    local inner_card_width = card_width - 2 * pad
    local cover_width = cover and math.min(Screen:scaleBySize(105), math.floor(card_width / 4)) or 0
    local cover_border = cover and Screen:scaleBySize(1) or 0
    local gap = cover and pad or 0
    local text_width = inner_card_width - cover_width - 2 * cover_border - gap

    local book = HorizontalGroup:new { align = "top" }
    if cover then
      table.insert(book, FrameContainer:new {
        bordersize = cover_border,
        color = Blitbuffer.COLOR_GRAY,
        padding = 0,
        margin = 0,
        ImageWidget:new {
          image = cover,
          width = cover_width,
          height = Screen:scaleBySize(145),
          scale_factor = 0,
        },
      })
      table.insert(book, HorizontalSpan:new { width = gap })
    end

    local book_text = VerticalGroup:new {
      align = "left",
      TextBoxWidget:new {
        text = self.book_title, width = text_width, face = Font:getFace("smalltfont"), bold = true,
      },
    }
    if type(self.book_author) == "string" and self.book_author ~= "" then
      table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(3) })
      table.insert(book_text, TextBoxWidget:new {
        text = self.book_author,
        width = text_width,
        face = Font:getFace("smallinfofont"),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
      })
    end
    if type(self.progress_text) == "string" and self.progress_text ~= "" then
      table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(6) })
      table.insert(book_text, TextBoxWidget:new {
        text = self.progress_text,
        width = text_width,
        face = Font:getFace("smallinfofont"),
      })
    end
    if self.progress then
      table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(5) })
      table.insert(book_text, ProgressWidget:new {
        width = text_width, height = Screen:scaleBySize(8), percentage = self.progress,
      })
    end
    table.insert(book, book_text)

    local card_content = VerticalGroup:new {
      align = "left",
      book,
    }
    local details_text = self.sync_details
    if details_text == nil then
      details_text = self.book_details
    end
    if type(details_text) == "string" and details_text ~= "" then
      table.insert(card_content, VerticalSpan:new { width = Screen:scaleBySize(10) })
      table.insert(card_content, LineWidget:new {
        dimen = Geom:new { w = inner_card_width, h = Screen:scaleBySize(1) },
        background = Blitbuffer.COLOR_LIGHT_GRAY,
      })
      table.insert(card_content, VerticalSpan:new { width = Screen:scaleBySize(8) })
      table.insert(card_content, TextBoxWidget:new {
        text = details_text,
        width = inner_card_width,
        face = Font:getFace("smallinfofont"),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
      })
    end

    local card = FrameContainer:new {
      width = card_width,
      padding = pad,
      bordersize = Screen:scaleBySize(1),
      radius = Screen:scaleBySize(6),
      card_content,
    }

    local card_border = Screen:scaleBySize(1)
    local inner_w = card_width - 2 * card_border
    self.layout = {}

    local function makeButtonCard(rows, invert)
      local table_widget = ButtonTable:new {
        width = inner_w,
        zero_sep = true,
        buttons = rows,
        show_parent = self,
      }
      self:mergeLayoutInVertical(table_widget)
      return FrameContainer:new {
        width = card_width,
        padding = 0,
        bordersize = card_border,
        radius = Screen:scaleBySize(6),
        background = Blitbuffer.COLOR_WHITE,
        invert = invert == true,
        table_widget,
      }
    end

    local function section(label)
      local text = TextWidget:new {
        text = label,
        face = Font:getFace("smallinfofontbold", 15),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
      }
      return LeftContainer:new { dimen = Geom:new { w = card_width, h = text:getSize().h }, text }
    end

    local content = VerticalGroup:new {
      align = "center",
      VerticalSpan:new { width = pad },
      card,
    }
    if self.document ~= nil and self.primary_button ~= nil then
      table.insert(content, VerticalSpan:new { width = Screen:scaleBySize(12) })
      table.insert(content, makeButtonCard({ { self.primary_button } }, true))
    end
    if self.document ~= nil and reading_rows and #reading_rows > 0 then
      table.insert(content, VerticalSpan:new { width = pad })
      table.insert(content, section(_("READING")))
      table.insert(content, VerticalSpan:new { width = Screen:scaleBySize(5) })
      table.insert(content, makeButtonCard(reading_rows))
    end
    if management_rows and #management_rows > 0 then
      table.insert(content, VerticalSpan:new { width = pad })
      table.insert(content, section(_("MANAGE")))
      table.insert(content, VerticalSpan:new { width = Screen:scaleBySize(5) })
      table.insert(content, makeButtonCard(management_rows))
    end
    table.insert(content, VerticalSpan:new { width = pad })
    return content
  end

  local available = height - title:getSize().h
  local content = buildContent(width)
  local content_height = content:getSize().h
  local content_width = width
  if content_height > available then
    content:free()
    content_width = width - ScrollableContainer:getScrollbarWidth()
    content = buildContent(content_width)
    content_height = content:getSize().h
  end
  local body = ScrollableContainer:new {
    dimen = Geom:new { w = width, h = available },
    show_parent = self,
    CenterContainer:new { dimen = Geom:new { w = content_width, h = content_height }, content },
  }
  self.scroll_body = body
  self[1] = FrameContainer:new {
    dimen = Geom:new { w = width, h = height },
    background = Blitbuffer.COLOR_WHITE,
    bordersize = 0,
    padding = 0,
    VerticalGroup:new { title, body },
  }
  self.key_events.Close = { { "Back" } }
end

function View:onFocusMove(args)
  local result = FocusManager.onFocusMove(self, args)
  local body, focus = self.scroll_body, self:getFocusItem()
  if body and body._is_scrollable and focus and focus.dimen then
    local top, bottom = body.dimen.y, body.dimen.y + body.dimen.h
    if focus.dimen.y < top then
      body:_scrollBy(0, focus.dimen.y - top)
    elseif focus.dimen.y + focus.dimen.h > bottom then
      body:_scrollBy(0, focus.dimen.y + focus.dimen.h - bottom)
    end
  end
  return result
end

function View:onScreenResize()
  self:free()
  self:init()
  UIManager:setDirty(self, "full")
  return false
end

function View:onShow()
  UIManager:setDirty(self, "ui")
end

function View:onClose()
  UIManager:close(self)
  UIManager:setDirty(nil, "ui")
  if self.close_callback then self.close_callback() end
  return true
end

return View
