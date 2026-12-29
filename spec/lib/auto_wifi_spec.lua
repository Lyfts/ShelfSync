local mocks = require("spec.support.koreader_mocks")
local UIManager, NetworkMgr, Clock = mocks.UIManager, mocks.NetworkMgr, mocks.Clock

local SETTING = require("shelfsync/lib/common/constants/settings")
local AutoWifi = require("shelfsync/lib/common/auto_wifi")
local Device = require("device")

describe("AutoWifi operation lifetime", function()
  before_each(function()
    mocks.reset()
  end)

  it("keeps restored wifi on until a yielding operation has completed", function()
    local settings = {
      readSetting = function(_, key)
        return key == SETTING.SHARED.ENABLE_WIFI
      end,
      debugLog = function() end,
      debugWarn = function() end,
    }
    local wifi = AutoWifi:new { settings = settings, label = "AutoWifi spec" }
    local operation_started = false
    local operation_finished = false

    wifi:withWifi(function()
      operation_started = true
      -- Trapper runs this callback in a coroutine. A yielded network
      -- operation keeps the wifi lease active until it resumes and returns.
      coroutine.yield(5)
      operation_finished = true
    end)

    -- The fake radio associates at t=2. Let the callback start and suspend,
    -- but stop before its simulated request completes at t=7.
    UIManager:_runUntil(3)
    assert.is_true(operation_started)
    assert.is_false(operation_finished)
    assert.is_true(NetworkMgr:isWifiOn())
    assert.is_true(NetworkMgr:isConnected())

    UIManager:_runUntilIdle()

    assert.is_true(operation_finished)
    assert.is_false(NetworkMgr:isWifiOn())
    assert.is_false(NetworkMgr:isConnected())
    assert.is_false(NetworkMgr.wifi_was_on)
  end)

  it("waits for internet readiness after the interface connects", function()
    NetworkMgr._online_delay = 3
    local settings = {
      readSetting = function(_, key)
        return key == SETTING.SHARED.ENABLE_WIFI
      end,
      debugLog = function() end,
      debugWarn = function() end,
    }
    local wifi = AutoWifi:new { settings = settings, label = "AutoWifi spec" }
    local callback_started = false
    local callback_error
    local online_when_callback_started

    wifi:withWifi(function(_, err)
      callback_started = true
      callback_error = err
      online_when_callback_started = NetworkMgr:isOnline()
    end)

    UIManager:_runUntil(3)
    assert.is_true(NetworkMgr:isConnected())
    assert.is_false(NetworkMgr:isOnline())
    assert.is_false(callback_started)

    UIManager:_runUntil(6)
    assert.is_true(callback_started)
    assert.is_nil(callback_error)
    assert.is_true(online_when_callback_started)

    UIManager:_runUntilIdle()
    assert.is_false(NetworkMgr:isWifiOn())
  end)

  it("reports and shuts down a restored connection that never becomes online", function()
    NetworkMgr._never_online = true
    local settings = {
      readSetting = function(_, key)
        return key == SETTING.SHARED.ENABLE_WIFI
      end,
      debugLog = function() end,
      debugWarn = function() end,
    }
    local wifi = AutoWifi:new { settings = settings, label = "AutoWifi spec" }
    local callback_error

    wifi:withWifi(function(_, err)
      callback_error = err
    end)

    UIManager:_runUntil(46)

    assert.are.equal("timed out", callback_error)
    assert.is_false(NetworkMgr:isWifiOn())
    assert.is_false(NetworkMgr:isConnected())
    assert.is_false(NetworkMgr:isOnline())
  end)

  describe("an update the user requests while Wi-Fi is on", function()
    local function newWifi()
      return AutoWifi:new {
        settings = {
          readSetting = function(_, key) return key == SETTING.SHARED.ENABLE_WIFI end,
          debugLog = function() end,
          debugWarn = function() end,
        },
        label = "AutoWifi spec",
      }
    end

    -- An update the user requests, as Cache:serializeUpdate sends it.
    local function requestUpdate(wifi, on_sent)
      wifi:whenConnected(function()
        wifi:withWifi(function()
          coroutine.yield(5)
          on_sent()
        end, true)
      end)
    end

    it("leaves Wi-Fi on when it was turned on for a background update", function()
      local wifi = newWifi()
      wifi:withWifi(function() coroutine.yield(10) end)
      UIManager:_runUntil(3)
      assert.is_true(NetworkMgr:isWifiOn())

      local sent = false
      requestUpdate(wifi, function() sent = true end)
      UIManager:_runUntilIdle()

      assert.is_true(sent)
      assert.is_true(NetworkMgr:isWifiOn())
      assert.is_true(NetworkMgr.wifi_was_on)
      assert.is_false(wifi:turnedWifiOn())
    end)

    it("still turns Wi-Fi off when an earlier request of the user's turned it on", function()
      local wifi = newWifi()
      local first, second = false, false
      requestUpdate(wifi, function() first = true end)
      UIManager:_runUntil(3)
      assert.is_true(NetworkMgr:isWifiOn())

      requestUpdate(wifi, function() second = true end)
      UIManager:_runUntilIdle()

      assert.is_true(first)
      assert.is_true(second)
      assert.is_false(NetworkMgr:isWifiOn())
    end)

    it("leaves Wi-Fi the user turned on themselves on", function()
      NetworkMgr._wifi_on, NetworkMgr._connected, NetworkMgr._online = true, true, true
      local wifi = newWifi()
      local sent = false
      requestUpdate(wifi, function() sent = true end)
      UIManager:_runUntilIdle()

      assert.is_true(sent)
      assert.is_true(NetworkMgr:isWifiOn())
    end)

    it("turns Wi-Fi off if the background update's connection never became usable", function()
      NetworkMgr._never_online = true
      local wifi = newWifi()
      wifi:withWifi(function() end)
      UIManager:_runUntil(3)

      local err
      wifi:whenConnected(function()
        wifi:withWifi(function(_, wifi_error) err = wifi_error end, true)
      end)
      UIManager:_runUntil(46)

      assert.are.equal("timed out", err)
      assert.is_false(NetworkMgr:isWifiOn())
    end)
  end)

  describe("asking to turn Wi-Fi on", function()
    local original_has_wifi_restore, original_turn_on, original_show
    local prompt, results

    before_each(function()
      original_has_wifi_restore, original_turn_on, original_show =
        Device.hasWifiRestore, NetworkMgr.turnOnWifiAndWaitForConnection, UIManager.show
      Device.hasWifiRestore = function() return false end
      UIManager.show = function(_, widget) prompt = widget end
      results = {}
      AutoWifi:new {
        settings = { readSetting = function() end, debugLog = function() end },
        label = "AutoWifi spec",
      }:whenConnected(function(err) table.insert(results, err or "connected") end)
    end)

    after_each(function()
      Device.hasWifiRestore, NetworkMgr.turnOnWifiAndWaitForConnection, UIManager.show =
        original_has_wifi_restore, original_turn_on, original_show
    end)

    local function connect()
      NetworkMgr._wifi_on, NetworkMgr._connected, NetworkMgr._online = true, true, true
      NetworkMgr.pending_connection = false
    end

    it("calls back once when it connects", function()
      prompt.ok_callback()
      UIManager:_runUntilIdle()
      assert.are.same({ "connected" }, results)
    end)

    it("reports straight away that it couldn't be turned on", function()
      NetworkMgr.turnOnWifiAndWaitForConnection = function() return false end
      prompt.ok_callback()
      assert.are.same({ "Wi-Fi didn't connect" }, results)
      UIManager:_runUntilIdle()
      assert.are.equal(1, #results)
    end)

    it("reports a connection KOReader gave up on", function()
      NetworkMgr.turnOnWifiAndWaitForConnection = function(self)
        self.pending_connection = true
        UIManager:scheduleIn(45, function() self.pending_connection = false end)
        return {}
      end
      prompt.ok_callback()
      UIManager:_runUntilIdle()
      assert.are.same({ "Wi-Fi didn't connect" }, results)
    end)

    it("keeps waiting for a slow connection while KOReader does", function()
      NetworkMgr.turnOnWifiAndWaitForConnection = function(self, callback)
        self.pending_connection = true
        UIManager:scheduleIn(100, function()
          callback()
          connect()
        end)
        return {}
      end
      prompt.ok_callback()
      UIManager:_runUntil(99)
      assert.are.same({}, results)
      UIManager:_runUntilIdle()
      assert.are.same({ "connected" }, results)
    end)

    it("goes ahead once an earlier connection attempt, which KOReader doesn't call back for, succeeds", function()
      NetworkMgr.pending_connection = true
      NetworkMgr.turnOnWifiAndWaitForConnection = function() end
      UIManager:scheduleIn(5, connect)
      prompt.ok_callback()
      UIManager:_runUntil(7)
      assert.are.same({ "connected" }, results)
    end)
  end)
end)
