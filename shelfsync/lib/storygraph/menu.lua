local _ = require("gettext")
local math = require("math")

local T = require("ffi/util").template

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")

local InfoMessage = require("ui/widget/infomessage")
local SpinWidget = require("ui/widget/spinwidget")

local _t = require("shelfsync/lib/common/table_util")

local STORYGRAPH = require("shelfsync/lib/storygraph/constants")
local StatusMenu = require("shelfsync/lib/common/status_menu")
local ICON = require("shelfsync/lib/common/constants/icons")
local SETTING = require("shelfsync/lib/common/constants/settings")

-- Falls back to shelfsync_config.lua's legacy cookies, same as api.lua's
-- get_headers(), so the menu doesn't show "(not set)" for a cookie that's
-- actually in use (e.g. carried over from a pre-Settings-menu install).
local config_ok, shelfsync_config = pcall(require, "shelfsync_config")
local legacy_config = (config_ok and shelfsync_config.storygraph) or {}

local StoryGraphMenu = {}
StoryGraphMenu.__index = StoryGraphMenu

function StoryGraphMenu:new(o)
  return setmetatable(o or {
    enabled = true
  }, self)
end

function StoryGraphMenu:isActive()
  return self.settings:providerEnabled()
    and self.api:hasCredential()
    and (self.enabled or self.settings:readSetting(SETTING.IGNORE_VERSION_BLOCK) == true)
end

function StoryGraphMenu:mainMenu()
  return {
    enabled_func = function()
      return true
    end,
    text_func = function()
      return self.settings:bookLinked() and _("StoryGraph: " .. ICON.LINK) or _("StoryGraph")
    end,
    sub_item_table_func = function()
      local has_book = self.ui.document and true or false
      return self:getSubMenuItems(has_book)
    end,
  }
end

function StoryGraphMenu:getSubMenuItems(book_view)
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
          return self.storygraph:getLinkedBookLabel()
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
              _delete = { 'book_id', 'edition_id', 'edition_format', 'pages', 'title', 'link_method' }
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

        self.storygraph:showLinkBookDialog(force_search, function()
          menu_instance:updateItems()
        end)
      end,
    },
    book_view and {
      text_func = function()
        local edition_format = self.settings:getLinkedEditionFormat()
        local title = "Change edition"

        if edition_format then
          title = title .. ": " .. edition_format
        elseif self.settings:getLinkedEditionId() then
          return title .. ": physical book"
        end

        return _(title)
      end,
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
      end,
      callback = function(menu_instance)
        self.storygraph:showChangeEditionDialog(function()
          menu_instance:updateItems()
        end)
      end,
      keep_menu_open = true,
      separator = true
    },
    book_view and {
      text = _("Automatically track progress"),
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
        return StatusMenu.subItems(self, STORYGRAPH.STATUS_NAME)
      end,
      separator = true
    },
    book_view and {
      text = _("Jump to linked book position"),
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
      end,
      callback = function()
        UIManager:broadcastEvent(Event:new("StoryGraphPullPosition"))
      end,
      separator = true
    },

    {
      text = _("Account (Cookies & Tokens)"),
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
-- StoryGraph (after confirmation), used for every entry in the status list
-- below except "Remove", which has no status_id of its own to set.
function StoryGraphMenu:_statusMenuItem(icon, status_id)
  return {
    text = _(icon .. " " .. STORYGRAPH.STATUS_NAME[status_id]),
    checked_func = function()
      return self.state.book_status.status_id == status_id
    end,
    callback = function(menu_instance)
      -- Only refreshed if it's still showing once the change is done.
      local item_table = menu_instance.item_table
      self.dialog_manager:maybeConfirm({
        text = ("Mark book as %s?"):format(STORYGRAPH.STATUS_NAME[status_id]),
        ok_callback = function()
          self.cache:queueBookStatus(self.ui.document.file, status_id, function(saved, wifi_error)
            self.dialog_manager:showStatusResult(saved,
              ("Marked as %s"):format(STORYGRAPH.STATUS_NAME[status_id]),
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

function StoryGraphMenu:getStatusSubMenuItems()
  local items = {
    self:_statusMenuItem(ICON.BOOKMARK, STORYGRAPH.STATUS.TO_READ),
    self:_statusMenuItem(ICON.OPEN_BOOK, STORYGRAPH.STATUS.READING),
    self:_statusMenuItem(ICON.CHECKMARK, STORYGRAPH.STATUS.FINISHED),
    self:_statusMenuItem(ICON.PAUSE, STORYGRAPH.STATUS.PAUSED),
    self:_statusMenuItem(ICON.STOP_CIRCLE, STORYGRAPH.STATUS.DNF),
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
    {
      text = _("Private"),
      enabled_func = function()
        return self:isActive() and self.state.book_status.id ~= nil
          and self.state.book_status.is_private ~= nil
      end,
      checked_func = function()
        return self.state.book_status.is_private == true
      end,
      callback = function(menu_instance)
        local new_status = not self.state.book_status.is_private
        if self.api:setPrivate(self.state.book_status.id, new_status) then
          self.state.book_status.is_private = new_status
          menu_instance:updateItems()
        else
          self.dialog_manager:showError(_("Book privacy could not be updated"))
        end
      end,
      keep_menu_open = true,
    },
    {
      text = _("Owned"),
      enabled_func = function()
        return self:isActive() and self.state.book_status.id ~= nil
      end,
      checked_func = function()
        return self.state.book_status.is_owned == true
      end,
      callback = function(menu_instance)
        local new_status = not self.state.book_status.is_owned
        local success = self.api:setOwned(self.state.book_status.id, new_status)
        if success then
          self.state.book_status.is_owned = new_status
          menu_instance:updateItems()
        end
      end,
      keep_menu_open = true,
    },
    {
      text = _("Favorite"),
      enabled_func = function()
        return self:isActive() and self.state.book_status.id ~= nil
      end,
      checked_func = function()
        return self.state.book_status.is_favorite == true
      end,
      callback = function(menu_instance)
        local new_status = not self.state.book_status.is_favorite
        local success = self.api:setFavorite(self.state.book_status.id, new_status)
        if success then
          self.state.book_status.is_favorite = new_status
          menu_instance:updateItems()
        end
      end,
      keep_menu_open = true,
      separator = true
    },
  }

  local status = self.state.book_status.status_id

  -- Update progress: only when NOT read, DNF, removed, or want to read
  if status and status ~= STORYGRAPH.STATUS.FINISHED and status ~= STORYGRAPH.STATUS.DNF and status ~= STORYGRAPH.STATUS.TO_READ then
    table.insert(items, {
      text_func = function()
        local current_page = self.ui:getCurrentPage()
        local total_pages = self.ui.document:getPageCount()
        local remote_pages = self.settings:pages()
        if self.settings:syncByRemotePages() then
          local mapped_page = self.page_mapper:getMappedPage(current_page, total_pages, remote_pages)
          return T(_("Update progress: Page %1 / %2"), mapped_page, remote_pages or "?")
        else
          local current_percent = math.floor((current_page / total_pages) * 100 + 0.5)
          return T(_("Update progress: %1%"), current_percent)
        end
      end,
      callback = function()
        local current_page = self.ui:getCurrentPage()
        local remote_percent = self.state.book_status.last_reached_percent or 0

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

  -- Review: only when read or DNF or can_review
  if status and (status == STORYGRAPH.STATUS.FINISHED or status == STORYGRAPH.STATUS.DNF or self.state.book_status.can_review) then
    table.insert(items, {
      text = _("Review"),
      enabled_func = function()
        return self:isActive()
      end,
      sub_item_table_func = function(menu_instance)
        return self:getReviewSubMenuItems(menu_instance)
      end,
      keep_menu_open = true,
      separator = true
    })
  end

  return items
end

function StoryGraphMenu:getReviewSubMenuItems(menu_instance)
  if not self.state.review then
    local existing_review = nil
    if self.state.book_status.review_url then
      local InfoMessage = require("ui/widget/infomessage")
      local info = InfoMessage:new{
        text = _("Fetching existing review..."),
      }
      UIManager:show(info)
      existing_review = self.api:getReview(self.state.book_status.review_url)
      UIManager:close(info)
    end

    if existing_review then
      self.state.review = existing_review
    else
      self.state.review = {
        stars = self.state.book_status.rating or 0,
        pace = "",
        driven = "",
        development = "",
        loveable = "",
        diverse = "",
        flaws = "",
        themes = "",
        thoughts = "",
        mood_ids = {}
      }
    end
  end

  local review = self.state.review
  local book_id = self.state.book_status.id

  local function make_options_items(key, options, menu_instance)
    local sub_items = {}
    for _, opt in ipairs(options) do
      local display_text
      if opt == "" then display_text = "Not selected"
      elseif opt == "n/a" then display_text = "N/A"
      else display_text = opt:gsub("^%l", string.upper)
      end
      table.insert(sub_items, {
        text = display_text,
        radio = true,
        checked_func = function() return review[key] == opt end,
        callback = function()
          review[key] = opt
          if menu_instance and menu_instance.updateItems then
            menu_instance:updateItems()
          end
        end
      })
    end
    return sub_items
  end

  local function get_display_val(val)
    if val == "" then return "Not selected" end
    if val == "n/a" then return "N/A" end
    return val:gsub("^%l", string.upper)
  end

  return {
    {
      text_func = function()
        local stars = review.stars or 0
        local whole = math.floor(stars)
        local star_string = string.rep(ICON.STAR, whole)
        if stars - whole >= 0.25 then star_string = star_string .. ICON.HALF_STAR end
        return "Rating: " .. stars .. " " .. star_string
      end,
      callback = function(menu_instance)
        local spinner = SpinWidget:new {
          value = review.stars or 2.5,
          value_min = 0,
          value_max = 5,
          value_step = 0.25,
          value_hold_step = 1,
          precision = "%.2f",
          ok_text = _("Set"),
          title_text = _("Set Rating"),
          callback = function(spin)
            review.stars = spin.value
            menu_instance:updateItems()
          end
        }
        UIManager:show(spinner)
      end,
      keep_menu_open = true,
    },
    {
      text = "Moods",
      sub_item_table_func = function(menu_instance)
        local moods = {
          "adventurous", "challenging", "dark", "emotional", "funny",
          "hopeful", "informative", "inspiring", "lighthearted",
          "mysterious", "reflective", "relaxing", "sad", "tense"
        }
        local sub_items = {}
        for i, mood in ipairs(moods) do
          table.insert(sub_items, {
            text = mood:gsub("^%l", string.upper),
            checked_func = function()
              for _, id in ipairs(review.mood_ids) do
                if id == i then return true end
              end
              return false
            end,
            callback = function()
              local found = false
              for idx, id in ipairs(review.mood_ids) do
                if id == i then
                  table.remove(review.mood_ids, idx)
                  found = true
                  break
                end
              end
              if not found then
                table.insert(review.mood_ids, i)
              end
              if menu_instance then menu_instance:updateItems() end
            end,
            keep_menu_open = true,
          })
        end
        return sub_items
      end
    },
    {
      text_func = function() return "Pace: " .. get_display_val(review.pace) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("pace", {"", "slow", "medium", "fast", "n/a"}, menu_instance)
      end
    },
    {
      text_func = function() return "Driven by: " .. get_display_val(review.driven) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("driven", {"", "plot", "character", "a mix", "n/a"}, menu_instance)
      end
    },
    {
      text_func = function() return "Character Development: " .. get_display_val(review.development) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("development", {"", "yes", "no", "it's complicated", "n/a"}, menu_instance)
      end
    },
    {
      text_func = function() return "Loveable characters: " .. get_display_val(review.loveable) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("loveable", {"", "yes", "no", "it's complicated", "n/a"}, menu_instance)
      end
    },
    {
      text_func = function() return "Diverse cast: " .. get_display_val(review.diverse) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("diverse", {"", "yes", "no", "it's complicated", "n/a"}, menu_instance)
      end
    },
    {
      text_func = function() return "Character flaws: " .. get_display_val(review.flaws) end,
      sub_item_table_func = function(menu_instance)
        return make_options_items("flaws", {"", "yes", "no", "it's complicated", "n/a"}, menu_instance)
      end
    },
    {
      text = "Themes",
      callback = function(menu_instance)
        local MultiInput = require("ui/widget/multiinputdialog")
        local themes_dialog
        themes_dialog = MultiInput:new {
          title = "Themes (comma separated)",
          fields = {
            {
              text = review.themes,
            }
          },
          buttons = {
            {
              {
                text = _("Cancel"),
                id = "close",
                callback = function()
                  UIManager:close(themes_dialog)
                end,
              },
              {
                text = _("Set"),
                callback = function()
                  review.themes = themes_dialog:getFields()[1]
                  menu_instance:updateItems()
                  UIManager:close(themes_dialog)
                end
              }
            }
          }
        }
        UIManager:show(themes_dialog)
      end,
      keep_menu_open = true,
    },
    {
      text = "Thoughts",
      callback = function(inner_menu)
        local m = inner_menu or menu_instance
        local MultiInput = require("ui/widget/multiinputdialog")
        local thoughts_dialog
        thoughts_dialog = MultiInput:new {
          title = "Your thoughts",
          fields = {
            {
              text = review.thoughts,
              input_type = "text",
            }
          },
          buttons = {
            {
              {
                text = _("Cancel"),
                id = "close",
                callback = function()
                  UIManager:close(thoughts_dialog)
                end,
              },
              {
                text = _("Set"),
                callback = function()
                  review.thoughts = thoughts_dialog:getFields()[1]
                  if m then m:updateItems() end
                  UIManager:close(thoughts_dialog)
                end
              }
            }
          }
        }
        UIManager:show(thoughts_dialog)
      end,
      keep_menu_open = true,
    },
    {
      text = "Save Review",
      callback = function(menu_instance)
        local success = self.api:saveReview(book_id, review, self.state.book_status.review_url)
        if success then
          self.cache:cacheUserBook()
          UIManager:show(InfoMessage:new { text = "Review saved!" })
          self.state.review = nil -- Clear temp state
          menu_instance:onClose()
        else
          UIManager:show(InfoMessage:new { text = "Failed to save review" })
        end
      end
    },
    {
      text = "Cancel Review",
      callback = function(menu_instance)
        self.state.review = nil
        menu_instance:onClose()
      end
    }
  }
end

function StoryGraphMenu:getAuthSubMenuItems()
  return {
    {
      text = _("Log in"),
      keep_menu_open = true,
      callback = function()
        local MultiInputDialog = require("ui/widget/multiinputdialog")
        local dialog
        dialog = MultiInputDialog:new {
          title = _("StoryGraph Login"),
          fields = {
            {
              text = "",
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
                    local info = InfoMessage:new { text = _("Logging in to StoryGraph...") }
                    UIManager:show(info)
                    local ok, err = self.api:login(email, password)
                    UIManager:close(info)

                    if ok then
                      UIManager:show(InfoMessage:new { text = _("Logged in to StoryGraph") })
                    else
                      UIManager:show(InfoMessage:new {
                        text = _("StoryGraph login failed: " .. (err or "unknown error")),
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
      text = _("How to get your cookies"),
      keep_menu_open = true,
      callback = function()
        UIManager:show(InfoMessage:new {
          text = _([[Use "Log in" above to sign in with your email and password. Your password is not stored. If StoryGraph blocks the login request, you can import cookies from a browser session instead.

1. Log in to app.thestorygraph.com in a browser
2. Open dev tools (F12) > Application/Storage tab > Cookies > app.thestorygraph.com
3. Copy the value of '_storygraph_session' into "StoryGraph Session Cookie" below
4. Copy the value of 'remember_user_token' into "StoryGraph Remember Token" below (only present if you ticked "Remember me" at login)

The session cookie expires periodically (StoryGraph, not this plugin, decides when). You'll get a warning here when that happens - log in again or repeat these steps.]]),
        })
      end,
      separator = true,
    },
    {
      text = _("StoryGraph Session Cookie"),
      text_func = function()
        local set = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE)
        if not set or set == "" then set = legacy_config.session_cookie end
        return _("StoryGraph Session Cookie") .. (set and set ~= "" and _(" (set)") or _(" (not set)"))
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = _("Value of the '_storygraph_session' cookie from a logged-in browser session. See \"How to get your cookies\" above."),
        })
      end,
      callback = function()
        local MultiInputDialog = require("ui/widget/multiinputdialog")
        local dialog
        dialog = MultiInputDialog:new {
          title = _("StoryGraph Session Cookie"),
          fields = {
            {
              text = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE) or legacy_config.session_cookie or "",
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
                text = _("Save"),
                callback = function()
                  local value = dialog:getFields()[1]
                  self.settings:updateSetting(SETTING.STORYGRAPH.SESSION_COOKIE, value)
                  UIManager:close(dialog)
                end,
              },
            },
          },
        }
        UIManager:show(dialog)
      end,
    },
    {
      text = _("StoryGraph Remember Token"),
      text_func = function()
        local set = self.settings:readSetting(SETTING.STORYGRAPH.REMEMBER_TOKEN)
        if not set or set == "" then set = legacy_config.remember_user_token end
        return _("StoryGraph Remember Token") .. (set and set ~= "" and _(" (set)") or _(" (not set)"))
      end,
      hold_callback = function()
        UIManager:show(InfoMessage:new {
          text = _("Value of the 'remember_user_token' cookie from a logged-in browser session. See \"How to get your cookies\" above."),
        })
      end,
      callback = function()
        local MultiInputDialog = require("ui/widget/multiinputdialog")
        local dialog
        dialog = MultiInputDialog:new {
          title = _("StoryGraph Remember Token"),
          fields = {
            {
              text = self.settings:readSetting(SETTING.STORYGRAPH.REMEMBER_TOKEN) or legacy_config.remember_user_token or "",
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
                text = _("Save"),
                callback = function()
                  local value = dialog:getFields()[1]
                  self.settings:updateSetting(SETTING.STORYGRAPH.REMEMBER_TOKEN, value)
                  UIManager:close(dialog)
                end,
              },
            },
          },
        }
        UIManager:show(dialog)
      end,
    }
  }
end

return StoryGraphMenu
