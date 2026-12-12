local mocks = require("spec.support.koreader_mocks")
local UIManager, NetworkMgr, Clock = mocks.UIManager, mocks.NetworkMgr, mocks.Clock

local SETTING = require("shelfsync/lib/common/constants/settings")
local AutoWifi = require("shelfsync/lib/common/auto_wifi")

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
  end)
end)
