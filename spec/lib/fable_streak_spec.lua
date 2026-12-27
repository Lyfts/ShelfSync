local mocks = require("spec.support.koreader_mocks")
local Api = require("shelfsync/lib/fable/api")
local Provider = require("shelfsync/lib/fable/provider")
local Engine = require("shelfsync/lib/common/sync_engine")

describe("Fable reading streaks", function()
  it("sends the captured request and accepts only success", function()
    local call
    local api = setmetatable({ request = function(_, path, method, body)
      call = { path, method, body }; return 200
    end }, { __index = Api })
    assert.is_true(api:markReadingDay("book-1", "Europe/Copenhagen"))
    assert.same({ "/api/v2/reading/books/book-1/streaks", "POST", { timezone = "Europe/Copenhagen" } }, call)
    api.request = function() return 503 end
    assert.is_false(api:markReadingDay("book-1", "Europe/Copenhagen"))
  end)

  local function setup()
    local data = { book_id = "book-1" }
    local writes = 0
    local settings = {
      readBookSetting = function(_, _, key) return data[key] end,
      updateBookSetting = function(_, _, fields) for key, value in pairs(fields) do data[key] = value end end,
    }
    local api = { markReadingDay = function(_, id, zone)
      writes = writes + 1
      assert.equals("book-1", id); assert.equals("Europe/Copenhagen", zone)
      return writes > 1
    end }
    local p = setmetatable({ settings = settings, api = api, getTimezone = function() return "Europe/Copenhagen" end }, { __index = Provider })
    return p, data, function() return writes end
  end

  it("retries a failed day, then records it only once", function()
    local p, data, count = setup()
    assert.is_true(p:recordReadingDay("book"))
    assert.is_false(p:sendReadingDay("book"))
    assert.is_nil(data.streak_day.sent)
    assert.is_true(p:sendReadingDay("book"))
    assert.is_true(data.streak_day.sent)
    assert.is_false(p:recordReadingDay("book"))
    assert.is_true(p:sendReadingDay("book"))
    assert.equals(2, count())
  end)

  it("does not submit an earlier day or a relinked book as today", function()
    local p, data, count = setup()
    data.streak_day = { day = "2000-01-01", book_id = "book-1" }
    assert.is_true(p:sendReadingDay("book"))
    data.streak_day = { day = os.date("%Y-%m-%d"), book_id = "old-book" }
    assert.is_true(p:sendReadingDay("book"))
    assert.equals(0, count())
  end)

  it("uses UTC when the device timezone cannot be detected", function()
    local timezone_name = "shelfsync/lib/fable/timezone"
    local provider_name = "shelfsync/lib/fable/provider"
    local original_timezone, original_provider = package.loaded[timezone_name], package.loaded[provider_name]
    package.loaded[timezone_name] = function() return nil end
    package.loaded[provider_name] = nil
    local fallback_provider = require(provider_name)
    package.loaded[timezone_name], package.loaded[provider_name] = original_timezone, original_provider
    assert.equals("UTC", fallback_provider:getTimezone())
  end)

  it("records a real forward turn even in session-end mode and behind remote progress", function()
    local calls = 0
    local p = { recordReadingDay = function() calls = calls + 1; return true end }
    local e = setmetatable({ provider = p, state = { page = 5, book_status = {} },
      ui = { document = { file = "book" } }, settings = { syncOnSessionEnd = function() return true end },
      isActive = function() return true end, syncFileUpdates = function() return true end,
    }, { __index = Engine })
    e:pageUpdateEvent(6, false)
    e:pageUpdateEvent(10, true)
    e:pageUpdateEvent(9, false)
    assert.equals(1, calls)
  end)

  it("retries a pending day after the network comes back", function()
    local p, data = setup()
    local e = setmetatable({ provider = p, label = "Fable", cache = {
      serializeUpdate = function(_, callback) callback() end,
    }, isActive = function() return true end, syncFileUpdates = function() return true end,
    }, { __index = Engine })
    p:recordReadingDay("book")
    mocks.NetworkMgr._connected = false
    e:_sendReadingDay("book", true)
    assert.is_nil(data.streak_day.sent)
    mocks.NetworkMgr._connected = true
    e:_sendReadingDay("book", true) -- first API attempt fails
    assert.is_nil(data.streak_day.sent)
    e:_sendReadingDay("book", true)
    assert.is_true(data.streak_day.sent)
    mocks.NetworkMgr._connected = false
  end)
end)
