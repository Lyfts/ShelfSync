require("spec.support.koreader_mocks")

local ICON = require("shelfsync/lib/common/constants/icons")
local UIManager = require("ui/uimanager")
local SpinWidget = { value = 1 }
SpinWidget.__index = SpinWidget
function SpinWidget:new(o) return setmetatable(o or {}, self) end
package.loaded["ui/widget/spinwidget"] = SpinWidget

local original_providers = package.loaded["shelfsync/lib/common/constants/providers"]
local original_menus = package.loaded["shelfsync/lib/common/ui/dashboard_menus"]
local providers = {
  { key = "one", label = "One" }, { key = "two", label = "Two" },
}
for _, provider in ipairs(providers) do
  provider.account_ui = { items = function() return { { text = "Account" } } end }
  provider.book_actions = { items = function() return {} end }
end
package.loaded["shelfsync/lib/common/constants/providers"] = providers
package.loaded["shelfsync/lib/common/ui/dashboard_menus"] = nil
local Menus = require("shelfsync/lib/common/ui/dashboard_menus")
package.loaded["shelfsync/lib/common/constants/providers"] = original_providers
package.loaded["shelfsync/lib/common/ui/dashboard_menus"] = original_menus

describe("Dashboard service controls", function()
  local app, states
  before_each(function()
    states = { one = { enabled = true, linked = true, tracking = false },
      two = { enabled = false, linked = true, tracking = false } }
    app = { engines = {} }
    for _, provider in ipairs(providers) do
      provider.book_actions.items = function() return {} end
      local state = states[provider.key]
      state.book_id = provider.key .. "-id"
      local engine = {
        settings = {
          providerEnabled = function() return state.enabled end,
          setProviderEnabled = function(_, value) state.enabled = value end,
          bookLinked = function() return state.linked end,
          syncEnabled = function() return state.tracking end,
          setSync = function(_, value) state.tracking = value end,
          readBookSetting = function() return state.book_id end,
        },
        api = { hasCredential = function() return true end },
      }
      function engine:isActive() return state.enabled end
      app.engines[provider.key] = engine
    end
  end)

  it("keeps account access available for disabled services", function()
    local items = Menus.connections(app)
    assert.equals(2, #items)
    assert.equals("One", items[1].text)
    assert.equals("Two", items[2].text)
    assert.equals("Disabled", items[2].mandatory_func())

    local sub = items[2].sub_item_table_func()
    assert.equals("Enable Two", sub[1].text)
    assert.is_true(sub[1].separator)
    assert.is_false(sub[1].checked_func())
    assert.equals("Account", sub[2].text)

    sub[1].callback()
    assert.is_true(states.two.enabled)
    assert.is_true(sub[1].checked_func())
  end)

  it("reports connection status for each service", function()
    local items = Menus.connections(app)
    assert.equals("Connected", items[1].mandatory_func())
    assert.equals("Disabled", items[2].mandatory_func())

    app.engines.one.api.hasCredential = function() return false end
    assert.equals("Sign in", items[1].mandatory_func())

    states.one.enabled = false
    assert.equals("Disabled", items[1].mandatory_func())
  end)

  it("changes tracking only for active linked services", function()
    local items = Menus.tracking(app)
    assert.is_true(items[2].separator)
    items[1].callback()
    assert.is_true(states.one.tracking)
    assert.is_false(states.two.tracking)
    assert.is_false(items[4].enabled_func())
    items[2].callback()
    assert.is_false(states.one.tracking)
  end)

  it("explains why a service cannot be used", function()
    local row = Menus.tracking(app)[4]
    assert.matches("Enable under Connections", row.unavailable_reason_func())
    states.two.enabled = true
    app.engines.two.api.hasCredential = function() return false end
    assert.matches("Sign in under Connections", row.unavailable_reason_func())
    app.engines.two.api.hasCredential = function() return true end
    states.two.linked = false
    assert.matches("Link this book", row.unavailable_reason_func())
  end)

  it("surfaces session-end sync in the dashboard settings", function()
    local CommonMenu = require("shelfsync/lib/common/menu")
    local StoryGraphSettings = require("shelfsync/lib/storygraph/settings")
    app.common_menu = CommonMenu:new {
      settings = StoryGraphSettings:new("/settings/storygraph.lua", nil), app = app,
    }
    local settings_items = Menus.settings(app)
    assert.equals(ICON.REFRESH .. "  Progress tracking settings", settings_items[1].text)
    assert.equals(ICON.LINK .. "  Auto Book Link", settings_items[2].text)
    assert.is_true(settings_items[2].separator)
    assert.equals(ICON.SLIDERS .. "  Service-specific options", settings_items[#settings_items].text)
    local tracking = settings_items[1].sub_item_table_func()
    local found = false
    for _, item in ipairs(tracking) do
      if item.text == "Sync only when a reading session ends" then found = true end
    end
    assert.is_true(found)
  end)

  it("loads service-specific book actions directly", function()
    local engine = app.engines.one
    local cached = false
    engine.cache = { cacheUserBook = function() cached = true end }
    providers[1].book_actions.items = function(received)
      assert.equals(engine, received)
      return { { text = "Service-only option" } }
    end
    local top = Menus.bookOptions(app)
    assert.equals(ICON.TRASH .. "  Remove reading status from services", top[1].text)
    assert.equals("1 available", top[1].mandatory_func())
    assert.equals(ICON.OPEN_BOOK .. "  Change edition", top[2].text)
    assert.equals("0 available", top[2].mandatory_func())
    assert.equals(ICON.BOOKMARK .. "  Jump to a service's position", top[3].text)
    assert.equals("1 available", top[3].mandatory_func())
    assert.equals(ICON.SLIDERS .. "  Service-specific book actions", top[4].text)
    assert.equals("1 available", top[4].mandatory_func())

    local action_rows = top[4].sub_item_table
    assert.equals(1, #action_rows)
    local options = action_rows[1].sub_item_table_func()
    assert.is_true(cached)
    assert.equals(1, #options)
    assert.equals("Service-only option", options[1].text)
  end)

  it("separates provider checkboxes from the remove action inside book options", function()
    local items = Menus.bookOptions(app)[1].sub_item_table_func()
    assert.is_nil(items[1].separator)
    assert.is_true(items[2].separator)
    assert.equals(ICON.TRASH .. "  Remove from selected services", items[3].text)
  end)

  it("removes only selected services and reports partial failures", function()
    local ICON = require("shelfsync/lib/common/constants/icons")
local UIManager = require("ui/uimanager")
    local original_show, message = UIManager.show
    UIManager.show = function(_, dialog) message = dialog.text end
    app.ui = { document = { file = "/book.epub" } }
    local removed = {}
    for _, provider in ipairs(providers) do
      local key, engine = provider.key, app.engines[provider.key]
      engine.label = provider.label
      engine.dialog_manager = { maybeConfirm = function(_, options) options.ok_callback() end }
      engine.cache = { queueBookRemoval = function(_, file, callback, interactive)
        assert.is_true(interactive)
        table.insert(removed, { key = key, file = file })
        callback(key == "one")
      end }
    end
    states.two.enabled = true
    local items = Menus.bookOptions(app)[1].sub_item_table_func()
    items[1].callback()
    items[2].callback()
    items[3].callback()
    UIManager:_runUntilIdle()
    UIManager.show = original_show
    assert.same({ { key = "one", file = "/book.epub" }, { key = "two", file = "/book.epub" } }, removed)
    assert.matches("Removed from: One", message)
    assert.matches("Could not remove from: Two", message)
  end)

  it("does not remove a replacement link after confirmation was shown", function()
    local ICON = require("shelfsync/lib/common/constants/icons")
local UIManager = require("ui/uimanager")
    local original_show, confirm, removed = UIManager.show, nil, false
    UIManager.show = function() end
    app.ui = { document = { file = "/book.epub" } }
    local engine = app.engines.one
    engine.label = "One"
    engine.dialog_manager = { maybeConfirm = function(_, options) confirm = options.ok_callback end }
    engine.cache = { queueBookRemoval = function() removed = true end }
    local items = Menus.bookOptions(app)[1].sub_item_table_func()
    items[1].callback()
    items[3].callback()
    states.one.book_id = "new-link"
    confirm()
    UIManager.show = original_show
    assert.is_false(removed)
  end)
end)
