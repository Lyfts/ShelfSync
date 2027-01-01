require("spec.support.koreader_mocks")
local Api = require("shelfsync/lib/fable/api")
local Provider = require("shelfsync/lib/fable/provider")
local STATUS = require("shelfsync/lib/fable/constants").STATUS

describe("Fable reading progress", function()
  it("finds a book on a later page without following the supplied host", function()
    local paths = {}
    local api = setmetatable({ request = function(_, path)
      paths[#paths + 1] = path
      if #paths == 1 then
        return 200, { books = { { id = "other" } }, next = "https://example.invalid/api/v2/reading?limit=10&offset=10" }
      end
      return 200, { books = { { id = "target", reading_progress = { current_percentage = 72 } } } }
    end }, { __index = Api })
    local getenv = os.getenv
    os.getenv = function(key) if key == "TZ" then return "Europe/Copenhagen" end return getenv(key) end
    local progress = api:findReadingProgress("target")
    os.getenv = getenv
    assert.equals(72, progress.current_percentage)
    assert.same({ "/api/v2/reading?timezone=Europe%2FCopenhagen&limit=10&offset=0", "/api/v2/reading?timezone=Europe%2FCopenhagen&limit=10&offset=10" }, paths)
  end)

  it("reports failed and malformed pagination rather than assuming zero", function()
    local api = setmetatable({ request = function(_, path)
      if path:match("offset=0$") then return 200, { books = {}, next = "?offset=10" } end
      return 503
    end }, { __index = Api })
    local progress, err = api:findReadingProgress("target")
    assert.is_nil(progress)
    assert.is_string(err)
    api.request = function() return 200, { books = {}, next = "?offset=0" } end
    progress, err = api:findReadingProgress("target")
    assert.is_nil(progress)
    assert.is_string(err)
  end)

  local function provider(progress)
    local writes = {}
    local settings = {
      pages = function() return 400 end,
      readBookSetting = function(_, _, key) return key == "book_id" and "target" or 400 end,
    }
    local api = {
      findReadingProgress = function() return progress, "unavailable" end,
      updateProgress = function(_, _, value) writes[#writes + 1] = value; return { status_id = STATUS.READING } end,
    }
    return setmetatable({ settings = settings, api = api }, { __index = Provider }), writes
  end

  it("uses exact pages for matching totals and percentage for different totals", function()
    local p = provider()
    assert.equals(301, p:getRemoteProgress({ reading_progress = { current_page = 301, page_count = 400, current_percentage = 75 } }, "pages"))
    assert.equals(300, p:getRemoteProgress({ reading_progress = { current_page = 150, page_count = 200, current_percentage = 75 } }, "pages"))
    assert.equals(73, p:getRemoteProgress({ reading_progress = { current_page = 300, page_count = 416, current_percentage = 72 } }, "percentage"))
    assert.equals(75, p:getRemotePercent({ reading_progress = { current_page = 150, page_count = 200 } }))
  end)

  it("does not overwrite a newer position and sends a later one", function()
    local p, writes = provider({ current_page = 300, page_count = 400, current_percentage = 75 })
    local result = p:pushProgress(nil, 200, "pages", "book.epub")
    assert.equals(300, result.reading_progress.current_page)
    assert.same({}, writes)
    assert.is_truthy(p:pushProgress(nil, 320, "pages", "book.epub"))
    assert.same({ 320 }, writes)
  end)

  it("does not write when lookup fails or cannot be compared", function()
    local p, writes = provider(nil)
    assert.is_nil(p:pushProgress(nil, 40, "percentage", "book.epub"))
    p.api.findReadingProgress = function() return { current_page = 100 } end
    assert.is_nil(p:pushProgress(nil, 100, "pages", "book.epub"))
    assert.same({}, writes)
  end)

  it("reports unreadable progress as unknown without treating zero as unknown", function()
    local p = provider()
    assert.is_true(p:isRemoteProgressUnknown({ status_id = STATUS.READING }, "percentage"))
    assert.is_true(p:isRemoteProgressUnknown({ status_id = STATUS.READING }, "pages"))
    assert.is_true(p:isRemoteProgressUnknown({ status_id = STATUS.READING, reading_progress = {} }, "percentage"))
    assert.is_true(p:isRemoteProgressUnknown({ status_id = STATUS.READING, reading_progress = { current_page = 100 } }, "pages"))
    assert.is_false(p:isRemoteProgressUnknown({ status_id = STATUS.READING, reading_progress = { current_percentage = 0 } }, "percentage"))
    assert.is_false(p:isRemoteProgressUnknown({ status_id = STATUS.READING, reading_progress = { current_page = 0, page_count = 400 } }, "pages"))
  end)
end)
