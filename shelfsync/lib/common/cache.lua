local NetworkManager = require("ui/network/manager")
local _ = require("gettext")
local logger = require("shelfsync/lib/common/safe_logger")
local StatusMessage = require("shelfsync/lib/common/ui/status_message")
local STATUS = require("shelfsync/lib/common/constants/status").STATUS

local Cache = {}
Cache.__index = Cache

function Cache:new(o) return setmetatable(o, self) end

-- Live, queued and manual writes share an order across reader instances.
local provider_updates = {}

-- `interactive` is set for a change the user asked for from a menu: Wi-Fi
-- is turned on for it if needed, and off again once it's done, even without
-- "Enable wifi on demand" (see AutoWifi:whenConnected). If the device can't
-- do that and the user declines to turn it on, or it doesn't connect,
-- `callback` is still called in turn, with that as its error.
-- `_asked` is set once that's been settled: "connected" or "failed".
function Cache:serializeUpdate(callback, interactive, _asked)
  if interactive and not _asked and self.wifi.whenConnected then
    self.wifi:whenConnected(function(wifi_error)
      if wifi_error then
        self:serializeUpdate(function() callback(wifi_error) end, false, "failed")
      else
        self:serializeUpdate(callback, true, "connected")
      end
    end)
    return
  end

  local key = self.settings.sidecar_key
  if provider_updates[key] then
    if interactive then
      logger.info(key .. ": requested update waits for " .. #provider_updates[key] .. " earlier update(s)")
    end
    table.insert(provider_updates[key], callback)
    return
  end
  local updates = { callback }
  provider_updates[key] = updates
  local function drain(_wifi_enabled, wifi_error)
    if interactive then
      logger.info(key .. ": sending requested update, wifi_error=" .. tostring(wifi_error))
    end
    for _, update in ipairs(updates) do
      local ok, err = pcall(update, wifi_error)
      if not ok then
        logger.warn(key .. ": could not send update: " .. tostring(err))
      end
    end
    provider_updates[key] = nil
  end
  if _asked == "failed" then
    -- Only reports that, sending nothing. withWifi could turn Wi-Fi on for it
    -- with "Enable wifi on demand", just after the user declined or it failed.
    drain(false)
    return
  end
  -- A callback queued behind another returns before it runs. Hold one Wi-Fi
  -- lease around the entire drain, including when a manual status starts it.
  self.wifi:withWifi(drain, interactive)
end

-- Drops the last position sent for book_id that's kept in filename's settings
-- (see SyncEngine:_rememberSentProgress), once it no longer says how far the
-- book's been read: it's been finished, is being read again, or was removed.
-- One for another book the file was linked to still does.
function Cache:forgetSentProgress(filename, book_id)
  if self.provider.has_remote_progress ~= false then return end
  local sent = self.settings:readBookSetting(filename, "sent_progress")
  if sent and tostring(sent.book_id) == tostring(book_id) then
    self.settings:updateBookSetting(filename, { _delete = { "sent_progress" } })
  end
end

-- The open book, book_id, has been finished, started again or removed, so
-- positions from before that say nothing about how far it's read next: what
-- was sent doesn't count as ahead (see SyncEngine:sendProgressNow), and what
-- wasn't, also `queued` if given, is no longer to be. Positions for another
-- book the file was linked to before are left alone.
function Cache:_endReading(filename, book_id, queued)
  local function ended(progress)
    return progress and tostring(progress.book_id) == tostring(book_id)
  end
  if ended(self.state.synced_progress) then self.state.synced_progress.earlier_reading = true end
  if ended(self.state.unsent_progress) then self.state.unsent_progress = nil end
  self:forgetSentProgress(filename, book_id)
  if queued then self.settings.pending_updates:clearProgress(filename, queued) end
end

-- Returns whether the provider accepted the new status. Once a finished
-- status has been, one still queued for the book is sent with it, dated
-- when that was finished, and kept until the date's set too (see
-- SyncEngine:flushPendingUpdates). Another status doesn't replace it here,
-- as Hardcover's visibility change also sends the status the book already
-- has; queueBookStatus does that for a status chosen in the menus.
function Cache:updateBookStatus(filename, status, ...)
  local settings = self.settings:readBookSettings(filename)
  local book_id = settings.book_id
  if not book_id or not self.settings:providerEnabled() then return false end
  local queued = self.settings.pending_updates:get(filename, settings)
  local pending = status == STATUS.FINISHED and queued
  local result
  if pending and pending.finished_at then
    result = self.provider:updateFinishedBookFor(settings, pending.finished_at, ...)
  else
    result = self.provider:updateUserBookFor(settings, status, ...)
  end
  local linked = tostring(self.settings:readBookSetting(filename, "book_id")) == tostring(book_id)
  -- A change that failed (e.g. Goodreads' bot check) leaves the status
  -- that was known: forgetting it would stop progress being sent, and leave
  -- nothing ticked in "Update status".
  if linked and result then
    if status == STATUS.FINISHED
        or status == STATUS.READING and self.state.book_status.status_id == STATUS.FINISHED then
      self:_endReading(filename, book_id, queued)
    end
    self.state.removed_book_id = nil
    self.state.book_status = result
    self.state.locally_finished_book_id = status == STATUS.FINISHED
      and result.status_id == STATUS.FINISHED and tostring(book_id) or nil
  end

  if result and status == STATUS.FINISHED then
    local finished_at = pending and pending.finished_at
    if self.provider:onMarkedFinished(book_id, filename, finished_at) and finished_at then
      self.settings.pending_updates:clearFinished(filename, pending)
    end
  end
  return result ~= nil and linked
end

-- The book's just been marked, or found to be, Currently Reading: lets the
-- engine send where it's been read to (SyncEngine:sendProgressNow), queued
-- behind the update that's running, so it goes out on the same connection.
-- `report` and what's returned are sendProgressNow's.
function Cache:onReading(filename, report)
  return self.on_reading and self.on_reading(filename, report)
end

-- Ends a change the user asked for, once its result's been shown. Queued, so
-- it comes after the position onReading sends. If nothing was changed, only
-- maybe the position sent, `sending` is what onReading returned (or an empty
-- table): the menu's then left open, to choose another status from, unless
-- the position was sent.
function Cache:finishRequest(sending)
  self:serializeUpdate(function() self.wifi:requestDone(sending ~= nil and not sending.sent) end)
end

-- Why the provider's last request didn't get through, worded for the user
-- (e.g. Goodreads' bot check), if it can tell.
function Cache:failureReason()
  return self.api and self.api.lastFailureReason and self.api:lastFailureReason() or nil
end

-- Menu actions refresh only after their queued write has finished. A status
-- chosen there replaces a queued "finished", even if it can't be set now.
-- `callback(saved, wifi_error)`. `interactive` is set for a status the user
-- chose (see serializeUpdate).
function Cache:queueBookStatus(filename, status, callback, interactive)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  logger.info(tostring(self.settings.sidecar_key) .. ": status " .. tostring(status) .. " chosen, interactive=" .. tostring(interactive))
  self:serializeUpdate(function(wifi_error)
    local ok, saved = pcall(function()
      local saved = false
      if tostring(self.settings:readBookSetting(filename, "book_id")) == tostring(book_id) then
        local pending = status ~= STATUS.FINISHED
          and self.settings.pending_updates:get(filename, self.settings:readBookSettings(filename))
        if pending then
          self.settings.pending_updates:clearFinished(filename, pending)
        end
        if status ~= STATUS.FINISHED then
          self.settings.pending_updates:clearFinishedElsewhere(filename, book_id)
        end
        if not wifi_error then
          if interactive then StatusMessage.step(self.wifi.label, _("Updating status…")) end
          saved = self:updateBookStatus(filename, status)
        end
      end
      return saved
    end)
    if not ok then logger.warn("Could not send queued book status: " .. tostring(saved)); saved = false end
    logger.info(tostring(self.settings.sidecar_key) .. ": status " .. tostring(status) .. " saved=" .. tostring(saved))
    if callback then callback(saved, wifi_error or (not saved and self:failureReason()) or nil) end
    -- After the result's been shown, as it's reported under it.
    if saved and status == STATUS.READING then self:onReading(filename, interactive and "after" or nil) end
    if interactive then self:finishRequest() end
  end, interactive)
end

-- Like a status chosen in the menus, this replaces what's queued for the
-- book, even if it can't be removed now. Takes `interactive` and calls
-- back like queueBookStatus.
function Cache:queueBookRemoval(filename, callback, interactive)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  local function linked()
    return tostring(self.settings:readBookSetting(filename, "book_id")) == tostring(book_id)
  end
  self:serializeUpdate(function(wifi_error)
    local ok, removed = pcall(function()
      local removed = false
      local pending = book_id and linked()
        and self.settings.pending_updates:get(filename, self.settings:readBookSettings(filename))
      if pending then
        self.settings.pending_updates:clearProgress(filename, pending)
        self.settings.pending_updates:clearFinished(filename, pending)
      end
      if book_id and linked() then
        self.settings.pending_updates:clearFinishedElsewhere(filename, book_id)
      end
      if not wifi_error and book_id and self.settings:providerEnabled() and linked() then
        if interactive then StatusMessage.step(self.wifi.label, _("Removing status…")) end
        local status, err = self.provider:findUserBookFor(self.settings:readBookSettings(filename))
        if not err and status and status.id and self.settings:providerEnabled() and linked() then
          if self.api:removeRead(status.id) and linked() then
            self.state.book_status = {}
            self.state.locally_finished_book_id = nil
            -- Known to have no status there until another is read or set, so
            -- closing the book doesn't queue its position.
            self.state.removed_status = self.state.book_status
            -- And so isn't marked Currently Reading again by opening "Update
            -- status" (see queueReadingIfNoStatus).
            self.state.removed_book_id = tostring(book_id)
            self:_endReading(filename, book_id)
            removed = true
          end
        end
      end
      return removed
    end)
    if not ok then logger.warn("Could not send queued book removal: " .. tostring(removed)); removed = false end
    if callback then callback(removed, wifi_error or (not removed and self:failureReason()) or nil) end
    if interactive then self:finishRequest() end
  end, interactive)
end

-- For "Update status" opened with nothing ticked: marks the book Currently
-- Reading, as opening it does for a linked book with no status (see
-- SyncEngine:startReadCache), turning Wi-Fi on for it like a status chosen
-- there. Looked up first, as with Wi-Fi off the status just isn't known, and
-- left alone if it has one. `callback(outcome, err)`, where `outcome` is
-- "marked", "found" (it had a status, now in state.book_status) or false.
function Cache:queueReadingIfNoStatus(filename, callback)
  local book_id = self.settings:readBookSetting(filename, "book_id")
  local function linked()
    return tostring(self.settings:readBookSetting(filename, "book_id")) == tostring(book_id)
  end
  logger.info(self.settings.sidecar_key .. ": no known status, checking it to mark Currently Reading")
  self:serializeUpdate(function(wifi_error)
    if wifi_error or not (book_id and linked() and self.settings:providerEnabled()) then
      return callback(false, wifi_error)
    end
    StatusMessage.step(self.wifi.label, _("Checking status…"))
    local status, err = self.provider:findUserBookFor(self.settings:readBookSettings(filename))
    if not linked() then return callback(false) end
    if err then
      logger.warn(self.settings.sidecar_key .. ": couldn't check the status to mark Currently Reading")
      return callback(false, self:failureReason() or _("couldn't check the current status"))
    end
    -- Hardcover has no entry at all for a book without one.
    status = status or {}
    if status.status_id or status.shelved or status.shelf then
      self.state.book_status = status
      self.state.locally_finished_book_id = nil
      callback("found")
      -- After the result's been shown, as it's reported under it.
      local sending = status.status_id == STATUS.READING and self:onReading(filename, "after")
      self:finishRequest(sending or {})
      return
    end
    StatusMessage.step(self.wifi.label, _("Updating status…"))
    local saved = self:updateBookStatus(filename, STATUS.READING)
    logger.info(self.settings.sidecar_key .. ": marked Currently Reading from the menu, saved=" .. tostring(saved))
    callback(saved and "marked" or false, not saved and self:failureReason() or nil)
    if saved then self:onReading(filename, "after") end
    self:finishRequest()
  end, true)
end

-- Refreshes the open book's remote status. Once it's closed, which clears
-- that, `filename`'s is looked up by its own link instead, e.g. for a review
-- that waited for its turn.
function Cache:cacheUserBook(filename)
  local document = self.ui and self.ui.document
  if not document then
    local book = filename and self.settings:readBookSettings(filename)
    if not (book and book.book_id) then
      return nil
    end
    local status, errors = self.provider:findUserBookFor(book)
    self.state.book_status = status or {}
    self.state.locally_finished_book_id = nil
    return errors
  end

  filename = document.file
  local book_id = self.settings:getLinkedBookId()
  local status, errors = self.api:findUserBook(book_id, self.user:getId())
  local known = self.state.book_status
  if errors and known and known.status_id and known.book_id
      and tostring(known.book_id) == tostring(book_id) then
    -- A lookup that failed (e.g. Goodreads' bot check) says nothing about the
    -- status, so the one already known for the book is kept, and progress
    -- goes on being sent while it does.
    logger.warn(self.settings.sidecar_key .. ": couldn't look up the book's status, keeping the known one: " .. tostring(errors))
    return errors
  end
  self.state.book_status = status or {}
  self.state.locally_finished_book_id = nil
  if status and status.page_count and status.page_count > 0 then
    local current_pages = self.settings:readBookSetting(filename, "pages")
    if not current_pages or current_pages == 0 then
      self.settings:updateBookSetting(filename, { pages = status.page_count })
    end
  end
  return errors
end

-- For a menu showing the open book's status, e.g. "Update status": looks it
-- up again when connected, but offline keeps the one already known, which
-- the failed lookup would clear (leaving nothing ticked and "Remove" greyed
-- out until Wi-Fi came back). A book that's Currently Reading (found so, or
-- still known to be if the lookup failed) has its position sent too, as it
-- is when it's marked so from the menu, saying how that went.
function Cache:refreshUserBook()
  if not NetworkManager:isConnected() then return end
  local errors = self:cacheUserBook()
  local document = self.ui and self.ui.document
  if document and self.state.book_status.status_id == STATUS.READING then
    self:onReading(document.file, "always")
  end
  return errors
end

return Cache
