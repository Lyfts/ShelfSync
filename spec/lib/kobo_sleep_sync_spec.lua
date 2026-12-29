local mocks = require("spec.support.koreader_mocks")
local UIManager, ReaderUI = mocks.UIManager, mocks.ReaderUI
local Device = require("device")

describe("Kobo pre-sleep sync", function()
  local app, engine, calls, complete, sleep_sync, original_kobo, original_power

  before_each(function()
    mocks.reset()
    original_kobo, original_power = Device.isKobo, Device.onPowerEvent
    Device.isKobo = function() return true end
    Device.screen_saver_mode = false
    calls = {}
    complete = nil
    Device.onPowerEvent = function(_, event)
      calls[#calls + 1] = { event = event, attempted = app._sleep_progress_attempted }
    end
    local ui = { document = {} }
    ReaderUI.instance = ui
    engine = {
      settings = { syncOnSessionEnd = function() return true end },
      isActive = function() return true end,
      _recordSessionEndProgress = function(_, done) complete = done end,
      cancelPendingUpdates = function(self) self.cancelled = true end,
    }
    app = { ui = ui, engines = { first = engine } }
    package.loaded["shelfsync/lib/common/kobo_sleep_sync"] = nil
    sleep_sync = require("shelfsync/lib/common/kobo_sleep_sync")
    sleep_sync.register(app)
  end)

  after_each(function()
    Device.isKobo, Device.onPowerEvent = original_kobo, original_power
    Device.screen_saver_mode = nil
    package.loaded["shelfsync/lib/common/kobo_sleep_sync"] = nil
  end)

  it("waits for all providers before passing sleep to KOReader", function()
    local second_done
    app.engines.second = {
      settings = engine.settings, isActive = engine.isActive,
      _recordSessionEndProgress = function(_, done) second_done = done end,
    }
    Device:onPowerEvent("Suspend")
    assert.equals(0, #calls)
    complete()
    UIManager:_runUntil(0)
    assert.equals(0, #calls)
    second_done()
    UIManager:_runUntil(0)
    assert.equals(1, #calls)
    assert.equals("Suspend", calls[1].event)
    assert.is_true(calls[1].attempted)
    assert.is_nil(app._sleep_progress_attempted)
    UIManager:_runUntilIdle()
    assert.equals(1, #calls)
  end)

  it("sleeps after the timeout and ignores late completions", function()
    Device:onPowerEvent("Power")
    UIManager:_runUntil(30)
    assert.equals(1, #calls)
    complete()
    UIManager:_runUntilIdle()
    assert.equals(1, #calls)
  end)

  it("cancels the delay when the power button is pressed again", function()
    Device:onPowerEvent("Power")
    Device:onPowerEvent("Power")
    assert.is_true(engine.cancelled)
    complete()
    UIManager:_runUntilIdle()
    assert.equals(0, #calls)
  end)

  it("passes wake events through without starting a sync", function()
    Device.screen_saver_mode = true
    Device:onPowerEvent("Power")
    assert.equals(1, #calls)
    assert.is_nil(complete)
  end)
end)
