-- Regression test for the "Version check frequency" spinner never saving
-- the picked value. KOReader's SpinWidget takes value_min/value_max/
-- title_text (defaulting to 0/20/"") and, on OK, calls `callback(self)`
-- with the widget itself before closing itself. The menu passed
-- min/max/title and read the value from a second callback argument that
-- is never passed, so it saved nil, which deletes the setting and leaves
-- main.lua on its `or 1` day fallback.

local mocks = require("spec.support.koreader_mocks")
local UIManager = mocks.UIManager

-- Mirrors the parts of KOReader's SpinWidget the menu relies on
-- (frontend/ui/widget/spinwidget.lua): option names and defaults, and that
-- pressing OK stores the picked value, calls `callback(self)`, then closes
-- the widget itself.
local SpinWidget = { value = 1, value_min = 0, value_max = 20, title_text = "" }
SpinWidget.__index = SpinWidget
function SpinWidget:new(o) return setmetatable(o or {}, self) end
function SpinWidget:pressOk(value)
  self.value = value
  if self.callback then self.callback(self) end
  UIManager:close(self)
end
package.loaded["ui/widget/spinwidget"] = SpinWidget

local SETTING = require("shelfsync/lib/common/constants/settings")
local StoryGraphSettings = require("shelfsync/lib/storygraph/settings")
local CommonMenu = require("shelfsync/lib/common/menu")

describe("CommonMenu version check frequency", function()
  local settings, item, menu_instance, shown, closed

  before_each(function()
    mocks.reset()
    settings = StoryGraphSettings:new("/settings/storygraph.lua", nil)
    local menu = CommonMenu:new { settings = settings, app = {} }
    for _, entry in ipairs(menu:getUpdateSubMenuItems()) do
      if entry.text == "Version check frequency" then item = entry end
    end

    menu_instance = { updated = 0 }
    function menu_instance:updateItems() self.updated = self.updated + 1 end

    shown, closed = nil, 0
    stub(UIManager, "show", function(_, widget) shown = widget end)
    stub(UIManager, "close", function() closed = closed + 1 end)
  end)
  after_each(function() mock.revert(UIManager) end)

  it("opens a 1-30 day picker at the saved interval", function()
    settings:updateSetting(SETTING.VERSION_CHECK_INTERVAL, 5)
    item.callback(menu_instance)

    assert.equals(5, shown.value)
    assert.equals(1, shown.value_min)
    assert.equals(30, shown.value_max)
    assert.equals("Set version check frequency", shown.title_text)
  end)

  it("saves the picked interval and refreshes the menu", function()
    item.callback(menu_instance)
    shown:pressOk(7)

    assert.equals(7, settings:readSetting(SETTING.VERSION_CHECK_INTERVAL))
    assert.equals(1, menu_instance.updated)
    assert.equals(1, closed) -- only SpinWidget's own close, not a second one
    assert.is_true(item.keep_menu_open)
    assert.equals("7 day(s)", item.mandatory_func())
    assert.is_true(item.mandatory_dim)
  end)
end)

describe("CommonMenu session-end tracking settings", function()
  local settings, items

  before_each(function()
    mocks.reset()
    settings = StoryGraphSettings:new("/settings/storygraph.lua", nil)
    items = CommonMenu:new { settings = settings, app = {} }:getTrackingSubMenuItems()
  end)

  it("greys out the interval settings while session-end syncing is on", function()
    -- Sync on open, the three tracking-mode radios and their interval spinners.
    local interval_items = { items[3], items[5], items[6], items[7], items[8], items[9], items[10] }
    for _, entry in ipairs(interval_items) do
      assert.is_function(entry.enabled_func)
    end
    assert.is_true(items[5].enabled_func())
    assert.is_true(items[6].enabled_func())

    settings:updateSetting(SETTING.SHARED.SYNC_ON_SESSION_END, true)
    for _, entry in ipairs(interval_items) do
      assert.is_false(entry.enabled_func())
    end

    -- These still apply to session-end syncing, so they stay available.
    assert.is_nil(items[1].enabled_func)
    assert.is_nil(items[2].enabled_func)
  end)

  it("refreshes the menu when the toggle changes", function()
    local refreshed = 0
    local menu_instance = { updateItems = function() refreshed = refreshed + 1 end }

    items[4].callback(menu_instance)
    assert.is_true(settings:syncOnSessionEnd())
    assert.equals(1, refreshed)
  end)
end)

describe("CommonMenu mandatory value labels", function()
  local settings, menu

  before_each(function()
    mocks.reset()
    settings = StoryGraphSettings:new("/settings/storygraph.lua", nil)
    menu = CommonMenu:new { settings = settings, app = {} }
  end)

  it("formats tracking interval values via right-aligned mandatory_func", function()
    local items = menu:getTrackingSubMenuItems()
    local freq, pct, pages = items[6], items[8], items[10]

    assert.equals("Track frequency", freq.text)
    assert.is_true(freq.mandatory_dim)
    assert.equals(settings:trackFrequency() .. " min", freq.mandatory_func())

    assert.equals("Progress interval", pct.text)
    assert.is_true(pct.mandatory_dim)
    assert.equals(settings:trackPercentageInterval() .. "%", pct.mandatory_func())

    assert.equals("Edition page interval", pages.text)
    assert.is_true(pages.mandatory_dim)
    assert.equals(settings:trackPageStep() .. " pages", pages.mandatory_func())

    settings:setTrackMethod(SETTING.TRACK.PAGES)
    settings.trackByPages = function() return false end
    assert.equals("Fallback: %", pages.mandatory_func())
  end)

  it("formats auto-link skip types via right-aligned mandatory_func", function()
    local items = menu:getAutoLinkSubMenuItems()
    local skip = items[4]

    assert.equals("Never link automatically", skip.text)
    assert.is_true(skip.mandatory_dim)
    assert.equals("none", skip.mandatory_func())

    settings:setAutolinkSkipTypes("cbz, cbr")
    assert.equals("cbz, cbr", skip.mandatory_func())
  end)
end)
