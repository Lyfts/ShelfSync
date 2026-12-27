local mocks = require("spec.support.koreader_mocks")
package.loaded.htmlparser = { parse = function()
  return { select = function() return {} end }
end }
package.loaded["shelfsync/lib/storygraph/api"] = nil
local Api = require("shelfsync/lib/storygraph/api")
package.loaded["ui/widget/spinwidget"] = package.loaded["ui/widget/spinwidget"] or {}
local Menu = require("shelfsync/lib/storygraph/menu")

local function page(target)
  return '<meta name="csrf-token" content="token">'
    .. '<form action="/toggle-book-privacy.js?book_id=abc&amp;private=' .. target .. '"></form>'
    .. '<button class="read-status-label" title="Book marked as currently reading, privately"><svg><path d="x"/></svg>Currently reading</button>'
    .. '<button class="progress-bar edit-progress"><span><span style="width: 47%">47%</span></span></button>'
    .. '<input name="read_status[last_reached_pages]" value="161">'
    .. '<input name="read_status[book_num_of_pages]" value="340">'
end

describe("StoryGraph private books", function()
  local api, calls
  before_each(function()
    mocks.reset()
    calls = {}
    api = setmetatable({ settings = { readSetting = function() end, debugLog = function() end, debugWarn = function() end } }, { __index = Api })
    api.request = function(_, url, method, data, headers)
      calls[#calls + 1] = { url = url, method = method, data = data, headers = headers }
      if method == "GET" then return 200, page("false"), {} end
      return 200, "", {}
    end
  end)

  it("reads private status and progress from nested controls", function()
    local status = api:findUserBook("abc")
    assert.equals(2, status.status_id)
    assert.is_true(status.is_private)
    assert.equals(47, status.percent_finished)
    assert.equals(161, status.last_reached_pages)
  end)

  it("sends progress and refreshes the private book status", function()
    local status = api:updatePage("abc_read", 180, nil, "pages")
    assert.equals(2, status.status_id)
    assert.is_true(status.is_private)
    assert.equals(180, calls[2].data["read_status[progress_number]"])
  end)

  it("sets the requested privacy and avoids redundant writes", function()
    assert.is_true(api:setPrivate("abc", true))
    assert.equals(1, #calls)
    assert.is_true(api:setPrivate("abc", false))
    assert.matches("private=false", calls[3].url, 1, true)
    assert.equals("token", calls[3].data.authenticity_token)
  end)

  it("refuses to write when privacy or CSRF cannot be read", function()
    api.request = function() return 200, '<meta name="csrf-token" content="token">' end
    assert.is_false(api:setPrivate("abc", true))
  end)

  it("updates the privacy menu only after a successful request", function()
    local state = { book_status = { id = "abc", is_private = false } }
    local menu = Menu:new({ state = state, api = { setPrivate = function(_, id, private)
      assert.equals("abc", id); assert.is_true(private); return true
    end }, settings = {}, dialog_manager = {} })
    menu.isActive = function() return true end
    local item
    for _, candidate in ipairs(menu:getStatusSubMenuItems()) do
      if candidate.text == "Private" then item = candidate end
    end
    assert.is_true(item.enabled_func())
    assert.is_false(item.checked_func())
    item.callback({ updateItems = function() end })
    assert.is_true(item.checked_func())
  end)
end)
