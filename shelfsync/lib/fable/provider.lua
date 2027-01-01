-- wrapper around fable_api to add higher level methods
local _ = require("gettext")
local logger = require("shelfsync/lib/common/safe_logger")

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")

local BaseProvider = require("shelfsync/lib/common/base_provider")
local Book = require("shelfsync/lib/common/book")
local FABLE = require("shelfsync/lib/fable/constants")
local getTimezone = require("shelfsync/lib/fable/timezone")

-- Fable's shelving endpoint doesn't require an existing reading_progress
-- entry to exist first (confirmed via HAR: book_lists/book succeeds
-- independent of reading_progress state), so -- same reasoning as
-- Goodreads -- SyncEngine shouldn't bail out of a page update just because
-- findUserBook came back with no user_book_reads to key off of.
local Fable = setmetatable({
  allows_new_read = true,
  -- Keep the one-day limit on queued writes: a lookup can be unavailable or
  -- stale, and Fable does not expose a reading identifier to detect rereads.
  has_remote_progress = false,
  retry_failed_progress = true,
}, { __index = BaseProvider })
Fable.__index = Fable

function Fable:getTimezone()
  return getTimezone() or "UTC"
end

-- Called only for a real forward page turn. Keep a pending day alongside the
-- book so a same-day reconnect can retry, even if progress is already ahead.
function Fable:recordReadingDay(filename)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  if not book_id then return end
  local day = os.date("%Y-%m-%d")
  local saved = self.settings:readBookSetting(filename, "streak_day")
  if not saved or saved.day ~= day or tostring(saved.book_id) ~= tostring(book_id) then
    self.settings:updateBookSetting(filename, { streak_day = { day = day, book_id = book_id } })
    return true
  end
  return not saved.sent
end

function Fable:hasPendingReadingDay(filename)
  local saved = self.settings:readBookSetting(filename, "streak_day")
  local book_id = self.settings:readBookSetting(filename, "book_id")
  return saved and not saved.sent and saved.day == os.date("%Y-%m-%d")
    and book_id and tostring(saved.book_id) == tostring(book_id) or false
end

function Fable:sendReadingDay(filename)
  local saved = self.settings:readBookSetting(filename, "streak_day")
  local book_id = self.settings:readBookSetting(filename, "book_id")
  if not self:hasPendingReadingDay(filename) then return true end
  local timezone = self:getTimezone()
  if not self.api:markReadingDay(book_id, timezone) then return false end
  -- The request may yield, so do not mark a newer reading or link as sent.
  local latest = self.settings:readBookSetting(filename, "streak_day")
  if latest and latest.day == saved.day and tostring(latest.book_id) == tostring(book_id)
      and tostring(self.settings:readBookSetting(filename, "book_id")) == tostring(book_id) then
    self.settings:updateBookSetting(filename, { streak_day = { day = saved.day, book_id = book_id, sent = true } })
  end
  return true
end

function Fable:linkBook(book, link_method)
  local filename = self.ui.document.file

  local status, lookup_error = self.api:findUserBook(book.book_id)
  status = status or {}

  -- Only worth an extra editions/ fetch here at link time -- see
  -- api.lua's findEditionPageCount for why findUserBook itself doesn't
  -- resolve a page count on every call.
  local pages = book.page_count
  if not pages or pages == 0 then
    local props = self.ui.document:getProps()
    local identifiers = Book:parseIdentifiers(props.identifiers)
    local isbn = identifiers.isbn_13 or identifiers.isbn_10 or book.isbn
    pages = self.api:findEditionPageCount(book.book_id, isbn)
  end

  local new_settings = { book_id = book.book_id, title = book.title, link_method = link_method }
  local delete = {}
  if pages and pages > 0 then
    new_settings.pages = pages
  else
    table.insert(delete, "pages")
  end
  new_settings._delete = delete

  self.settings:updateBookSetting(filename, new_settings)
  self.state.book_status = status

  -- A failed lookup isn't proof the book has no status, and adding it could
  -- replace one it already has (e.g. Finished).
  if lookup_error then
    logger.warn("Fable: Couldn't check the book's status, not adding it to Currently Reading: " .. tostring(lookup_error))
    UIManager:show(InfoMessage:new {
      text = _("Linked, but couldn't check the book's status on Fable, so it wasn't marked as Currently Reading automatically. Use \"Reading status\" to set it manually."),
      icon = "notice-warning",
    })
  elseif not self.state.book_status.status_id then
    logger.info("Fable: Book has no status, adding to Currently Reading automatically")
    local added = self.api:updateUserBook(book.book_id, FABLE.STATUS.READING)
    if added and added.status_id then
      self.state.book_status = added
    else
      logger.warn("Fable: Failed to automatically mark book as Currently Reading on Fable")
      self.state.book_status = added or {}
      UIManager:show(InfoMessage:new {
        text = _("Linked, but couldn't automatically mark the book as Currently Reading on Fable. Use \"Reading status\" to set it manually."),
        icon = "notice-warning",
      })
    end
  end

  return true
end

function Fable:_remoteProgress(status, update_type, filename)
  local progress = status and status.reading_progress
  if not progress then return nil end
  local percent = tonumber(progress.current_percentage)
  local page, total = tonumber(progress.current_page), tonumber(progress.page_count)
  if update_type == "pages" then
    local local_total = tonumber(self.settings:pages(filename))
    if page and total and local_total and total == local_total then return page end
    if page and total and total > 0 and local_total and local_total > 0 then
      return math.ceil(page * local_total / total)
    end
    if percent and local_total and local_total > 0 then
      return math.ceil(percent * local_total / 100)
    end
    return nil
  end
  if page and total and total > 0 then return math.ceil(page * 100 / total) end
  return percent
end

function Fable:getRemoteProgress(status, update_type, filename)
  return self:_remoteProgress(status, update_type, filename) or 0
end

function Fable:isRemoteProgressUnknown(status, update_type, filename)
  return self:_remoteProgress(status, update_type, filename) == nil
end

function Fable:getRemotePercent(status)
  local progress = status and status.reading_progress
  if not progress then return nil end
  local percent = tonumber(progress.current_percentage)
  local page, total = tonumber(progress.current_page), tonumber(progress.page_count)
  return percent or (page and total and total > 0 and math.floor(page * 100 / total)) or nil
end

-- Writes a progress update to Fable and returns the refreshed status, or nil
-- on failure. Moves the book to Fable's "Finished" list once the pushed
-- value reaches its known total, same as Goodreads (Fable's
-- reading_progress response has no percent_finished-style field to key this
-- off of instead).
function Fable:pushProgress(_current_read, value, update_type, filename, _status, _finished_at, manual)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  if not book_id then
    return nil, "No linked book found on Fable"
  end

  local pages = update_type == "pages"
    and self.settings:readBookSetting(filename, "pages")
  if not manual then
    -- Compare immediately before the write, including queued updates, because
    -- the position cached when the book opened may now be out of date.
    local progress, err = self.api:findReadingProgress(book_id)
    if not progress then return nil, err end
    local current = { id = book_id, book_id = book_id, status_id = FABLE.STATUS.READING, reading_progress = progress }
    local remote = self:_remoteProgress(current, update_type, filename)
    if remote == nil then
      return nil, "Fable did not return a usable reading position"
    end
    if value < remote then
      return current, _("Reading progress on Fable is already ahead"), true
    end
  end
  local result = self.api:updateProgress(book_id, value, update_type, pages)
  if not result then
    return nil
  end

  local finished
  if update_type == "pages" then
    finished = pages and pages > 0 and value >= pages
  else
    finished = value >= 100
  end

  if result.status_id == FABLE.STATUS.READING and finished then
    local finished_result = self.api:updateUserBook(book_id, FABLE.STATUS.FINISHED)
    if finished_result then
      result = finished_result
      self:onMarkedFinished(book_id, filename)
    end
  end

  return result
end

-- ReviewMenu entry point. Fable accepts fractional ratings, so the
-- quarter-star value is passed through unrounded.
function Fable:submitReview(filename, rating, text)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  if not book_id then
    return false, "No linked book found on Fable"
  end

  local review_rating = rating and rating > 0 and rating or nil
  local ok, err = self.api:setReview(book_id, review_rating, text)
  return ok == true, err
end

return Fable
