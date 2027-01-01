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

function Dashboard:_currentBookTitle()
  local document = self.app.ui and self.app.ui.document
  if not document or not document.getProps then return nil end
  local props = document:getProps() or {}
  if type(props.title) == "string" and props.title ~= "" then
    return props.title
  end
  return nil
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
  local author, progress_text, progress, needs_link, has_active_service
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
    has_active_service = false
    for _index, provider in ipairs(PROVIDERS) do
      if self.app.engines[provider.key]:isActive() then
        has_active_service = true
        break
      end
    end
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
    if #names > 0 then
      table.insert(lines, _("Linked: ") .. table.concat(names, ", "))
    elseif not has_active_service then
      table.insert(lines, _("No active services yet. Enable a service and sign in under Connections to get started."))
    else
      table.insert(lines, _("No services linked yet. Link this book to get started; sign in under Connections if needed."))
    end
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
      text = ICON.REFRESH .. "  " .. _("Sync progress"),
      enabled = not needs_link,
      callback = function() self:_syncNow() end,
    }
    local link_button = {
      text = ICON.LINK .. "  " .. _("Link or relink"),
      enabled = true,
      callback = function() self:_showLinkPicker() end,
    }
    if needs_link and not has_active_service then
      primary_button = {
        text = ICON.PLUG .. "  " .. _("Set up connections"),
        callback = function() self:_showProvidersMenu() end,
      }
    elseif needs_link then
      primary_button = {
        text = ICON.LINK .. "  " .. _("Link this book"),
        callback = function() self:_showLinkPicker() end,
      }
    else
      primary_button = sync_button
    end
    reading_buttons = {
      {
        {
          text = ICON.OPEN_BOOK .. "  " .. _("Edit progress"),
          enabled = not needs_link,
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
          enabled = not needs_link,
          callback = function() self:_showStatusPicker() end,
        },
      },
      {
        needs_link and sync_button or link_button,
        {
          text = ICON.STAR .. "  " .. _("Write a review"),
          enabled = not needs_link,
          callback = function() self.app.review_menu:show() end,
        },
      },
      {
        {
          text = ICON.CHECKMARK .. "  " .. _("Automatic tracking"),
          enabled = not needs_link,
          callback = function() self:_showTrackingMenu() end,
        },
        {
          text = ICON.SLIDERS .. "  " .. _("Book options"),
          enabled = not needs_link,
          callback = function() self:_showBookOptions() end,
        },
      },
    }
  end
  local management_buttons = {
    {
      { text = ICON.PLUG .. "  " .. _("Connections"), callback = function() self:_showProvidersMenu() end },
      { text = ICON.COG .. "  " .. _("Settings"), callback = function() self:_showSettingsMenu() end },
    },
  }
  if not document then
    table.insert(management_buttons, {
      { text = ICON.INFO .. "  " .. _("About"), callback = function() self:_showAbout() end },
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

local STATUS_ICONS = {
  [STATUS.STATUS.TO_READ] = ICON.BOOKMARK,
  [STATUS.STATUS.READING] = ICON.OPEN_BOOK,
  [STATUS.STATUS.FINISHED] = ICON.CHECKMARK,
  [STATUS.STATUS.PAUSED] = ICON.PAUSE,
  [STATUS.STATUS.DNF] = ICON.STOP_CIRCLE,
}

local function statusSupportedByKey(provider_key, status_id)
  if status_id == STATUS.STATUS.PAUSED then
    return provider_key ~= "librarything" and provider_key ~= "fable"
  elseif status_id == STATUS.STATUS.DNF then
    return provider_key ~= "librarything"
  end
  return true
end

function Dashboard:_statusItems(selection, parent_menu)
  local targeted = {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = self.app.engines[provider.key]
    if engine:isActive() and engine.settings:bookLinked()
        and (selection == nil or selection[provider.key]) then
      table.insert(targeted, { key = provider.key, engine = engine })
    end
  end
  local target_engine = #targeted == 1 and targeted[1].engine or nil

  local items = {}
  for _index, status_id in ipairs({
    STATUS.STATUS.TO_READ, STATUS.STATUS.READING, STATUS.STATUS.FINISHED,
    STATUS.STATUS.PAUSED, STATUS.STATUS.DNF,
  }) do
    local any_supported = #targeted == 0
    for _target_index, target in ipairs(targeted) do
      if statusSupportedByKey(target.key, status_id) then
        any_supported = true
        break
      end
    end
    if any_supported then
      local icon = STATUS_ICONS[status_id]
      local item = {
        text = (icon and (icon .. "  ") or "") .. _(STATUS.STATUS_NAME[status_id]),
        callback = function()
          self.app:onShelfSyncSetCommonStatus(status_id, function()
            local menu = parent_menu or self.menu_dialog
            if menu and menu._shelfsync_open then
              menu:updateItems()
            end
          end, selection)
        end,
      }
      if target_engine then
        item.radio = true
        item.checked_func = function()
          return target_engine.state.book_status ~= nil
            and target_engine.state.book_status.status_id == status_id
        end
      end
      table.insert(items, item)
    end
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
      local marked, found, failed = {}, {}, {}
      local function updateNext(index)
        local target = targets[index]
        if not target then
          local messages = {}
          if #marked > 0 then
            table.insert(messages, _("Marked as Currently Reading on: ") .. table.concat(marked, ", "))
          end
          if #found > 0 then
            table.insert(messages, _("Already has a status on: ") .. table.concat(found, ", "))
          end
          if #failed > 0 then
            table.insert(messages, _("Could not check reading status on: ") .. table.concat(failed, ", "))
          end
          if #messages > 0 then
            UIManager:show(InfoMessage:new {
              text = table.concat(messages, "\n"),
              icon = #failed > 0 and "notice-warning" or nil,
              timeout = #failed == 0 and 3 or nil,
            })
          end
          return
        end
        local engine = target.engine
        if self.app.ui.document ~= document or not engine:isActive()
            or tostring(engine.settings:readBookSetting(document.file, "book_id")) ~= tostring(target.book_id)
            or not StatusMenu.wantsReading(engine, document.file) then
          return updateNext(index + 1)
        end
        engine.cache:queueReadingIfNoStatus(document.file, function(outcome, err)
          if outcome == "marked" then
            table.insert(marked, engine.label)
          elseif outcome == "found" then
            table.insert(found, engine.label)
          elseif not outcome then
            table.insert(failed, engine.label .. (err and (" (" .. tostring(err) .. ")") or ""))
          end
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
    self:_showMenu(
      _("Reading status") .. " — " .. _(provider.label),
      self:_statusItems({ [provider.key] = true }),
      self:_currentBookTitle()
    )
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
  self:_showMenu(_("Reading status"), items, self:_currentBookTitle())
end

function Dashboard:_showLinkPicker()
  self:_closeHome()
  self.app.manual_link_dialog:show(nil, nil, function() self:show() end)
end

function Dashboard:_showProvidersMenu()
  local connected_count = 0
  for _index, provider in ipairs(PROVIDERS) do
    local engine = self.app.engines[provider.key]
    if engine and engine.settings:providerEnabled() and engine.api:hasCredential() then
      connected_count = connected_count + 1
    end
  end
  self:_showMenu(
    _("Connections"),
    DashboardMenus.connections(self.app),
    string.format(_("%d of %d connected"), connected_count, #PROVIDERS)
  )
end

function Dashboard:_showTrackingMenu()
  if #self:_linkedEngines() == 0 then
    UIManager:show(InfoMessage:new { text = _("Link this book to a service first."), icon = "notice-warning" })
    return
  end
  self:_showMenu(_("Automatic tracking"), DashboardMenus.tracking(self.app), self:_currentBookTitle())
end

function Dashboard:_showBookOptions()
  self:_showMenu(_("Book options"), DashboardMenus.bookOptions(self.app), self:_currentBookTitle())
end

function Dashboard:_showSettingsMenu()
  self:_showMenu(_("ShelfSync settings"), DashboardMenus.settings(self.app), _("ShelfSync"))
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

function Dashboard:_showMenu(title, item_table, subtitle)
  self:_closeHome()

  local Menu = require("ui/widget/menu")
  local function fillMenuItemText(items)
    for _index, item in ipairs(items or {}) do
      if not item._shelfsync_prepared then
        local original_text, original_func = item.text, item.text_func
        item._shelfsync_original_dim = item.dim
        item._shelfsync_original_mandatory = item.mandatory
        item._shelfsync_original_mandatory_dim = item.mandatory_dim
        if item.checked_func then
          local checked_icon = item.radio and ICON.RADIO_CHECKED or ICON.CHECKBOX_CHECKED
          local unchecked_icon = item.radio and ICON.RADIO_UNCHECKED or ICON.CHECKBOX_UNCHECKED
          item.text_func = function()
            local label = original_func and original_func() or original_text or ""
            return (item.checked_func() and checked_icon or unchecked_icon) .. "  " .. label
          end
        end
        item._shelfsync_prepared = true
      end
      if item.text_func then
        item.text = item.text_func()
      end
      local is_disabled = item.enabled == false or (item.enabled_func and not item.enabled_func())
      item.dim = is_disabled and true or item._shelfsync_original_dim
      if item.enabled_func and not item.enabled_func() then
        if item.unavailable_reason_func then
          item.mandatory = item.unavailable_reason_func()
        elseif item.mandatory_func then
          item.mandatory = item.mandatory_func()
        else
          item.mandatory = _("Unavailable")
        end
        item.mandatory_dim = true
      elseif item.mandatory_func then
        item.mandatory = item.mandatory_func()
        if item._shelfsync_original_mandatory_dim ~= nil then
          item.mandatory_dim = item._shelfsync_original_mandatory_dim
        else
          item.mandatory_dim = true
        end
      else
        item.mandatory = item._shelfsync_original_mandatory
        item.mandatory_dim = item._shelfsync_original_mandatory_dim
      end
      local is_submenu = item.sub_item_table ~= nil or item.sub_item_table_func ~= nil
      if is_submenu and not is_disabled then
        if type(item.mandatory) == "string" and item.mandatory ~= "" then
          if not item.mandatory:match("›$") then
            item.mandatory = item.mandatory .. "  ›"
          end
        else
          item.mandatory = "›"
          item.mandatory_dim = true
        end
      end
    end
  end
  fillMenuItemText(item_table)

  local menu
  menu = Menu:new {
    title = title,
    subtitle = subtitle or _("ShelfSync"),
    is_popout = false,
    is_borderless = true,
    items_per_page = 10,
    items_font_size = 20,
    items_mandatory_font_size = 16,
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
        if menu_instance._shelfsync_open ~= false then
          menu_instance:updateItems()
        end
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
      elseif item.help_text then
        UIManager:show(InfoMessage:new { text = item.help_text })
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
