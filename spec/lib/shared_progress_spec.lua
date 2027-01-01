require("spec.support.koreader_mocks")
local SyncEngine = require("shelfsync/lib/common/sync_engine")

describe("Shared manual progress", function()
  local engine, remote_pages, by_pages, sent

  before_each(function()
    remote_pages, by_pages, sent = 400, true, nil
    engine = SyncEngine:new {
      label = "Hardcover",
      ui = { document = { file = "/books/current.epub", getPageCount = function() return 200 end } },
      settings = { pages = function() return remote_pages end, syncByRemotePages = function() return by_pages end },
      provider = { getRemoteProgress = function() return 0 end },
      page_mapper = { getRemotePagePercent = function(_, page, total, remote)
        return page / total, remote and math.floor(page / total * remote + 0.5)
      end },
    }
    engine.state.book_status = { status_id = "reading" }
    engine._handlePageUpdate = function(_, file, value, immediate, callback, kind)
      sent = { file = file, value = value, immediate = immediate, kind = kind }
      callback(true)
    end
  end)

  it("maps the selected local page to an edition page", function()
    local result
    engine:updateProgressAtLocalPage(function(ok) result = ok end, 50)
    assert.is_true(result)
    assert.same({ file = "/books/current.epub", value = 100, immediate = true, kind = "pages" }, sent)
  end)

  it("uses a percentage when edition-page tracking is off", function()
    by_pages = false
    engine:updateProgressAtLocalPage(function() end, 50)
    assert.equals(25, sent.value)
    assert.equals("percentage", sent.kind)
  end)

  it("rejects missing required edition page counts", function()
    remote_pages = nil
    engine.provider.requires_remote_page_count = true
    local result, reason
    engine:updateProgressAtLocalPage(function(ok, err) result, reason = ok, err end, 50)
    assert.is_nil(result)
    assert.matches("page count", reason)
    assert.is_nil(sent)
  end)

  it("refreshes an unknown remote status before sending a manual update", function()
    engine.state.book_status = {}
    local refreshes, interactive_arg = 0
    engine.cache = {
      serializeUpdate = function(_, fn, interactive) interactive_arg = interactive; fn(nil) end,
      cacheUserBook = function()
        refreshes = refreshes + 1
        engine.state.book_status = { status_id = "reading" }
      end,
    }

    local result
    engine:updateProgressAtLocalPage(function(ok) result = ok end, 50)

    assert.is_true(interactive_arg)
    assert.equals(1, refreshes)
    assert.is_true(result)
    assert.equals(100, sent.value)
  end)

  it("reports a failed status refresh instead of sending blind", function()
    engine.state.book_status = {}
    engine.cache = {
      serializeUpdate = function(_, fn) fn(nil) end,
      cacheUserBook = function() return "offline" end,
    }

    local result, reason
    engine:updateProgressAtLocalPage(function(ok, err) result, reason = ok, err end, 50)

    assert.is_nil(result)
    assert.matches("Could not fetch book information", reason)
    assert.is_nil(sent)
  end)

  it("stops before refreshing if the document changes during the wifi wait", function()
    engine.state.book_status = {}
    local resume, refreshed, reason
    engine.cache = {
      serializeUpdate = function(_, fn) resume = fn end,
      cacheUserBook = function() refreshed = true end,
    }
    engine:updateProgressAtLocalPage(function(_, err) reason = err end, 50)
    engine.ui.document = { file = "/books/other.epub" }
    resume(nil)
    assert.is_nil(refreshed)
    assert.is_nil(sent)
    assert.matches("Book changed", reason)
  end)

  it("requests connectivity before refreshing an unknown status", function()
    engine.state.book_status = {}
    local reason, refreshed, interactive_arg
    engine.cache = {
      serializeUpdate = function(_, fn, interactive) interactive_arg = interactive; fn("offline") end,
      cacheUserBook = function() refreshed = true end,
    }
    engine:updateProgressValue(function(_, err) reason = err end, 10, "percentage")
    assert.is_true(interactive_arg)
    assert.equals("offline", reason)
    assert.is_nil(refreshed)
    assert.is_nil(sent)
  end)

  it("does not refresh or send if the link changes while waiting for Wi-Fi", function()
    engine.state.book_status = {}
    local book_id, resume, reason, refreshed = "original"
    engine.settings.readBookSettings = function() return { book_id = book_id, edition_id = 1 } end
    engine.cache = {
      serializeUpdate = function(_, fn) resume = fn end,
      cacheUserBook = function() refreshed = true end,
    }
    engine:updateProgressValue(function(_, err) reason = err end, 10, "percentage", nil,
      { book_id = "original", edition_id = 1 })
    book_id = "replacement"
    resume(nil)
    assert.matches("Book changed", reason)
    assert.is_nil(refreshed)
    assert.is_nil(sent)
  end)

  it("serializes unknown-status refresh behind active writes and keeps the newer status", function()
    local Cache = require("shelfsync/lib/common/cache")
    engine.state.book_status = {}
    local release_first, refreshed, result
    engine.settings.sidecar_key = "shared_progress_serialize_test"
    engine.wifi = {
      whenConnected = function(_, fn) fn(nil) end,
      withWifi = function(_, fn) release_first = fn end,
    }
    local cache = Cache:new { settings = engine.settings, wifi = engine.wifi, state = engine.state }
    cache.cacheUserBook = function()
      refreshed = true
      engine.state.book_status = { status_id = "reading" }
    end
    engine.cache = cache

    local first_done = false
    cache:serializeUpdate(function()
      first_done = true
      engine.state.book_status = { status_id = "finished" }
    end)

    engine:updateProgressValue(function(ok) result = ok end, 10, "percentage")
    assert.is_false(first_done)
    assert.is_nil(refreshed)
    assert.is_nil(sent)

    release_first(true, nil)
    assert.is_true(first_done)
    assert.is_nil(refreshed)
    assert.is_true(result)
    assert.equals("finished", engine.state.book_status.status_id)
    assert.equals(10, sent.value)
  end)
end)
