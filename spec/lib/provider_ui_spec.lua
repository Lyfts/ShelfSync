require("spec.support.koreader_mocks")
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o end }

local LibraryThingAccount = require("shelfsync/lib/librarything/account_ui")

describe("Provider dashboard actions", function()
  it("exposes the account controls for every registered service", function()
    for _, key in ipairs({ "storygraph", "hardcover", "goodreads", "fable", "pagebound", "librarything" }) do
      local account = require("shelfsync/lib/" .. key .. "/account_ui")
      local items = account.items({})
      assert.is_true(#items > 0, key)
    end
  end)

  it("keeps provider book actions free of progress editors", function()
    for _, key in ipairs({ "storygraph", "hardcover", "goodreads" }) do
      local actions = require("shelfsync/lib/" .. key .. "/book_actions")
      local engine = { state = { book_status = { status_id = "reading" } } }
      for _, item in ipairs(actions.items(engine)) do
        local text = item.text or (item.text_func and item.text_func()) or ""
        assert.is_nil(text:find("Update progress", 1, true), key)
        assert.is_nil(text:find("Update page", 1, true), key)
      end
    end
  end)

  it("keeps Pagebound's forum note action with the current progress", function()
    local actions = require("shelfsync/lib/pagebound/book_actions")
    local captured
    local engine = {
      state = { book_status = { status_id = require("shelfsync/lib/pagebound/constants").STATUS.READING } },
      ui = { document = {}, getCurrentPage = function() return 42 end },
      settings = { pages = function() return 200 end, bookLinked = function() return true end },
      provider = { getRemotePercent = function() return 25 end },
      isActive = function() return true end,
      dialog_manager = { journalEntryForm = function(_, ...) captured = { ... } end },
    }
    local items = actions.items(engine)
    assert.equals(1, #items)
    assert.equals("Add forum note", items[1].text)
    assert.is_true(items[1].enabled_func())
    engine.state.book_status.status_id = require("shelfsync/lib/pagebound/constants").STATUS.FINISHED
    assert.is_false(items[1].enabled_func())
    items[1].callback()
    assert.equals(42, captured[3])
    assert.equals(25, captured[6])
    assert.equals("note", captured[7])
    assert.is_nil(captured[8])
  end)

  it("offers editable StoryGraph notes for reading and paused books", function()
    local actions = require("shelfsync/lib/storygraph/book_actions")
    local status = require("shelfsync/lib/storygraph/constants").STATUS
    local captured
    local engine = { state = { book_status = { status_id = status.READING } },
      ui = { document = {}, getCurrentPage = function() return 42 end },
      settings = { pages = function() return 200 end }, isActive = function() return true end,
      dialog_manager = { journalEntryForm = function(_, ...) captured = { ... } end } }
    for _, reading_status in ipairs({ status.READING, status.PAUSED }) do
      engine.state.book_status.status_id = reading_status
      captured = nil
      for _, item in ipairs(actions.items(engine)) do
        if item.text == "Add a note" then item.callback() end
      end
      assert.equals(42, captured[3])
      assert.equals("note", captured[7])
      assert.is_nil(captured[8])
    end
  end)

  it("offers Goodreads Add a note for reading and paused books only", function()
    local actions = require("shelfsync/lib/goodreads/book_actions")
    local status = require("shelfsync/lib/goodreads/constants").STATUS
    local captured
    local active, linked = true, true
    local engine = {
      state = { book_status = { status_id = status.READING } },
      ui = { document = {}, getCurrentPage = function() return 42 end },
      settings = { pages = function() return 200 end, bookLinked = function() return linked end },
      isActive = function() return active end,
      dialog_manager = { journalEntryForm = function(_, ...) captured = { ... } end },
    }
    local items = actions.items(engine)
    assert.equals(1, #items)
    assert.equals("Add a note", items[1].text)
    assert.is_true(items[1].keep_menu_open)
    assert.is_true(items[1].enabled_func())

    engine.state.book_status.status_id = status.PAUSED
    assert.is_true(items[1].enabled_func())

    engine.state.book_status.status_id = status.FINISHED
    assert.is_false(items[1].enabled_func())

    engine.state.book_status.status_id = status.READING
    linked = false
    assert.is_false(items[1].enabled_func())
    linked = true
    active = false
    assert.is_false(items[1].enabled_func())
    active = true

    items[1].callback()
    assert.equals("", captured[1])
    assert.equals(42, captured[3])
    assert.equals(200, captured[4])
    assert.is_nil(captured[5])
    assert.is_nil(captured[6])
    assert.equals("note", captured[7])
  end)

  it("drops the book-action modules that only held progress editors", function()
    for _, key in ipairs({ "fable" }) do
      local loaded = pcall(require, "shelfsync/lib/" .. key .. "/book_actions")
      assert.is_false(loaded, key)
    end
  end)

  it("updates Goodreads account menu items when saving cookie or refresher settings", function()
    local orig_multi = package.loaded["ui/widget/multiinputdialog"]
    local orig_input = package.loaded["ui/widget/inputdialog"]
    local saved = {}
    local active_dialog
    local function fake_dialog(extra)
      return {
        new = function(_, o)
          active_dialog = o
          for k, v in pairs(extra) do o[k] = v end
          return o
        end,
      }
    end
    package.loaded["ui/widget/multiinputdialog"] = fake_dialog({
      getFields = function() return { "cookie-val" } end,
    })
    package.loaded["ui/widget/inputdialog"] = fake_dialog({
      getInputText = function(d) return "input-for-" .. d.title end,
    })

    local ok, err = pcall(function()
      local GoodreadsAccount = require("shelfsync/lib/goodreads/account_ui")
      local engine = {
        settings = {
          readSetting = function() return "" end,
          updateSetting = function(_, k, v) saved[k] = v end,
        },
      }
      local items = GoodreadsAccount.items(engine)
      local targets = {
        ["Goodreads Cookie"] = true,
        ["Cookie Auto-Refresh URL"] = true,
        ["Cookie Auto-Refresh Token"] = true,
      }
      local tested = 0
      for _, item in ipairs(items) do
        if targets[item.text] then
          tested = tested + 1
          local updated = 0
          local menu = { updateItems = function() updated = updated + 1 end }
          active_dialog = nil
          item.callback(menu)
          assert.is_not_nil(active_dialog)
          local save_btn = active_dialog.buttons[1][2]
          assert.equals("Save", save_btn.text)
          save_btn.callback()
          assert.equals(1, updated, item.text)
        end
      end
      local SETTING = require("shelfsync/lib/common/constants/settings")
      assert.equals(3, tested)
      assert.equals("cookie-val", saved[SETTING.GOODREADS.SESSION_COOKIE])
      assert.equals("input-for-Cookie Auto-Refresh URL", saved[SETTING.GOODREADS.COOKIE_REFRESH_URL])
      assert.equals("input-for-Cookie Auto-Refresh Token", saved[SETTING.GOODREADS.COOKIE_REFRESH_TOKEN])
    end)

    package.loaded["ui/widget/multiinputdialog"] = orig_multi
    package.loaded["ui/widget/inputdialog"] = orig_input
    assert.is_true(ok, err)
  end)

  it("returns to the parent menu on StoryGraph Save Review and Cancel Review", function()
    local actions = require("shelfsync/lib/storygraph/book_actions")
    local engine = {
      state = { book_status = { id = "book-1" } },
      api = { saveReview = function() return true end },
      cache = { cacheUserBook = function() end },
    }
    local function findItem(items, label)
      for _, item in ipairs(items) do
        if item.text == label then return item end
      end
    end

    for _, label in ipairs({ "Save Review", "Cancel Review" }) do
      engine.state.review = { stars = 4, thoughts = "Great" }
      local returned, closed = false, false
      local menu = {
        onReturn = function() returned = true end,
        onClose = function() closed = true end,
      }
      local items = actions.reviewItems(engine, menu)
      findItem(items, label).callback(menu)
      assert.is_true(returned, label)
      assert.is_false(closed, label)
      assert.is_nil(engine.state.review)
    end
  end)

  it("refreshes LibraryThing collections and updates the open settings menu", function()
    local refreshed, updated = false, false
    local engine = {
      provider = { wifi = { withWifi = function(_, callback) callback(true) end } },
      api = {
        collectionId = function(_, id) return id end,
        collections = function() return {} end,
        refreshCollections = function() refreshed = true return {} end,
      },
    }
    local menu = { item_table = {}, updateItems = function() updated = true end }
    local items = LibraryThingAccount.getReadCollectionItems(engine)
    items[#items].callback(menu)
    assert.is_true(refreshed)
    assert.is_true(updated)
    assert.equals(1, #menu.item_table)
  end)
end)
