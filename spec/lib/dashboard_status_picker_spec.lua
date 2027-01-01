-- The Reading status menu must separate "all services", an explicit subset
-- action and individual services, instead of mixing statuses and a vague
-- "Choose services" button in one dialog.
local mocks = require("spec.support.koreader_mocks")

local menus, set_calls = {}, {}
local Menu = { updateItems = function() end }
function Menu:new(o) table.insert(menus, o); return o end
package.loaded["ui/widget/menu"] = Menu
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o end }
package.loaded["ui/widget/buttondialog"] = { new = function(_, o) return o end }
package.loaded["shelfsync/lib/common/constants/providers"] = {
  { key = "one", label = "One" },
  { key = "two", label = "Two" },
}

local ICON = require("shelfsync/lib/common/constants/icons")
local STATUS = require("shelfsync/lib/common/constants/status")
local Dashboard = require("shelfsync/lib/common/ui/dashboard")

local function findItem(items, text)
  for _, item in ipairs(items) do
    if item.text == text then return item end
  end
end

describe("Dashboard Reading status picker", function()
  local dashboard

  before_each(function()
    menus, set_calls = {}, {}
    mocks.NetworkMgr._connected = false
    local engines = {}
    for _, key in ipairs({ "one", "two" }) do
      local engine = {
        label = key,
        state = { book_status = { status_id = STATUS.STATUS.READING } },
        settings = { bookLinked = function() return true end,
          readBookSettings = function() return { book_id = key } end,
          readBookSetting = function() return key end,
          getDocSettings = function() return { readSetting = function() end } end,
          updateBookSetting = function() end },
        provider = { findUserBookFor = function() return { status_id = STATUS.STATUS.READING } end },
      }
      function engine:isActive() return true end
      engines[key] = engine
    end
    local app = {
      engines = engines,
      ui = { document = { file = "/book.epub" } },
      onShelfSyncSetCommonStatus = function(_, status_id, done, selected)
        table.insert(set_calls, { status = status_id, selected = selected })
        for key, engine in pairs(engines) do
          if selected == nil or selected[key] then
            engine.state.book_status.status_id = status_id
          end
        end
        if done then done() end
      end,
    }
    dashboard = Dashboard:new { app = app }
  end)

  it("labels the group actions and each individual service", function()
    dashboard:_showStatusPicker()

    local items = menus[1].item_table
    assert.equals("Reading status", menus[1].title)
    assert.equals("ShelfSync", menus[1].subtitle)
    assert.is_false(menus[1].is_popout)
    assert.is_true(menus[1].is_borderless)
    assert.equals(20, menus[1].items_font_size)
    assert.equals(16, menus[1].items_mandatory_font_size)
    assert.equals("›", findItem(items, "All linked services").mandatory)
    assert.is_true(findItem(items, "All linked services").mandatory_dim)
    assert.equals("›", findItem(items, "Some linked services…").mandatory)
    assert.is_true(findItem(items, "Some linked services…").separator)
    assert.equals("Currently Reading  ›", findItem(items, "One").mandatory)
    assert.equals("Currently Reading  ›", findItem(items, "Two").mandatory)
  end)

  it("opens statuses directly for the only active linked service", function()
    dashboard.app.engines.two.isActive = function() return false end
    dashboard:_showStatusPicker()

    assert.equals("Reading status — One", menus[1].title)
    local reading = findItem(menus[1].item_table, ICON.RADIO_CHECKED .. "  " .. ICON.OPEN_BOOK .. "  Currently Reading")
    local read = findItem(menus[1].item_table, ICON.RADIO_UNCHECKED .. "  " .. ICON.CHECKMARK .. "  Read")
    assert.is_not_nil(reading)
    assert.is_not_nil(read)
    assert.is_true(read.radio)

    read.callback()
    assert.same({ one = true }, set_calls[1].selected)
    assert.equals(STATUS.STATUS.FINISHED, set_calls[1].status)
    menus[1]:updateItems()
    assert.equals(ICON.RADIO_UNCHECKED .. "  " .. ICON.OPEN_BOOK .. "  Currently Reading", reading.text)
    assert.equals(ICON.RADIO_CHECKED .. "  " .. ICON.CHECKMARK .. "  Read", read.text)
  end)

  it("distinguishes active tracking from saved settings on unavailable services", function()
    local original_view = package.loaded["shelfsync/lib/common/ui/dashboard_view"]
    local view
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = {
      new = function(_, options) view = options; return options end,
    }
    local original_show = mocks.UIManager.show
    mocks.UIManager.show = function() end
    dashboard.app.ui.document.getProps = function() return { title = "Book" } end
    dashboard.app.ui.document.getPageCount = function() return 200 end
    dashboard.app.ui.getCurrentPage = function() return 10 end
    dashboard.app.engines.one.settings.syncEnabled = function() return true end
    dashboard.app.engines.two.settings.syncEnabled = function() return true end
    dashboard.app.engines.two.isActive = function() return false end
    dashboard:show()
    mocks.UIManager.show = original_show
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = original_view
    assert.matches("Active automatic tracking: 1/2", view.book_details)
    assert.matches("Tracking enabled in settings: 2/2", view.book_details)
  end)

  it("highlights linking and explains sign-in when no services are linked", function()
    local original_view = package.loaded["shelfsync/lib/common/ui/dashboard_view"]
    local original_show = mocks.UIManager.show
    local view
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = { new = function(_, options) view = options; return options end }
    mocks.UIManager.show = function() end
    dashboard.app.ui.document.getProps = function() return { title = "Book" } end
    dashboard.app.ui.document.getPageCount = function() return 200 end
    for _, engine in pairs(dashboard.app.engines) do engine.settings.bookLinked = function() return false end end
    dashboard:show()
    mocks.UIManager.show = original_show
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = original_view
    assert.matches("Link this book", view.primary_button.text)
    assert.matches("sign in under Connections", view.book_details)
    for _, row in ipairs(view.reading_buttons) do
      for _, button in ipairs(row) do
        assert.is_false(button.enabled)
      end
    end
  end)

  it("shows Set up connections CTA when unlinked and no services are active", function()
    local original_view = package.loaded["shelfsync/lib/common/ui/dashboard_view"]
    local original_show = mocks.UIManager.show
    local view
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = { new = function(_, options) view = options; return options end }
    mocks.UIManager.show = function() end
    dashboard.app.ui.document.getProps = function() return { title = "Book" } end
    dashboard.app.ui.document.getPageCount = function() return 200 end
    for _, engine in pairs(dashboard.app.engines) do
      engine.settings.bookLinked = function() return false end
      engine.isActive = function() return false end
    end
    dashboard:show()
    mocks.UIManager.show = original_show
    package.loaded["shelfsync/lib/common/ui/dashboard_view"] = original_view
    assert.equals(ICON.PLUG .. "  Set up connections", view.primary_button.text)
    assert.matches("No active services yet", view.sync_details)
    for _, row in ipairs(view.reading_buttons) do
      for _, button in ipairs(row) do
        assert.is_false(button.enabled)
      end
    end
  end)

  it("renders radio icons when item.radio is true and checkbox icons otherwise", function()
    local selected, checked = "A", false
    dashboard:_showMenu("Choices", {
      { text = "Option A", radio = true, checked_func = function() return selected == "A" end },
      { text = "Option B", radio = true, checked_func = function() return selected == "B" end },
      { text = "Checkbox", checked_func = function() return checked end },
    })
    local items = menus[1].item_table
    assert.equals(ICON.RADIO_CHECKED .. "  Option A", items[1].text)
    assert.equals(ICON.RADIO_UNCHECKED .. "  Option B", items[2].text)
    assert.equals(ICON.CHECKBOX_UNCHECKED .. "  Checkbox", items[3].text)

    selected, checked = "B", true
    menus[1]:updateItems()
    assert.equals(ICON.RADIO_UNCHECKED .. "  Option A", items[1].text)
    assert.equals(ICON.RADIO_CHECKED .. "  Option B", items[2].text)
    assert.equals(ICON.CHECKBOX_CHECKED .. "  Checkbox", items[3].text)
  end)

  it("refreshes the open dashboard after sync finishes but does not reopen a closed one", function()
    local done, refreshes = nil, 0
    dashboard.app.engines.one.provider.tracks_progress = true
    dashboard.app.onShelfSyncUpdateAllProgress = function(_, callback) done = callback end
    dashboard.show = function() refreshes = refreshes + 1 end
    dashboard.home_dialog = {}
    dashboard:_syncNow()
    done()
    assert.equals(1, refreshes)
    dashboard.home_dialog = nil
    done()
    assert.equals(1, refreshes)
  end)

  it("refreshes each status when online and keeps cached status on failure", function()
    mocks.NetworkMgr._connected = true
    dashboard.app.engines.one.provider.findUserBookFor = function()
      return { status_id = STATUS.STATUS.FINISHED }
    end
    dashboard.app.engines.two.provider.findUserBookFor = function() return nil, "offline" end
    dashboard:_showStatusPicker()
    assert.equals("Read  ›", findItem(menus[1].item_table, "One").mandatory)
    assert.equals("Currently Reading  ›", findItem(menus[1].item_table, "Two").mandatory)
  end)

  it("shows a loading message during status checks and closes it afterward", function()
    mocks.NetworkMgr._connected = true
    local original_show, original_close = mocks.UIManager.show, mocks.UIManager.close
    local loading, closed
    mocks.UIManager.show = function(_, widget)
      if widget.text == "Checking reading statuses…" then loading = widget end
    end
    mocks.UIManager.close = function(_, widget) if widget == loading then closed = true end end
    dashboard.app.engines.one.provider.findUserBookFor = function()
      assert.is_not_nil(loading)
      assert.is_nil(closed)
      return { status_id = STATUS.STATUS.READING }
    end
    dashboard:_showStatusPicker()
    mocks.UIManager.show, mocks.UIManager.close = original_show, original_close
    assert.is_true(closed)
    assert.is_not_nil(menus[1])
  end)

  it("closes the loading message if the document changes during a check", function()
    mocks.NetworkMgr._connected = true
    local original_show, original_close = mocks.UIManager.show, mocks.UIManager.close
    local loading, closed
    mocks.UIManager.show = function(_, widget) if widget.text == "Checking reading statuses…" then loading = widget end end
    mocks.UIManager.close = function(_, widget) if widget == loading then closed = true end end
    dashboard.app.engines.one.provider.findUserBookFor = function()
      dashboard.app.ui.document = { file = "/other.epub" }
      return { status_id = STATUS.STATUS.READING }
    end
    dashboard:_showStatusPicker()
    mocks.UIManager.show, mocks.UIManager.close = original_show, original_close
    assert.is_true(closed)
    assert.equals(0, #menus)
  end)

  it("saves a newly discovered page count without replacing a known one", function()
    mocks.NetworkMgr._connected = true
    local engine, saved = dashboard.app.engines.one
    engine.provider.findUserBookFor = function() return { status_id = STATUS.STATUS.READING, page_count = 300 } end
    engine.settings.updateBookSetting = function(_, file, data) saved = { file = file, pages = data.pages } end
    dashboard:_showStatusPicker()
    assert.same({ file = "/book.epub", pages = 300 }, saved)
    saved = nil
    engine.settings.readBookSettings = function() return { book_id = "one", pages = 200 } end
    dashboard:_showStatusPicker()
    assert.is_nil(saved)
  end)

  it("offers to check and initialize missing statuses", function()
    local engine, question, checked = dashboard.app.engines.one, nil, false
    engine.state.book_status = {}
    engine.dialog_manager = { maybeConfirm = function(_, options) question = options end }
    engine.cache = { queueReadingIfNoStatus = function(_, file, callback)
      assert.equals("/book.epub", file)
      checked = true
      callback("marked")
    end }
    dashboard:_showStatusPicker()
    assert.is_not_nil(question)
    assert.matches("One", question.text)
    assert.is_false(checked)
    question.ok_callback()
    assert.is_true(checked)
  end)

  it("does not offer to restart a removed or completed book", function()
    local engine = dashboard.app.engines.one
    engine.state.book_status = {}
    engine.state.removed_book_id = "one"
    dashboard:_showStatusPicker()
    engine.state.removed_book_id = nil
    engine.settings.getDocSettings = function()
      return { readSetting = function() return { status = "complete" } end }
    end
    dashboard:_showStatusPicker()
    assert.equals(2, #menus)
  end)

  it("ignores a refresh if the link changes while it waits", function()
    mocks.NetworkMgr._connected = true
    local engine = dashboard.app.engines.one
    local id = "one"
    engine.settings.readBookSettings = function() return { book_id = id } end
    engine.provider.findUserBookFor = function()
      id = "replacement"
      return { status_id = STATUS.STATUS.FINISHED }
    end
    dashboard:_showStatusPicker()
    assert.equals("Currently Reading  ›", findItem(menus[1].item_table, "One").mandatory)
  end)

  it("ignores a refresh when the saved link table changes in place", function()
    mocks.NetworkMgr._connected = true
    local engine = dashboard.app.engines.one
    local book = { book_id = "one" }
    engine.settings.readBookSettings = function() return book end
    engine.provider.findUserBookFor = function()
      book.book_id = "replacement"
      return { status_id = STATUS.STATUS.FINISHED, page_count = 300 }
    end
    engine.settings.updateBookSetting = function() error("must not update the replacement link") end
    dashboard:_showStatusPicker()
    assert.equals("Currently Reading  ›", findItem(menus[1].item_table, "One").mandatory)
  end)

  it("keeps a newer status set while the refresh waits", function()
    mocks.NetworkMgr._connected = true
    local engine = dashboard.app.engines.one
    engine.provider.findUserBookFor = function()
      engine.state.book_status = { status_id = STATUS.STATUS.PAUSED }
      return { status_id = STATUS.STATUS.FINISHED }
    end
    dashboard:_showStatusPicker()
    assert.equals("Paused  ›", findItem(menus[1].item_table, "One").mandatory)
  end)

  it("sets one service's status from its own submenu", function()
    dashboard:_showStatusPicker()
    local item = findItem(menus[1].item_table, "One")
    local statuses = item.sub_item_table_func(menus[1])

    local read = findItem(statuses, ICON.CHECKMARK .. "  Read")
    assert.is_true(read.radio)
    assert.is_false(read.checked_func())
    read.callback()

    assert.equals(1, #set_calls)
    assert.equals(STATUS.STATUS.FINISHED, set_calls[1].status)
    assert.same({ one = true }, set_calls[1].selected)
    assert.is_true(read.checked_func())
    assert.equals("Read  ›", findItem(menus[1].item_table, "One").mandatory)
  end)

  it("sets all linked services at once", function()
    dashboard:_showStatusPicker()
    local statuses = findItem(menus[1].item_table, "All linked services").sub_item_table_func(menus[1])

    local to_read = findItem(statuses, ICON.BOOKMARK .. "  Want To Read")
    assert.is_nil(to_read.radio)
    to_read.callback()

    assert.equals(1, #set_calls)
    assert.is_nil(set_calls[1].selected)
  end)

  it("applies a subset status to the checked services", function()
    dashboard:_showStatusPicker()
    local sub = findItem(menus[1].item_table, "Some linked services…").sub_item_table_func(menus[1])
    local one = findItem(sub, "One")
    assert.is_true(one.checked_func())
    one.callback()
    assert.is_false(one.checked_func())

    local statuses = findItem(sub, "Set status on checked services").sub_item_table_func()
    local read = findItem(statuses, ICON.CHECKMARK .. "  Read")
    assert.is_true(read.radio)
    read.callback()

    assert.equals(1, #set_calls)
    assert.is_false(set_calls[1].selected.one)
    assert.is_true(set_calls[1].selected.two)
  end)

  it("dims disabled items, adds submenu chevrons, and sets contextual subtitles", function()
    local dynamic_enabled = false
    dashboard:_showMenu("Test", {
      { text = "Static disabled", enabled = false, sub_item_table = {} },
      {
        text = "Dynamic submenu",
        enabled_func = function() return dynamic_enabled end,
        unavailable_reason_func = function() return "Link first" end,
        mandatory_func = function() return "Ready" end,
        sub_item_table = {},
      },
      { text = "Plain submenu", sub_item_table_func = function() return {} end },
    }, "My Book")

    local menu = menus[1]
    assert.is_false(menu.is_popout)
    assert.is_true(menu.is_borderless)
    assert.equals("My Book", menu.subtitle)

    local items = menu.item_table
    assert.is_true(items[1].dim)
    assert.is_nil(items[1].mandatory)
    assert.is_true(items[2].dim)
    assert.equals("Link first", items[2].mandatory)
    assert.equals("›", items[3].mandatory)
    assert.is_true(items[3].mandatory_dim)

    dynamic_enabled = true
    menu:updateItems()
    assert.is_nil(items[2].dim)
    assert.equals("Ready  ›", items[2].mandatory)
    assert.equals("›", items[3].mandatory)

    -- Calling updateItems again must not double-append the chevron.
    menu:updateItems()
    assert.equals("Ready  ›", items[2].mandatory)
  end)

  it("passes contextual subtitles from dashboard menu callers", function()
    dashboard.app.ui.document.getProps = function() return { title = "Dune" } end
    dashboard.app.engines.one.settings.providerEnabled = function() return true end
    dashboard.app.engines.one.api = { hasCredential = function() return true end }
    dashboard.app.engines.two.settings.providerEnabled = function() return false end
    dashboard.app.engines.two.api = { hasCredential = function() return true end }

    dashboard:_openStatusPicker()
    assert.equals("Dune", menus[1].subtitle)

    dashboard:_showProvidersMenu()
    assert.equals("1 of 2 connected", menus[2].subtitle)
  end)

  it("shows help_text on hold when no enabled hold_callback handles it", function()
    local original_show = mocks.UIManager.show
    local shown, held = {}, 0
    mocks.UIManager.show = function(_, widget) table.insert(shown, widget) end

    dashboard:_showMenu("Help", {
      { text = "With help", help_text = "Explains the option" },
      { text = "With hold callback", help_text = "Ignored while enabled",
        hold_callback = function() held = held + 1 end },
      { text = "Disabled hold callback", enabled_func = function() return false end,
        help_text = "Shown when disabled",
        hold_callback = function() held = held + 1 end },
    })

    local menu = menus[1]
    menu:onMenuHold(menu.item_table[1])
    assert.equals("Explains the option", shown[#shown].text)

    menu:onMenuHold(menu.item_table[2])
    assert.equals(1, held)
    assert.equals(2, #shown) -- initial menu + first help InfoMessage

    menu:onMenuHold(menu.item_table[3])
    assert.equals(1, held)
    assert.equals("Shown when disabled", shown[#shown].text)

    mocks.UIManager.show = original_show
  end)

  it("preserves mandatory_func on disabled items without unavailable_reason_func", function()
    dashboard:_showMenu("Disabled mandatory", {
      { text = "Reason", enabled_func = function() return false end,
        unavailable_reason_func = function() return "Sign in" end,
        mandatory_func = function() return "Ignored" end },
      { text = "Fallback", enabled_func = function() return false end,
        mandatory_func = function() return "Fallback: %" end },
      { text = "Plain", enabled_func = function() return false end },
    })

    local items = menus[1].item_table
    assert.equals("Sign in", items[1].mandatory)
    assert.is_true(items[1].mandatory_dim)
    assert.equals("Fallback: %", items[2].mandatory)
    assert.is_true(items[2].mandatory_dim)
    assert.equals("Unavailable", items[3].mandatory)
    assert.is_true(items[3].mandatory_dim)
  end)

  it("does not call updateItems in onMenuChoice after the menu closes", function()
    local updates = 0
    dashboard:_showMenu("Close guard", {
      { text = "Close me", callback = function(m) m._shelfsync_open = false end },
      { text = "Stay open", callback = function() end },
    })

    local menu = menus[1]
    local orig_update = menu.updateItems
    menu.updateItems = function(m, ...)
      updates = updates + 1
      return orig_update(m, ...)
    end

    menu:onMenuChoice(menu.item_table[2])
    assert.equals(1, updates)

    menu:onMenuChoice(menu.item_table[1])
    assert.equals(1, updates)
  end)

  it("refreshes the single-provider menu_dialog when async status update completes", function()
    local done_cb
    dashboard.app.engines.two.isActive = function() return false end
    dashboard.app.onShelfSyncSetCommonStatus = function(_, status_id, done)
      done_cb = function()
        dashboard.app.engines.one.state.book_status.status_id = status_id
        done()
      end
    end

    dashboard:_openStatusPicker()
    local menu = menus[1]
    local updates = 0
    local orig_update = menu.updateItems
    menu.updateItems = function(m, ...)
      updates = updates + 1
      return orig_update(m, ...)
    end

    local read = findItem(menu.item_table, ICON.RADIO_UNCHECKED .. "  " .. ICON.CHECKMARK .. "  Read")
    read.callback()
    assert.equals(0, updates)
    done_cb()
    assert.equals(1, updates)
    assert.equals(ICON.RADIO_CHECKED .. "  " .. ICON.CHECKMARK .. "  Read", read.text)
  end)

  it("filters unsupported statuses by targeted provider", function()
    local saved_providers = package.loaded["shelfsync/lib/common/constants/providers"]
    local saved_dashboard = package.loaded["shelfsync/lib/common/ui/dashboard"]
    package.loaded["shelfsync/lib/common/constants/providers"] = {
      { key = "storygraph", label = "StoryGraph" },
      { key = "fable", label = "Fable" },
      { key = "librarything", label = "LibraryThing" },
    }
    package.loaded["shelfsync/lib/common/ui/dashboard"] = nil
    local FilteredDashboard = require("shelfsync/lib/common/ui/dashboard")
    package.loaded["shelfsync/lib/common/constants/providers"] = saved_providers
    package.loaded["shelfsync/lib/common/ui/dashboard"] = saved_dashboard

    local engines = {}
    for _, key in ipairs({ "storygraph", "fable", "librarything" }) do
      engines[key] = {
        label = key,
        state = { book_status = { status_id = STATUS.STATUS.READING } },
        settings = { bookLinked = function() return true end },
        isActive = function() return true end,
      }
    end
    local d = FilteredDashboard:new { app = { engines = engines, ui = { document = { file = "/b.epub" } } } }

    local fable_items = d:_statusItems({ fable = true })
    assert.is_nil(findItem(fable_items, ICON.PAUSE .. "  Paused"))
    assert.is_not_nil(findItem(fable_items, ICON.STOP_CIRCLE .. "  Did Not Finish"))

    local lt_items = d:_statusItems({ librarything = true })
    assert.is_nil(findItem(lt_items, ICON.PAUSE .. "  Paused"))
    assert.is_nil(findItem(lt_items, ICON.STOP_CIRCLE .. "  Did Not Finish"))

    local all_items = d:_statusItems(nil)
    assert.is_not_nil(findItem(all_items, ICON.PAUSE .. "  Paused"))
    assert.is_not_nil(findItem(all_items, ICON.STOP_CIRCLE .. "  Did Not Finish"))
  end)

  it("reports marked, found, and failed reasons in _promptMissingStatuses", function()
    local original_show = mocks.UIManager.show
    local shown = {}
    mocks.UIManager.show = function(_, widget) table.insert(shown, widget) end

    local one, two = dashboard.app.engines.one, dashboard.app.engines.two
    one.state.book_status = {}
    two.state.book_status = {}
    one.dialog_manager = { maybeConfirm = function(_, options) options.ok_callback() end }
    one.cache = { queueReadingIfNoStatus = function(_, _, cb) cb("marked") end }
    two.cache = { queueReadingIfNoStatus = function(_, _, cb) cb("found") end }

    dashboard:_promptMissingStatuses(dashboard.app.ui.document)
    mocks.UIManager:_runUntilIdle()
    assert.equals(3, shown[#shown].timeout)
    assert.matches("Marked as Currently Reading on: one", shown[#shown].text)
    assert.matches("Already has a status on: two", shown[#shown].text)

    shown = {}
    one.cache = { queueReadingIfNoStatus = function(_, _, cb) cb(false, "timeout") end }
    two.cache = { queueReadingIfNoStatus = function(_, _, cb) cb("marked") end }
    dashboard:_promptMissingStatuses(dashboard.app.ui.document)
    mocks.UIManager:_runUntilIdle()
    assert.equals("notice-warning", shown[#shown].icon)
    assert.is_nil(shown[#shown].timeout)
    assert.matches("Marked as Currently Reading on: two", shown[#shown].text)
    assert.matches("one %(timeout%)", shown[#shown].text)

    mocks.UIManager.show = original_show
  end)
end)
