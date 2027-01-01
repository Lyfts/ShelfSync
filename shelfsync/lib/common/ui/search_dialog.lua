local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local ButtonTable = require("ui/widget/buttontable")
local SearchMenu = require("shelfsync/lib/common/ui/search_menu")
local Size = require("ui/size")
local VerticalGroup = require("ui/widget/verticalgroup")
local UIManager = require("ui/uimanager")
local TitleBar = require("ui/widget/titlebar")
local _ = require("gettext")
local _t = require("shelfsync/lib/common/table_util")

local Screen = Device.screen

local BookSearchDialog = InputContainer:extend {
  width = nil,
  bordersize = Size.border.window,
  items = {},
  active_item = {},
  select_cb = nil,
  title = nil,
  search_callback = nil,
  left_icon_callback = nil,
  left_icon = nil,
  search_value = nil,
  close_callback = nil,
  tab_items = nil,
  tab_callback = nil,
  active_tab = nil,
  footer_items = nil,
  dashboard_style = false,
}

function BookSearchDialog:createListItem(book, active_item)
  local info = ""
  local title = book.title
  local authors = {}

  if book.contributions.author then
    table.insert(authors, book.contributions.author)
  end

  if #book.contributions > 0 then
    for _, a in ipairs(book.contributions) do
      table.insert(authors, a.author.name)
    end
  end

  if book.release_year then
    title = title .. " (" .. book.release_year .. ")"
  end

  if book.users_count then
    info = book.users_count .. " readers"
  elseif book.users_read_count then
    info = book.users_read_count .. " reads"
  end

  local active = active_item and ((active_item.edition_id and book.edition_id == active_item.edition_id)
    or (not active_item.edition_id and active_item.book_id and book.book_id == active_item.book_id))

  local result = {
    source_book = book,
    title = title,
    mandatory = info,
    mandatory_dim = true,
    file = "book-" .. tostring(book.book_id or "unavailable"),
    book_id = book.book_id,
    book_uuid = book.book_uuid or book.uuid,
    edition_format = book.edition_format,
    highlight = active,
  }

  if not book.edition_id and _t.dig(book, "book_series", 1, "position") then
    result.series = book.book_series[1].series.name
    if book.book_series[1].position then
      result.series = result.series .. " #" .. book.book_series[1].position
    end
  end

  if book.language and book.language.code2 then
    if self.series then
      result.series = " - " .. book.language.code2
    else
      result.series = book.language.language
    end
  end

  if book.duration then
    result.pages = book.duration
  elseif book.pages then
    result.pages = book.pages
  end

  if book.book_series and book.book_series.position then
    result.series = book.book_series.series.name
    result.series_index = book.book_series.position
  end

  if #authors > 0 then
    result.authors = table.concat(authors, ", ")
  end

  local details = {}
  if book.book_id then
    if book.isbn and book.isbn ~= "" and book.isbn ~= "None" then table.insert(details, "ISBN: " .. book.isbn) end
    local format_str = book.edition_format or book.filetype or ""
    if format_str ~= "" then table.insert(details, format_str) end
    if book.edition_language and book.edition_language ~= "" then table.insert(details, book.edition_language) end
    if book.pub_date and book.pub_date ~= "" and book.pub_date ~= "Not specified" then table.insert(details, book.pub_date) end
    if book.publisher and book.publisher ~= "" then table.insert(details, book.publisher) end
  end
  local details_lines = {}
  if #details > 0 then
    local line1, line2 = {}, {}
    for i, v in ipairs(details) do
      if i <= 3 then table.insert(line1, v) else table.insert(line2, v) end
    end
    if #line1 > 0 then table.insert(details_lines, table.concat(line1, " • ")) end
    if #line2 > 0 then table.insert(details_lines, table.concat(line2, " • ")) end
  end
  local details_str = table.concat(details_lines, "\n")

  if book.book_id and details_str ~= "" then
    result.authors = details_str
  end

  if book.filetype then
    result.filetype = book.filetype
  end

  if book.cached_image and book.cached_image.url then
    result.cover_url = book.cached_image.url
    result.cover_w = book.cached_image.width
    result.cover_h = book.cached_image.height
    result.lazy_load_cover = true
  end

  return result
end

function BookSearchDialog:init()
  if Device:isTouchDevice() then
    self.ges_events.Tap = {
      GestureRange:new {
        ges = "tap",
        range = Geom:new {
          x = 0,
          y = 0,
          w = Screen:getWidth(),
          h = Screen:getHeight(),
        }
      }
    }
  end

  if self.dashboard_style then
    self.width = Screen:getWidth()
    self.height = Screen:getHeight()
  else
    self.width = self.width or Screen:getWidth() - Screen:scaleBySize(50)
    self.width = math.min(self.width, Screen:scaleBySize(600))
    self.height = Screen:getHeight() - Screen:scaleBySize(50)
  end

  local left_icon, left_icon_callback
  if self.search_callback then
    left_icon = "appbar.search"
    left_icon_callback = function() self:search() end
  elseif self.left_icon_callback then
    left_icon = self.left_icon
    left_icon_callback = self.left_icon_callback
  end

  local header
  if self.dashboard_style then
    header = TitleBar:new {
      width = self.width,
      title = self.title or _("Select book"),
      subtitle = _("Link or relink"),
      with_bottom_line = true,
      left_icon = left_icon,
      left_icon_tap_callback = left_icon_callback,
      close_callback = function() self:onClose() end,
      show_parent = self,
    }
    self.header = header
  end

  local tab_button_table
  if self.tab_items and #self.tab_items > 0 then
    local tab_rows = {}
    local row = {}
    for i, tab in ipairs(self.tab_items) do
      local current_tab = tab
      local is_active = self.active_tab == current_tab.key
      table.insert(row, {
        id = current_tab.key,
        height = self.dashboard_style and Screen:scaleBySize(44) or nil,
        font_size = self.dashboard_style and 16 or nil,
        font_bold = is_active,
        background = is_active and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_WHITE,
        text_func = function()
          return current_tab.text_func and current_tab.text_func() or current_tab.text
        end,
        callback = function()
          if self.tab_callback then
            self.tab_callback(current_tab.key)
          end
        end,
      })
      if #row == 3 or i == #self.tab_items then
        table.insert(tab_rows, row)
        row = {}
      end
    end

    tab_button_table = ButtonTable:new {
      width = self.width,
      buttons = tab_rows,
      zero_sep = true,
      show_parent = self,
    }
  end

  local footer_button_table
  if self.footer_items and #self.footer_items > 0 then
    footer_button_table = ButtonTable:new {
      width = self.width,
      buttons = { self.footer_items },
      zero_sep = true,
      show_parent = self,
    }
  end

  local fixed_height = (tab_button_table and tab_button_table:getSize().h or 0)
    + (footer_button_table and footer_button_table:getSize().h or 0)
    + (header and header:getSize().h or 0)
    + (not self.dashboard_style and (tab_button_table or footer_button_table)
      and 2 * Size.span.vertical_default or 0)

  self.menu = SearchMenu:new {
    no_title = self.dashboard_style,
    single_line = false,
    multilines_show_more_text = true,
    title = self.title or "Select book",
    fullscreen = true,
    item_table = self:parseItems(self.items, self.active_item),
    width = self.width,
    height = math.max(Screen:scaleBySize(self.dashboard_style and 70 or 140), self.height - fixed_height),
    is_popout = not tab_button_table,
    title_bar_left_icon = left_icon,
    onLeftButtonTap = left_icon_callback,
    onMenuSelect = function(menu, book)
      if self.select_book_cb and not (book.source_book and book.source_book.unavailable) then
        self.select_book_cb(book.source_book or book)
      end
    end,
    close_callback = function()
      self:onClose()
    end
  }

  self.items = nil

  local content = VerticalGroup:new { align = "center", width = self.width }
  if header then table.insert(content, header) end
  if tab_button_table and self.dashboard_style then table.insert(content, tab_button_table) end
  table.insert(content, self.menu)
  if tab_button_table then
    if not self.dashboard_style then table.insert(content, tab_button_table) end
    self.tab_button_table = tab_button_table
  end
  if footer_button_table then
    table.insert(content, footer_button_table)
    self.footer_button_table = footer_button_table
  end

  self.content = FrameContainer:new {
    bordersize = 0, padding = 0,
    background = self.dashboard_style and Blitbuffer.COLOR_WHITE or nil,
    content,
  }
  self.container = CenterContainer:new {
    dimen = Screen:getSize(),
    self.content,
  }

  self.menu.show_parent = self

  self[1] = self.container
end

function BookSearchDialog:search()
  local search_dialog
  search_dialog = InputDialog:new {
    title = "New search",
    input = self.search_value,
    save_button_text = "Search",
    buttons = { {
      {
        text = _("Cancel"),
        callback = function()
          UIManager:close(search_dialog)
        end,
      },
      {
        text = _("Search"),
        -- button with is_enter_default set to true will be
        -- triggered after user press the enter key from keyboard
        is_enter_default = true,
        callback = function()
          local text = search_dialog:getInputText()
          local result = self.search_callback(text)
          if result then
            UIManager:close(search_dialog)
          end
        end,
      }
    } }
  }

  UIManager:show(search_dialog)
  search_dialog:onShowKeyboard()
end

function BookSearchDialog:setTitle(title)
  self.menu.title = title
  if self.header and title and self.header.setTitle then
    self.header:setTitle(title)
  end
end

function BookSearchDialog:onClose()
  UIManager:close(self)
  if self.close_callback then
    self.close_callback()
  end
  local ImageLoader = require("shelfsync/lib/common/ui/image_loader")
  ImageLoader:clearCache()

  return true
end

function BookSearchDialog:onTapClose(arg, ges)
  if self.content and self.content.dimen and ges.pos:notIntersectWith(self.content.dimen) then
    self:onClose()
  end
  return true
end

function BookSearchDialog:parseItems(items, active_item)
  return _t.map(items, function(book)
    return self:createListItem(book, active_item)
  end)
end

function BookSearchDialog:setItems(title, items, active_item, search_value)
  if self.menu.halt_image_loading then
    self.menu.halt_image_loading()
  end

  -- hack: Allow reusing menu (and closing more than once)
  self.menu._covermenu_onclose_done = false
  local new_item_table = self:parseItems(items, active_item)
  if self.menu.item_table then
    for _, v in ipairs(self.menu.item_table) do
      if v.cover_bb then
        v.cover_bb:free()
      end
    end
  end
  if self.header and title and self.header.setTitle then
    self.header:setTitle(title)
  end
  self.menu:switchItemTable(title, new_item_table)
  self.search_value = search_value
end

function BookSearchDialog:setActiveTab(key)
  self.active_tab = key
  if self.tab_button_table then
    for _, tab in ipairs(self.tab_items) do
      local button = self.tab_button_table:getButtonById(tab.key)
      if button then
        local is_active = key == tab.key
        button.font_bold = is_active
        button.text_font_bold = is_active
        button.background = is_active and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_WHITE
        if button.frame then
          button.frame.background = button.background
        end
        local label = tab.text_func and tab.text_func() or tab.text
        button:setText(label, button.width)
      end
    end
    if self.footer_button_table then
      for _, item in ipairs(self.footer_items) do
        local button = item.id and self.footer_button_table:getButtonById(item.id)
        if button then
          if item.text_func then button:setText(item.text_func(), button.width) end
          if item.enabled_func and button.enableDisable then
            button:enableDisable(item.enabled_func())
          end
        end
      end
    end
    UIManager:setDirty(self, "ui")
  end
end

function BookSearchDialog:onTap(_, ges)
  if self.content and self.content.dimen and ges.pos:notIntersectWith(self.content.dimen) then
    -- Tap outside closes widget
    self:onClose()
    return true
  end
end

return BookSearchDialog
