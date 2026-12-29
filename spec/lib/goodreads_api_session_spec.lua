local mocks = require("spec.support.koreader_mocks")
local Api = require("shelfsync/lib/goodreads/api")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local Trapper = require("ui/trapper")
local NetworkManager = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("shelfsync/lib/common/safe_logger")

describe("GoodreadsApi session cookies", function()
  local api, requests, responses, settings_data, sent_cookies, timeouts

  before_each(function()
    mocks.reset()
    requests = {}
    responses = {}
    sent_cookies = {}
    timeouts = {}
    settings_data = { session_cookie = "goodreads-session=secret" }
    api = setmetatable({
      settings = {
        readSetting = function(_, key) return settings_data[key] end,
        updateSetting = function(_, key, value) settings_data[key] = value end,
        debugLog = function() end,
        debugWarn = function() end,
      },
    }, { __index = Api })

    stub(NetworkManager, "isConnected", function() return true end)
    stub(Trapper, "dismissableRunInSubprocess", function(_, fn) return true, fn() end)
    stub(socketutil, "set_timeout", function(_, timeout, maxtime)
      timeouts[#timeouts + 1] = { timeout, maxtime }
    end)
    stub(socketutil, "reset_timeout", function() end)
    ltn12.source = ltn12.source or {}
    stub(ltn12.source, "string", function(s) return s end)
    stub(socketutil, "table_sink", function(chunks)
      return function(chunk)
        if chunk then chunks[#chunks + 1] = chunk end
        return 1
      end
    end)
    stub(http, "request", function(request)
      requests[#requests + 1] = request
      sent_cookies[#requests] = request.headers and request.headers.Cookie
      local response = responses[#requests]
      assert.is_truthy(response, "unexpected HTTP request " .. tostring(request.url))
      if response.during then response.during() end
      if response.body then request.sink(response.body) end
      return 1, response.code, response.headers or {}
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

  local function set_session(code)
    return { code = code or 200, body = "page", headers = { ["set-cookie"] = "_session_id2=fresh; path=/; HttpOnly" } }
  end

  it("sends cookies Goodreads set with the requests that follow", function()
    responses[1] = set_session()
    responses[2] = { code = 200, body = "page", headers = {} }
    responses[3] = { code = 200, body = "page", headers = {} }

    local _, _, headers = api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/review/list")
    api:request("https://www.goodreads.com/book/show/1")

    assert.equals("goodreads-session=secret", sent_cookies[1])
    assert.equals("goodreads-session=secret; _session_id2=fresh", sent_cookies[2])
    assert.equals("goodreads-session=secret; _session_id2=fresh", sent_cookies[3])
    assert.is_nil(headers["x-session-cookie"])
    assert.equals("goodreads-session=secret", settings_data.session_cookie)
  end)

  it("keeps cookies set on every hop of a redirect", function()
    responses[1] = { code = 302, headers = { location = "/", ["set-cookie"] = "first=1; path=/" } }
    responses[2] = { code = 200, body = "page", headers = { ["set-cookie"] = "second=2; path=/" } }
    responses[3] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/review/list")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=secret; first=1; second=2", sent_cookies[3])
  end)

  it("drops them when the saved cookie changes", function()
    responses[1] = set_session()
    responses[2] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    settings_data.session_cookie = "goodreads-session=new"
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=new", sent_cookies[2])
  end)

  it("drops them when the saved cookie is removed, even if it's restored later", function()
    responses[1] = set_session()
    responses[2] = { code = 200, body = "page", headers = {} }
    responses[3] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    settings_data.session_cookie = nil
    api:request("https://www.goodreads.com/")
    settings_data.session_cookie = "goodreads-session=secret"
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=secret", sent_cookies[3])
  end)

  it("doesn't keep cookies from a request sent before the saved cookie changed", function()
    responses[1] = set_session()
    responses[1].during = function() settings_data.session_cookie = "goodreads-session=new" end
    responses[2] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=new", sent_cookies[2])
  end)

  it("adds cookies from a slower response to those kept since it went out", function()
    responses[1] = { code = 200, body = "page", headers = { ["set-cookie"] = "_session_id2=old; path=/" } }
    responses[2] = { code = 200, body = "page", headers = { ["set-cookie"] = "analytics=1; path=/" } }
    -- Another request, sent and back before the first is.
    responses[2].during = function() api:request("https://www.goodreads.com/") end
    responses[3] = set_session()
    responses[4] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=secret; _session_id2=old", sent_cookies[3])
    assert.equals("goodreads-session=secret; _session_id2=fresh; analytics=1", sent_cookies[4])
  end)

  it("keeps cookies for the saved cookie a retry went out with", function()
    Trapper.dismissableRunInSubprocess:revert()
    local attempts = 0
    stub(Trapper, "dismissableRunInSubprocess", function(_, fn)
      attempts = attempts + 1
      if attempts == 1 then
        settings_data.session_cookie = "goodreads-session=new"
        return false
      end
      return true, fn()
    end)
    responses[1] = set_session()
    responses[2] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=new", sent_cookies[1])
    assert.equals("goodreads-session=new; _session_id2=fresh", sent_cookies[2])
  end)

  it("lets the UI process a dismissed request before retrying it", function()
    Trapper.dismissableRunInSubprocess:revert()
    local attempts = 0
    stub(Trapper, "dismissableRunInSubprocess", function(_, fn)
      attempts = attempts + 1
      if attempts == 1 then return false end
      return true, fn()
    end)

    local retry_callback, retry_delay
    stub(UIManager, "scheduleIn", function(_, delay, callback)
      retry_delay = delay
      retry_callback = callback
    end)
    responses[1] = { code = 200, body = "page", headers = {} }

    local result
    local request = coroutine.create(function()
      result = api:request("https://www.goodreads.com/review/edit/42")
    end)
    local resumed, err = coroutine.resume(request)

    assert.is_true(resumed, err)
    assert.equals(1, attempts)
    assert.equals("suspended", coroutine.status(request))
    assert.equals(0.1, retry_delay)
    assert.is_function(retry_callback)

    retry_callback()

    assert.equals("dead", coroutine.status(request))
    assert.equals(2, attempts)
    assert.equals(200, result)
  end)

  it("doesn't keep cookies from a request out while the cookie-refresher replaced the cookie", function()
    settings_data.cookie_refresh_url = "http://127.0.0.1:5080"
    settings_data.cookie_refresh_token = "refresh-token"
    responses[1] = { code = 200, body = "page", headers = { ["set-cookie"] = "aws-waf-token=stale; path=/" } }
    responses[2] = { code = 200, body = "page", headers = { ["set-cookie"] = "_session_id2=late; path=/" } }
    -- Another request, refreshed to the same cookie, before the first is back.
    responses[2].during = function() api:request("https://www.goodreads.com/") end
    responses[3] = { code = 202, body = "", headers = { ["x-amzn-waf-action"] = "challenge" } }
    responses[4] = { code = 200, body = "goodreads-session=secret" }
    responses[5] = { code = 200, body = "page", headers = {} }
    responses[6] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("http://127.0.0.1:5080/refresh", requests[4].url)
    assert.equals("goodreads-session=secret", sent_cookies[5])
    assert.equals("goodreads-session=secret", sent_cookies[6])
  end)

  it("waits for the browser refresh before removing a book after a WAF challenge", function()
    settings_data.cookie_refresh_url = "https://refresher.example/accounts/jose"
    settings_data.cookie_refresh_token = "refresh-token"
    responses[1] = {
      code = 202,
      body = "challenge",
      headers = { ["x-amzn-waf-action"] = "challenge" },
    }
    responses[2] = { code = 200, body = "goodreads-session=refreshed; aws-waf-token=solved" }
    responses[3] = {
      code = 200,
      body = '<meta name="csrf-token" content="fresh-csrf"><a href="/user/show/123">',
    }
    responses[4] = { code = 302, headers = { location = "/review/list" } }

    local result = api:removeRead("42")

    assert.same({ id = "42" }, result)
    assert.equals("https://refresher.example/accounts/jose/refresh", requests[2].url)
    assert.equals("refresh-token", requests[2].headers["X-Auth-Token"])
    assert.is_true(timeouts[2][1] > 60)
    assert.is_true(timeouts[2][2] > 60)
    assert.equals("https://www.goodreads.com/", requests[3].url)
    assert.equals("https://www.goodreads.com/review/destroy/42", requests[4].url)
    assert.equals("goodreads-session=refreshed; aws-waf-token=solved", sent_cookies[4])
  end)

  it("drops them when the cookie-refresher replaces the cookie, even with the same one", function()
    settings_data.cookie_refresh_url = "http://127.0.0.1:5080"
    settings_data.cookie_refresh_token = "refresh-token"
    responses[1] = { code = 200, body = "page", headers = { ["set-cookie"] = "aws-waf-token=stale; path=/" } }
    responses[2] = { code = 202, body = "", headers = { ["x-amzn-waf-action"] = "challenge" } }
    responses[3] = { code = 200, body = "goodreads-session=secret" }
    responses[4] = { code = 200, body = "page", headers = {} }
    responses[5] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    local code = api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals(200, code)
    assert.equals("http://127.0.0.1:5080/refresh", requests[3].url)
    assert.equals("goodreads-session=secret; aws-waf-token=stale", sent_cookies[2])
    assert.equals("goodreads-session=secret", sent_cookies[4])
    assert.equals("goodreads-session=secret", sent_cookies[5])
  end)

  it("doesn't keep cookies set before the cookie-refresher replaced the cookie", function()
    settings_data.cookie_refresh_url = "http://127.0.0.1:5080"
    settings_data.cookie_refresh_token = "refresh-token"
    responses[1] = {
      code = 202,
      body = "",
      headers = { ["x-amzn-waf-action"] = "challenge", ["set-cookie"] = "aws-waf-token=challenged; path=/" },
    }
    responses[2] = { code = 200, body = "goodreads-session=secret; aws-waf-token=solved" }
    responses[3] = { code = 200, body = "page", headers = {} }
    responses[4] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("http://127.0.0.1:5080/refresh", requests[2].url)
    assert.equals("goodreads-session=secret; aws-waf-token=solved", sent_cookies[3])
    assert.equals("goodreads-session=secret; aws-waf-token=solved", sent_cookies[4])
  end)

  it("drops them when Goodreads asks to sign in again", function()
    stub(api, "notifyAuthFailure")
    responses[1] = set_session()
    responses[2] = { code = 401, body = "", headers = {} }
    responses[3] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    local _, _, _, err = api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("Unauthorized", err)
    assert.equals("goodreads-session=secret", sent_cookies[3])
  end)

  it("keeps cookies for a new saved cookie when a request sent before it gets a 401", function()
    stub(api, "notifyAuthFailure")
    responses[1] = { code = 401, body = "", headers = {} }
    responses[1].during = function()
      settings_data.session_cookie = "goodreads-session=new"
      api:request("https://www.goodreads.com/")
    end
    responses[2] = set_session()
    responses[3] = { code = 200, body = "page", headers = {} }

    local _, _, _, err = api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("Unauthorized", err)
    assert.equals("goodreads-session=new; _session_id2=fresh", sent_cookies[3])
  end)

  it("keeps the cookie-refresher's replacement when a request sent before it gets a 401", function()
    stub(api, "notifyAuthFailure")
    settings_data.cookie_refresh_url = "http://127.0.0.1:5080"
    settings_data.cookie_refresh_token = "refresh-token"
    responses[1] = { code = 200, body = "page", headers = { ["set-cookie"] = "_session_id2=old; path=/" } }
    responses[2] = { code = 401, body = "", headers = {} }
    -- Another request, refreshed to the same cookie, before the first is back.
    responses[2].during = function() api:request("https://www.goodreads.com/") end
    responses[3] = { code = 202, body = "", headers = { ["x-amzn-waf-action"] = "challenge" } }
    responses[4] = { code = 200, body = "goodreads-session=secret" }
    responses[5] = set_session()
    responses[6] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    local _, _, _, err = api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("Unauthorized", err)
    assert.equals("http://127.0.0.1:5080/refresh", requests[4].url)
    assert.equals("goodreads-session=secret; _session_id2=fresh", sent_cookies[6])
  end)

  it("doesn't keep cookies set by another site", function()
    responses[1] = { code = 200, body = "page", headers = { ["set-cookie"] = "tracker=1; path=/" } }
    responses[2] = { code = 200, body = "page", headers = {} }

    api:request("https://example.com/collect")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=secret", sent_cookies[2])
  end)

  it("doesn't take a response header of the same name as kept cookies", function()
    responses[1] = { code = 200, body = "page", headers = { ["x-session-cookie"] = "planted=1" } }
    responses[2] = { code = 200, body = "page", headers = {} }

    api:request("https://www.goodreads.com/")
    api:request("https://www.goodreads.com/")

    assert.equals("goodreads-session=secret", sent_cookies[2])
  end)

  it("sends a shelf change with the session its CSRF token came from", function()
    responses[1] = {
      code = 200,
      body = '<meta name="csrf-token" content="token-for-fresh" />',
      headers = { ["set-cookie"] = "_session_id2=fresh; path=/; HttpOnly" },
    }
    responses[2] = { code = 404, body = "Page not found", headers = {} }

    api:updateUserBook("286957", 2)

    assert.equals(2, #requests)
    assert.equals("https://www.goodreads.com/shelf/add_to_shelf", requests[2].url)
    assert.equals("token-for-fresh", requests[2].headers["X-CSRF-Token"])
    assert.equals("goodreads-session=secret; _session_id2=fresh", sent_cookies[2])
  end)

  it("reports a rejected cookie when a page ends up on the sign-in page", function()
    stub(api, "notifyAuthFailure")
    responses[1] = { code = 302, headers = { location = "https://www.goodreads.com/user/sign_in" } }
    responses[2] = {
      code = 200,
      body = '<form action="/user/sign_in"><input name="email" /></form>',
      headers = {},
    }

    local _, _, _, err = api:request("https://www.goodreads.com/book/show/1")

    assert.equals("Unauthorized", err)
    assert.stub(api.notifyAuthFailure).was_called(1)
  end)

  it("doesn't mistake a search for \"signin\" for the sign-in page", function()
    stub(api, "notifyAuthFailure")
    responses[1] = { code = 200, body = "results", headers = {} }

    local code, _, _, err = api:request("https://www.goodreads.com/search?q=signing")

    assert.equals(200, code)
    assert.is_nil(err)
    assert.stub(api.notifyAuthFailure).was_not_called()
  end)

  it("reports a rejected cookie instead of updating a shelf from the signed-out homepage", function()
    stub(api, "notifyAuthFailure")
    responses[1] = {
      code = 200,
      body = '<meta name="csrf-token" content="anon" /><a href="/user/sign_in">Sign in</a>',
      headers = {},
    }

    local result = api:updateUserBook("286957", 2)

    assert.is_nil(result)
    assert.equals(1, #requests)
    assert.stub(api.notifyAuthFailure).was_called(1)
  end)

  describe("when the homepage is signed out and the cookie-refresher is set up", function()
    local signed_out = {
      code = 200,
      body = '<meta name="csrf-token" content="anon" /><a href="/user/sign_in">Sign in</a>',
      headers = {},
    }

    before_each(function()
      stub(api, "notifyAuthFailure")
      settings_data.cookie_refresh_url = "http://127.0.0.1:5080"
      settings_data.cookie_refresh_token = "refresh-token"
      responses[1] = signed_out
      responses[2] = { code = 200, body = "goodreads-session=refreshed" }
    end)

    it("refreshes the cookie and goes on with the change", function()
      responses[3] = {
        code = 200,
        body = '<meta name="csrf-token" content="fresh-csrf"><a href="/user/show/123">',
      }
      responses[4] = { code = 302, headers = { location = "/review/list" } }

      local result = api:removeRead("42")

      assert.same({ id = "42" }, result)
      assert.equals("http://127.0.0.1:5080/refresh", requests[2].url)
      assert.is_truthy(requests[4].source:find("authenticity_token=fresh-csrf", 1, true))
      assert.equals("goodreads-session=refreshed", sent_cookies[4])
      assert.equals("goodreads-session=refreshed", settings_data.session_cookie)
      assert.stub(api.notifyAuthFailure).was_not_called()
    end)

    it("reports the session, without sending the change, if it's still signed out", function()
      api.last_csrf = "stale"
      responses[3] = signed_out

      assert.is_nil(api:removeRead("42"))

      assert.equals(3, #requests)
      assert.stub(api.notifyAuthFailure).was_called(1)
    end)

    it("reports the session, without sending the change, if the cookie-refresher fails", function()
      responses[2] = { code = 500, body = "" }

      assert.is_nil(api:removeRead("42"))

      assert.equals(2, #requests)
      assert.stub(api.notifyAuthFailure).was_called(1)
    end)
  end)

  it("doesn't take another page that links to sign-in for a rejected cookie", function()
    stub(api, "notifyAuthFailure")
    responses[1] = { code = 200, body = '<a href="/user/sign_in">Sign in</a>', headers = {} }

    local code, _, _, err = api:request("https://www.goodreads.com/book/show/1")

    assert.equals(200, code)
    assert.is_nil(err)
    assert.stub(api.notifyAuthFailure).was_not_called()
  end)

  local homepage = {
    code = 200,
    body = '<meta name="csrf-token" content="token" /><a href="/user/show/1">Me</a>',
    headers = {},
  }
  local bot_check = { code = 202, body = "challenge", headers = { ["x-amzn-waf-action"] = "challenge" } }

  it("takes a shelf Goodreads accepted as set when reading it back hits the bot check", function()
    responses[1] = homepage
    responses[2] = { code = 200, body = "ok", headers = {} }
    responses[3] = bot_check

    local result = api:updateUserBook("286957", 2)

    assert.equals(3, #requests)
    assert.equals(2, result.status_id)
    assert.equals("286957", result.book_id)
    assert.equals("currently-reading", result.shelf)
  end)

  it("doesn't take a shelf as set when the change itself hit the bot check", function()
    responses[1] = homepage
    responses[2] = bot_check
    responses[3] = bot_check

    local result = api:updateUserBook("286957", 2)

    assert.is_nil(result)
    assert.equals(2, #requests)
    assert.matches("bot check", api:lastFailureReason())
  end)

  describe("when the session expires between the homepage and the change", function()
    before_each(function()
      stub(api, "notifyAuthFailure")
      responses[1] = homepage
      responses[2] = {
        code = 200,
        body = '<form action="/user/sign_in"><input name="email" /></form>',
        headers = {},
      }
      responses[3] = bot_check
    end)

    after_each(function()
      assert.equals(2, #requests)
      assert.stub(api.notifyAuthFailure).was_called(1)
    end)

    it("doesn't take a shelf as set", function()
      assert.is_nil(api:updateUserBook("286957", 3))
    end)

    it("doesn't take progress as sent", function()
      assert.is_nil(api:updateProgress("286957", 33, "percent"))
    end)

    it("doesn't take a book as removed", function()
      assert.is_nil(api:removeRead("286957"))
    end)
  end)

  it("says Goodreads didn't answer when a request times out", function()
    responses[1] = { code = "timeout", body = "", headers = {} }

    assert.is_nil(api:updateProgress("286957", 33, "percent"))
    assert.matches("didn't answer", api:lastFailureReason())
  end)

  it("doesn't take progress stopped by the bot check as sent", function()
    responses[1] = homepage
    responses[2] = bot_check

    local result = api:updateProgress("286957", 33, "percent")

    assert.is_nil(result)
    assert.equals(2, #requests)
    assert.matches("bot check", api:lastFailureReason())
  end)

  it("says the bot check stopped a write that couldn't get a CSRF token", function()
    responses[1] = bot_check

    assert.is_nil(api:updateProgress("286957", 33, "percent"))
    assert.matches("bot check", api:lastFailureReason())
  end)

  describe("when a request isn't answered", function()
    local logged, verbose

    before_each(function()
      logged, verbose = {}, {}
      stub(logger, "warn", function(text) table.insert(logged, text) end)
      api.settings.debugWarn = function(_, text) table.insert(verbose, text) end
    end)

    after_each(function() logger.warn:revert() end)

    -- The book's only named in the log with verbose logging on.
    local function assertBookOnlyInVerboseLog()
      assert.is_true(#logged > 0)
      assert.is_nil(table.concat(logged, "\n"):find("286957", 1, true))
      assert.is_truthy(table.concat(verbose, "\n"):find("286957", 1, true))
    end

    it("doesn't log which book it was for while offline", function()
      NetworkManager.isConnected:revert()
      stub(NetworkManager, "isConnected", function() return false end)

      api:findUserBook("286957")

      assert.equals(0, #requests)
      assertBookOnlyInVerboseLog()
    end)

    it("doesn't log which book it was for when it's interrupted", function()
      Trapper.dismissableRunInSubprocess:revert()
      stub(Trapper, "dismissableRunInSubprocess", function() return false end)

      api:findUserBook("286957")

      assertBookOnlyInVerboseLog()
    end)
  end)

  it("only names the book in the verbose log when its page is read after a progress update", function()
    local logged, verbose = {}, {}
    stub(logger, "info", function(text) table.insert(logged, text) end)
    stub(logger, "warn", function(text) table.insert(logged, text) end)
    finally(function()
      logger.info:revert()
      logger.warn:revert()
    end)
    api.settings.debugLog = function(_, text) table.insert(verbose, text) end
    responses[1] = homepage
    responses[2] = { code = 200, body = "{}", headers = {} }
    responses[3] = { code = 302, headers = { location = "/book/show/286957-some-title?ref=some-title" } }
    responses[4] = { code = 200, body = "page", headers = {} }

    api:updateProgress("286957", 33, "percent")

    assert.equals(4, #requests)
    local log = table.concat(logged, "\n")
    assert.is_truthy(log:find("url=https://www.goodreads.com/book/show/[id] code=302", 1, true))
    assert.is_nil(log:find("286957", 1, true))
    assert.is_nil(log:find("some-title", 1, true))
    assert.is_truthy(table.concat(verbose, "\n"):find("/book/show/286957-some-title?ref=some-title", 1, true))
  end)

  it("has no failure reason once a request gets through", function()
    responses[1] = bot_check
    api:updateProgress("286957", 33, "percent")
    responses[2] = homepage

    api:refreshSession()

    assert.is_nil(api:lastFailureReason())
  end)
end)
