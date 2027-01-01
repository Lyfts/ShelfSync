local _ = require("gettext")
local math = require("math")

local InfoMessage = require("ui/widget/infomessage")
local NetworkManager = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")

local ICON = require("shelfsync/lib/common/constants/icons")
local PROVIDERS = require("shelfsync/lib/common/constants/providers")
local STATUS = require("shelfsync/lib/common/constants/status")
local DashboardMenus = require("shelfsync/lib/common/ui/dashboard_menus")
local SharedProgress = require("shelfsync/lib/common/ui/shared_progress")
local StatusMenu = require("shelfsync/lib/common/status_menu")

local Dashboard = {}
Dashboard.__index = Dashboard

local function engineStatusName(engine)
  local status_id = engine.state.book_status and engine.state.book_status.status_id
  local name = status_id and STATUS.STATUS_NAME[status_id]
  return name and _(name) or _("Unknown")
end

function Dashboard:new(o)
  return setmetatable(o or {}, self)
end

function Dashboard:_linkedEngines()
  local linked = {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = self.app.engines[provider.key]
    if self.app.ui.document and engine.settings:bookLinked() then
      table.insert(linked, engine)
    end
  end
  return linked
end

function Dashboard:_closeHome()
  local dialog = self.home_dialog
  self.home_dialog = nil
  if dialog then
    dialog:onClose()
  end
end

function Dashboard:show()
  self:_closeHome()
  local document = self.app.ui.document
  local title = _("No book open")
  local author, progress_text, progress, needs_link
  local sync_details = _("Open a book to manage its reading and sync.")
  if document then
    local props = document:getProps() or {}
    title = props.title and props.title ~= "" and props.title or _("Current book")
    local raw_author = type(props.authors) == "string" and props.authors or props.author
    if type(raw_author) == "string" and raw_author ~= "" then
      author = raw_author
    end
    local page = self.app.ui.getCurrentPage and self.app.ui:getCurrentPage()
    local total = document:getPageCount()
    if page and total and total > 0 then
      progress = math.max(0, math.min(1, page / total))
      progress_text = _("Page ") .. tostring(page) .. _(" of ") .. tostring(total)
        .. "  ·  " .. tostring(math.floor(page * 100 / total + 0.5)) .. "%"
    end
    local linked = self:_linkedEngines()
    needs_link = #linked == 0
    local names, status, mixed, unknown, tracking, saved_tracking = {}, nil, false, false, 0, 0
    for _index, engine in ipairs(linked) do
      table.insert(names, engine.label)
      if engine.settings:syncEnabled() then
        saved_tracking = saved_tracking + 1
        if engine:isActive() then tracking = tracking + 1 end
      end
      local current = engine.state.book_status and engine.state.book_status.status_id
      if current then
        if status and status ~= current then mixed = true end
        status = current
      else
        unknown = true
      end
    end
    local lines = {}
    table.insert(lines, #names > 0 and (_("Linked: ") .. table.concat(names, ", "))
      or _("No services linked yet. Link this book to get started; sign in under Connections if needed."))
    if #names > 0 then
      local state = mixed and _("Mixed statuses") or (unknown and _("Some statuses unknown"))
        or (status and STATUS.STATUS_NAME[status] and _(STATUS.STATUS_NAME[status]))
      if state then table.insert(lines, _("Last known: ") .. state) end
      table.insert(lines, _("Active automatic tracking: ") .. tracking .. "/" .. #names)
      if saved_tracking ~= tracking then
        table.insert(lines, _("Tracking enabled in settings: ") .. saved_tracking .. "/" .. #names)
      end
    end
    sync_details = table.concat(lines, "\n")
  end

  local View = require("shelfsync/lib/common/ui/dashboard_view")
  local dialog
  local primary_button, reading_buttons
  if document then
    local sync_button = {
      text = ICON.CHECKMARK .. "  " .. _("Sync progress"),
      callback = function() self:_syncNow() end,
    }
    local link_button = {
      text = ICON.LINK .. "  " .. _("Link or relink"),
      callback = function() self:_showLinkPicker() end,
    }
    primary_button = needs_link and {
      text = ICON.LINK .. "  " .. _("Link this book"),
      callback = function() self:_showLinkPicker() end,
    } or sync_button
    reading_buttons = {
      {
        {
          text = ICON.OPEN_BOOK .. "  " .. _("Edit progress"),
          callback = function()
            SharedProgress:new {
              ui = self.app.ui,
              providers = PROVIDERS,
              engines = self.app.engines,
              on_update = function() if self.home_dialog == dialog then self:show() end end,
            }:show()
          end,
        },
        {
          text = ICON.BOOKMARK .. "  " .. _("Reading status"),
          callback = function() self:_showStatusPicker() end,
        },
      },
      {
        needs_link and sync_button or link_button,
        {
          text = ICON.STAR .. "  " .. _("Write a review"),
          callback = function() self.app.review_menu:show() end,
        },
      },
      {
        {
          text = _("Automatic tracking"),
          callback = function() self:_showTrackingMenu() end,
        },
        {
          text = _("Book options"),
          callback = function() self:_showBookOptions() end,
        },
      },
    }
  end
  local management_buttons = {
    {
      { text = _("Connections"), callback = function() self:_showProvidersMenu() end },
      { text = _("Settings"), callback = function() self:_showSettingsMenu() end },
    },
  }
  if not document then
    table.insert(management_buttons, {
      { text = _("About"), callback = function() self:_showAbout() end },
    })
  end
  dialog = View:new {
    document = document,
    progress = progress,
    progress_text = progress_text,
    book_title = title,
    book_author = author,
    sync_details = sync_details,
    book_details = sync_details,
    primary_button = primary_button,
    reading_buttons = reading_buttons,
    management_buttons = management_buttons,
    about_callback = function() self:_showAbout() end,
    close_callback = function()
      if self.home_dialog == dialog then self.home_dialog = nil end
    end,
  }
  self.home_dialog = dialog
  UIManager:show(dialog)
end

function Dashboard:_syncNow()
  local linked = self:_linkedEngines()
  for _index, engine in ipairs(linked) do
    if engine:isActive() and engine.provider.tracks_progress ~= false then
      local dialog = self.home_dialog
      self.app:onShelfSyncUpdateAllProgress(function()
        if dialog and self.home_dialog == dialog then self:show() end
      end)
      return
    end
  end
  UIManager:show(InfoMessage:new {
    text = #linked == 0 and _("Link this book to a service first.")
      or _("No active linked service can sync reading progress."),
    icon = "notice-warning",
  })
end

function Dashboard:_statusItems(selection, parent_menu)
  local items = {}
  for _index, status_id in ipairs({
    STATUS.STATUS.TO_READ, STATUS.STATUS.READING, STATUS.STATUS.FINISHED,
    STATUS.STATUS.PAUSED, STATUS.STATUS.DNF,
  }) do
    table.insert(items, {
      text = _(STATUS.STATUS_NAME[status_id]),
      callback = function()
        self.app:onShelfSyncSetCommonStatus(status_id, function()
          if parent_menu and parent_menu._shelfsync_open then
            parent_menu:updateItems()
          end
        end, selection)
      end,
    })
  end
  return items
end

function Dashboard:_showStatusPicker()
  local document = self.app.ui.document
  if not document then return end
  Trapper:wrap(function()
    local loading
    if NetworkManager:isConnected() then
      for _index, provider in ipairs(PROVIDERS) do
        local engine = self.app.engines[provider.key]
        if self.app.ui.document ~= document then break end
        if engine:isActive() and engine.settings:bookLinked() then
          if not loading then
            loading = InfoMessage:new { text = _("Checking reading statuses…") }
            UIManager:show(loading)
          end
          local current = engine.settings:readBookSettings(document.file)
          local book = {}
          for key, value in pairs(current or {}) do book[key] = value end
          local previous = engine.state.book_status
          local status, err
          if book and book.book_id then
            local ok
            ok, status, err = pcall(engine.provider.findUserBookFor, engine.provider, book)
            if not ok then err = status end
          else
            err = true
          end
          if self.app.ui.document ~= document then break end
          local linked = engine.settings:readBookSettings(document.file)
          if not err and linked and book and engine.state.book_status == previous
              and tostring(linked.book_id) == tostring(book.book_id)
              and tostring(linked.edition_id) == tostring(book.edition_id) then
            engine.state.book_status = status or {}
            engine.state.locally_finished_book_id = nil
            local pages = status and tonumber(status.page_count)
            if pages and pages > 0 and not (tonumber(linked.pages) and tonumber(linked.pages) > 0) then
              engine.settings:updateBookSetting(document.file, { pages = pages })
            end
          end
        end
      end
    end
    if loading then UIManager:close(loading) end
    if self.app.ui.document == document then
      self:_openStatusPicker()
      self:_promptMissingStatuses(document)
    end
  end)
end

function Dashboard:_promptMissingStatuses(document)
  local targets, labels = {}, {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = self.app.engines[provider.key]
    if engine:isActive() and engine.settings:bookLinked() and StatusMenu.wantsReading(engine, document.file) then
      table.insert(targets, { engine = engine, book_id = engine.settings:readBookSetting(document.file, "book_id") })
      table.insert(labels, _(provider.label))
    end
  end
  if #targets == 0 then return end

  targets[1].engine.dialog_manager:maybeConfirm {
    text = _("These services have no known reading status: ") .. table.concat(labels, ", ")
      .. _(". Check them and mark as Currently Reading if they have no status?"),
    ok_callback = function()
      local failed = {}
      local function updateNext(index)
        local target = targets[index]
        if not target then
          if #failed > 0 then
            UIManager:show(InfoMessage:new { text = _("Could not check reading status on: ") .. table.concat(failed, ", "),
              icon = "notice-warning" })
          end
          return
        end
        local engine = target.engine
        if self.app.ui.document ~= document or not engine:isActive()
            or tostring(engine.settings:readBookSetting(document.file, "book_id")) ~= tostring(target.book_id)
            or not StatusMenu.wantsReading(engine, document.file) then
          return updateNext(index + 1)
        end
        engine.cache:queueReadingIfNoStatus(document.file, function(outcome)
          if not outcome then table.insert(failed, engine.label) end
          if self.menu_dialog and self.menu_dialog._shelfsync_open then self.menu_dialog:updateItems() end
          UIManager:nextTick(function() updateNext(index + 1) end)
        end)
      end
      updateNext(1)
    end,
  }
end

function Dashboard:_openStatusPicker()
  local linked = {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = self.app.engines[provider.key]
    if engine:isActive() and engine.settings:bookLinked() then
      table.insert(linked, provider)
    end
  end
  if #linked == 0 then
    UIManager:show(InfoMessage:new {
      text = _("Link this book to an active service before changing its status."),
      icon = "notice-warning",
    })
    return
  end

  if #linked == 1 then
    local provider = linked[1]
    self:_showMenu(_("Reading status") .. " — " .. _(provider.label), self:_statusItems({ [provider.key] = true }))
    return
  end

  local items = {
    { text = _("All linked services"), sub_item_table_func = function(parent_menu)
        return self:_statusItems(nil, parent_menu)
      end },
    { text = _("Some linked services…"),
      separator = true,
      sub_item_table_func = function(parent_menu)
        local selected = {}
        for _index, provider in ipairs(linked) do selected[provider.key] = true end
        local sub = {}
        for _index, provider in ipairs(linked) do
          table.insert(sub, {
            text = _(provider.label),
            checked_func = function() return selected[provider.key] == true end,
            callback = function() selected[provider.key] = not selected[provider.key] end,
          })
        end
        table.insert(sub, { text = _("Set status on checked services"),
          sub_item_table_func = function() return self:_statusItems(selected, parent_menu) end })
        return sub
      end },
  }
  for _index, provider in ipairs(linked) do
    local engine = self.app.engines[provider.key]
    local selection = { [provider.key] = true }
    table.insert(items, {
      text = _(provider.label),
      mandatory_func = function() return engineStatusName(engine) end,
      mandatory_dim = true,
      sub_item_table_func = function(parent_menu)
        return self:_statusItems(selection, parent_menu)
      end,
    })
  end
  self:_showMenu(_("Reading status"), items)
end

function Dashboard:_showLinkPicker()
  self:_closeHome()
  self.app.manual_link_dialog:show(nil, nil, function() self:show() end)
end

function Dashboard:_showProvidersMenu()
  self:_showMenu(_("Connections"), DashboardMenus.connections(self.app))
end

function Dashboard:_showTrackingMenu()
  if #self:_linkedEngines() == 0 then
    UIManager:show(InfoMessage:new { text = _("Link this book to a service first."), icon = "notice-warning" })
    return
  end
  self:_showMenu(_("Automatic tracking"), DashboardMenus.tracking(self.app))
end

function Dashboard:_showBookOptions()
  self:_showMenu(_("Book options"), DashboardMenus.bookOptions(self.app))
end

function Dashboard:_showSettingsMenu()
  self:_showMenu(_("ShelfSync settings"), DashboardMenus.settings(self.app))
end

function Dashboard:_showAbout()
  local Font = require("ui/font")
  local Github = require("shelfsync/lib/common/github")
  local VERSION = require("shelfsync_version")

  local info = Github:fetchVersionInfo()
  local version = table.concat(VERSION, ".")
  local latest = ""
  if info and info.plugin_version and Github:isNewer(info.plugin_version) then
    latest = " (latest v" .. info.plugin_version .. ")"
  end

  UIManager:show(InfoMessage:new {
    text = [[
ShelfSync plugin
v]] .. version .. latest .. [[

Synchronizes reading progress, notes, and status to The StoryGraph, Hardcover, Goodreads, Fable, Pagebound, and/or LibraryThing.

Project:
github.com/Lyfts/ShelfSync]],
    face = Font:getFace("cfont", 18),
    show_icon = false,
  })
end

function Dashboard:_showMenu(title, item_table)
  self:_closeHome()

  local Menu = require("ui/widget/menu")
  local function fillMenuItemText(items)
    for _index, item in ipairs(items or {}) do
      if not item._shelfsync_prepared then
        local original_text, original_func = item.text, item.text_func
        item._shelfsync_original_mandatory = item.mandatory
        item._shelfsync_original_mandatory_dim = item.mandatory_dim
        if item.checked_func then
          item.text_func = function()
            local label = original_func and original_func() or original_text or ""
            return (item.checked_func() and ICON.CHECKBOX_CHECKED or ICON.CHECKBOX_UNCHECKED) .. "  " .. label
          end
        end
        item._shelfsync_prepared = true
      end
      if item.text_func then
        item.text = item.text_func()
      end
      if item.enabled_func and not item.enabled_func() then
        item.mandatory = item.unavailable_reason_func and item.unavailable_reason_func() or _("Unavailable")
        item.mandatory_dim = true
      elseif item.mandatory_func then
        item.mandatory = item.mandatory_func()
        if item.mandatory_dim == nil then
          item.mandatory_dim = true
        end
      elseif item.enabled_func then
        item.mandatory = item._shelfsync_original_mandatory
        item.mandatory_dim = item._shelfsync_original_mandatory_dim
      end
    end
  end
  fillMenuItemText(item_table)

  local menu
  menu = Menu:new {
    title = title,
    items_per_page = 10,
    items_font_size = 22,
    item_table = item_table,
    onMenuSelect = function(menu_instance, item)
      if item.enabled == false or (item.enabled_func and not item.enabled_func(menu_instance)) then
        return true
      end
      Trapper:wrap(function()
        if item.sub_item_table_func then
          item.sub_item_table = item.sub_item_table_func(menu_instance)
        end
        if self.menu_dialog ~= menu_instance then return end
        fillMenuItemText(item.sub_item_table)
        Menu.onMenuSelect(menu_instance, item)
      end)
      return true
    end,
    onMenuChoice = function(menu_instance, item)
      if item.callback then
        item.callback(menu_instance)
        menu_instance:updateItems()
      end
      return true
    end,
    updateItems = function(menu_instance, ...)
      fillMenuItemText(menu_instance.item_table)
      return Menu.updateItems(menu_instance, ...)
    end,
    onMenuHold = function(menu_instance, item)
      if item.hold_callback and (not item.enabled_func or item.enabled_func(menu_instance)) then
        item.hold_callback(menu_instance)
      end
      return true
    end,
    onCloseAllMenus = function(menu_instance)
      menu_instance._shelfsync_open = false
      UIManager:close(menu_instance)
      if self.menu_dialog == menu_instance then self.menu_dialog = nil end
      self:show()
      return true
    end,
  }
  menu._shelfsync_open = true
  self.menu_dialog = menu
  UIManager:show(menu)
end

return Dashboard
