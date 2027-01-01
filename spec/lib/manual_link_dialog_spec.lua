local mocks = require("spec.support.koreader_mocks")
local UIManager = mocks.UIManager
local ICON = require("shelfsync/lib/common/constants/icons")

-- Capture the SearchDialog options and provide just the mutators this class
-- uses, without loading KOReader's widget tree.
local original_search_dialog = package.loaded["shelfsync/lib/common/ui/search_dialog"]
local original_template = package.loaded["ffi/util"].template
local SearchDialog = {}
function SearchDialog.new(_, options)
  function options:setItems(title, items, active_item, search_value)
    self.title = title
    self.items = items
    self.active_item = active_item
    self.search_value = search_value
  end
  function options:setActiveTab(key) self.active_tab = key end
  function options:onClose()
    if self.close_callback then self.close_callback() end
  end
  return options
end
package.loaded["shelfsync/lib/common/ui/search_dialog"] = SearchDialog
package.loaded["ffi/util"].template = function(s, ...)
  local args = { ... }
  return (s:gsub("%%(%d+)", function(n)
    local value = args[tonumber(n)]
    return value ~= nil and tostring(value) or ("%" .. n)
  end))
end
local ManualLinkDialog = require("shelfsync/lib/common/manual_link_dialog")
package.loaded["shelfsync/lib/common/ui/search_dialog"] = original_search_dialog
package.loaded["ffi/util"].template = original_template

local providers = {
  { key = "storygraph", label = "StoryGraph" },
  { key = "hardcover", label = "Hardcover" },
  { key = "goodreads", label = "Goodreads" },
  { key = "fable", label = "Fable" },
  { key = "pagebound", label = "Pagebound" },
  { key = "librarything", label = "LibraryThing" },
}

local LINK_FIELDS = {
  storygraph = { "book_id", "edition_id", "edition_format", "pages", "title", "link_method" },
  hardcover = { "book_id", "edition_id", "edition_format", "pages", "title", "link_method" },
  goodreads = { "book_id", "edition_id", "pages", "title", "link_method" },
  fable = { "book_id", "pages", "title", "link_method" },
  pagebound = { "book_id", "book_uuid", "pages", "title", "link_method" },
  librarything = { "book_id", "pages", "title", "link_method" },
}

local function makeEngine(key)
  local state = {
    linked = false,
    active = true,
    provider_enabled = true,
    has_credential = true,
    linked_book_id = nil,
    searches = {},
    seed_calls = 0,
    linked_books = {},
  }
  local engine = {
    label = key,
    enabled = true,
    plugin_settings = { readSetting = function() return false end },
    settings = {
      bookLinked = function() return state.linked end,
      getLinkedBookId = function() return state.linked_book_id end,
      getLinkedEditionId = function() return state.linked_edition_id end,
      providerEnabled = function() return state.provider_enabled end,
      updateBookSetting = function(_, file, change)
        table.insert(state.linked_books, { file = file, change = change })
        state.linked = false
        state.linked_book_id = nil
      end,
    },
    api = {
      hasCredential = function() return state.has_credential end,
      findBooks = function(_, query)
        table.insert(state.searches, query)
        if state.search_error then return {}, state.search_error end
        return { { book_id = key .. "-result", title = key .. " result", contributions = {} } }
      end,
    },
    provider = {
      findBookOptions = function(_, already_linked)
        state.seed_calls = state.seed_calls + 1
        return already_linked and "linked" or "initial", {
          { book_id = key .. "-seed", title = key .. " seed", contributions = {} },
        }
      end,
      linkBookManually = function(_, book)
        state.linked = true
        state.linked_book_id = book.book_id
        table.insert(state.linked_books, book)
        return true
      end,
      getLinkedBookLabel = function() return key .. " linked book" end,
    },
    user = { getId = function() return 17 end },
  }
  function engine:isActive() return state.active end
  function engine:isWikipediaDocument() return false end
  return engine, state
end

local function makeEngines()
  local engines, states = {}, {}
  for _, provider in ipairs(providers) do
    engines[provider.key], states[provider.key] = makeEngine(provider.key)
  end
  return engines, states
end

describe("ManualLinkDialog provider tabs", function()
  local original_show, shown

  before_each(function()
    mocks.reset()
    shown = {}
    original_show = UIManager.show
    UIManager.show = function(_, dialog) table.insert(shown, dialog) end
  end)

  after_each(function()
    UIManager.show = original_show
  end)

  it("keeps tab searches and saved links scoped to the selected provider", function()
    local engines, states = makeEngines()
    states.hardcover.linked = true
    states.hardcover.linked_book_id = "saved-hardcover"
    local changed = {}
    local dialog = ManualLinkDialog:new {
      providers = providers,
      engines = engines,
      ui = { document = { file = "/books/test.epub" } },
    }

    dialog:show(nil, function(provider, book) table.insert(changed, { provider = provider.key, book = book }) end)

    local widget = shown[1]
    assert.is_true(widget.dashboard_style)
    assert.equals(6, #widget.tab_items)
    assert.equals("storygraph", widget.active_tab)
    assert.equals("StoryGraph", widget.tab_items[1].text_func())
    assert.equals("Hardcover " .. ICON.CHECKMARK, widget.tab_items[2].text_func())
    assert.equals("storygraph-seed", widget.items[1].book_id)
    assert.equals(2, #widget.footer_items)
    assert.equals("link_status", widget.footer_items[1].id)
    assert.equals("unlink_action", widget.footer_items[2].id)
    assert.equals(ICON.TRASH .. "  Unlink", widget.footer_items[2].text)
    assert.matches("Not linked on", widget.footer_items[1].text_func())
    assert.is_false(widget.footer_items[1].enabled_func())
    assert.is_false(widget.footer_items[2].enabled_func())

    widget.tab_callback("goodreads")
    assert.equals("goodreads", widget.active_tab)
    assert.equals("goodreads-seed", widget.items[1].book_id)
    widget.search_callback("Goodreads title")
    assert.same({ "Goodreads title" }, states.goodreads.searches)
    assert.equals("goodreads-result", widget.items[1].book_id)

    widget.tab_callback("storygraph")
    assert.equals("storygraph-seed", widget.items[1].book_id)
    assert.equals("goodreads-result", dialog.provider_data.goodreads.items[1].book_id)

    widget.tab_callback("goodreads")
    local selected_book = { book_id = "goodreads-manual", title = "Manual choice" }
    widget.select_book_cb(selected_book)
    assert.equals("goodreads-manual", states.goodreads.linked_book_id)
    assert.equals("goodreads", changed[#changed].provider)
    assert.equals(selected_book, changed[#changed].book)
    assert.equals("goodreads-manual", widget.active_item.book_id)
    assert.matches("Linked:", widget.footer_items[1].text_func())
    assert.is_true(widget.footer_items[2].enabled_func())

    widget.footer_items[2].callback()
    assert.is_true(states.goodreads.linked)
    assert.matches("Unlink", shown[#shown].text)
    shown[#shown].ok_callback()
    assert.same({
      file = "/books/test.epub",
      change = { _delete = LINK_FIELDS.goodreads },
    }, states.goodreads.linked_books[#states.goodreads.linked_books])
    assert.is_false(states.goodreads.linked)
    assert.equals("goodreads", changed[#changed].provider)
    assert.is_nil(changed[#changed].book)
  end)

  it("surfaces search errors and avoids keeping failed results in the tab cache", function()
    local engines, states = makeEngines()
    states.goodreads.search_error = "temporary network failure"
    local dialog = ManualLinkDialog:new {
      providers = providers,
      engines = engines,
      ui = { document = { file = "/books/test.epub" } },
    }

    dialog:show("goodreads")
    local widget = shown[1]
    widget.search_callback("title")

    assert.is_nil(dialog.provider_data.goodreads)
    assert.equals(2, #shown) -- the dialog and the search error message
    assert.equals("notice-warning", shown[2].icon)
    assert.is_table(widget.items)
    assert.equals(0, #widget.items)
  end)

  it("links and unlinks LibraryThing without affecting another provider", function()
    local engines, states = makeEngines()
    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/books/test.epub" } },
    }
    dialog:show("librarything")
    local widget = shown[1]
    widget.select_book_cb({ book_id = "lt-1", title = "Book" })
    assert.equals("lt-1", states.librarything.linked_book_id)
    widget.footer_items[2].hold_callback()
    shown[#shown].ok_callback()
    assert.same(LINK_FIELDS.librarything, states.librarything.linked_books[#states.librarything.linked_books].change._delete)
    assert.is_false(states.storygraph.linked)
  end)

  it("does not unlink a replacement after confirmation is shown", function()
    local engines, states = makeEngines()
    states.storygraph.linked, states.storygraph.linked_book_id = true, "original"
    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/book.epub" } },
    }
    dialog:show("storygraph")
    local status = shown[1].footer_items[1]
    local unlink_action = shown[1].footer_items[2]
    assert.matches("Linked:", status.text_func())
    assert.is_false(status.enabled_func())
    assert.is_true(unlink_action.enabled_func())
    unlink_action.callback()
    states.storygraph.linked_book_id = "replacement"
    shown[#shown].ok_callback()
    assert.is_true(states.storygraph.linked)
    assert.equals("replacement", states.storygraph.linked_book_id)
  end)

  it("does not link a selection after the open document changes", function()
    local engines, states = makeEngines()
    local ui = { document = { file = "/books/first.epub" } }
    local dialog = ManualLinkDialog:new { providers = providers, engines = engines, ui = ui }
    dialog:show("storygraph")
    ui.document = { file = "/books/second.epub" }
    shown[1].select_book_cb({ book_id = "wrong-book", title = "Book" })
    assert.is_false(states.storygraph.linked)
  end)

  it("shows guidance when a service cannot be used", function()
    local engines, states = makeEngines()
    engines.storygraph.label = "StoryGraph"
    states.storygraph.active = false
    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/book.epub" } },
    }
    dialog:show("storygraph")
    assert.is_true(shown[1].items[1].unavailable)
    assert.matches("unavailable", shown[1].items[1].title)

    states.storygraph.provider_enabled = false
    dialog:show("storygraph")
    assert.matches("Enable it under Connections > StoryGraph%.", shown[2].items[1].title)

    states.storygraph.provider_enabled = true
    states.storygraph.has_credential = false
    dialog:show("storygraph")
    assert.matches("Sign in to StoryGraph under Connections > StoryGraph%.", shown[3].items[1].title)
  end)

  it("toggles unlink_action enabled_func and status text across tabs", function()
    local engines, states = makeEngines()
    states.hardcover.linked = true
    states.hardcover.linked_book_id = "hc-1"
    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/books/test.epub" } },
    }
    dialog:show("storygraph")
    local widget = shown[1]
    local status = widget.footer_items[1]
    local unlink_action = widget.footer_items[2]

    assert.is_false(status.enabled)
    assert.is_false(status.enabled_func())
    assert.is_false(unlink_action.enabled_func())
    assert.matches("Not linked on", status.text_func())

    widget.tab_callback("hardcover")
    assert.is_false(status.enabled_func())
    assert.is_true(unlink_action.enabled_func())
    assert.matches("Linked:", status.text_func())

    widget.tab_callback("storygraph")
    assert.is_false(unlink_action.enabled_func())
    assert.matches("Not linked on", status.text_func())
  end)

  it("omits disabled unlinked providers from tabs and falls back to all providers when none qualify", function()
    local engines, states = makeEngines()
    for _, provider in ipairs(providers) do
      states[provider.key].provider_enabled = false
      states[provider.key].active = false
    end
    states.hardcover.provider_enabled = true
    states.hardcover.active = true
    states.fable.linked = true

    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/books/test.epub" } },
    }
    dialog:show(nil)

    local widget = shown[1]
    assert.equals(2, #widget.tab_items)
    assert.equals("hardcover", widget.tab_items[1].key)
    assert.equals("fable", widget.tab_items[2].key)
    assert.equals("hardcover", widget.active_tab)

    -- Passing a disabled, unlinked provider_key keeps that tab visible and active.
    dialog:show("goodreads")
    local requested_widget = shown[2]
    assert.equals(3, #requested_widget.tab_items)
    assert.equals("hardcover", requested_widget.tab_items[1].key)
    assert.equals("goodreads", requested_widget.tab_items[2].key)
    assert.equals("fable", requested_widget.tab_items[3].key)
    assert.equals("goodreads", requested_widget.active_tab)

    -- When every provider is disabled and unlinked, fall back to showing all tabs.
    states.hardcover.provider_enabled = false
    states.hardcover.active = false
    states.fable.linked = false
    dialog:show(nil)
    local fallback_widget = shown[3]
    assert.equals(#providers, #fallback_widget.tab_items)
    assert.equals("storygraph", fallback_widget.active_tab)
  end)

  it("shows a searching placeholder before uncached tab and manual search results arrive", function()
    local engines, states = makeEngines()
    local observed_tab_items, observed_search_items, observed_search_value
    local original_find_options = engines.goodreads.provider.findBookOptions
    local original_find_books = engines.goodreads.api.findBooks
    local widget

    engines.goodreads.provider.findBookOptions = function(self_provider, already_linked)
      observed_tab_items = widget.items
      return original_find_options(self_provider, already_linked)
    end
    engines.goodreads.api.findBooks = function(self_api, query, edition_id, user_id)
      observed_search_items = widget.items
      observed_search_value = widget.search_value
      return original_find_books(self_api, query, edition_id, user_id)
    end

    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/books/test.epub" } },
    }
    dialog:show("storygraph")
    widget = shown[1]

    widget.tab_callback("goodreads")
    assert.equals(1, #observed_tab_items)
    assert.is_true(observed_tab_items[1].unavailable)
    assert.matches("Searching", observed_tab_items[1].title)
    assert.equals("goodreads-seed", widget.items[1].book_id)

    widget.search_callback("Dune")
    assert.equals(1, #observed_search_items)
    assert.is_true(observed_search_items[1].unavailable)
    assert.matches("Searching", observed_search_items[1].title)
    assert.equals("Dune", observed_search_value)
    assert.equals("goodreads-result", widget.items[1].book_id)
    assert.same({ "Dune" }, states.goodreads.searches)
  end)

  it("does not let a slower in-flight initial provider load overwrite a subsequent search", function()
    local engines, states = makeEngines()
    local original_find_options = engines.storygraph.provider.findBookOptions
    local original_find_books = engines.storygraph.api.findBooks

    engines.storygraph.provider.findBookOptions = function(self_provider, already_linked)
      coroutine.yield(1)
      return original_find_options(self_provider, already_linked)
    end
    engines.storygraph.api.findBooks = function(self_api, query, edition_id, user_id)
      coroutine.yield(0.1)
      return original_find_books(self_api, query, edition_id, user_id)
    end

    local dialog = ManualLinkDialog:new {
      providers = providers, engines = engines, ui = { document = { file = "/books/test.epub" } },
    }
    dialog:show("storygraph")
    local widget = shown[1]

    widget.search_callback("Dune")
    UIManager:_runUntilIdle()

    assert.equals(1, states.storygraph.seed_calls)
    assert.same({ "Dune" }, states.storygraph.searches)
    assert.equals("storygraph-result", widget.items[1].book_id)
    assert.equals("Dune", widget.search_value)
    assert.equals("storygraph-result", dialog.provider_data.storygraph.items[1].book_id)
    assert.equals("Dune", dialog.provider_data.storygraph.search_value)
  end)
end)
