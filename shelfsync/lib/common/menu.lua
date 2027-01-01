-- Settings shared across every provider (progress tracking, wifi-on-demand,
-- confirmation prompts, note location info, verbose logging, and plugin
-- update checks), surfaced once under the top-level
-- ShelfSync > Common settings menu instead of being configured separately
-- per service. `settings` is the shared plugin_settings instance (see
-- ShelfSyncApp:init/base_settings.lua's SHARED_KEYS), and `app` is the
-- ShelfSyncApp instance, needed to (re)start/cancel both engines' pending
-- updates when a version-block override changes.
local Device = require("device")
local _ = require("gettext")

local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")

local ICON = require("shelfsync/lib/common/constants/icons")
local SETTING = require("shelfsync/lib/common/constants/settings")

local CommonMenu = {}
CommonMenu.__index = CommonMenu

function CommonMenu:new(o)
  return setmetatable(o or {}, self)
end

function CommonMenu:getTrackingSubMenuItems()
  -- These interval settings have no effect while session-end syncing is on.
  local function trackingEnabled()
    return not self.settings:syncOnSessionEnd()
  end

  return {
    {
      text = _("Auto sync by edition pages"),
      checked_func = function()
        return self.settings:syncByRemotePages()
      end,
      callback = function()
        local setting = self.settings:syncByRemotePages()
        self.settings:updateSetting(SETTING.SHARED.SYNC_BY_REMOTE_PAGES, not setting)
      end,
    },
    {
      text = _("Always track progress by default"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.ALWAYS_SYNC) ~= false
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.ALWAYS_SYNC) ~= false
        self.settings:updateSetting(SETTING.SHARED.ALWAYS_SYNC, not setting)
      end,
    },
    {
      text = _("Sync immediately when opening a book"),
      checked_func = function()
        return self.settings:syncOnOpen()
      end,
      enabled_func = trackingEnabled,
      callback = function()
        local setting = self.settings:syncOnOpen()
        self.settings:updateSetting(SETTING.SHARED.SYNC_ON_OPEN, not setting)
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Try syncing progress as soon as a book is opened, rather than waiting for the first page turn or tracking interval.

Disable this if you'd rather sync only follow the usual periodic/threshold pattern below.]],
        })
      end,
    },
    {
      text = _("Sync only when a reading session ends"),
      checked_func = function()
        return self.settings:syncOnSessionEnd()
      end,
      callback = function(menu_instance)
        self.settings:updateSetting(SETTING.SHARED.SYNC_ON_SESSION_END,
          not self.settings:syncOnSessionEnd())
        -- Refresh the neighbouring items' enabled_func as soon as the toggle
        -- changes, so the tracking settings grey out without leaving the menu.
        if menu_instance and menu_instance.updateItems then
          menu_instance:updateItems()
        end
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = _([[Record just one progress update per reading session, with your final position, instead of updating at each time, percentage or page threshold.

The update is sent when you close the book or put the device to sleep. There's no minimum to reach: progress is recorded whenever it has moved on since the last sync, even by a few pages. Nothing is sent if it hasn't changed, so there are no duplicate or zero-progress entries. "Sync immediately when opening a book" has no effect while this is on.]]),
        })
      end,
      separator = true
    },
    {
      text = _("Update periodically"),
      radio = true,
      checked_func = function()
        return self.settings:trackByTime()
      end,
      enabled_func = trackingEnabled,
      callback = function()
        self.settings:setTrackMethod(SETTING.TRACK.FREQUENCY)
      end
    },
    {
      text = _("Track frequency"),
      mandatory_func = function()
        return self.settings:trackFrequency() .. " " .. _("min")
      end,
      mandatory_dim = true,
      enabled_func = function()
        return trackingEnabled() and self.settings:trackByTime()
      end,
      callback = function(menu_instance)
        local spinner = SpinWidget:new {
          value = self.settings:trackFrequency(),
          value_min = 1,
          value_max = 120,
          value_step = 1,
          value_hold_step = 6,
          ok_text = _("Save"),
          title_text = _("Set track frequency"),
          callback = function(spin)
            self.settings:updateSetting(SETTING.SHARED.TRACK_FREQUENCY, spin.value)
            menu_instance:updateItems()
          end
        }

        UIManager:show(spinner)
      end,
      keep_menu_open = true
    },
    {
      text = _("Update by progress"),
      radio = true,
      checked_func = function()
        return self.settings:trackMethod() == SETTING.TRACK.PROGRESS
      end,
      enabled_func = trackingEnabled,
      callback = function()
        self.settings:setTrackMethod(SETTING.TRACK.PROGRESS)
      end
    },
    {
      text = _("Progress interval"),
      mandatory_func = function()
        return self.settings:trackPercentageInterval() .. "%"
      end,
      mandatory_dim = true,
      enabled_func = function()
        return trackingEnabled() and self.settings:trackByProgress()
      end,
      callback = function(menu_instance)
        local spinner = SpinWidget:new {
          value = self.settings:trackPercentageInterval(),
          value_min = 1,
          value_max = 50,
          value_step = 1,
          value_hold_step = 10,
          ok_text = _("Save"),
          title_text = _("Set track progress"),
          callback = function(spin)
            self.settings:changeTrackPercentageInterval(spin.value)
            menu_instance:updateItems()
          end
        }

        UIManager:show(spinner)
      end,
      keep_menu_open = true
    },
    {
      text = _("Update by edition pages"),
      radio = true,
      checked_func = function()
        return self.settings:trackMethod() == SETTING.TRACK.PAGES
      end,
      enabled_func = trackingEnabled,
      callback = function()
        self.settings:setTrackMethod(SETTING.TRACK.PAGES)
      end
    },
    {
      text = _("Edition page interval"),
      mandatory_func = function()
        if self.settings:trackMethod() == SETTING.TRACK.PAGES and not self.settings:trackByPages() then
          return _("Fallback: %")
        end
        return self.settings:trackPageStep() .. " " .. _("pages")
      end,
      mandatory_dim = true,
      enabled_func = function()
        return trackingEnabled() and self.settings:trackByPages()
      end,
      callback = function(menu_instance)
        local spinner = SpinWidget:new {
          value = self.settings:trackPageStep(),
          value_min = 1,
          value_max = 500,
          value_step = 1,
          value_hold_step = 10,
          ok_text = _("Save"),
          title_text = _("Set track pages"),
          callback = function(spin)
            self.settings:updateSetting(SETTING.SHARED.TRACK_PAGE_STEP, spin.value)
            menu_instance:updateItems()
          end
        }

        UIManager:show(spinner)
      end,
      keep_menu_open = true
    },
  }
end

function CommonMenu:getAutoLinkSubMenuItems()
  return {
    {
      text = _("Automatically link by provider identifier"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.LINK_BY_IDENTIFIER) ~= false
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.LINK_BY_IDENTIFIER) ~= false
        self.settings:updateSetting(SETTING.SHARED.LINK_BY_IDENTIFIER, not setting)
      end
    },
    {
      text = _("Automatically link by ISBN"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.LINK_BY_ISBN) ~= false
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.LINK_BY_ISBN) ~= false
        self.settings:updateSetting(SETTING.SHARED.LINK_BY_ISBN, not setting)
      end
    },
    {
      text = _("Automatically link by title and author"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.LINK_BY_TITLE) ~= false
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.LINK_BY_TITLE) ~= false
        self.settings:updateSetting(SETTING.SHARED.LINK_BY_TITLE, not setting)
      end,
      separator = true,
    },
    {
      text = _("Never link automatically"),
      mandatory_func = function()
        local types = self.settings:autolinkSkipTypes()
        return #types > 0 and table.concat(types, ", ") or _("none")
      end,
      mandatory_dim = true,
      help_text = _("File types (e.g. cbz, cbr for manga and comics) that are never linked automatically, by any method. They can still be linked by hand with \"Link book\"."),
      keep_menu_open = true,
      callback = function(menu_instance)
        local InputDialog = require("ui/widget/inputdialog")
        local dialog
        dialog = InputDialog:new {
          title = _("Never link these file types automatically"),
          input = table.concat(self.settings:autolinkSkipTypes(), ", "),
          input_hint = "cbz, cbr, cb7",
          description = _("File extensions, separated by commas. Leave empty to link every file type."),
          buttons = {
            {
              {
                text = _("Cancel"),
                id = "close",
                callback = function()
                  UIManager:close(dialog)
                end,
              },
              {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                  self.settings:setAutolinkSkipTypes(dialog:getInputText())
                  UIManager:close(dialog)
                  menu_instance:updateItems()
                end,
              },
            },
          },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
      end,
    },
  }
end

function CommonMenu:getUpdateSubMenuItems()
  return {
    {
      text = _("Ignore version blocks"),
      checked_func = function()
        return self.settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) == true
      end,
      callback = function(menu_instance)
        local setting = self.settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) == true
        local new_setting = not setting
        self.settings:updateSetting(SETTING.IGNORE_VERSION_BLOCK, new_setting)

        if new_setting then
          UIManager:show(Notification:new {
            text = _("ShelfSync: Version block ignored. Sync enabled."),
            timeout = 5
          })
          self.app:startReadCache()
        else
          UIManager:show(Notification:new {
            text = _("ShelfSync: Version block active. Sync disabled."),
            timeout = 5
          })
          self.app:cancelPendingUpdates()
        end
        menu_instance:updateItems()
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Bypass mandatory update requirements. Use at your own risk as older versions may break sync or cause errors if the StoryGraph/Hardcover API changes.]],
        })
      end
    },
    {
      text = _("Show version alert dialog"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHOW_VERSION_DIALOG) ~= false
      end,
      callback = function(menu_instance)
        local setting = self.settings:readSetting(SETTING.SHOW_VERSION_DIALOG) ~= false
        self.settings:updateSetting(SETTING.SHOW_VERSION_DIALOG, not setting)
        menu_instance:updateItems()
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Show a popup dialog when a mandatory update is required. If disabled, the plugin will silently stop working until updated.]],
        })
      end
    },
    {
      text = _("Version check frequency"),
      callback = function(menu_instance)
        local current = self.settings:readSetting(SETTING.VERSION_CHECK_INTERVAL) or 1
        if type(current) == "table" then current = 1 end
        local spinner = SpinWidget:new {
          value = current,
          value_min = 1,
          value_max = 30,
          value_step = 1,
          value_hold_step = 7,
          unit = _("day(s)"),
          ok_text = _("Save"),
          title_text = _("Set version check frequency"),
          callback = function(spin)
            self.settings:updateSetting(SETTING.VERSION_CHECK_INTERVAL, spin.value)
            menu_instance:updateItems()
          end,
        }
        UIManager:show(spinner)
      end,
      keep_menu_open = true,
      mandatory_func = function()
        local current = self.settings:readSetting(SETTING.VERSION_CHECK_INTERVAL) or 1
        if type(current) == "table" then current = 1 end
        return current .. " " .. _("day(s)")
      end,
      mandatory_dim = true,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[How often to check for mandatory updates. Default is 1 day.]],
        })
      end
    },
  }
end

function CommonMenu:getSubMenuItems()
  return {
    {
      text = ICON.REFRESH .. "  " .. _("Progress tracking settings"),
      sub_item_table_func = function()
        return self:getTrackingSubMenuItems()
      end,
    },
    {
      text = ICON.LINK .. "  " .. _("Auto Book Link"),
      separator = true,
      sub_item_table_func = function()
        return self:getAutoLinkSubMenuItems()
      end,
    },
    {
      text = _("Enable wifi on demand"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI) == true
      end,
      enabled_func = function()
        return Device:hasWifiRestore()
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.ENABLE_WIFI) == true
        self.settings:updateSetting(SETTING.SHARED.ENABLE_WIFI, not setting)
      end
    },
    {
      text = _("Confirm changes to book read status"),
      checked_func = function()
        return self.settings:menuConfirm()
      end,
      callback = function()
        local setting = self.settings:menuConfirm() == true
        self.settings:setMenuConfirm(not setting)
      end
    },
    {
      text = _("Include location info in regular notes"),
      checked_func = function()
        return self.settings:readSetting(SETTING.SHARED.INCLUDE_LOCATION_IN_NOTES) == true
      end,
      callback = function()
        local setting = self.settings:readSetting(SETTING.SHARED.INCLUDE_LOCATION_IN_NOTES) == true
        self.settings:updateSetting(SETTING.SHARED.INCLUDE_LOCATION_IN_NOTES, not setting)
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Automatically append Chapter, Page, and % info to your regular notes.

Quotes always include this info.]],
        })
      end,
    },
    {
      text = _("Verbose logging"),
      checked_func = function()
        return self.settings:verboseLogging()
      end,
      callback = function()
        local setting = self.settings:verboseLogging()
        self.settings:updateSetting(SETTING.SHARED.VERBOSE_LOGGING, not setting)
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = [[Log extra detail useful for diagnosing sync issues to KOReader's log file.

Off by default since it can be noisy; only worth enabling while troubleshooting.]],
        })
      end,
      separator = true
    },
    {
      text = ICON.COG .. "  " .. _("Plugin Updates"),
      sub_item_table_func = function()
        return self:getUpdateSubMenuItems()
      end,
    },
  }
end

return CommonMenu
