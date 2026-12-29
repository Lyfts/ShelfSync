local _ = require("gettext")

local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local FileSearcher = require("apps/filemanager/filemanagerfilesearcher")

local SETTING = require("shelfsync/lib/common/constants/settings")
local logger = require("shelfsync/lib/common/safe_logger")
local StatusMessage = require("shelfsync/lib/common/ui/status_message")

local JournalDialog = require("shelfsync/lib/common/ui/journal_dialog")
local SearchDialog = require("shelfsync/lib/common/ui/search_dialog")

local DialogManager = {}
DialogManager.__index = DialogManager

function DialogManager:new(o)
  return setmetatable(o or {}, self)
end

function DialogManager:buildSearchDialog(title, items, active_item, book_callback, search_callback, search)
  local callback = function(book)
    self.search_dialog:onClose()
    -- Tapping a result fires this straight from the menu widget's own event
    -- dispatch, not from inside showLinkBookDialog's Trapper:wrap() (that
    -- coroutine already returned once the dialog was shown) -- so
    -- book_callback's linkBook() network call needs its own wrap here, same
    -- reasoning as updateSearchResults above.
    Trapper:wrap(function()
      book_callback(book)
    end)
  end

  if self.search_dialog then
    self.search_dialog:free()
  end

  self.search_dialog = SearchDialog:new {
    title = title,
    items = items,
    active_item = active_item,
    select_book_cb = callback,
    search_callback = search_callback,
    search_value = search
  }

  UIManager:show(self.search_dialog)
end

function DialogManager:confirm(options)
  options.text = options.text or "Are you sure"

  UIManager:show(ConfirmBox:new(options))
end

function DialogManager:maybeConfirm(options)
  local original_callback = options.ok_callback

  local manual_confirm_callback = options.no_confirm_callback
  options.no_confirm_callback = nil

  logger.info(tostring(self.label) .. ": menu action chosen, confirm=" .. tostring(self.settings:menuConfirm()))
  if self.settings:menuConfirm() then
    options.ok_callback = function()
      logger.info(tostring(self.label) .. ": menu action confirmed")
      original_callback()
      if manual_confirm_callback then
        manual_confirm_callback()
      end
    end

    self:confirm(options)
  else
    original_callback()
  end
end

function DialogManager:buildBookListDialog(title, items, icon_callback, disable_wifi_after)
  if self.search_dialog then
    self.search_dialog:free()
  end

  self.search_dialog = SearchDialog:new {
    title = title,
    items = items,
    left_icon_callback = icon_callback,
    left_icon = "cre.render.reload",
    select_book_cb = function(book)
      local clean_title = book.title:gsub("^The ", ""):gsub("^An ", ""):gsub("^A ", ""):gsub(" ?%(%d+%)$", "")

      FileSearcher.search_path = G_reader_settings:readSetting("home_dir")
      FileSearcher.search_string = clean_title
      self.ui.filesearcher.case_sensitive = false
      self.ui.filesearcher.include_subfolders = true
      self.ui.filesearcher.include_metadata = true
      self.ui.filesearcher:doSearch()
    end,
    close_callback = function()
      if disable_wifi_after then
        UIManager:nextTick(function()
          self.wifi:wifiDisablePrompt()
        end)
      end
    end
  }

  UIManager:show(self.search_dialog)
end

function DialogManager:updateSearchResults(search)
  Trapper:wrap(function()
    local books, error = self.api:findBooks(search, nil, self.user:getId())
    if error then
      if not self.api.enabled then
        UIManager:close(self.search_dialog)
      end

      return
    end

    self.search_dialog:setItems(self.search_dialog.title, books, self.search_dialog.active_item)
    self.search_dialog.search_value = search
  end)
end

function DialogManager:updateRandomBooks(books)
  self.search_dialog:setItems(self.search_dialog.title, books)
end

function DialogManager:journalEntryForm(text, document, page, remote_pages, initial_percent, remote_percent, event_type, note_only)
  local settings = self.settings:readBookSettings(document.file) or {}
  local total_pages = document:getPageCount()

  local sync_by_pages = self.settings:syncByRemotePages()
  if not initial_percent and page then
    if sync_by_pages then
      initial_percent = self.page_mapper:getMappedPage(page, total_pages, remote_pages)
    else
      initial_percent = math.floor((page / total_pages) * 100 + 0.5)
    end
  end
  initial_percent = initial_percent or 0

  -- Augment text with location info
  local include_location = (event_type == "quote") or (self.settings:readSetting(SETTING.SHARED.INCLUDE_LOCATION_IN_NOTES) == true)

  if include_location then
    local chapter
    if self.ui.toc and self.ui.toc.getTocTitleOfCurrentPage then
      chapter = self.ui.toc:getTocTitleOfCurrentPage()
    elseif self.ui.toc and self.ui.toc.getChapterName then
      chapter = self.ui.toc:getChapterName()
    end

    local location_info = string.format("\n\n(Chapter: %s, Page %d of %d, %d%%)", 
      chapter or "N/A", page, total_pages, initial_percent)

    if text and text ~= "" then
      text = text .. location_info
    else
      text = location_info
    end
  end

  local wifi_was_off = false
  local dialog
  dialog = JournalDialog:new {
    input = text,
    input_box_height = 250,
    label = self.label,
    book_id = settings.book_id,
    edition_id = settings.edition_id,
    page = initial_percent,
    remote_page = remote_pages,
    remote_percent = remote_percent,
    progress_type = sync_by_pages and "pages" or "percentage",
    event_type = event_type or "note",
    note_only = note_only,
    page_mapper = self.page_mapper,
    save_dialog_callback = function(book_data)
      local saving_msg = InfoMessage:new{
        text = _("Saving progress to " .. self.label .. "..."),
      }
      UIManager:show(saving_msg)

      UIManager:scheduleIn(0.1, function()
        -- Scheduled UI callbacks aren't inside the Trapper coroutine that
        -- dismissableRunInSubprocess() needs for provider network requests.
        Trapper:wrap(function()
          local result, err = self.api:createJournalEntry(book_data)
          UIManager:close(saving_msg)

          if result then
            UIManager:close(dialog)
            UIManager:setDirty(nil, "full")

            if err then
              self:showError(err)
            end

            if wifi_was_off then
              UIManager:nextTick(function()
                self.wifi:wifiDisablePrompt()
              end)
            end
          else
            self:showError(err or _("Failed to update " .. self.label))
            UIManager:setDirty(nil, "full")
          end
        end)
      end)
    end,

    close_callback = function()
      if wifi_was_off then
        UIManager:nextTick(function()
          self.wifi:wifiDisablePrompt()
        end)
      end
    end
  }
  -- scroll to the bottom instead of overscroll displayed
  dialog._input_widget:scrollToBottom()

  self.wifi:wifiPrompt(function(wifi_enabled)
    wifi_was_off = wifi_enabled

    UIManager:show(dialog)
    dialog:onShowKeyboard()
  end)
end

function DialogManager:showError(err, timeout)
  UIManager:show(InfoMessage:new {
    text = err,
    icon = "notice-warning",
    timeout = timeout or 2
  })
end

-- Reports how a status change chosen in a menu went (see
-- Cache:queueBookStatus/queueBookRemoval): `success_text` when it was saved,
-- otherwise `failure_text`, with why if there was no connection for it. It
-- replaces the steps shown on the way, and stays up until it's tapped or
-- Wi-Fi being turned off again is added below it, as it can come a while
-- after the tap (see StatusMessage).
function DialogManager:showStatusResult(saved, success_text, failure_text, wifi_error)
  if saved then
    StatusMessage.result(self.label, _(success_text))
  elseif wifi_error then
    StatusMessage.result(self.label, _(failure_text) .. " (" .. tostring(wifi_error) .. ")", true)
  else
    StatusMessage.result(self.label, _(failure_text), true)
  end
end

return DialogManager
