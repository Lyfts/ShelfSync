-- Fable expects an IANA zone, not an abbreviation or an offset. Devices use
-- different sources; the caller falls back to UTC if none is available.
local function valid(zone)
  if type(zone) ~= "string" then return nil end
  zone = zone:match("^%s*:?(.-)%s*$")
  zone = zone:match("zoneinfo/(.+)$") or zone
  if zone == "UTC" or (zone:match("^[%w_+%-]+/[%w_+%-%/]+$") and not zone:find("..", 1, true)) then
    return zone
  end
end

local function localtimeLink()
  local ok, ffi = pcall(require, "ffi")
  if not ok then return end
  pcall(ffi.cdef, "long readlink(const char *path, char *buf, unsigned long bufsiz);")
  local buffer = ffi.new("char[1024]")
  local success, n = pcall(ffi.C.readlink, "/etc/localtime", buffer, 1023)
  if success and n and n > 0 then return ffi.string(buffer, n) end
end

return function()
  local zone = valid(os.getenv("TZ"))
  if zone then return zone end
  local file = io.open("/etc/timezone", "r")
  if file then
    zone = valid(file:read("*l"))
    file:close()
    if zone then return zone end
  end
  return valid(localtimeLink())
end
