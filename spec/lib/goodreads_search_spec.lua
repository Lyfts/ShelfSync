local mocks = require("spec.support.koreader_mocks")
local dkjson = require("dkjson")
local Api = require("shelfsync/lib/goodreads/api")
local BaseProvider = require("shelfsync/lib/common/base_provider")
local json = require("json")
local http = require("socket.http")
local socketutil = require("socketutil")
local Trapper = require("ui/trapper")
local NetworkManager = require("ui/network/manager")

describe("GoodreadsApi:findBooks", function()
  local api, requests, responses, orig_decode

  before_each(function()
    mocks.reset()
    orig_decode = json.decode
    json.decode = function(text)
      local value, _, err = dkjson.decode(text, 1, dkjson.null)
      if err then error(err) end
      return value
    end

    requests = {}
    responses = {}
    local settings_data = { session_cookie = "goodreads-session=secret" }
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
    stub(socketutil, "set_timeout", function() end)
    stub(socketutil, "reset_timeout", function() end)
    stub(socketutil, "table_sink", function(chunks)
      return function(chunk)
        if chunk then chunks[#chunks + 1] = chunk end
        return 1
      end
    end)
    stub(http, "request", function(request)
      requests[#requests + 1] = request
      local response = responses[#requests]
      assert.is_truthy(response, "unexpected HTTP request " .. tostring(request.url))
      if response.body then request.sink(response.body) end
      return 1, response.code, response.headers or {}
    end)
  end)

  after_each(function()
    json.decode = orig_decode
    mock.revert(NetworkManager)
    mock.revert(Trapper)
    mock.revert(socketutil)
    mock.revert(http)
  end)

  it("uses /book/auto_complete JSON and maps fields while guarding against null", function()
    responses[1] = {
      code = 200,
      body = dkjson.encode({
        {
          bookId = "238740256",
          title = "The Thorn Queen (The Rose Bargain, #2)",
          bookTitleBare = "The Thorn Queen",
          author = { name = "Sasha Peyton Smith" },
          imageUrl = "https://images-na.ssl-images-amazon.com/images/S/compressed.photo.goodreads.com/books/123/238740256.jpg",
          numPages = 432,
          ratingsCount = 12345,
        },
        {
          bookId = dkjson.null,
          bookUrl = "/book/show/999-missing-id",
          title = "Mystery Book &amp; Co.",
          bookTitleBare = dkjson.null,
          author = { name = dkjson.null },
          imageUrl = dkjson.null,
          numPages = dkjson.null,
          ratingsCount = dkjson.null,
        },
      }),
    }

    local results, err = api:findBooks("The Thorn Queen", "Sasha Peyton Smith")

    assert.is_nil(err)
    assert.equals(1, #requests)
    assert.equals(
      "https://www.goodreads.com/book/auto_complete?format=json&q=The+Thorn+Queen+Sasha+Peyton+Smith",
      requests[1].url
    )
    assert.equals("application/json, text/javascript, */*; q=0.01", requests[1].headers["Accept"])
    assert.equals("XMLHttpRequest", requests[1].headers["X-Requested-With"])
    assert.equals("same-origin", requests[1].headers["Sec-Fetch-Site"])
    assert.equals("cors", requests[1].headers["Sec-Fetch-Mode"])
    assert.equals("empty", requests[1].headers["Sec-Fetch-Dest"])

    assert.equals(2, #results)
    assert.equals("238740256", results[1].book_id)
    assert.equals("The Thorn Queen (The Rose Bargain, #2)", results[1].title)
    assert.equals("The Thorn Queen", results[1].bare_title)
    assert.equals("Sasha Peyton Smith", results[1].contributions[1].author.name)
    assert.equals(
      "https://images-na.ssl-images-amazon.com/images/S/compressed.photo.goodreads.com/books/123/238740256.jpg",
      results[1].cached_image.url
    )
    assert.equals(432, results[1].pages)
    assert.equals(432, results[1].page_count)
    assert.equals(12345, results[1].users_count)

    assert.equals("999", results[2].book_id)
    assert.equals("Mystery Book & Co.", results[2].title)
    assert.is_nil(results[2].bare_title)
    assert.equals("Unknown Author", results[2].contributions[1].author.name)
    assert.is_nil(results[2].cached_image.url)
    assert.is_nil(results[2].pages)
    assert.is_nil(results[2].users_count)
  end)

  it("retries /book/auto_complete with title only before falling back to /search", function()
    responses[1] = { code = 200, body = "[]" }
    responses[2] = {
      code = 200,
      body = dkjson.encode({
        {
          bookId = "238740256",
          title = "The Thorn Queen (The Rose Bargain, #2)",
          bookTitleBare = "The Thorn Queen",
          author = { name = "Sasha Peyton Smith" },
          imageUrl = "https://images-na.ssl-images-amazon.com/books/238740256.jpg",
          ratingsCount = 500,
        },
      }),
    }

    local results, err = api:findBooks("The Thorn Queen", "Smith, Sasha Peyton")

    assert.is_nil(err)
    assert.equals(2, #requests)
    assert.equals(
      "https://www.goodreads.com/book/auto_complete?format=json&q=The+Thorn+Queen+Smith+Sasha+Peyton",
      requests[1].url
    )
    assert.equals(
      "https://www.goodreads.com/book/auto_complete?format=json&q=The+Thorn+Queen",
      requests[2].url
    )
    assert.equals(1, #results)
    assert.equals("238740256", results[1].book_id)
  end)

  it("falls back to /search when autocomplete returns empty or HTTP error", function()
    local ldjson = '<script type="application/ld+json">'
      .. '{"@type":"Book","name":"The Thorn Queen","image":"https://covers.example/1.jpg","bookFormat":"Hardcover",'
      .. '"author":[{"@type":"Person","name":"Sasha Peyton Smith"}]}</script>'

    -- Empty autocomplete -> /search redirect to /book/show/{id}
    responses[1] = { code = 200, body = "[]" }
    responses[2] = { code = 302, headers = { location = "/book/show/238740256-the-thorn-queen" } }
    responses[3] = { code = 200, body = ldjson }

    local results, err = api:findBooks("9780063315389")

    assert.is_nil(err)
    assert.equals(3, #requests) -- single token query: no title-only retry
    assert.equals("https://www.goodreads.com/book/auto_complete?format=json&q=9780063315389", requests[1].url)
    assert.equals("https://www.goodreads.com/search?q=9780063315389", requests[2].url)
    assert.equals("https://www.goodreads.com/book/show/238740256-the-thorn-queen", requests[3].url)
    assert.equals(1, #results)
    assert.equals("238740256", results[1].book_id)
    assert.equals("The Thorn Queen", results[1].title)
    assert.equals("Sasha Peyton Smith", results[1].contributions[1].author.name)

    -- HTTP 500 on autocomplete falls back to /search
    requests = {}
    responses = {
      { code = 500, body = "error" },
      { code = 404, body = "missing" },
      {
        code = 200,
        body = '<div data-testid="book-item-kca://book/1"><img data-testid="responsive-image" src="https://covers.example/1.jpg" /></div>'
          .. '<h3 data-testid="book-item-title"><a href="/book/show/1">Dune</a></h3>'
          .. '<span data-testid="name">Frank Herbert</span>',
      },
    }

    results, err = api:findBooks("Dune", "Frank Herbert")

    assert.is_nil(err)
    assert.equals(3, #requests)
    assert.equals("https://www.goodreads.com/search?q=Dune+Frank+Herbert", requests[3].url)
    assert.equals("1", results[1].book_id)
    assert.equals("Frank Herbert", results[1].contributions[1].author.name)
  end)

  it("re-ranks /search HTML results by author and real cover while keeping order within tiers", function()
    local html = table.concat({
      '<div data-testid="book-item-kca://book/1"><img data-testid="responsive-image" src="https://s.gr-assets.com/assets/nophoto/book/111x148.png" /></div>',
      '<div data-testid="book-item-kca://book/2"><img data-testid="responsive-image" src="https://covers.example/2.jpg" /></div>',
      '<div data-testid="book-item-kca://book/3"><img data-testid="responsive-image" src="https://s.gr-assets.com/assets/nophoto/book/111x148.png" /></div>',
      '<div data-testid="book-item-kca://book/4"><img data-testid="responsive-image" src="https://covers.example/4.jpg" /></div>',
      '<div data-testid="book-item-kca://book/5"><img data-testid="responsive-image" src="https://covers.example/5.jpg" /></div>',
      '<h3 data-testid="book-item-title"><a href="/book/show/1">The Thorn Queen by Sasha Peyton Smith</a></h3>',
      '<span data-testid="name">Unknown Author</span>',
      '<h3 data-testid="book-item-title"><a href="/book/show/2">Placeholder With Cover</a></h3>',
      '<span data-testid="name">Unknown Author</span>',
      '<h3 data-testid="book-item-title"><a href="/book/show/3">Known Author No Cover</a></h3>',
      '<span data-testid="name">Sasha Peyton Smith</span>',
      '<h3 data-testid="book-item-title"><a href="/book/show/4">Real Book First</a></h3>',
      '<span data-testid="name">Sasha Peyton Smith</span>',
      '<h3 data-testid="book-item-title"><a href="/book/show/5">Real Book Second</a></h3>',
      '<span data-testid="name">Sasha Peyton Smith</span>',
    }, "\n")

    responses[1] = { code = 200, body = "[]" }
    responses[2] = { code = 200, body = html }

    local results = api:findBooks("The Thorn Queen")

    assert.equals(5, #results)
    assert.equals("4", results[1].book_id) -- known author + real cover (first)
    assert.equals("5", results[2].book_id) -- known author + real cover (second)
    assert.equals("3", results[3].book_id) -- known author + nophoto cover
    assert.equals("2", results[4].book_id) -- unknown author + real cover
    assert.equals("1", results[5].book_id) -- unknown author + nophoto cover
  end)

  it("bounds the /search HTML author window and handles spacing over 600 bytes", function()
    local padding = string.rep("x", 800)
    local html = table.concat({
      '<div data-testid="book-item-kca://book/1"><img data-testid="responsive-image" src="https://s.gr-assets.com/assets/nophoto/book/111x148.png" /></div>',
      '<div data-testid="book-item-kca://book/2"><img data-testid="responsive-image" src="https://covers.example/2.jpg" /></div>',
      '<h3 data-testid="book-item-title"><a href="/book/show/1">No Author Card</a></h3>',
      '<div>no author span here</div>',
      '<h3 data-testid="book-item-title"><a href="/book/show/2">Real Book</a></h3>',
      padding,
      '<span data-testid="name">Sasha Peyton Smith</span>',
    }, "\n")

    responses[1] = { code = 200, body = "[]" }
    responses[2] = { code = 200, body = html }

    local results = api:findBooks("Real Book")

    assert.equals(2, #results)
    -- Card 2 gets its author even past 600 bytes, and ranks ahead of card 1.
    assert.equals("2", results[1].book_id)
    assert.equals("Sasha Peyton Smith", results[1].contributions[1].author.name)
    -- Card 1 must not steal card 2's author across the next book-item-title boundary.
    assert.equals("1", results[2].book_id)
    assert.equals("Unknown Author", results[2].contributions[1].author.name)
  end)

  it("aborts without falling back to /search on Unauthorized, WAF, or network failure", function()
    stub(api, "notifyAuthFailure")

    -- Unauthorized
    responses[1] = { code = 401, body = "" }
    local results, err = api:findBooks("The Thorn Queen", "Sasha Peyton Smith")
    assert.same({}, results)
    assert.equals("Unauthorized", err)
    assert.equals(1, #requests)

    -- WAF 202
    requests = {}
    responses = { { code = 202, body = "challenge", headers = { ["x-amzn-waf-action"] = "challenge" } } }
    results, err = api:findBooks("The Thorn Queen", "Sasha Peyton Smith")
    assert.same({}, results)
    assert.matches("WAF", err)
    assert.equals(1, #requests)

    -- Network failure (non-numeric code -> nil code_num from request())
    requests = {}
    responses = { { code = "timeout", body = "" } }
    results, err = api:findBooks("The Thorn Queen", "Sasha Peyton Smith")
    assert.same({}, results)
    assert.equals("Search failed with code unknown", err)
    assert.equals(1, #requests)
  end)
end)

describe("BaseProvider:linkBookByTitle", function()
  local function make_provider(props, results)
    local linked
    local provider = BaseProvider:new {
      label = "Goodreads",
      ui = {
        document = {
          getProps = function() return props end,
        },
      },
      user = {
        getId = function() return 1 end,
      },
      api = {
        findBooks = function() return results end,
      },
      autolinkBook = function(_, book, method)
        linked = { book = book, method = method }
      end,
    }
    return provider, function() return linked end
  end

  it("rejects Unknown Author and selects the real author-matched book with series suffix or bare_title", function()
    local props = { title = "The Thorn Queen", authors = "Sasha Peyton Smith" }
    local results = {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Unknown Author" } } },
        cached_image = { url = "https://s.gr-assets.com/assets/nophoto/book/111x148.png" },
      },
      {
        book_id = "2",
        title = "The Thorn Queen (The Rose Bargain, #2)",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://covers.example/2.jpg" },
      },
    }

    local provider, get_linked = make_provider(props, results)
    assert.is_true(provider:linkBookByTitle())
    assert.equals("2", get_linked().book.book_id)
    assert.equals("title_author", get_linked().method)

    -- Also works when bare_title is populated from autocomplete
    local results_with_bare = {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Unknown Author" } } },
      },
      {
        book_id = "3",
        title = "The Thorn Queen: Special Edition",
        bare_title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
      },
    }
    provider, get_linked = make_provider(props, results_with_bare)
    assert.is_true(provider:linkBookByTitle())
    assert.equals("3", get_linked().book.book_id)
  end)

  it("does not strip non-series parentheticals like (Summary)", function()
    local props = { title = "The Thorn Queen", authors = "Sasha Peyton Smith" }
    local results = {
      {
        book_id = "99",
        title = "The Thorn Queen (Summary)",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
      },
    }

    local provider, get_linked = make_provider(props, results)
    assert.is_nil(provider:linkBookByTitle())
    assert.is_nil(get_linked())
  end)

  it("leaves the book unlinked when local author is known and only Unknown Author candidates exist", function()
    local props = { title = "The Thorn Queen", authors = "Sasha Peyton Smith" }
    local results = {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Unknown Author" } } },
      },
      {
        book_id = "2",
        title = "The Thorn Queen",
        contributions = {},
      },
    }

    local provider, get_linked = make_provider(props, results)
    assert.is_nil(provider:linkBookByTitle())
    assert.is_nil(get_linked())
  end)

  it("breaks exact-title ties without local author by known author, real cover, then users_count", function()
    local props = { title = "The Thorn Queen", authors = "" }

    -- Known author beats Unknown Author even with a cover on Unknown Author
    local provider, get_linked = make_provider(props, {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Unknown Author" } } },
        cached_image = { url = "https://covers.example/1.jpg" },
        users_count = 99999,
      },
      {
        book_id = "2",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://s.gr-assets.com/assets/nophoto/book/111x148.png" },
        users_count = 1,
      },
    })
    assert.is_true(provider:linkBookByTitle())
    assert.equals("2", get_linked().book.book_id)

    -- Real cover beats nophoto cover when both have known authors
    provider, get_linked = make_provider(props, {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://s.gr-assets.com/assets/nophoto/book/111x148.png" },
        users_count = 50000,
      },
      {
        book_id = "2",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://covers.example/2.jpg" },
        users_count = 10,
      },
    })
    assert.is_true(provider:linkBookByTitle())
    assert.equals("2", get_linked().book.book_id)

    -- Higher users_count wins when author and cover status are tied
    provider, get_linked = make_provider(props, {
      {
        book_id = "1",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://covers.example/1.jpg" },
        users_count = 10,
      },
      {
        book_id = "2",
        title = "The Thorn Queen",
        contributions = { { author = { name = "Sasha Peyton Smith" } } },
        cached_image = { url = "https://covers.example/2.jpg" },
        users_count = 12345,
      },
    })
    assert.is_true(provider:linkBookByTitle())
    assert.equals("2", get_linked().book.book_id)
  end)
end)
