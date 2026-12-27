local _ = require("gettext")
local math = require("math")

local T = require("ffi/util").template

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")

local InfoMessage = require("ui/widget/infomessage")

local _t = require("shelfsync/lib/common/table_util")

local PAGEBOUND = require("shelfsync/lib/pagebound/constants")
local StatusMenu = require("shelfsync/lib/common/status_menu")
local ICON = require("shelfsync/lib/common/constants/icons")
local SETTING = require("shelfsync/lib/common/constants/settings")

local PageboundMenu = {}
PageboundMenu.__index = PageboundMenu

function PageboundMenu:new(o)
  return setmetatable(o or {
    enabled = true
  }, self)
end

function PageboundMenu:isActive()
  return self.settings:providerEnabled()
    and self.api:hasCredential()
    and (self.enabled or self.settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) == true)
end

function PageboundMenu:trackingDisabledReason()
  if not self.settings:providerEnabled() then
    return _("enable Pagebound first")
  end
  if not self.api:hasCredential() then
    return _("log in first")
  end
  if not self.enabled and self.settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) ~= true then
    return _("update ShelfSync to continue")
  end
  if not self.settings:bookLinked() then
    return _("link this book first")
  end
  return nil
end

function PageboundMenu:mainMenu()
  return {
    enabled_func = function()
      return true
    end,
    text_func = function()
      return self.settings:bookLinked() and _("Pagebound: " .. ICON.LINK) or _("Pagebound")
    end,
    sub_item_table_func = function()
      local has_book = self.ui.document and true or false
      return self:getSubMenuItems(has_book)
    end,
  }
end

function PageboundMenu:getSubMenuItems(book_view)
  local menu_items = {
    {
      text = _("Enabled"),
      checked_func = function()
        return self.settings:providerEnabled()
      end,
      callback = function()
        self.settings:setProviderEnabled(not self.settings:providerEnabled())
      end,
      separator = true,
    },
    book_view and {
      text_func = function()
        if self.settings:bookLinked() then
          return self.pagebound:getLinkedBookLabel()
        else
          return _("Link book")
        end
      end,
      enabled_func = function()
        return self:isActive()
      end,
      hold_callback = function(menu_instance)
        if self.settings:bookLinked() then
          self.settings:updateBookSetting(
            self.ui.document.file,
            {
              _delete = { 'book_id', 'book_uuid', 'pages', 'title', 'link_method' }
            }
          )

          menu_instance:updateItems()
        end
      end,
      keep_menu_open = true,
      callback = function(menu_instance)
        if not self:isActive() then
          return
        end

        local force_search = self.settings:bookLinked()

        self.pagebound:showLinkBookDialog(force_search, function()
          menu_instance:updateItems()
        end)
      end,
      separator = true
    },
    book_view and {
      text_func = function()
        local reason = self:trackingDisabledReason()
        if reason then
          return T(_("Automatically track progress (%1)"), reason)
        end
        return _("Automatically track progress")
      end,
      checked_func = function()
        return self.settings:syncEnabled()
      end,
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
      end,
      callback = function()
        local sync = not self.settings:syncEnabled()
        self.settings:setSync(sync)
      end,
    },
    book_view and {
      text = _("Update status"),
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
      end,
      sub_item_table_func = function()
        return StatusMenu.subItems(self, PAGEBOUND.STATUS_NAME)
      end,
      separator = true
    },
    book_view and {
      text = _("Jump to linked book position"),
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
      end,
      callback = function()
        UIManager:broadcastEvent(Event:new("PageboundPullPosition"))
      end,
      separator = true
    },
    {
      text = _("Account"),
      sub_item_table_func = function()
        return self:getAuthSubMenuItems()
      end,
    },
  }
  return _t.filter(menu_items, function(v)
    return v
  end)
end

-- Builds a radio menu item that marks the current book with `status_id` on
-- Pagebound (after confirmation), used for every entry in the status list below
-- except "Remove", which has no status_id of its own to set. Pagebound uses
-- its own current/interested/finished/paused/dnf status strings.
function PageboundMenu:_statusMenuItem(icon, status_id)
  return {
    text = _(icon .. " " .. PAGEBOUND.STATUS_NAME[status_id]),
    checked_func = function()
      return self.state.book_status.status_id == status_id
    end,
    callback = function(menu_instance)
      -- Only refreshed if it's still showing once the change is done.
      local item_table = menu_instance.item_table
      self.dialog_manager:maybeConfirm({
        text = ("Mark book as %s?"):format(PAGEBOUND.STATUS_NAME[status_id]),
        ok_callback = function()
          self.cache:queueBookStatus(self.ui.document.file, status_id, function(saved, wifi_error)
            self.dialog_manager:showStatusResult(saved,
              ("Marked as %s"):format(PAGEBOUND.STATUS_NAME[status_id]),
              "Book status could not be updated", wifi_error)
            if menu_instance.item_table == item_table then
              menu_instance.item_table = self:getStatusSubMenuItems()
              menu_instance:updateItems()
            end
          end, true)
        end,
        no_confirm_callback = function()
          menu_instance:updateItems()
        end
      })
    end,
    radio = true
  }
end

function PageboundMenu:getStatusSubMenuItems()
  local items = {
    self:_statusMenuItem(ICON.BOOKMARK, PAGEBOUND.STATUS.TO_READ),
    self:_statusMenuItem(ICON.OPEN_BOOK, PAGEBOUND.STATUS.READING),
    self:_statusMenuItem(ICON.CHECKMARK, PAGEBOUND.STATUS.FINISHED),
    self:_statusMenuItem(ICON.PAUSE, PAGEBOUND.STATUS.PAUSED),
    self:_statusMenuItem(ICON.STOP_CIRCLE, PAGEBOUND.STATUS.DNF),
    {
      text = _(ICON.TRASH .. " Remove"),
      enabled_func = function()
        return self:isActive() and self.state.book_status.status_id ~= nil
      end,
      callback = function(menu_instance)
        -- Only refreshed if it's still showing once the change is done.
        local item_table = menu_instance.item_table
        self.dialog_manager:maybeConfirm({
          text = "Remove current book status?",
          ok_callback = function()
            self.cache:queueBookRemoval(self.ui.document.file, function(removed, wifi_error)
              self.dialog_manager:showStatusResult(removed, "Book status removed",
                "Book status could not be removed", wifi_error)
              if removed and menu_instance.item_table == item_table then
                menu_instance.item_table = self:getStatusSubMenuItems()
                menu_instance:updateItems()
              end
            end, true)
          end
        })
      end,
      keep_menu_open = true,
    },
  }

  local status = self.state.book_status.status_id

  -- Progress updates are available only during an active reading session.
  if status == PAGEBOUND.STATUS.READING then
    table.insert(items, {
      text_func = function()
        local current_page = self.ui:getCurrentPage()
        local total_pages = self.ui.document:getPageCount()
        local remote_pages = self.settings:pages()
        if self.settings:syncByRemotePages() then
          local mapped_page = self.page_mapper:getMappedPage(current_page, total_pages, remote_pages)
          return T(_("Update progress or add forum note: Page %1 / %2"), mapped_page, remote_pages or "?")
        else
          local current_percent = math.floor((current_page / total_pages) * 100 + 0.5)
          return T(_("Update progress or add forum note: %1%"), current_percent)
        end
      end,
      callback = function()
        local current_page = self.ui:getCurrentPage()
        local remote_percent = self.pagebound:getRemotePercent(self.state.book_status) or 0

        self.dialog_manager:journalEntryForm(
          "",
          self.ui.document,
          current_page,
          self.settings:pages(),
          nil, -- let journalEntryForm handle it based on settings
          remote_percent,
          "note"
        )
      end,
      keep_menu_open = true
    })
  end

  return items
end

function PageboundMenu:getAuthSubMenuItems()
  return {
    {
      text = _("How Pagebound login works"),
      keep_menu_open = true,
      callback = function()
        UIManager:show(InfoMessage:new {
          text = _([[This plugin signs in with your Pagebound email and password through Firebase, then exchanges that session for a Pagebound API token. Firebase refresh tokens renew automatically. Your password is cached on this device -- encrypted at rest where possible -- so the plugin can re-authenticate if the refresh token stops working. If you change your Pagebound password, log in again here; "Log out" clears the credentials cached by this plugin.]]),
        })
      end,
      separator = true,
    },
    {
      text_func = function()
        local email = self.settings:readSetting(SETTING.PAGEBOUND.EMAIL)
        return (email and email ~= "") and _("Saved account: " .. email) or _("Log in")
      end,
      keep_menu_open = true,
      callback = function(menu_instance)
        local MultiInputDialog = require("ui/widget/multiinputdialog")
        local dialog
        dialog = MultiInputDialog:new {
          title = _("Pagebound Login"),
          fields = {
            {
              text = self.settings:readSetting(SETTING.PAGEBOUND.EMAIL) or "",
              hint = _("Email"),
            },
            {
              text = "",
              hint = _("Password"),
              text_type = "password",
            },
          },
          buttons = {
            {
              {
                text = _("Cancel"),
                callback = function()
                  UIManager:close(dialog)
                end,
              },
              {
                text = _("Log in"),
                callback = function()
                  local fields = dialog:getFields()
                  local email, password = fields[1], fields[2]
                  UIManager:close(dialog)

                  Trapper:wrap(function()
                    local info
                    local function showLoginStatus(text)
                      if info then UIManager:close(info) end
                      info = InfoMessage:new { text = text }
                      UIManager:show(info)
                    end

                    showLoginStatus(_("Checking your Pagebound credentials..."))
                    local ok, err = self.api:login(email, password, function(stage)
                      if stage == "pagebound_exchange" then
                        showLoginStatus(_("Connecting to Pagebound (the first connection can take a minute)..."))
                      end
                    end)
                    UIManager:close(info)

                    if ok then
                      menu_instance:updateItems()
                      UIManager:show(InfoMessage:new { text = _("Logged in to Pagebound") })
                    else
                      UIManager:show(InfoMessage:new {
                        text = _("Pagebound login failed: " .. (err or "unknown error")),
                        icon = "notice-warning",
                      })
                    end
                  end)
                end,
              },
            },
          },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
      end,
    },
    {
      text = _("Log out"),
      enabled_func = function()
        return self.api:hasCredential()
      end,
      keep_menu_open = true,
      callback = function(menu_instance)
        self.dialog_manager:maybeConfirm({
          text = _("Log out of Pagebound on this device?"),
          ok_callback = function()
            self.settings:updateSetting(SETTING.PAGEBOUND.EMAIL, "")
            self.settings:updateSetting(SETTING.PAGEBOUND.FIREBASE_ID_TOKEN, "")
            self.settings:updateSetting(SETTING.PAGEBOUND.REFRESH_TOKEN, "")
            self.settings:updateSetting(SETTING.PAGEBOUND.TOKEN_EXPIRES_AT, 0)
            self.settings:updateSetting(SETTING.PAGEBOUND.API_TOKEN, "")
            self.settings:updateSetting(SETTING.PAGEBOUND.PASSWORD_ENC, "")
            self.settings:updateSetting(SETTING.PAGEBOUND.PASSWORD_PLAIN, "")
            menu_instance:updateItems()
          end,
        })
      end,
    },
  }
end

return PageboundMenu
