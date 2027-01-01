local mocks = require("spec.support.koreader_mocks")
package.loaded.htmlparser = package.loaded.htmlparser or { parse = function() end }
local Api = require("shelfsync/lib/storygraph/api")
local StoryGraphProvider = require("shelfsync/lib/storygraph/provider")
local Cache = require("shelfsync/lib/common/cache")
local SyncEngine = require("shelfsync/lib/common/sync_engine")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local NetworkManager = require("ui/network/manager")
local VERSION = require("shelfsync_version")
local expected_ua = "ShelfSync/" .. table.concat(VERSION, ".")

describe("StoryGraph headers and failure reasons", function()
  local api, settings, requests, responses

  before_each(function()
    mocks.reset()
    settings = { session_cookie = "existing-session", remember_token = "existing-remember" }
    api = setmetatable({
      settings = {
        readSetting = function(_, key) return settings[key] end,
        updateSetting = function(_, key, value) settings[key] = value end,
        debugLog = function() end,
        debugWarn = function() end,
      },
    }, { __index = Api })
    requests = {}
    responses = {
      { 200, "OK", {} },
    }
    stub(NetworkManager, "isConnected", function() return true end)
    stub(Trapper, "dismissableRunInSubprocess", function(_, fn) return true, fn() end)
    stub(socketutil, "set_timeout", function() end)
    stub(socketutil, "reset_timeout", function() end)
    stub(socketutil, "table_sink", function(t)
      return function(chunk) if chunk then t[#t + 1] = chunk end return 1 end
    end)
    ltn12.source = ltn12.source or {}
    stub(ltn12.source, "string", function(s)
      return function() local chunk = s; s = nil; return chunk end
    end)
    stub(http, "request", function(req)
      requests[#requests + 1] = req
      req.body = req.source and req.source() or nil
      local response = responses[#requests] or { 200, "OK", {} }
      if type(response) == "function" then
        return response(req)
      end
      req.sink(response[2])
      return 1, response[1], response[3]
    end)
  end)

  after_each(function()
    mock.revert(NetworkManager)
    mock.revert(Trapper)
    mock.revert(socketutil)
    mock.revert(ltn12.source)
    mock.revert(http)
    mock.revert(UIManager)
  end)

  it("sends neutral client headers without browser metadata on GET requests", function()
    api:request("https://app.thestorygraph.com/books/1", "GET")
    local h = requests[1].headers
    assert.equals(expected_ua, h["User-Agent"])
    assert.equals("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", h["Accept"])
    assert.is_nil(h["Origin"])
    assert.is_nil(h["DNT"])
    assert.is_nil(h["X-Requested-With"])
    assert.is_nil(h["Sec-Ch-Ua"])
    assert.is_nil(h["Sec-Ch-Ua-Mobile"])
    assert.is_nil(h["Sec-Ch-Ua-Platform"])
    assert.is_nil(h["Sec-Fetch-Site"])
    assert.is_nil(h["Sec-Fetch-Mode"])
    assert.is_nil(h["Sec-Fetch-Dest"])
    assert.is_nil(h["Sec-Fetch-User"])
  end)

  it("treats omitted method as GET for default headers", function()
    api:request("https://app.thestorygraph.com/books/1")
    local h = requests[1].headers
    assert.equals(expected_ua, h["User-Agent"])
    assert.equals("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", h["Accept"])
    assert.is_nil(h["Origin"])
    assert.is_nil(h["DNT"])
    assert.is_nil(h["X-Requested-With"])
    assert.is_nil(h["Sec-Ch-Ua"])
    assert.is_nil(h["Sec-Ch-Ua-Mobile"])
    assert.is_nil(h["Sec-Ch-Ua-Platform"])
    assert.is_nil(h["Sec-Fetch-Site"])
    assert.is_nil(h["Sec-Fetch-Mode"])
    assert.is_nil(h["Sec-Fetch-Dest"])
    assert.is_nil(h["Sec-Fetch-User"])
  end)

  it("sends Origin and Turbo Accept on POST and DELETE without browser metadata and allows custom_headers overrides", function()
    api:request("https://app.thestorygraph.com/update-progress", "POST", { a = "1" }, {
      ["X-Requested-With"] = "XMLHttpRequest",
      ["Accept"] = "text/javascript",
    })
    local post_h = requests[1].headers
    assert.equals(expected_ua, post_h["User-Agent"])
    assert.equals("https://app.thestorygraph.com", post_h["Origin"])
    assert.is_nil(post_h["Sec-Ch-Ua"])
    assert.is_nil(post_h["Sec-Ch-Ua-Mobile"])
    assert.is_nil(post_h["Sec-Ch-Ua-Platform"])
    assert.is_nil(post_h["Sec-Fetch-Site"])
    assert.is_nil(post_h["Sec-Fetch-Mode"])
    assert.is_nil(post_h["Sec-Fetch-Dest"])
    assert.is_nil(post_h["Sec-Fetch-User"])
    assert.is_nil(post_h["DNT"])
    assert.equals("XMLHttpRequest", post_h["X-Requested-With"])
    assert.equals("text/javascript", post_h["Accept"])

    api:request("https://app.thestorygraph.com/books/1", "DELETE")
    local del_h = requests[2].headers
    assert.equals(expected_ua, del_h["User-Agent"])
    assert.equals("https://app.thestorygraph.com", del_h["Origin"])
    assert.equals("text/vnd.turbo-stream.html, text/html, application/xhtml+xml", del_h["Accept"])
    assert.is_nil(del_h["X-Requested-With"])
    assert.is_nil(del_h["Sec-Ch-Ua"])
    assert.is_nil(del_h["Sec-Ch-Ua-Mobile"])
    assert.is_nil(del_h["Sec-Ch-Ua-Platform"])
    assert.is_nil(del_h["Sec-Fetch-Site"])
    assert.is_nil(del_h["Sec-Fetch-Mode"])
    assert.is_nil(del_h["Sec-Fetch-Dest"])
    assert.is_nil(del_h["Sec-Fetch-User"])
    assert.is_nil(del_h["DNT"])
  end)

  it("tracks lastFailureReason for Cloudflare challenge, plain 403, and no response, clearing on 200", function()
    responses[1] = { 403, "Just a moment", { ["cf-mitigated"] = "challenge" } }
    api:request("https://app.thestorygraph.com/books/1", "GET")
    assert.equals("blocked by StoryGraph's Cloudflare check, try again in a few minutes", api:lastFailureReason())

    responses[2] = { 403, "Forbidden", {} }
    api:request("https://app.thestorygraph.com/books/1", "GET")
    assert.equals("blocked by StoryGraph (HTTP 403), try again in a few minutes", api:lastFailureReason())

    responses[3] = function() return nil, "timeout" end
    api:request("https://app.thestorygraph.com/books/1", "GET")
    assert.equals("StoryGraph didn't answer, or the request was interrupted", api:lastFailureReason())

    responses[4] = { 200, "OK", {} }
    api:request("https://app.thestorygraph.com/books/1", "GET")
    assert.is_nil(api:lastFailureReason())

    Trapper.dismissableRunInSubprocess:revert()
    stub(Trapper, "dismissableRunInSubprocess", function() return false end)
    stub(UIManager, "scheduleIn", function() end)
    api:request("https://app.thestorygraph.com/books/1", "GET")
    assert.equals("StoryGraph didn't answer, or the request was interrupted", api:lastFailureReason())
  end)

  it("logs cf_mitigated and surfaces failure reason in findBooks", function()
    responses[1] = { 403, "Just a moment", { ["cf-mitigated"] = "challenge", ["content-type"] = "text/html" } }
    local books, err = api:findBooks("Dune", "Frank Herbert")
    assert.same({}, books)
    assert.equals("blocked by StoryGraph's Cloudflare check, try again in a few minutes", err)
    assert.is_truthy(table.concat(mocks.LOG, "\n"):find("cf_mitigated=%s*challenge"))
  end)

  it("logs cf_mitigated on switchEdition GET failure", function()
    responses[1] = { 403, "Just a moment", { ["cf-mitigated"] = "challenge", ["content-type"] = "text/html" } }
    local ok = api:switchEdition("book-1", "book-2")
    assert.is_false(ok)
    assert.is_truthy(table.concat(mocks.LOG, "\n"):find("cf_mitigated=%s*challenge"))
  end)

  it("forwards lastFailureReason from StoryGraph:pushProgress when updatePage fails", function()
    responses[1] = { 403, "Just a moment", { ["cf-mitigated"] = "challenge", ["content-type"] = "text/html" } }
    local provider = setmetatable({ api = api }, { __index = StoryGraphProvider })
    local res, err = provider:pushProgress({ id = "book-1_read" }, 42, "pages", "/books/dune.epub")
    assert.is_nil(res)
    assert.equals("blocked by StoryGraph's Cloudflare check, try again in a few minutes", err)

    responses[2] = { 403, "Forbidden", {} }
    res, err = provider:pushProgress({ id = "book-1_read" }, 42, "pages", "/books/dune.epub")
    assert.is_nil(res)
    assert.equals("blocked by StoryGraph (HTTP 403), try again in a few minutes", err)
  end)

  it("surfaces cache:failureReason on gesture cacheUserBook failure in SyncEngine", function()
    responses[1] = { 403, "Just a moment", { ["cf-mitigated"] = "challenge" } }
    local ui = {
      document = { file = "/books/dune.epub", getPageCount = function() return 100 end },
      getCurrentPage = function() return 10 end,
    }
    local state = { book_status = {} }
    local shared_settings = {
      bookLinked = function() return true end,
      getLinkedBookId = function() return "book-1" end,
      readBookSetting = function() return "book-1" end,
      readBookSettings = function() return {} end,
      debugLog = function() end,
    }
    local cache = Cache:new {
      api = api,
      ui = ui,
      state = state,
      settings = shared_settings,
      provider = setmetatable({ api = api }, { __index = StoryGraphProvider }),
      wifi = { withWifi = function(_, fn) fn(true) end },
      user = { getId = function() return 1 end },
    }
    local engine = SyncEngine:new {
      label = "StoryGraph",
      ui = ui,
      state = state,
      settings = shared_settings,
      api = api,
      cache = cache,
      wifi = { withWifi = function(_, fn) fn(true) end },
      isActive = function() return true end,
      syncFileUpdates = function() return true end,
      registerHighlight = function() end,
    }
    local got_result, got_reason
    engine:onUpdateProgress(function(result, reason)
      got_result = result
      got_reason = reason
    end, true, true)
    assert.is_nil(got_result)
    assert.equals("blocked by StoryGraph's Cloudflare check, try again in a few minutes", got_reason)
  end)
end)
