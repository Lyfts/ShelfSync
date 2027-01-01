local _ = require("gettext")
local InfoMessage = require("ui/widget/infomessage")
local NetworkManager = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local ICON = require("shelfsync/lib/common/constants/icons")
local PROVIDERS = require("shelfsync/lib/common/constants/providers")
local StatusMessage = require("shelfsync/lib/common/ui/status_message")

local Menus = {}

local function countAvailable(items)
  local count = 0
  for _index, item in ipairs(items) do
    if item.enabled_func and item.enabled_func() then
      count = count + 1
    end
  end
  return count
end

local function unavailableReason(engine)
  if not engine.settings:providerEnabled() then return _("Enable under Connections") end
  if not engine.api:hasCredential() then return _("Sign in under Connections") end
  if not engine:isActive() then return _("Service unavailable; check account settings or update ShelfSync") end
  if not engine.settings:bookLinked() then return _("Link this book first") end
end

function Menus.connections(app)
  local items = {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = app.engines[provider.key]
    table.insert(items, {
      text = _(provider.label),
      mandatory_func = function()
        if not engine.settings:providerEnabled() then return _("Disabled") end
        return engine.api:hasCredential() and _("Connected") or _("Sign in")
      end,
      mandatory_dim = true,
      sub_item_table_func = function()
        local sub = {
          {
            text = _("Enable ") .. _(provider.label),
            checked_func = function() return engine.settings:providerEnabled() end,
            callback = function() engine.settings:setProviderEnabled(not engine.settings:providerEnabled()) end,
            separator = true,
          },
        }
        for _item_index, account_item in ipairs(provider.account_ui.items(engine)) do
          table.insert(sub, account_item)
        end
        return sub
      end,
    })
  end
  return items
end

function Menus.tracking(app)
  local items = {
    {
      text = _("Enable tracking for all linked services"),
      callback = function()
        for _index, provider in ipairs(PROVIDERS) do
          local engine = app.engines[provider.key]
          if engine:isActive() and engine.settings:bookLinked() then engine.settings:setSync(true) end
        end
      end,
    },
    {
      text = _("Disable tracking for all linked services"),
      separator = true,
      callback = function()
        for _index, provider in ipairs(PROVIDERS) do
          local engine = app.engines[provider.key]
          if engine:isActive() and engine.settings:bookLinked() then engine.settings:setSync(false) end
        end
      end,
    },
  }
  for _index, provider in ipairs(PROVIDERS) do
    local engine = app.engines[provider.key]
    table.insert(items, {
      text = _(provider.label),
      enabled_func = function() return engine:isActive() and engine.settings:bookLinked() end,
      unavailable_reason_func = function() return unavailableReason(engine) end,
      checked_func = function() return engine.settings:bookLinked() and engine.settings:syncEnabled() end,
      callback = function() engine.settings:setSync(not engine.settings:syncEnabled()) end,
      help_text = provider.key == "librarything"
        and _("LibraryThing doesn't track reading progress; this only marks the book Read when you finish it.")
        or nil,
    })
  end
  return items
end

function Menus.bookOptions(app)
  local exceptions, editions, positions = {}, {}, {}
  local selected = {}
  for _index, provider in ipairs(PROVIDERS) do
    local engine = app.engines[provider.key]
    local available = function() return engine:isActive() and engine.settings:bookLinked() end
    if provider.book_actions and #provider.book_actions.items(engine) > 0 then
      table.insert(exceptions, {
        text = _(provider.label),
        enabled_func = available,
        unavailable_reason_func = function() return unavailableReason(engine) end,
        sub_item_table_func = function()
          if NetworkManager:isConnected() then
            engine.cache:cacheUserBook()
          end
          return provider.book_actions.items(engine)
        end,
      })
    end
    if provider.key ~= "librarything" and provider.key ~= "goodreads" then
      table.insert(positions, {
        text = _(provider.label), enabled_func = available,
        unavailable_reason_func = function() return unavailableReason(engine) end,
        callback = function(menu)
          engine:onPullPosition(function()
            if menu and menu._shelfsync_open ~= false then
              menu._shelfsync_open = false
              UIManager:close(menu)
              if app.dashboard and app.dashboard.menu_dialog == menu then
                app.dashboard.menu_dialog = nil
              end
            end
          end)
        end,
      })
    end
    if provider.key == "storygraph" or provider.key == "hardcover" then
      table.insert(editions, {
        text = _(provider.label), enabled_func = available,
        unavailable_reason_func = function() return unavailableReason(engine) end,
        mandatory_func = function()
          return engine.settings:getLinkedEditionFormat()
            or (engine.settings:getLinkedEditionId() and _("physical book"))
            or nil
        end,
        mandatory_dim = true,
        callback = function(menu)
          if provider.key == "storygraph" then
            engine.provider:showChangeEditionDialog(function() menu:updateItems() end)
          else
            local edition_results = engine.api:findEditions(engine.settings:getLinkedBookId(), engine.user:getId())
            engine.dialog_manager:buildSearchDialog(_("Select edition"), edition_results,
              { edition_id = engine.settings:getLinkedEditionId() }, function(book)
                engine.provider:linkBookManually(book)
                menu:updateItems()
              end)
          end
        end,
        keep_menu_open = true,
      })
    end
  end
  local function countActiveLinked()
    local count = 0
    for _index, provider in ipairs(PROVIDERS) do
      local engine = app.engines[provider.key]
      if engine:isActive() and engine.settings:bookLinked() then
        count = count + 1
      end
    end
    return count
  end
  return {
    {
      text = ICON.TRASH .. "  " .. _("Remove reading status from services"),
      mandatory_func = function()
        return string.format(_("%d available"), countActiveLinked())
      end,
      mandatory_dim = true,
      sub_item_table_func = function()
      local items = {}
      for _index, provider in ipairs(PROVIDERS) do
        local engine = app.engines[provider.key]
        table.insert(items, {
          text = _(provider.label),
          enabled_func = function() return engine:isActive() and engine.settings:bookLinked() end,
          unavailable_reason_func = function() return unavailableReason(engine) end,
          checked_func = function() return selected[provider.key] == true end,
          callback = function() selected[provider.key] = not selected[provider.key] end,
          help_text = provider.key == "librarything"
            and _("Removes the book's reading status from LibraryThing; the book stays in your library with its reading dates.")
            or nil,
        })
      end
      if #items > 0 then
        items[#items].separator = true
      end
      table.insert(items, {
        text = ICON.TRASH .. "  " .. _("Remove from selected services"),
        callback = function(menu)
          local document, targets, labels = app.ui.document, {}, {}
          local item_table = menu and menu.item_table
          if not document then return end
          for _index, provider in ipairs(PROVIDERS) do
            local engine = app.engines[provider.key]
            if selected[provider.key] and engine:isActive() and engine.settings:bookLinked() then
              table.insert(targets, {
                engine = engine,
                key = provider.key,
                book_id = engine.settings:readBookSetting(document.file, "book_id"),
              })
              table.insert(labels, engine.label)
            end
          end
          if #targets == 0 then
            UIManager:show(InfoMessage:new { text = _("Select at least one linked service.") })
            return
          end
          targets[1].engine.dialog_manager:maybeConfirm({
            text = _("Remove this book's reading status from ") .. table.concat(labels, ", ")
              .. _("? The local links will remain."),
            ok_callback = function()
              local succeeded, failed = {}, {}
              local function nextTarget(index)
                local target = targets[index]
                if not target then
                  local messages = {}
                  if #succeeded > 0 then
                    table.insert(messages, _("Removed from: ") .. table.concat(succeeded, ", "))
                  end
                  if #failed > 0 then
                    table.insert(messages, _("Could not remove from: ") .. table.concat(failed, ", "))
                  end
                  if menu and menu._shelfsync_open and menu.item_table == item_table then menu:updateItems() end
                  UIManager:show(InfoMessage:new { text = table.concat(messages, "\n"),
                    icon = #failed > 0 and "notice-warning" or nil })
                  return
                end
                local engine = target.engine
                if tostring(engine.settings:readBookSetting(document.file, "book_id")) ~= tostring(target.book_id) then
                  table.insert(failed, engine.label)
                  return nextTarget(index + 1)
                end
                engine.cache:queueBookRemoval(document.file, function(ok, reason)
                  StatusMessage.result(engine.label, ok and _("Status removed.") or (_("Status could not be removed")
                    .. (reason and (" (" .. tostring(reason) .. ")") or "")), not ok)
                  table.insert(ok and succeeded or failed, engine.label .. (not ok and reason and (" (" .. tostring(reason) .. ")") or ""))
                  if ok then selected[target.key] = nil end
                  UIManager:nextTick(function() nextTarget(index + 1) end)
                end, true)
              end
              nextTarget(1)
            end,
          })
        end,
      })
      return items
    end },
    {
      text = ICON.OPEN_BOOK .. "  " .. _("Change edition"),
      mandatory_func = function()
        return string.format(_("%d available"), countAvailable(editions))
      end,
      mandatory_dim = true,
      sub_item_table = editions,
    },
    {
      text = ICON.BOOKMARK .. "  " .. _("Jump to a service's position"),
      mandatory_func = function()
        return string.format(_("%d available"), countAvailable(positions))
      end,
      mandatory_dim = true,
      sub_item_table = positions,
    },
    {
      text = ICON.SLIDERS .. "  " .. _("Service-specific book actions"),
      mandatory_func = function()
        return string.format(_("%d available"), countAvailable(exceptions))
      end,
      mandatory_dim = true,
      sub_item_table = exceptions,
    },
  }
end

function Menus.settings(app)
  local items = app.common_menu:getSubMenuItems()
  local librarything = app.engines.librarything
  local librarything_account = require("shelfsync/lib/librarything/account_ui")
  local hardcover = app.engines.hardcover
  local options = {
    { text = _("LibraryThing read collection"),
      mandatory_func = function()
        local col = librarything.api:readCollection()
        return col and col.name or nil
      end,
      mandatory_dim = true,
      help_text = _("The LibraryThing collection a finished book is moved to."),
      sub_item_table_func = function()
        return librarything_account.getReadCollectionItems(librarything)
      end },
    { text = _("LibraryThing book source"),
      mandatory_func = function()
        local src = librarything.api:addSource()
        return src and src.name or _("don't search")
      end,
      mandatory_dim = true,
      help_text = _("External catalog to search when a book isn't on LibraryThing yet."),
      sub_item_table_func = function()
        return librarything_account.getAddSourceItems(librarything)
      end },
    { text = _("Hardcover: Suggest a book"), enabled_func = function() return hardcover:isActive() end,
      callback = function() hardcover.provider:showRandomBookDialog() end },
  }
  table.insert(items, { text = ICON.SLIDERS .. "  " .. _("Service-specific options"), sub_item_table = options })
  return items
end

return Menus
