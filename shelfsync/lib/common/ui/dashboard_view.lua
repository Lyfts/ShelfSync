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

local NORMAL_STYLE = {
  pad = 16,
  card_pad = 16,
  cover_max_width = 105,
  cover_width_ratio = 4,
  cover_height = 145,
  title_size = nil,
  info_size = nil,
  details_size = 17,
  primary_height = 54,
  primary_font = 20,
  secondary_height = 52,
  secondary_font = 18,
  section_font = 15,
  section_gap = 5,
  block_gap = 16,
  primary_gap = 12,
  divider_top = 10,
  divider_bottom = 8,
  author_gap = 3,
  progress_gap = 6,
  bar_gap = 5,
  progress_height = 8,
}

local COMPACT_STYLE = {
  pad = 10,
  card_pad = 10,
  cover_max_width = 70,
  cover_width_ratio = 5,
  cover_height = 96,
  title_size = 19,
  info_size = 16,
  details_size = 15,
  primary_height = 42,
  primary_font = 18,
  secondary_height = 40,
  secondary_font = 16,
  section_font = 13,
  section_gap = 3,
  block_gap = 10,
  primary_gap = 8,
  divider_top = 6,
  divider_bottom = 5,
  author_gap = 2,
  progress_gap = 4,
  bar_gap = 4,
  progress_height = 6,
}

local WIDE_MIN_WIDTH = 720

local function styleButton(button, height, font_size, font_bold, background)
  local copy = {}
  for k, v in pairs(button) do
    copy[k] = v
  end
  copy.height = height
  copy.font_size = font_size
  copy.font_bold = font_bold
  if background then
    copy.background = background
  end
  return copy
end

local function styleRows(rows, height, font_size)
  if not rows then return nil end
  local styled = {}
  for _, row in ipairs(rows) do
    local styled_row = {}
    for _, button in ipairs(row) do
      table.insert(styled_row, styleButton(button, height, font_size, false))
    end
    table.insert(styled, styled_row)
  end
  return styled
end

function View:init()
  local width, height = Screen:getWidth(), Screen:getHeight()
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

  local cover
  if self.document and self.document.getCoverPageImage then
    local ok, image = pcall(self.document.getCoverPageImage, self.document)
    if ok then cover = image end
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

  local function buildContent(avail_width, style, wide)
    local pad = Screen:scaleBySize(style.pad)
    local card_pad = Screen:scaleBySize(style.card_pad)
    local card_border = Screen:scaleBySize(1)
    local block_gap = Screen:scaleBySize(style.block_gap)
    local primary_gap = Screen:scaleBySize(style.primary_gap)
    local section_gap = Screen:scaleBySize(style.section_gap)
    local button_tables = {}
    local cover_widget

    local styled_primary = self.primary_button and styleButton(
      self.primary_button,
      Screen:scaleBySize(style.primary_height),
      style.primary_font,
      true,
      Blitbuffer.COLOR_WHITE
    )
    local styled_reading = styleRows(reading_rows, Screen:scaleBySize(style.secondary_height), style.secondary_font)
    local styled_management = styleRows(
      management_rows,
      Screen:scaleBySize(style.secondary_height),
      style.secondary_font
    )

    local function buildBookCard(card_w)
      local inner_card_width = card_w - 2 * card_pad
      local cover_width = cover and math.min(
        Screen:scaleBySize(style.cover_max_width),
        math.floor(card_w / style.cover_width_ratio)
      ) or 0
      local cover_border = cover and Screen:scaleBySize(1) or 0
      local gap = cover and card_pad or 0
      local text_width = inner_card_width - cover_width - 2 * cover_border - gap

      local book = HorizontalGroup:new { align = "top" }
      if cover then
        cover_widget = ImageWidget:new {
          image = cover,
          image_disposable = false,
          width = cover_width,
          height = Screen:scaleBySize(style.cover_height),
          scale_factor = 0,
        }
        table.insert(book, FrameContainer:new {
          bordersize = cover_border,
          color = Blitbuffer.COLOR_GRAY,
          padding = 0,
          margin = 0,
          cover_widget,
        })
        table.insert(book, HorizontalSpan:new { width = gap })
      end

      local book_text = VerticalGroup:new {
        align = "left",
        TextBoxWidget:new {
          text = self.book_title,
          width = text_width,
          face = Font:getFace("smalltfont", style.title_size),
          bold = true,
        },
      }
      if type(self.book_author) == "string" and self.book_author ~= "" then
        table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(style.author_gap) })
        table.insert(book_text, TextBoxWidget:new {
          text = self.book_author,
          width = text_width,
          face = Font:getFace("smallinfofont", style.info_size),
          fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        })
      end
      if type(self.progress_text) == "string" and self.progress_text ~= "" then
        table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(style.progress_gap) })
        table.insert(book_text, TextBoxWidget:new {
          text = self.progress_text,
          width = text_width,
          face = Font:getFace("smallinfofont", style.info_size),
        })
      end
      if self.progress then
        table.insert(book_text, VerticalSpan:new { width = Screen:scaleBySize(style.bar_gap) })
        table.insert(book_text, ProgressWidget:new {
          width = text_width,
          height = Screen:scaleBySize(style.progress_height),
          percentage = self.progress,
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
        table.insert(card_content, VerticalSpan:new { width = Screen:scaleBySize(style.divider_top) })
        table.insert(card_content, LineWidget:new {
          dimen = Geom:new { w = inner_card_width, h = Screen:scaleBySize(1) },
          background = Blitbuffer.COLOR_LIGHT_GRAY,
        })
        table.insert(card_content, VerticalSpan:new { width = Screen:scaleBySize(style.divider_bottom) })
        table.insert(card_content, TextBoxWidget:new {
          text = details_text,
          width = inner_card_width,
          face = Font:getFace("smallinfofont", style.details_size),
          fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        })
      end

      return FrameContainer:new {
        width = card_w,
        padding = card_pad,
        bordersize = card_border,
        radius = Screen:scaleBySize(6),
        card_content,
      }
    end

    local function makeButtonCard(rows, card_w, invert)
      local table_widget = ButtonTable:new {
        width = card_w - 2 * card_border,
        zero_sep = true,
        buttons = rows,
        show_parent = self,
      }
      table.insert(button_tables, table_widget)
      return FrameContainer:new {
        width = card_w,
        padding = 0,
        bordersize = card_border,
        radius = Screen:scaleBySize(6),
        background = Blitbuffer.COLOR_WHITE,
        invert = invert == true,
        table_widget,
      }
    end

    local function section(label, card_w)
      local text = TextWidget:new {
        text = label,
        face = Font:getFace("smallinfofontbold", style.section_font),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
      }
      return LeftContainer:new { dimen = Geom:new { w = card_w, h = text:getSize().h }, text }
    end

    if wide then
      local col_gap = Screen:scaleBySize(12)
      local usable_width = avail_width - 2 * pad - col_gap
      local left_width = math.floor(usable_width * 0.44)
      local right_width = usable_width - left_width

      local left_col = VerticalGroup:new {
        align = "center",
        buildBookCard(left_width),
      }
      if self.document ~= nil and styled_primary ~= nil then
        table.insert(left_col, VerticalSpan:new { width = primary_gap })
        table.insert(left_col, makeButtonCard({ { styled_primary } }, left_width, true))
      end

      local right_col = VerticalGroup:new { align = "center" }
      if self.document ~= nil and styled_reading and #styled_reading > 0 then
        table.insert(right_col, section(_("READING"), right_width))
        table.insert(right_col, VerticalSpan:new { width = section_gap })
        table.insert(right_col, makeButtonCard(styled_reading, right_width))
      end
      if styled_management and #styled_management > 0 then
        if #right_col > 0 then
          table.insert(right_col, VerticalSpan:new { width = block_gap })
        end
        table.insert(right_col, section(_("MANAGE"), right_width))
        table.insert(right_col, VerticalSpan:new { width = section_gap })
        table.insert(right_col, makeButtonCard(styled_management, right_width))
      end

      local columns = HorizontalGroup:new {
        align = "top",
        left_col,
        HorizontalSpan:new { width = col_gap },
        right_col,
      }
      return VerticalGroup:new {
        align = "center",
        VerticalSpan:new { width = pad },
        columns,
        VerticalSpan:new { width = pad },
      }, button_tables, cover_widget
    end

    local card_width = avail_width - 2 * pad
    local content = VerticalGroup:new {
      align = "center",
      VerticalSpan:new { width = pad },
      buildBookCard(card_width),
    }
    if self.document ~= nil and styled_primary ~= nil then
      table.insert(content, VerticalSpan:new { width = primary_gap })
      table.insert(content, makeButtonCard({ { styled_primary } }, card_width, true))
    end
    if self.document ~= nil and styled_reading and #styled_reading > 0 then
      table.insert(content, VerticalSpan:new { width = block_gap })
      table.insert(content, section(_("READING"), card_width))
      table.insert(content, VerticalSpan:new { width = section_gap })
      table.insert(content, makeButtonCard(styled_reading, card_width))
    end
    if styled_management and #styled_management > 0 then
      table.insert(content, VerticalSpan:new { width = block_gap })
      table.insert(content, section(_("MANAGE"), card_width))
      table.insert(content, VerticalSpan:new { width = section_gap })
      table.insert(content, makeButtonCard(styled_management, card_width))
    end
    table.insert(content, VerticalSpan:new { width = pad })
    return content, button_tables, cover_widget
  end

  local available = height - title:getSize().h
  local can_wide = self.document ~= nil
    and reading_rows ~= nil
    and #reading_rows > 0
    and width > height
    and width >= Screen:scaleBySize(WIDE_MIN_WIDTH)

  local active_style = NORMAL_STYLE
  local active_wide = false
  local content_width = width
  local content, button_tables, cover_widget = buildContent(content_width, active_style, active_wide)
  local content_height = content:getSize().h

  if content_height > available then
    content:free()
    active_style = COMPACT_STYLE
    content, button_tables, cover_widget = buildContent(content_width, active_style, false)
    content_height = content:getSize().h
  end

  if content_height > available and can_wide then
    local wide_content, wide_buttons, wide_cover = buildContent(content_width, active_style, true)
    local wide_height = wide_content:getSize().h
    if wide_height < content_height then
      content:free()
      content, button_tables, cover_widget = wide_content, wide_buttons, wide_cover
      content_height = wide_height
      active_wide = true
    else
      wide_content:free()
    end
  end

  if content_height > available then
    content:free()
    content_width = width - ScrollableContainer:getScrollbarWidth()
    local scroll_wide = active_wide and content_width >= Screen:scaleBySize(WIDE_MIN_WIDTH)
    content, button_tables, cover_widget = buildContent(content_width, active_style, scroll_wide)
    content_height = content:getSize().h
  end

  if cover_widget then
    cover_widget.image_disposable = true
  elseif cover and cover.free then
    cover:free()
  end

  self.layout = {}
  for _, table_widget in ipairs(button_tables) do
    self:mergeLayoutInVertical(table_widget)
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
