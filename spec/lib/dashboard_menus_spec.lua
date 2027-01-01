local mocks = require("spec.support.koreader_mocks")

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
    mocks.NetworkMgr._connected = false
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

  it("loads service-specific book actions directly and only caches when online", function()
    local engine = app.engines.one
    local cached = 0
    engine.cache = { cacheUserBook = function() cached = cached + 1 end }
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
    local offline_options = action_rows[1].sub_item_table_func()
    assert.equals(0, cached)
    assert.equals(1, #offline_options)
    assert.equals("Service-only option", offline_options[1].text)

    mocks.NetworkMgr._connected = true
    local online_options = action_rows[1].sub_item_table_func()
    assert.equals(1, cached)
    assert.equals(1, #online_options)
    assert.equals("Service-only option", online_options[1].text)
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

describe("Dashboard provider-specific menus", function()
  local ProviderMenus, app

  before_each(function()
    local saved_providers = package.loaded["shelfsync/lib/common/constants/providers"]
    local saved_menus = package.loaded["shelfsync/lib/common/ui/dashboard_menus"]
    local custom_providers = {
      { key = "storygraph", label = "StoryGraph", prefix = "StoryGraph" },
      { key = "hardcover", label = "Hardcover", prefix = "Hardcover" },
      { key = "librarything", label = "LibraryThing", prefix = "LibraryThing" },
    }
    for _, provider in ipairs(custom_providers) do
      provider.account_ui = { items = function() return {} end }
      provider.book_actions = { items = function() return {} end }
    end
    package.loaded["shelfsync/lib/common/constants/providers"] = custom_providers
    package.loaded["shelfsync/lib/common/ui/dashboard_menus"] = nil
    ProviderMenus = require("shelfsync/lib/common/ui/dashboard_menus")
    package.loaded["shelfsync/lib/common/constants/providers"] = saved_providers
    package.loaded["shelfsync/lib/common/ui/dashboard_menus"] = saved_menus

    app = {
      engines = {
        storygraph = {
          isActive = function() return true end,
          settings = {
            bookLinked = function() return true end,
            syncEnabled = function() return true end,
            getLinkedEditionFormat = function() return "digital" end,
            getLinkedEditionId = function() return "sg-ed" end,
          },
        },
        hardcover = {
          isActive = function() return true end,
          settings = {
            bookLinked = function() return true end,
            syncEnabled = function() return true end,
            getLinkedEditionFormat = function() return nil end,
            getLinkedEditionId = function() return "hc-ed" end,
          },
        },
        librarything = {
          isActive = function() return true end,
          settings = {
            bookLinked = function() return true end,
            syncEnabled = function() return true end,
          },
          api = {
            readCollection = function() return { name = "Your library" } end,
            addSource = function() return nil end,
          },
        },
      },
      common_menu = { getSubMenuItems = function() return {} end },
    }
  end)

  it("shows the current edition format on Change edition items", function()
    local top = ProviderMenus.bookOptions(app)
    local editions = top[2].sub_item_table
    assert.equals(2, #editions)
    assert.equals("StoryGraph", editions[1].text)
    assert.equals("digital", editions[1].mandatory_func())
    assert.is_true(editions[1].mandatory_dim)

    assert.equals("Hardcover", editions[2].text)
    assert.equals("physical book", editions[2].mandatory_func())
    assert.is_true(editions[2].mandatory_dim)

    app.engines.hardcover.settings.getLinkedEditionId = function() return nil end
    assert.is_nil(editions[2].mandatory_func())
  end)

  it("shows current values and help text on LibraryThing settings items", function()
    local settings_items = ProviderMenus.settings(app)
    local service_options = settings_items[#settings_items].sub_item_table
    local lt_collection, lt_source = service_options[1], service_options[2]

    assert.equals("LibraryThing read collection", lt_collection.text)
    assert.equals("Your library", lt_collection.mandatory_func())
    assert.is_true(lt_collection.mandatory_dim)
    assert.is_string(lt_collection.help_text)

    assert.equals("LibraryThing book source", lt_source.text)
    assert.equals("don't search", lt_source.mandatory_func())
    assert.is_true(lt_source.mandatory_dim)
    assert.is_string(lt_source.help_text)

    app.engines.librarything.api.readCollection = function() return nil end
    app.engines.librarything.api.addSource = function() return { name = "Overcat" } end
    assert.is_nil(lt_collection.mandatory_func())
    assert.equals("Overcat", lt_source.mandatory_func())
  end)

  it("adds LibraryThing help text in tracking and remove status menus", function()
    local tracking = ProviderMenus.tracking(app)
    assert.is_nil(tracking[3].help_text)
    assert.matches("doesn't track reading progress", tracking[5].help_text)

    local remove_items = ProviderMenus.bookOptions(app)[1].sub_item_table_func()
    assert.is_nil(remove_items[1].help_text)
    assert.matches("stays in your library", remove_items[3].help_text)
  end)

  it("closes the dashboard menu on Jump accept without reopening it, and keeps it open on cancel", function()
    local SyncEngine = require("shelfsync/lib/common/sync_engine")
    local original_show, original_close = UIManager.show, UIManager.close
    local confirm_box, closed, jumped_to, dashboard_shown = nil, {}, nil, 0
    UIManager.show = function(_, widget)
      if widget.ok_callback then confirm_box = widget end
    end
    UIManager.close = function(_, widget) table.insert(closed, widget) end

    app.ui = {
      document = { getPageCount = function() return 200 end },
      handleEvent = function(_, event)
        if event.name == "GotoPage" then jumped_to = event.args end
      end,
    }
    local event_mod = package.loaded["ui/event"]
    local real_event_new = event_mod.new
    event_mod.new = function(_, name, arg) return { name = name, args = arg } end

    local engine = SyncEngine:new {
      label = "StoryGraph",
      ui = app.ui,
      settings = {
        bookLinked = function() return true end,
        getLinkedBookId = function() return "sg-1" end,
        syncEnabled = function() return true end,
      },
      api = { findUserBook = function() return { status_id = "reading" } end },
      user = { getId = function() return "u1" end },
      wifi = { withWifi = function(_, fn) fn(true, nil) end },
      provider = { getRemotePercent = function() return 50 end },
      state = {},
    }
    function engine:isActive() return true end
    app.engines.storygraph = engine

    local menu = { _shelfsync_open = true }
    app.dashboard = { menu_dialog = menu, show = function() dashboard_shown = dashboard_shown + 1 end }

    local positions = ProviderMenus.bookOptions(app)[3].sub_item_table
    positions[1].callback(menu)
    assert.is_not_nil(confirm_box)

    -- Cancel leaves menu open (no ok_callback invoked).
    assert.is_true(menu._shelfsync_open)
    assert.same({}, closed)
    assert.equals(menu, app.dashboard.menu_dialog)

    -- Accept jumps, closes the menu directly, and does not reopen dashboard.
    confirm_box.ok_callback()
    UIManager.show, UIManager.close = original_show, original_close
    event_mod.new = real_event_new

    assert.equals(100, jumped_to)
    assert.is_false(menu._shelfsync_open)
    assert.same({ menu }, closed)
    assert.is_nil(app.dashboard.menu_dialog)
    assert.equals(0, dashboard_shown)
  end)
end)
