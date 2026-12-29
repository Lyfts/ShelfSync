require("spec.support.koreader_mocks")

local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")

local transport_error = "host or service not provided, or not known"
local decode = setmetatable({ simple = {} }, {
  __call = function() return nil end,
})

package.loaded["socket.http"] = {
  request = function() return nil, transport_error end,
}
package.loaded["ltn12"] = {
  source = { string = function() return function() end end },
}
package.loaded["json"] = {
  encode = function() return "{}" end,
  decode = decode,
  util = { null = {}, InitArray = function(values) return values end },
}
package.loaded["socketutil"] = {
  set_timeout = function() end,
  reset_timeout = function() end,
  table_sink = function() return function() end end,
}
Trapper.dismissableRunInSubprocess = function(_, fn)
  return true, fn()
end

local PageboundApi = require("shelfsync/lib/pagebound/api")
local SETTING = require("shelfsync/lib/common/constants/settings")

describe("PageboundApi network transport failures", function()
  before_each(function()
    NetworkMgr._connected = true
    NetworkMgr._online = true
  end)

  it("returns the transport error when an authenticated request cannot connect", function()
    local values = {
      [SETTING.PAGEBOUND.API_TOKEN] = "api-token",
      [SETTING.PAGEBOUND.FIREBASE_ID_TOKEN] = "firebase-token",
      [SETTING.PAGEBOUND.REFRESH_TOKEN] = "refresh-token",
      [SETTING.PAGEBOUND.TOKEN_EXPIRES_AT] = os.time() + 3600,
    }
    PageboundApi.settings = {
      readSetting = function(_, key) return values[key] end,
      updateSetting = function(_, key, value) values[key] = value end,
      debugWarn = function() end,
    }

    local code, err = PageboundApi:request("/api/v1/books", "GET")

    assert.is_nil(code)
    assert.are.equal(transport_error, err)
  end)

  it("does not report a Firebase transport failure as an authentication failure", function()
    local values = {
      [SETTING.PAGEBOUND.EMAIL] = "reader@example.test",
      [SETTING.PAGEBOUND.PASSWORD_PLAIN] = "password",
    }
    local notified = false
    PageboundApi.settings = {
      readSetting = function(_, key) return values[key] end,
      updateSetting = function(_, key, value) values[key] = value end,
      debugWarn = function() end,
    }
    PageboundApi.on_error = function() notified = true end

    local code, err = PageboundApi:request("/api/v1/books", "GET")

    assert.is_nil(code)
    assert.is_truthy(err and err:find(transport_error, 1, true))
    assert.is_false(notified)
  end)
end)

describe("PageboundApi status updates and reading goals", function()
  local original_find, original_request
  local existing, payload, method

  before_each(function()
    original_find, original_request = PageboundApi.findUserBook, PageboundApi.request
    PageboundApi.settings = nil
    existing = { id = "entry", user_book_uuid = "entry", status_id = 2, challenge_year = 2020 }
    PageboundApi.findUserBook = function() return existing end
    PageboundApi.request = function(_, _, request_method, body)
      method, payload = request_method, body
      return 200
    end
  end)

  after_each(function()
    PageboundApi.findUserBook, PageboundApi.request = original_find, original_request
  end)

  it("includes a finished book in the goal for the finished date's year", function()
    local status = require("shelfsync/lib/pagebound/constants").STATUS
    PageboundApi:updateUserBook(123, status.FINISHED, nil, "book")
    assert.are.equal("PUT", method)
    local today = os.date("*t")
    assert.are.equal(("%d/%d/%d"):format(today.month, today.day, today.year), payload.finished_reading_at)
    assert.are.equal(today.year, payload.challenge_year)
  end)

  it("sets the goal year when creating a finished book", function()
    existing = {}
    local status = require("shelfsync/lib/pagebound/constants").STATUS
    PageboundApi:updateUserBook(123, status.FINISHED, nil, "book")
    assert.are.equal("POST", method)
    assert.are.equal(tonumber(payload.finished_reading_at:match("(%d%d%d%d)$")), payload.challenge_year)
  end)

  it("uses the queued finish date and year in a new reading without a known start date", function()
    existing = {}
    local status = require("shelfsync/lib/pagebound/constants").STATUS
    local finished_at = os.time { year = 2026, month = 12, day = 31, hour = 23, min = 55, sec = 0 }
    PageboundApi:updateUserBook(123, status.FINISHED, nil, "book", finished_at)
    assert.are.equal("POST", method)
    assert.are.equal("12/31/2026", payload.started_reading_at)
    assert.are.equal("12/31/2026", payload.finished_reading_at)
    assert.are.equal(2026, payload.challenge_year)
  end)

  it("preserves the goal year for other status updates", function()
    local status = require("shelfsync/lib/pagebound/constants").STATUS
    PageboundApi:updateUserBook(123, status.READING, nil, "book")
    assert.are.equal(2020, payload.challenge_year)
  end)
end)
