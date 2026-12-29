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
    assert.is_table(findItem(items, "All linked services"))
    assert.is_table(findItem(items, "Some linked services…"))
    assert.is_false(findItem(items, "── Individual services ──").enabled)
    assert.is_table(findItem(items, "One — Currently Reading"))
    assert.is_table(findItem(items, "Two — Currently Reading"))
  end)

  it("opens statuses directly for the only active linked service", function()
    dashboard.app.engines.two.isActive = function() return false end
    dashboard:_showStatusPicker()

    assert.equals("Reading status — One", menus[1].title)
    findItem(menus[1].item_table, "Read").callback()
    assert.same({ one = true }, set_calls[1].selected)
    assert.equals(STATUS.STATUS.FINISHED, set_calls[1].status)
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
    assert.equals("Link this book", view.buttons[1][1].text)
    assert.matches("sign in under Connections", view.book_details)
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
    assert.is_table(findItem(menus[1].item_table, "One — Read"))
    assert.is_table(findItem(menus[1].item_table, "Two — Currently Reading"))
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
    assert.is_table(findItem(menus[1].item_table, "One — Currently Reading"))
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
    assert.is_table(findItem(menus[1].item_table, "One — Currently Reading"))
  end)

  it("keeps a newer status set while the refresh waits", function()
    mocks.NetworkMgr._connected = true
    local engine = dashboard.app.engines.one
    engine.provider.findUserBookFor = function()
      engine.state.book_status = { status_id = STATUS.STATUS.PAUSED }
      return { status_id = STATUS.STATUS.FINISHED }
    end
    dashboard:_showStatusPicker()
    assert.is_table(findItem(menus[1].item_table, "One — Paused"))
  end)

  it("sets one service's status from its own submenu", function()
    dashboard:_showStatusPicker()
    local item = findItem(menus[1].item_table, "One — Currently Reading")
    local statuses = item.sub_item_table_func(menus[1])

    findItem(statuses, "Read").callback()

    assert.equals(1, #set_calls)
    assert.equals(STATUS.STATUS.FINISHED, set_calls[1].status)
    assert.same({ one = true }, set_calls[1].selected)
    assert.is_table(findItem(menus[1].item_table, "One — Read"))
  end)

  it("sets all linked services at once", function()
    dashboard:_showStatusPicker()
    local statuses = findItem(menus[1].item_table, "All linked services").sub_item_table_func(menus[1])

    findItem(statuses, "Want To Read").callback()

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
    findItem(statuses, "Read").callback()

    assert.equals(1, #set_calls)
    assert.is_false(set_calls[1].selected.one)
    assert.is_true(set_calls[1].selected.two)
  end)
end)
