-- Goodreads has no official public API, so this mirrors StoryGraph's
-- approach of replaying browser requests. Most Goodreads operations still
-- use Rails/AJAX endpoints, but review text and reading sessions are saved
-- through Server Actions discovered from the current Next.js editor chunks.
-- Two quirks specific to Goodreads, relative to StoryGraph:
--
-- 1. Goodreads accounts are linked through Amazon, so a valid session is a
--    bundle of ~13 cookies across goodreads.com and Amazon's own domains,
--    not a couple of named values. Rather than trying to parse/merge that
--    bundle, the whole raw `Cookie` header is stored and replayed verbatim
--    as one opaque blob (SETTING.GOODREADS.SESSION_COOKIE). Cookies set by
--    responses aren't saved back to it, but request() keeps them in memory
--    for later requests to Goodreads, so a write sends the cookies that came
--    with its CSRF token. Without them, shelf changes could get Goodreads'
--    generic 404 page (#28).
-- 2. The book page (/book/show/{id}) and search page are server-rendered
--    Next.js/Apollo, not classic Rails forms, so there's no HTML form to
--    scrape a CSRF token from directly -- but the plain homepage (`/`) still
--    is classic Rails, and conveniently also exposes the viewer's legacy
--    numeric user id in a nav link, so one GET of `/` covers both `me()`
--    and CSRF-priming for a write.
local config_ok, shelfsync_config = pcall(require, "shelfsync_config")
local config = (config_ok and shelfsync_config.goodreads) or {}
local logger = require("shelfsync/lib/common/safe_logger")
local math = require("math")
local os = require("os")
local http = require("socket.http")
local ltn12 = require("ltn12")
local json = require("json")
local Trapper = require("ui/trapper")
local NetworkManager = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local socketutil = require("socketutil")

local SETTING = require("shelfsync/lib/common/constants/settings")
local _t = require("shelfsync/lib/common/table_util")

local base_url = "https://www.goodreads.com"
-- A forced refresh waits for the Selenium browser to navigate Goodreads;
-- unlike a cached /cookie read, it can take longer than the normal HTTP
-- request timeout (the refresher allows up to 60 seconds for page loading).
local REFRESHER_TIMEOUT = 75
local SUBPROCESS_RETRY_UI_DELAY = 0.1

-- Trapper resends the tap that dismissed a subprocess. Let the UI handle it
-- before opening another dismissable subprocess, or that same tap may dismiss
-- the immediate retry as well.
local function yieldBeforeSubprocessRetry()
  local co, is_main_thread = coroutine.running()
  if not co or is_main_thread then return end

  UIManager:scheduleIn(SUBPROCESS_RETRY_UI_DELAY, function()
    coroutine.resume(co)
  end)
  coroutine.yield()
end

-- Goodreads cookies are stored as one opaque header, so their original
-- per-cookie domain and path scopes are unavailable. Keep that header on the
-- exact HTTPS origin it was copied from.
local function is_goodreads_origin(url)
  if type(url) ~= "string" then return false end
  local scheme, authority = url:match("^([%a][%w+%.%-]*)://([^/%?#]*)")
  if not scheme or not authority or scheme:lower() ~= "https" then return false end
  authority = authority:lower()
  return authority == "www.goodreads.com" or authority == "www.goodreads.com:443"
end

local function remove_cookie_headers(headers)
  for name in pairs(headers) do
    if type(name) == "string" and name:lower() == "cookie" then
      headers[name] = nil
    end
  end
end

local function resolve_redirect(current_url, location)
  if type(location) ~= "string" or location == "" then return nil end
  if location:match("^[%a][%w+%.%-]*:") then return location end

  local scheme, authority, path = current_url:match("^([%a][%w+%.%-]*)://([^/%?#]+)([^?#]*)")
  if not scheme or not authority then return nil end
  local origin = scheme .. "://" .. authority
  if location:sub(1, 2) == "//" then
    return scheme .. ":" .. location
  elseif location:sub(1, 1) == "/" then
    return origin .. location
  end

  path = path ~= "" and path or "/"
  if location:sub(1, 1) == "?" then return origin .. path .. location end
  if location:sub(1, 1) == "#" then return origin .. path .. location end

  local directory = path:match("^(.*)/") or ""
  if directory == "" then directory = "/" else directory = directory .. "/" end
  return origin .. directory .. location
end

-- url without the IDs in its path (/book/show/123-title) or its query, for the
-- normal log.
local function without_ids(url)
  return (url:gsub("%?.*", "?[query]"):gsub("/%d[^/?#]*", "/[id]"))
end

local function is_sign_in_url(url)
  if type(url) ~= "string" then return false end
  -- Only the path: a search query could contain "signin" too.
  local lower_url = url:match("^[^?#]*"):lower()
  return lower_url:find("/user/sign_in", 1, true) ~= nil
    or lower_url:find("signin", 1, true) ~= nil
end

local function is_sign_in_page(body)
  if type(body) ~= "string" then return false end
  local lower_body = body:lower()
  return lower_body:find("something wrong with your goodreads cookie", 1, true) ~= nil
    or (lower_body:find("/user/sign_in", 1, true) ~= nil
      and lower_body:find('name="email"', 1, true) ~= nil)
end

-- The homepage as shown when signed out: it links to the sign-in page, and to
-- no profile. Only that page: others may link to sign-in, or not to a profile,
-- while signed in.
local function is_signed_out_homepage(url, body)
  return is_goodreads_origin(url) and type(body) == "string"
    and url:match("^%a+://[^/%?#]*/?([^%?#]*)") == ""
    and not body:find("/user/show/%d+")
    and body:find("/user/sign_in", 1, true) ~= nil
end

local GoodreadsApi = {
  enabled = true,
  settings = nil, -- Injected by main.lua
}

local function request_field_names(data)
  if type(data) ~= "table" then
    return "unknown"
  end
  local names = {}
  for key in pairs(data) do
    names[#names + 1] = tostring(key)
  end
  table.sort(names)
  return table.concat(names, ",")
end

-- The stored session cookie, or the legacy config fallback
local function saved_cookie(self)
  local cookie = ""

  if self.settings then
    cookie = self.settings:readSetting(SETTING.GOODREADS.SESSION_COOKIE)
  end
  if not cookie or cookie == "" then cookie = config.cookie or "" end
  return cookie
end

-- Drops the cookies kept from responses (see the top of this file). A
-- request already out doesn't keep those from its response either.
local function forget_session(self)
  self.session_cookie = nil
  self.session_generation = (self.session_generation or 0) + 1
end

-- Private helper to build headers with cookies
local function get_headers(self, custom_headers)
  local cookie = saved_cookie(self)
  -- With what Goodreads has set since (see the top of this file), unless the
  -- saved cookie was changed or removed in the meantime.
  local session = self.session_cookie
  if session and cookie ~= "" and session.saved == cookie then
    cookie = session.cookie
  end

  if cookie == "" then
    logger.warn("Goodreads: No session cookie found!")
  else
    logger.info("Goodreads: Using session cookie (length: " .. #cookie .. ")")
  end

  -- Defaults model a plain browser navigation (page load via address bar /
  -- link click), which is what every GET in this file is. Real browsers
  -- never send Origin on those, and omitting Referer/Sec-Fetch-*/
  -- Upgrade-Insecure-Requests -- confirmed via direct testing -- makes
  -- goodreads.com treat the request as suspicious and get stuck in an
  -- infinite self-redirect loop instead of ever serving the page. Write
  -- endpoints are real XHR calls, so they override these with their own
  -- Origin/Sec-Fetch-Mode: cors/Sec-Fetch-Dest: empty via custom_headers.
  local headers = {
    ["User-Agent"] = "Mozilla/5.0 (X11; Linux x86_64; rv:154.0) Gecko/20100101 Firefox/154.0",
    ["Cookie"] = cookie,
    ["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    ["Accept-Language"] = "en-US,en;q=0.9",
    ["Referer"] = base_url .. "/",
    ["Sec-Fetch-Site"] = "same-origin",
    ["Sec-Fetch-Mode"] = "navigate",
    ["Sec-Fetch-Dest"] = "document",
    ["Sec-Fetch-User"] = "?1",
    ["Upgrade-Insecure-Requests"] = "1",
    ["DNT"] = "1",
  }
  if custom_headers then
    for k, v in pairs(custom_headers) do
      headers[k] = v
    end
  end
  return headers
end

-- Check for a stored cookie or configured refresher without triggering a
-- network request or the "no session cookie" warning log.
function GoodreadsApi:hasCredential()
  local cookie = ""
  if self.settings then
    cookie = self.settings:readSetting(SETTING.GOODREADS.SESSION_COOKIE)
  end
  if not cookie or cookie == "" then cookie = config.cookie or "" end
  local refresh_url = self.settings
    and self.settings:readSetting(SETTING.GOODREADS.COOKIE_REFRESH_URL)
  return cookie ~= "" or (refresh_url ~= nil and refresh_url ~= "")
end

-- Helper to decode HTML entities
local function decode_entities(str)
  local entities = {
    ["&amp;"] = "&",
    ["&lt;"] = "<",
    ["&gt;"] = ">",
    ["&quot;"] = "\"",
    ["&apos;"] = "'",
    ["&#39;"] = "'",
    ["&rsquo;"] = "'",
    ["&lsquo;"] = "'",
    ["&ldquo;"] = "\"",
    ["&rdquo;"] = "\"",
    ["&ndash;"] = "-",
    ["&mdash;"] = "--",
  }
  return str:gsub("(&%w+;)", entities)
    :gsub("(&#x(%x+);)", function(_, hex) return string.char(tonumber(hex, 16) or 63) end)
    :gsub("(&#(%d+);)", function(_, dec) return string.char(tonumber(dec) or 63) end)
end

-- URL encoding helper
local function urlencode(str)
  if str then
    str = str:gsub("\n", "\r\n")
    str = str:gsub("([^%w %-%_%.%~])", function(c)
      return ("%%%02X"):format(string.byte(c))
    end)
    str = str:gsub(" ", "+")
  end
  return str
end

-- Talks to the local cookie-refresher (see the separate
-- goodreads-cookie-refresher repo) -- shared by the two escape hatches
-- below, which only differ in HTTP method and endpoint. Best-effort
-- throughout: any failure here (not configured, refresher unreachable,
-- still logged out) just falls through to the caller's existing fallback.
local function fetch_from_refresher(url, method, auth_token, timeout)
  local sink = {}
  socketutil:set_timeout(timeout, timeout)
  local ok, code = http.request {
    url = url,
    method = method,
    headers = (auth_token and auth_token ~= "") and { ["X-Auth-Token"] = auth_token } or nil,
    sink = socketutil.table_sink(sink),
  }
  socketutil:reset_timeout()
  if ok and code == 200 then
    local cookie = table.concat(sink):gsub("^%s+", ""):gsub("%s+$", "")
    if cookie ~= "" then return cookie, code end
  end
  return nil, code
end

-- Turns a cookie-refresher response code or transport error into an
-- actionable log hint. A nonnumeric value such as "wantread" is a socket
-- error, not an HTTP status, so don't label it as evidence of a logged-out
-- browser session.
local function refresher_failure_hint(code)
  if code == 401 then
    return "check Cookie Auto-Refresh Token matches REFRESHER_AUTH_TOKEN in the refresher's .env"
  end
  if code == 404 then
    return "check Cookie Auto-Refresh URL includes the correct account path"
  end
  if code == 503 then
    return "the refresher has no cookie; check that its browser is logged in via noVNC"
  end
  if type(code) == "string" or code == nil then
    return "no HTTP response (network, TLS, or timeout); check the refresher logs"
  end
  if type(code) == "number" and code >= 500 then
    return "the refresher returned a server error; check its logs and noVNC view"
  end
  return "check the refresher endpoint and its noVNC browser session"
end

-- Hits the refresher's /refresh endpoint to force a freshly browser-solved
-- cookie when Goodreads rejects the current session.
local function fetch_refreshed_cookie(refresh_url, auth_token, timeout)
  return fetch_from_refresher(refresh_url, "POST", auth_token, timeout)
end

-- Escape hatch for a never-configured cookie (fresh install, or
-- shelfsync_config.lua just never filled in): hits the refresher's /cookie
-- endpoint, which returns whatever it already has cached from a prior
-- noVNC login instead of forcing a new browser round-trip -- cheaper than
-- /refresh for something that would otherwise run on every request until a
-- cookie is actually found.
local function fetch_cached_cookie(cookie_url, auth_token, timeout)
  return fetch_from_refresher(cookie_url, "GET", auth_token, timeout)
end

local COOKIE_SKIP_ATTRS = {
  path = true, domain = true, expires = true, ["max-age"] = true,
  samesite = true, secure = true, httponly = true, version = true,
}

-- Goodreads' Rails session bootstrap issues a Set-Cookie for a fresh
-- _session_id2/srb_10 pair alongside a same-URL redirect, and won't proceed
-- past it until the client presents that exact cookie back -- confirmed via
-- curl: replaying the redirect without also resending the newly issued
-- cookies makes the same redirect repeat forever, always reissuing the same
-- Set-Cookie. LuaSocket comma-folds repeated Set-Cookie headers together,
-- and Expires values also contain commas, so this walks name=value pairs
-- directly (skipping known non-cookie attribute keys) instead of trying to
-- split into whole Set-Cookie statements first.
local function merge_set_cookie(cookie_header, set_cookie_value)
  if not set_cookie_value or set_cookie_value == "" then return cookie_header end

  local jar = {}
  local order = {}
  for k, v in (cookie_header or ""):gmatch("([%w_%-%.]+)=([^;]*)") do
    if not jar[k] then table.insert(order, k) end
    jar[k] = v
  end

  for k, v in set_cookie_value:gmatch("([%w_%-%.]+)=([^;,]*)") do
    if not COOKIE_SKIP_ATTRS[k:lower()] then
      if not jar[k] then table.insert(order, k) end
      jar[k] = v
    end
  end

  local parts = {}
  for _, k in ipairs(order) do
    table.insert(parts, k .. "=" .. jar[k])
  end
  return table.concat(parts, "; ")
end

-- Every /book/show/{id} page carries a <script type="application/ld+json">
-- block with a clean schema.org/Book object -- confirmed against a real
-- page as a far more reliable source for title/author/cover than either the
-- sparse OG tags (no author) or dereferencing the Next.js Apollo cache. Key
-- order is server-templated and stable, so each field is anchored to the
-- literal key that follows it in Goodreads' own output rather than
-- attempting a general JSON parse.
local function parse_ldjson_book(html)
  local block = html:match('<script type="application/ld%+json">(.-)</script>')
  if not block then return nil end

  local title = block:match('"name":"(.-)","image"')
  local image = block:match('"image":"(.-)","bookFormat"')
  local author = block:match('"author":%[{"@type":"Person","name":"(.-)"')

  if not title then return nil end

  return {
    title = decode_entities(title),
    image = image,
    author = author and decode_entities(author) or "Unknown Author",
  }
end

local function html_attribute(tag, name)
  local _, value_start = tag:lower():find("%s" .. name:lower() .. "%s*=%s*")
  if not value_start then return nil end

  local rest = tag:sub(value_start + 1)
  local quote = rest:sub(1, 1)
  if quote == "\"" or quote == "'" then
    local value_end = rest:find(quote, 2, true)
    return value_end and rest:sub(2, value_end - 1) or nil
  end
  return rest:match("^([^%s>]+)")
end

-- The current Goodreads review editor is a Next.js app. Its mutation IDs are
-- compiled into the client chunks and can rotate between builds, so discover
-- the actions from the script URLs on the editor page instead of pinning IDs
-- copied from one HAR. The editor loads its page chunk last; walking scripts
-- backwards finds its action chunks before downloading unrelated site code.
local REVIEW_SERVER_ACTIONS = { "submitReviewFormAction" }

local function balanced_json_end(text, start)
  local stack = {}
  local quoted, escaped = false, false
  for pos = start, #text do
    local char = text:sub(pos, pos)
    if quoted then
      if escaped then
        escaped = false
      elseif char == "\\" then
        escaped = true
      elseif char == '"' then
        quoted = false
      end
    elseif char == '"' then
      quoted = true
    elseif char == "{" then
      stack[#stack + 1] = "}"
    elseif char == "[" then
      stack[#stack + 1] = "]"
    elseif char == "}" or char == "]" then
      if stack[#stack] ~= char then return nil end
      stack[#stack] = nil
      if #stack == 0 then return pos end
    end
  end
  return nil
end

local function decode_json_value_at(text, start)
  while start <= #text and text:sub(start, start):match("%s") do
    start = start + 1
  end
  local first = text:sub(start, start)
  local finish
  if first == '"' then
    local escaped = false
    for pos = start + 1, #text do
      local char = text:sub(pos, pos)
      if escaped then
        escaped = false
      elseif char == "\\" then
        escaped = true
      elseif char == '"' then
        finish = pos
        break
      end
    end
  elseif first == "{" or first == "[" then
    finish = balanced_json_end(text, start)
  else
    finish = start
    while finish <= #text do
      local char = text:sub(finish, finish)
      if char == "," or char == "}" or char == "]" or char:match("%s") then break end
      finish = finish + 1
    end
    finish = finish - 1
  end
  if not finish or finish < start then return nil end
  local ok, value = pcall(json.decode, text:sub(start, finish), json.decode.simple)
  if ok then return value, finish end
  return nil
end

local function extract_json_property(text, name, expected_type)
  local needle = '"' .. name .. '":'
  local pos = 1
  while true do
    local key_start = text:find(needle, pos, true)
    if not key_start then return nil end
    local value, value_end = decode_json_value_at(text, key_start + #needle)
    if value_end and (not expected_type or type(value) == expected_type) then
      return value
    end
    pos = key_start + #needle
  end
end

local function parse_next_flight(html)
  local rows = {}
  for script in html:gmatch("<script[^>]*>(.-)</script%s*>") do
    local search_from = 1
    while true do
      local push_at = script:find("self.__next_f.push", search_from, true)
      if not push_at then break end
      local array_start = script:find("[", push_at + #"self.__next_f.push", true)
      local array_end = array_start and balanced_json_end(script, array_start)
      if not array_end then break end
      local ok, payload = pcall(json.decode, script:sub(array_start, array_end), json.decode.simple)
      if ok and type(payload) == "table" and payload[1] == 1 and type(payload[2]) == "string" then
        rows[#rows + 1] = payload[2]
      end
      search_from = array_end + 1
    end
  end
  if #rows == 0 then return nil end
  return table.concat(rows, "\n")
end

local function parse_next_chunk_paths(html)
  local paths, seen = {}, {}
  for tag in html:gmatch("<script[^>]*>") do
    local src = html_attribute(tag, "src")
    if src then
      src = decode_entities(src)
      local path = src:match("^https://www%.goodreads%.com(/_next/static/chunks/[^?#]+)$") or src
      local unrelated_chunk = path:find("/polyfills-", 1, true)
        or path:find("/webpack-", 1, true)
        or path:find("/app/not-found-", 1, true)
        or path:find("/app/review/edit/", 1, true) and path:find("/error-", 1, true)
      if path:sub(1, #"/_next/static/chunks/") == "/_next/static/chunks/"
          and path:sub(-3) == ".js" and not path:find("..", 1, true)
          and not unrelated_chunk and not seen[path] then
        paths[#paths + 1] = path
        seen[path] = true
      end
    end
  end
  return paths
end

local function find_server_action_id(source, action_name)
  local label = '"' .. action_name .. '"'
  local from = 1
  while true do
    local label_at = source:find(label, from, true)
    if not label_at then return nil end
    local prefix_start = math.max(1, label_at - 220)
    local prefix = source:sub(prefix_start, label_at - 1)
    local marker = prefix:match(".*()createServerReference")
    if marker then
      local call = prefix:sub(marker) .. source:sub(label_at, label_at + #label - 1)
      local action_id = call:match("createServerReference[^%(]*%(%s*[\"']([%x]+)[\"']")
      if action_id and #action_id >= 32 then return action_id end
    end
    from = label_at + #label
  end
end

local function get_next_review_action_id(self, html, referer)
  local paths = parse_next_chunk_paths(html)
  if #paths == 0 then return nil end
  local cache_key = table.concat(paths, "\n")
  local cache = self.goodreads_review_action_cache
  if not cache or cache.key ~= cache_key then
    cache = { key = cache_key, ids = {}, checked = {} }
    self.goodreads_review_action_cache = cache
  end
  if cache.ids.submitReviewFormAction then return cache.ids.submitReviewFormAction end

  for index = #paths, 1, -1 do
    local path = paths[index]
    if not cache.checked[path] then
      local code, source = self:request(base_url .. path, "GET", nil, {
        ["Accept"] = "*/*",
        ["Referer"] = referer,
        ["Sec-Fetch-Site"] = "same-origin",
        ["Sec-Fetch-Mode"] = "no-cors",
        ["Sec-Fetch-Dest"] = "script",
      })
      if code == 200 and type(source) == "string" then
        cache.checked[path] = true
        for _, known_action in ipairs(REVIEW_SERVER_ACTIONS) do
          local id = find_server_action_id(source, known_action)
          if id then cache.ids[known_action] = id end
        end
      elseif code == 202 then
        -- A WAF challenge affects every asset fetch; stop instead of retrying
        -- the same blocked request across the rest of the page's chunks.
        return nil
      end
    end
    if cache.ids.submitReviewFormAction then return cache.ids.submitReviewFormAction end
  end
  return nil
end

local function parse_next_review_state(html)
  local flight = parse_next_flight(html)
  if not flight then return nil end

  local sessions = extract_json_property(flight, "readingSessions", "table")
  if not sessions then
    local ok, empty = pcall(json.decode, "[]", json.decode.simple)
    sessions = ok and empty or {}
  end
  local book_id = (sessions[1] and sessions[1].bookId)
    or flight:match('"bookId":"(kca://book/.-)"')
    or flight:match('"id":"(kca://book/.-)"')
  if not book_id then return nil end

  local private_notes = extract_json_property(flight, "initialPrivateNotes", "string")
    or extract_json_property(flight, "privateNotes", "string") or ""
  local review_text = extract_json_property(flight, "userFormattedText", "string")
    or extract_json_property(flight, "reviewText", "string") or ""
  local post_to_blog = extract_json_property(flight, "initialPostToBlog", "boolean")
  local add_to_feed = extract_json_property(flight, "initialAddToUpdateFeed", "boolean")
  local spoiler_status = extract_json_property(flight, "spoilerStatus", "boolean")
  local is_already_owned = extract_json_property(flight, "isAlreadyOwned", "boolean")

  return {
    book_id = book_id,
    reading_sessions = sessions,
    review_text = review_text,
    private_notes = private_notes,
    post_to_blog = post_to_blog == true,
    add_to_feed = add_to_feed ~= false,
    spoiler_status = spoiler_status == true,
    is_owned_edition = is_already_owned == true,
  }
end

local function next_review_action_headers(action_id, book_id, edit_url)
  -- This is Next.js' serialized App Router tree for /review/edit/[id].
  -- The dynamic route segment is the Goodreads legacy book ID.
  local router_tree = '["",{"children":["review",{"children":["edit",{"children":[["id","'
    .. tostring(book_id) .. '","d"],{"children":["__PAGE__",{},null,null]},null,null]}]},null,null]},null,null,true]'
  return {
    ["Accept"] = "text/x-component",
    ["Content-Type"] = "text/plain;charset=UTF-8",
    ["Next-Action"] = action_id,
    ["Next-Router-State-Tree"] = urlencode(router_tree),
    ["Referer"] = edit_url,
    ["Origin"] = base_url,
    ["Sec-Fetch-Site"] = "same-origin",
    ["Sec-Fetch-Mode"] = "cors",
    ["Sec-Fetch-Dest"] = "empty",
  }
end

local function next_action_has_no_errors(response)
  local error_ref = response:match('"errors":"%$Q([%w]+)"')
  if not error_ref then return true end
  local error_row = response:match("[\r\n]" .. error_ref .. ":([^\r\n]+)")
  if not error_row then return false end
  local ok, errors = pcall(json.decode, error_row, json.decode.simple)
  return ok and type(errors) == "table" and #errors == 0
end

local function submit_next_review_text(self, book_id, text, edit_url, edit_html, state)
  if not state then
    return nil, "Could not read the Goodreads review editor state; review text was not saved"
  end

  local action_id = get_next_review_action_id(self, edit_html, edit_url)
  if not action_id then
    if self.settings then
      self.settings:debugWarn("Goodreads: could not find submitReviewFormAction in the review page assets")
    end
    return nil, "Could not identify Goodreads' current review-save action; review text was not saved"
  end

  local payload = {
    bookId = state.book_id,
    reviewText = text,
    spoilerStatus = state.spoiler_status,
    isOwnedEdition = state.is_owned_edition,
    privateNotes = state.private_notes,
    postToBlog = state.post_to_blog,
    addToUpdateFeed = state.add_to_feed,
    readingSessions = state.reading_sessions,
    initialReadingSessions = "$0:0:readingSessions",
  }
  local body = json.encode({ payload, "/review/edit/[id]" })
  if #state.reading_sessions == 0 then
    -- Some Lua JSON encoders serialize an unmarked empty table as an object;
    -- the Server Action expects the browser's empty readingSessions array.
    body = body:gsub('("readingSessions":)%s*{}', "%1[]")
  end
  local code, response = self:request(edit_url, "POST", body,
    next_review_action_headers(action_id, book_id, edit_url))
  self.settings:debugLog("Goodreads: Next.js review submit response code=" .. tostring(code)
    .. " response_length=" .. tostring(type(response) == "string" and #response or 0))

  local has_saved_review = type(response) == "string"
    and response:match('"legacyId":"%d+"') ~= nil
  if code == 200 and has_saved_review and next_action_has_no_errors(response) then
    return true
  end

  self.settings:debugWarn("Goodreads: Next.js review submit did not confirm a saved review (HTTP "
    .. tostring(code) .. ")")
  return nil, "Goodreads did not confirm saving the review (HTTP " .. tostring(code) .. ")"
end

local function next_date_parts(value)
  if type(value) ~= "table" then return nil end
  local year, month, day = tonumber(value.year), tonumber(value.month), tonumber(value.day)
  if not year or not month or not day or year < 1 or month < 1 or month > 12 or day < 1 or day > 31 then
    return nil
  end
  return { year = year, month = month, day = day }
end

local function same_date(left, right)
  local left_parts, right_parts = next_date_parts(left), next_date_parts(right)
  return left_parts and right_parts
    and left_parts.year == right_parts.year
    and left_parts.month == right_parts.month
    and left_parts.day == right_parts.day
end

local function date_is_after(left, right)
  local left_parts, right_parts = next_date_parts(left), next_date_parts(right)
  if not left_parts or not right_parts then return false end
  if left_parts.year ~= right_parts.year then return left_parts.year > right_parts.year end
  if left_parts.month ~= right_parts.month then return left_parts.month > right_parts.month end
  return left_parts.day > right_parts.day
end

local function prepare_next_finished_sessions(sessions, book_id, finished_date, finished_at)
  local updated_sessions = {}
  for index, session in ipairs(sessions or {}) do
    updated_sessions[index] = session
    if type(session) == "table" and same_date(session.endedDate, finished_date) then
      return updated_sessions, true
    end
  end

  local active_index
  for index, session in ipairs(sessions or {}) do
    if type(session) == "table" and session.bookId == book_id and session.state == "READING"
        and not next_date_parts(session.endedDate) and not date_is_after(session.startedDate, finished_date) then
      active_index = index
      break
    end
  end

  if active_index then
    local active_session = {}
    for key, value in pairs(sessions[active_index]) do active_session[key] = value end
    active_session.endedDate = finished_date
    updated_sessions[active_index] = active_session
    return updated_sessions, false
  end

  if #(sessions or {}) >= 25 then
    return nil, false, "Goodreads already has the maximum number of reading sessions"
  end

  updated_sessions[#updated_sessions + 1] = {
    __typename = "ReadingSession",
    id = "new-" .. tostring(math.floor(finished_at * 1000)),
    bookId = book_id,
    state = "COMPLETED",
    startedDate = finished_date,
    endedDate = finished_date,
  }
  return updated_sessions, false
end

local function submit_next_finished_date(self, book_id, finished_at, edit_url, edit_html, state)
  local finished = os.date("*t", finished_at)
  local finished_date = {
    __typename = "NullableDate",
    year = finished.year,
    month = finished.month,
    day = finished.day,
  }
  local sessions, already_finished, prepare_error = prepare_next_finished_sessions(
    state.reading_sessions, state.book_id, finished_date, finished_at)
  if prepare_error then
    self.settings:debugWarn("Goodreads: setDateFinished - " .. prepare_error)
    return nil, prepare_error
  end
  if already_finished then
    self.settings:debugLog("Goodreads: setDateFinished - requested date already exists, skipping")
    return true
  end

  local action_id = get_next_review_action_id(self, edit_html, edit_url)
  if not action_id then
    self.settings:debugWarn("Goodreads: could not find submitReviewFormAction for date-finished")
    return nil, "Could not identify Goodreads' current review-save action; finish date was not saved"
  end

  local payload = {
    bookId = state.book_id,
    reviewText = state.review_text,
    spoilerStatus = state.spoiler_status,
    isOwnedEdition = state.is_owned_edition,
    privateNotes = state.private_notes,
    postToBlog = state.post_to_blog,
    addToUpdateFeed = state.add_to_feed,
    readingSessions = sessions,
    initialReadingSessions = state.reading_sessions,
  }
  local body = json.encode({ payload, "/review/edit/[id]" })
  if #(state.reading_sessions or {}) == 0 then
    body = body:gsub('("initialReadingSessions":)%s*{}', "%1[]")
  end
  local code, response = self:request(edit_url, "POST", body,
    next_review_action_headers(action_id, book_id, edit_url))
  self.settings:debugLog("Goodreads: setDateFinished Next.js submit response code=" .. tostring(code)
    .. " response_length=" .. tostring(type(response) == "string" and #response or 0))
  if code ~= 200 or type(response) ~= "string" or not next_action_has_no_errors(response) then
    self.settings:debugWarn("Goodreads: setDateFinished Next.js submit failed (HTTP " .. tostring(code) .. ")")
    return nil, "Goodreads did not confirm saving the finish date (HTTP " .. tostring(code) .. ")"
  end

  local verify_code, verify_html = self:request(edit_url, "GET")
  if verify_code ~= 200 or not verify_html then
    self.settings:debugWarn("Goodreads: setDateFinished could not reload the review editor to verify the date")
    return nil, "Could not verify that Goodreads saved the finish date"
  end
  local verify_state = parse_next_review_state(verify_html)
  for _, session in ipairs((verify_state and verify_state.reading_sessions) or {}) do
    if type(session) == "table" and same_date(session.endedDate, finished_date) then
      self.settings:debugLog("Goodreads: setDateFinished verified the finish date")
      return true
    end
  end

  self.settings:debugWarn("Goodreads: setDateFinished did not find the requested date after saving")
  return nil, "Goodreads did not confirm saving the finish date"
end

-- Extracts the authenticity token from a classic Goodreads HTML page. Normal
-- callers may reuse the cached value if parsing fails; connection checks pass
-- fresh_only so an old token cannot make a stale cookie look valid.
function GoodreadsApi:extract_csrf(html, fresh_only)
  if not html then
    if fresh_only then return nil end
    return self.last_csrf
  end

  local csrf = html:match('<meta%s+[^>]*name=["\']csrf%-token["\']%s+[^>]*content=["\']([^"\']+)["\']')
            or html:match('<meta%s+[^>]*content=["\']([^"\']+)["\']%s+[^>]*name=["\']csrf%-token["\']')
            -- Some classic pages expose the token only in a hidden form field.
            or html:match('name=["\']authenticity_token["\']%s+value=["\']([^"\']+)["\']')

  if csrf then
    self.last_csrf = csrf
  end

  if fresh_only and not csrf then return nil end
  return csrf or self.last_csrf
end

function GoodreadsApi:request(url, method, data, custom_headers, request_options)
  -- Why this request didn't get through, for lastFailureReason.
  self.last_failure = nil
  if not NetworkManager:isConnected() or not self.enabled then
    -- The URL can say which book it's for, so it's only logged when verbose.
    logger.warn("Goodreads: request not sent - connected="
      .. tostring(NetworkManager:isConnected()) .. " enabled=" .. tostring(self.enabled))
    if self.settings then
      self.settings:debugWarn("Goodreads: request not sent - url=" .. url)
    end
    return nil, "Network not connected"
  end

  local completed, content, sent_saved, sent_generation
  local subprocess_fn = function()
    local maxtime = 15
    local timeout = 10

    local body = nil
    if data then
      if type(data) == "table" then
        local parts = {}
        for k, v in pairs(data) do
          table.insert(parts, urlencode(k) .. "=" .. urlencode(tostring(v)))
        end
        body = table.concat(parts, "&")
      else
        body = data
      end
    end

    local headers = get_headers(self, custom_headers)
    local refreshed_cookie -- surfaced to the parent via a pseudo-header below

    -- No cookie configured at all yet (fresh install, or shelfsync_config.lua
    -- never filled in) -- try the local cookie-refresher's cached cookie
    -- before ever making a request, instead of failing until the user
    -- manually pastes one in.
    if is_goodreads_origin(url) and (not headers["Cookie"] or headers["Cookie"] == "") then
      local refresh_base = self.settings and self.settings:readSetting(SETTING.GOODREADS.COOKIE_REFRESH_URL)
      if refresh_base and refresh_base ~= "" then
        local refresh_token = self.settings and self.settings:readSetting(SETTING.GOODREADS.COOKIE_REFRESH_TOKEN)
        local cookie_url = refresh_base:gsub("/+$", "") .. "/cookie"
        logger.info("Goodreads: no session cookie configured, trying local cookie-refresher at " .. cookie_url)
        local cookie, refresher_code = fetch_cached_cookie(cookie_url, refresh_token, timeout)
        if cookie then
          headers["Cookie"] = cookie
          refreshed_cookie = cookie
          logger.info("Goodreads: bootstrapped session cookie from local cookie-refresher")
        else
          logger.warn("Goodreads: cookie-refresher at " .. cookie_url .. " didn't return a cookie (response/error "
            .. tostring(refresher_code) .. " -- " .. refresher_failure_hint(refresher_code) .. ")")
        end
      end
    end

    if headers["Cookie"] then
      logger.info("Goodreads: Final Cookie length: " .. #headers["Cookie"])
    end

    if method == "POST" and body then
      if not headers["Content-Type"] then
        headers["Content-Type"] = "application/x-www-form-urlencoded"
      end
      headers["Content-Length"] = tostring(#body)
      logger.info("Goodreads: POST request fields=" .. request_field_names(data)
        .. " body_length=" .. #body)
    end

    -- Goodreads relies on a couple of real 30x redirects as part of normal
    -- navigation, not just error handling: signing in bootstraps the Rails
    -- session with a self-redirect back to the same URL, and a search with
    -- exactly one match (eg. by ISBN) redirects straight to the book page
    -- instead of returning a results list. This loop follows GET/HEAD redirects
    -- itself so every hop can be restricted to Goodreads' HTTPS origin.
    local current_url = url
    local current_method = method or "GET"
    local max_hops = 5
    local code, _headers, response_body
    local cookie_refresh_attempted = false
    -- Only those Goodreads set, so the parent can add them to whatever it has
    -- kept by the time this is back.
    local set_cookies = ""

    for hop = 0, max_hops do
      -- The request may be initiated by an internal caller with a URL other
      -- than Goodreads. Never attach this opaque credential bundle there.
      if not is_goodreads_origin(current_url) then
        remove_cookie_headers(headers)
      end

      local sink = {}
      socketutil:set_timeout(timeout, maxtime)

      local request = {
        url = current_url,
        method = current_method,
        headers = headers,
        -- LuaSocket otherwise follows GET/HEAD redirects before this loop can
        -- validate their destinations, reusing the same headers table.
        redirect = false,
        source = (current_method == "POST" and body) and ltn12.source.string(body) or nil,
        sink = socketutil.table_sink(sink),
      }

      local ok
      ok, code, _headers = http.request(request)
      socketutil:reset_timeout()

      if type(code) ~= "number" and self.settings then
        self.settings:debugWarn("Goodreads: http.request to " .. current_url .. " failed - ok="
          .. tostring(ok) .. " code=" .. tostring(code))
      end

      response_body = table.concat(sink)

      -- Must happen before the redirect decision below: the bootstrap
      -- redirect won't resolve unless its own newly issued cookie is
      -- carried into the next hop's request.
      local set_cookie = _headers and _headers["set-cookie"]
      if set_cookie then
        headers["Cookie"] = merge_set_cookie(headers["Cookie"], set_cookie)
        set_cookies = merge_set_cookie(set_cookies, set_cookie)
      end

      local location = _headers and _headers["location"]
      local content_type = _headers and _headers["content-type"] or "unknown"
      -- Confirmed via live testing: an anonymous request gets a real 302 for
      -- an exact single-result match (eg. by ISBN), but an authenticated
      -- session -- what this plugin always sends -- gets a 200 with the
      -- same Location header instead, seemingly meant for Goodreads' own
      -- client-side router rather than a raw HTTP client. Treat that the
      -- same as a real redirect so it's still followed to the actual book
      -- page, instead of silently treating whatever body came with that 200
      -- (never a results list) as one.
      local is_redirect = code == 301 or code == 302 or code == 303 or code == 307 or code == 308
        or (code == 200 and location and location ~= current_url)
      local waf_action = _headers and _headers["x-amzn-waf-action"]
      -- Which book it's for is only logged when verbose.
      logger.info("Goodreads: hop " .. hop .. " url=" .. without_ids(current_url) .. " code=" .. tostring(code)
        .. " location=" .. without_ids(tostring(location)) .. " set_cookie=" .. tostring(set_cookie ~= nil)
        .. " waf_action=" .. tostring(waf_action) .. " content_type=" .. tostring(content_type)
        .. " response_length=" .. #response_body)
      if self.settings then
        self.settings:debugLog("Goodreads: hop " .. hop .. " full url=" .. current_url
          .. " location=" .. tostring(location))
      end
      local cookie_retry_now = false
      local expired_session = code == 401 or code == 403
        or is_sign_in_url(location) or is_sign_in_url(current_url)
        or is_sign_in_page(response_body)
        or (code == 200 and is_signed_out_homepage(current_url, response_body))
      local refresh_reason = (waf_action or code == 202) and "WAF challenge"
        or (expired_session and "expired session")
      local session_replaced_while_request_was_in_flight = self.session_generation ~= sent_generation
        or saved_cookie(self) ~= sent_saved
      if refresh_reason and is_goodreads_origin(current_url) and session_replaced_while_request_was_in_flight then
        logger.info("Goodreads: rejected response belongs to a replaced session; keeping the newer session")
      elseif refresh_reason and is_goodreads_origin(current_url) then
        -- Stored setting is just the refresher's base URL (e.g.
        -- http://192.168.1.50:5080) -- the /refresh path is always the
        -- same, so there's no reason to make the user type it.
        local refresh_base = self.settings and self.settings:readSetting(SETTING.GOODREADS.COOKIE_REFRESH_URL)
        local refresh_url = refresh_base and refresh_base ~= "" and (refresh_base:gsub("/+$", "") .. "/refresh")
        local refresh_token = self.settings and self.settings:readSetting(SETTING.GOODREADS.COOKIE_REFRESH_TOKEN)
        if refresh_url and not cookie_refresh_attempted then
          cookie_refresh_attempted = true
          logger.info("Goodreads: " .. refresh_reason .. ", trying local cookie-refresher at " .. refresh_url)
          local fresh_cookie, refresher_code = fetch_refreshed_cookie(
            refresh_url, refresh_token, REFRESHER_TIMEOUT)
          if fresh_cookie and fresh_cookie ~= headers["Cookie"] then
            headers["Cookie"] = fresh_cookie
            refreshed_cookie = fresh_cookie
            set_cookies = ""
            cookie_retry_now = true
            logger.info("Goodreads: got a refreshed cookie, retrying")
          else
            logger.warn("Goodreads: cookie-refresher at " .. refresh_url .. " didn't return a usable cookie (response/error "
              .. tostring(refresher_code) .. " -- " .. refresher_failure_hint(refresher_code) .. ")")
          end
        elseif not cookie_refresh_attempted then
          logger.warn("Goodreads: " .. refresh_reason .. " but no Cookie Auto-Refresh URL is configured")
        else
          logger.warn("Goodreads: " .. refresh_reason .. " persisted after retrying with a refreshed cookie")
        end
      end

      if cookie_retry_now and hop < max_hops then
        -- Retry the same page with the refresher's cookie before following a
        -- sign-in redirect from the rejected session.
      elseif is_redirect and location and hop < max_hops
          and (current_method == "GET" or current_method == "HEAD") then
        local next_url = resolve_redirect(current_url, location)
        if is_goodreads_origin(next_url) then
          current_url = next_url
        else
          logger.warn("Goodreads: refusing redirect outside https://www.goodreads.com")
          break
        end
      else
        break
      end
    end

    local header_str = ""
    if _headers then
      for k, v in pairs(_headers) do
        header_str = header_str .. k .. "=" .. tostring(v) .. "\n"
      end
    end
    -- Smuggled through as a pseudo-header so callers that care which URL a
    -- request actually landed on after redirects can read
    -- headers["x-final-url"].
    header_str = header_str .. "x-final-url=" .. current_url .. "\n"
    -- Same trick: a cookie pulled from the local refresher above was only
    -- ever applied to this subprocess's own copy of `headers` -- surface it
    -- so the parent (which owns self.settings) can persist it for next time.
    if refreshed_cookie then
      header_str = header_str .. "x-refreshed-cookie=" .. refreshed_cookie .. "\n"
    end
    -- And the cookies Goodreads set along the way, for the parent to send
    -- with the requests that follow. Always written, if only empty, so a
    -- response header of the same name can't stand in for it.
    local session_cookie = is_goodreads_origin(url) and set_cookies or ""
    header_str = header_str .. "x-session-cookie=" .. session_cookie .. "\n"
    -- header_str's length is prefixed (rather than relying on a "|"
    -- delimiter to find where it ends) because it can itself contain "|" --
    -- e.g. the refreshed-cookie value above, which per RFC 6265 is legally
    -- allowed to contain one, and real Amazon-linked session tokens do.
    -- Scanning for the next "|" would silently truncate it mid-cookie.
    return (code or "error") .. "|" .. #header_str .. "|" .. header_str .. response_body
  end

  -- One retry recovers a transient interruption. Defer it by one UI cycle:
  -- Trapper can resend the tap that dismissed the first subprocess, and an
  -- immediate retry can mistake that same tap for a second dismissal.
  for attempt = 1, 2 do
    -- Cookies kept from earlier responses go with the saved cookie they were
    -- set for, so they're dropped once that's changed or removed. This
    -- attempt's are only kept if that's still the one it went out with, and
    -- they weren't forgotten (see forget_session), by the time it's back.
    sent_saved = saved_cookie(self)
    if self.session_cookie and self.session_cookie.saved ~= sent_saved then
      forget_session(self)
    end
    sent_generation = self.session_generation
    completed, content = Trapper:dismissableRunInSubprocess(subprocess_fn, true, true)
    if completed then break end
    if self.settings and attempt == 1 then
      self.settings:debugWarn("Goodreads: request() subprocess did not complete on first attempt for "
        .. url .. ", yielding to the UI before retrying once")
    end
    if attempt == 1 then
      yieldBeforeSubprocessRetry()
    end
  end

  if completed and content then
    local code, header_len, rest = string.match(content, "^([^|]*)|(%d+)|(.*)")
    local header_str, response
    if header_len then
      header_len = tonumber(header_len)
      header_str = rest:sub(1, header_len)
      response = rest:sub(header_len + 1)
    end
    local headers = {}
    if header_str then
      for line in header_str:gmatch("[^\r\n]+") do
        local k, v = line:match("([^=]*)=(.*)")
        if k then headers[k:lower()] = v end
      end
    end
    local code_num = tonumber(code)
    -- An error (e.g. "timeout") instead of a response.
    if not code_num then self.last_failure = "no_response" end
    local session_cookie = headers["x-session-cookie"]
    headers["x-session-cookie"] = nil
    if code_num == 202 or headers["x-amzn-waf-action"] then
      self.last_failure = "bot_check"
    end

    -- GET redirects were already followed in the subprocess, so a rejected
    -- cookie usually shows up as having ended on the sign-in page (often
    -- with a 200), rather than as a 401 or a redirect to it.
    local redirect = headers["location"] or ""
    if code_num == 401 or is_sign_in_url(redirect)
        or (is_goodreads_origin(url) and (is_sign_in_url(headers["x-final-url"]) or is_sign_in_page(response)))
        or (code_num == 200 and is_signed_out_homepage(headers["x-final-url"], response)) then
      -- Unless the cookie it went out with has been replaced since.
      if self.session_generation == sent_generation and saved_cookie(self) == sent_saved then
        forget_session(self)
      end
      if not (request_options and request_options.suppress_auth_error) then
        self:notifyAuthFailure()
      end
      return code_num, response, headers, "Unauthorized"
    end

    -- self.settings only exists here in the parent, not inside the forked
    -- subprocess above -- so a cookie the local refresher handed us mid-hop
    -- gets persisted here instead, mirroring StoryGraph's own refreshed-
    -- session save.
    if headers["x-refreshed-cookie"] and self.settings then
      logger.info("Goodreads: saving refreshed cookie from local cookie-refresher")
      self.settings:updateSetting(SETTING.GOODREADS.SESSION_COOKIE, headers["x-refreshed-cookie"])
      -- CSRF tokens may be tied to the cookie session that fetched them.
      self.last_csrf = nil
    end

    -- Kept for the saved cookie the request went out with, or the refresher's
    -- replacement, which also replaces any kept before. Added to those kept
    -- since it went out, which may have come from requests sent after it.
    local refreshed = headers["x-refreshed-cookie"]
    if refreshed then
      forget_session(self)
      sent_saved, sent_generation = refreshed, self.session_generation
    end
    if session_cookie and session_cookie ~= "" and self.session_generation == sent_generation
        and saved_cookie(self) == sent_saved then
      local kept = self.session_cookie
      local cookie = kept and kept.saved == sent_saved and kept.cookie or sent_saved
      self.session_cookie = { saved = sent_saved, cookie = merge_set_cookie(cookie, session_cookie) }
    end

    return code_num, response, headers
  end
  -- e.g. cancelled by a tap on the screen while it was being sent.
  logger.warn("Goodreads: request got no response (cancelled or interrupted) - completed="
    .. tostring(completed) .. " content_present=" .. tostring(content ~= nil))
  if self.settings then
    self.settings:debugWarn("Goodreads: request got no response - url=" .. url)
  end
  self.last_failure = "no_response"
  return nil, "Request failed"
end

-- Why the last request didn't get through, worded for the user, or nil
-- (see Cache:failureReason).
function GoodreadsApi:lastFailureReason()
  if self.last_failure == "bot_check" then
    return "blocked by Goodreads' bot check, try again in a few minutes"
  elseif self.last_failure == "no_response" then
    return "Goodreads didn't answer, or the request was interrupted"
  end
end

-- Read-only account check, mirroring the separate Goodreads plugin's GET
-- /review/list probe. request() bootstraps a missing cookie from /cookie and
-- retries an expired/WAF-blocked session through the configured refresher.
function GoodreadsApi:testConnection()
  if not self:hasCredential() then
    return { ok = false, error = "no_cookies" }
  end
  if not NetworkManager:isConnected() then
    return { ok = false, error = "no_network" }
  end

  local html_headers = {
    ["Accept"] = "text/html,application/xhtml+xml",
    ["X-Requested-With"] = nil,
  }
  local code, body, headers, request_error = self:request(
    base_url .. "/review/list",
    "GET",
    nil,
    html_headers,
    { suppress_auth_error = true }
  )

  headers = headers or {}
  if code == 202 or headers["x-amzn-waf-action"] then
    return { ok = false, error = "waf_challenge" }
  end

  local final_url = headers["x-final-url"] or ""
  local location = headers.location or ""
  if code == 401 or code == 403 or request_error == "Unauthorized"
      or is_sign_in_url(final_url) or is_sign_in_url(location) or is_sign_in_page(body) then
    return { ok = false, error = "session_expired" }
  end

  if code == 200 and body and self:extract_csrf(body, true) then
    local user_id = body:match("/user/show/(%d+)")
    if user_id then self.last_user_id = user_id end
    return {
      ok = true,
      user_id = user_id,
      cookie_refreshed = headers["x-refreshed-cookie"] ~= nil,
    }
  end

  if not code then
    return { ok = false, error = request_error or "connection_failed" }
  end
  if code == 200 then
    return { ok = false, error = "unexpected_response" }
  end
  return { ok = false, error = "HTTP " .. tostring(code) }
end

-- Warn (once per cooldown) that the stored session cookie is dead
function GoodreadsApi:notifyAuthFailure()
  local now = os.time()
  if self.last_auth_warning and now - self.last_auth_warning < 300 then
    return
  end
  self.last_auth_warning = now
  if self.on_error then
    self.on_error("Unauthorized")
  end
end

-- Fetches the classic homepage, which is the only page that reliably serves
-- both a Rails CSRF meta tag and a plain nav link to the viewer's own legacy
-- profile id (the book/search pages are Next.js-rendered and expose
-- neither), caching both on self so every write only needs one extra GET.
-- request() keeps any cookies this GET sets for the requests that follow.
function GoodreadsApi:refreshSession()
  local code, html, _headers, request_error = self:request(base_url .. "/", "GET")
  if code ~= 200 then
    -- The reason a write then fails to find a CSRF token: 202 is Goodreads'
    -- bot check, nil no response at all.
    logger.warn("Goodreads: couldn't load the homepage for a CSRF token - code=" .. tostring(code)
      .. " error=" .. tostring(request_error or (code == nil and html) or nil))
  end
  if request_error == "Unauthorized" then
    -- request() has tried the cookie-refresher and reported the session. The
    -- signed-out page may still have a CSRF token, but a write sent with it,
    -- or one from before, would just be rejected.
    logger.warn("Goodreads: signed out, session cookie rejected")
    self.last_csrf = nil
    return nil, self.last_user_id
  end
  if code == 200 and html then
    self:extract_csrf(html)
    local uid = html:match("/user/show/(%d+)")
    if uid then self.last_user_id = uid end
  end
  return self.last_csrf, self.last_user_id
end

function GoodreadsApi:me()
  self:refreshSession()
  return { id = self.last_user_id or "goodreads_user" }
end

local function is_placeholder_cover(url)
  return type(url) ~= "string" or url == "" or url:lower():find("nophoto", 1, true) ~= nil
end

local function has_known_author(author_text)
  if type(author_text) ~= "string" then return false end
  local normalized = author_text:lower():gsub("^%s+", ""):gsub("%s+$", "")
  return normalized ~= ""
    and normalized ~= "unknown"
    and normalized ~= "unknown author"
    and normalized ~= "not a book"
end

local function rank_goodreads_results(results)
  local wrapped = {}
  for i, book in ipairs(results) do
    local author_name = _t.dig(book, "contributions", 1, "author", "name")
    local cover_url = _t.dig(book, "cached_image", "url")
    local tier = (has_known_author(author_name) and 4 or 0)
      + (not is_placeholder_cover(cover_url) and 2 or 0)
      + ((tonumber(book.users_count) or 0) > 0 and 1 or 0)
    wrapped[i] = { book = book, index = i, tier = tier }
  end
  table.sort(wrapped, function(a, b)
    if a.tier ~= b.tier then
      return a.tier > b.tier
    end
    return a.index < b.index
  end)
  local ranked = {}
  for i, entry in ipairs(wrapped) do
    ranked[i] = entry.book
  end
  return ranked
end

local function parse_autocomplete_results(body)
  local ok, items = pcall(json.decode, body)
  if not ok or type(items) ~= "table" then
    return {}
  end

  local results = {}
  local seen = {}
  for _, item in ipairs(items) do
    if type(item) == "table" then
      local book_id
      if type(item.bookId) == "string" or type(item.bookId) == "number" then
        local id_str = tostring(item.bookId)
        if id_str ~= "" then book_id = id_str end
      end
      if not book_id and type(item.bookUrl) == "string" then
        book_id = item.bookUrl:match("/book/show/(%d+)")
      end

      local raw_title = (type(item.title) == "string" and item.title ~= "" and item.title)
        or (type(item.bookTitleBare) == "string" and item.bookTitleBare ~= "" and item.bookTitleBare)

      if book_id and raw_title and not seen[book_id] then
        seen[book_id] = true
        local title_text = decode_entities(raw_title)
        local bare_title = (type(item.bookTitleBare) == "string" and item.bookTitleBare ~= "")
          and decode_entities(item.bookTitleBare) or nil
        local author_text = (type(item.author) == "table" and type(item.author.name) == "string" and item.author.name ~= "")
          and decode_entities(item.author.name) or "Unknown Author"
        local cover_url = (type(item.imageUrl) == "string" and item.imageUrl ~= "") and item.imageUrl or nil
        local num_pages = tonumber(item.numPages)
        if not (num_pages and num_pages > 0) then num_pages = nil end
        local ratings_count = tonumber(item.ratingsCount)
        if not (ratings_count and ratings_count > 0) then ratings_count = nil end

        table.insert(results, {
          book_id = book_id,
          title = title_text,
          bare_title = bare_title,
          contributions = { { author = { name = author_text } } },
          cached_image = { url = cover_url },
          book_series = {},
          description = "",
          pages = num_pages,
          page_count = num_pages,
          users_count = ratings_count,
        })
      end
    end
  end

  return rank_goodreads_results(results)
end

local function search_autocomplete(self, query)
  local url = base_url .. "/book/auto_complete?format=json&q=" .. urlencode(query)
  local autocomplete_headers = {
    ["Accept"] = "application/json, text/javascript, */*; q=0.01",
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Sec-Fetch-Site"] = "same-origin",
    ["Sec-Fetch-Mode"] = "cors",
    ["Sec-Fetch-Dest"] = "empty",
  }
  local code, body, resp_headers, request_error = self:request(url, "GET", nil, autocomplete_headers)

  if request_error == "Unauthorized" then
    return nil, "Unauthorized", true
  end
  if code == 202 or (resp_headers and resp_headers["x-amzn-waf-action"]) then
    return nil, "Search blocked by Goodreads bot-challenge (WAF) -- try a fresh session cookie", true
  end
  if not code then
    return nil, "Search failed with code unknown", true
  end
  if code == 200 and type(body) == "string" then
    return parse_autocomplete_results(body), nil, false
  end

  if self.settings then
    self.settings:debugLog("Goodreads: auto_complete returned code=" .. tostring(code) .. ", falling back to /search")
  end
  return {}, nil, false
end

local function search_html(self, query)
  local search_url = base_url .. "/search?q=" .. urlencode(query)
  local code, html, resp_headers, request_error = self:request(search_url, "GET")

  if request_error == "Unauthorized" then
    return {}, "Unauthorized"
  end
  if code ~= 200 or not html then
    if code == 202 or (resp_headers and resp_headers["x-amzn-waf-action"]) then
      return {}, "Search blocked by Goodreads bot-challenge (WAF) -- try a fresh session cookie"
    end
    logger.warn("Goodreads search failed. Code:", code)
    return {}, "Search failed with code " .. (code or "unknown")
  end

  -- An exact single match (eg. an ISBN search) doesn't return a
  -- search-results page at all -- Goodreads 302s straight to the book page,
  -- which request() now follows transparently. Detect landing on
  -- /book/show/{id} here and build a single result from that page's JSON-LD
  -- data instead of running the search-results card parser below against
  -- HTML that was never a results list to begin with.
  local final_url = resp_headers and resp_headers["x-final-url"]
  local redirected_book_id = final_url and final_url:match("/book/show/(%d+)")
  if redirected_book_id then
    local book_data = parse_ldjson_book(html)
    if not book_data then return {} end
    return {
      {
        book_id = redirected_book_id,
        title = book_data.title,
        contributions = { { author = { name = book_data.author } } },
        cached_image = { url = book_data.image },
        book_series = {},
        description = "",
      },
    }
  end

  local results = {}
  local seen = {}

  -- The search page is Next.js-rendered, and -- confirmed against real
  -- captured search HTML -- each result's cover image and its title/author
  -- "details" live in two separate DOM sections rather than one contiguous
  -- card (a book's cover marker and its title text can be tens of
  -- thousands of bytes apart). The two sections stay in matching order
  -- though, so book-item-title matches are scraped globally in document
  -- order and zipped positionally against the book-item-kca cover markers
  -- (also collected globally, in document order), instead of slicing the
  -- HTML into per-card chunks.
  local kca_positions = {}
  for pos in html:gmatch('()data%-testid="book%-item%-kca://book/') do
    table.insert(kca_positions, pos)
  end

  local search_pos = 1
  local card_index = 0
  while true do
    local s, e, book_id, title_text = html:find(
      'data%-testid="book%-item%-title"><a href="/book/show/(%d+)[^"]*">(.-)</a>',
      search_pos
    )
    if not s or not e then break end
    search_pos = e + 1
    card_index = card_index + 1

    if book_id and not seen[book_id] then
      seen[book_id] = true
      title_text = decode_entities(title_text)

      local next_title_pos = html:find('data%-testid="book%-item%-title">', e + 1)
      local after_end = next_title_pos and math.min(next_title_pos - 1, e + 2000) or (e + 2000)
      local after = html:sub(e, after_end)
      local author_text = after:match('data%-testid="name">([^<]+)</span>') or "Unknown Author"
      author_text = decode_entities(author_text)

      local cover_url
      local kca_pos = kca_positions[card_index]
      if kca_pos then
        -- Window has to clear the `srcSet` attribute (4 URLs, several
        -- hundred bytes) that comes before the actual `src` one.
        local cover_window = html:sub(kca_pos, kca_pos + 1500)
        cover_url = cover_window:match('data%-testid="responsive%-image"[^>]-src="([^"]+)"')
      end

      table.insert(results, {
        book_id = book_id,
        title = title_text,
        contributions = { { author = { name = author_text } } },
        cached_image = { url = cover_url },
        book_series = {},
        description = "",
      })
    end
  end

  return rank_goodreads_results(results)
end

function GoodreadsApi:findBooks(title, author, _userId)
  local clean_title = ""
  if type(title) == "string" then
    clean_title = title:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  end

  local clean_author = ""
  if type(author) == "string" then
    local first_author = author:match("^[^\n&;]+") or ""
    clean_author = first_author:gsub(",", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  end

  local query
  if clean_title ~= "" and clean_author ~= "" then
    query = clean_title .. " " .. clean_author
  elseif clean_title ~= "" then
    query = clean_title
  else
    query = clean_author
  end

  if query == "" then
    return {}
  end

  local results, err, abort = search_autocomplete(self, query)
  if abort then
    return {}, err
  end
  if #results > 0 then
    return results
  end

  if clean_author ~= "" and clean_title ~= "" and clean_title ~= query then
    results, err, abort = search_autocomplete(self, clean_title)
    if abort then
      return {}, err
    end
    if #results > 0 then
      return results
    end
  end

  return search_html(self, query)
end

local function find_book_cache(data, book_query)
  if type(data) ~= "table" then return nil end
  if _t.dig(data, "ROOT_QUERY", book_query, "__ref") then return data end
  for _, value in pairs(data) do
    local cache = find_book_cache(value, book_query)
    if cache then return cache end
  end
end

function GoodreadsApi:findUserBook(book_id, _user_id)
  if not book_id then return {} end
  local book_url = base_url .. "/book/show/" .. book_id
  local code, html = self:request(book_url, "GET")

  if code ~= 200 or not html then
    logger.warn("Goodreads: couldn't fetch the book page to read its shelf - code=" .. tostring(code))
    return {}, "Failed to fetch book"
  end

  -- Decode complete script payloads so fields cannot leak between books or
  -- shelving objects. The Apollo cache may be nested in the page's data.
  local book_query = ('getBookByLegacyId({"legacyId":"%s"})'):format(book_id)
  local cache
  for script in html:gmatch("<script[^>]*>(.-)</script>") do
    if script:find("getBookByLegacyId", 1, true) then
      local ok, data = pcall(json.decode, script)
      if ok then cache = find_book_cache(data, book_query) end
      if cache then break end
    end
  end
  local book_ref = _t.dig(cache, "ROOT_QUERY", book_query, "__ref")
  local book = book_ref and cache[book_ref]
  local shelving = _t.dig(book, "viewerShelving")

  -- Keep JSON null distinct from a missing field: only null confirms that
  -- it is safe to add the book to Currently Reading automatically.
  if shelving == nil then
    logger.warn("Goodreads: book page has no shelf for the viewer - book_cache="
      .. tostring(cache ~= nil) .. " book=" .. tostring(book ~= nil) .. " response_length=" .. #html)
    return {}, "Failed to read shelf from book page"
  end

  local shelved = shelving ~= json.util.null
  local shelf_name = nil

  if shelved then
    local ref = _t.dig(shelving, "__ref")
    shelf_name = ref and _t.dig(cache, ref, "shelf", "name")
    if type(shelf_name) ~= "string" or shelf_name == "" then
      logger.warn("Goodreads: book page's shelf has no name")
      return {}, "Failed to read shelf from book page"
    end
  end

  -- Goodreads' viewerShelving/shelf.name only ever reflects the 3 canonical
  -- exclusive shelves; Paused/Did Not Finish are tracked as non-exclusive
  -- "taggings" whose shape isn't confirmed from available data, so read-back
  -- for those two statuses isn't supported (write-only, via updateUserBook).
  -- Any other shelf comes back as `shelved` (with its name in `shelf`) but no
  -- status_id, so callers leave the book where it is.
  local status_id = nil
  if shelf_name == "to-read" then status_id = 1
  elseif shelf_name == "currently-reading" then status_id = 2
  elseif shelf_name == "read" then status_id = 3
  end

  local book_num_of_pages = tonumber(_t.dig(book, "details", "numPages")) or 0

  return {
    id = book_id,
    book_id = book_id,
    status_id = status_id,
    shelved = shelved,
    shelf = shelf_name,
    book_num_of_pages = book_num_of_pages,
    page_count = book_num_of_pages,
  }
end

function GoodreadsApi:findBookByIdentifiers(identifiers, user_id)
  if not identifiers then return nil end

  -- A Goodreads book id names an exact book page directly, so it's fetched
  -- straight from /book/show/<id> (same endpoint findUserBook polls status
  -- from) instead of going through a search -- same JSON-LD scrape findBooks
  -- uses for its own ISBN-redirect case.
  if identifiers.goodreads_id then
    local book_url = base_url .. "/book/show/" .. identifiers.goodreads_id
    local code, html = self:request(book_url, "GET")
    if code == 200 and html then
      local book_data = parse_ldjson_book(html)
      if book_data then
        return {
          book_id = identifiers.goodreads_id,
          title = book_data.title,
          contributions = { { author = { name = book_data.author } } },
          cached_image = { url = book_data.image },
          book_series = {},
          description = "",
        }
      end
    end
  end

  local isbn = identifiers.isbn_13 or identifiers.isbn_10
  if not isbn then return nil end

  local results = self:findBooks(isbn, nil, user_id)
  if results and #results > 0 then
    return results[1]
  end
  return nil
end

function GoodreadsApi:updateUserBook(book_id, status_id)
  local status_map = {
    [1] = "to-read",
    [2] = "currently-reading",
    [3] = "read",
    [4] = "paused",
    [5] = "did-not-finish",
  }
  local shelf = status_map[status_id] or "currently-reading"

  local csrf = self:refreshSession()
  if not csrf then
    logger.warn("Goodreads: Could not extract CSRF token for shelf update")
    return nil
  end

  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["X-Prototype-Version"] = "1.7",
    ["Accept"] = "text/javascript, text/html, application/xml, text/xml, */*",
    ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8",
    ["Referer"] = base_url .. "/",
    ["Origin"] = base_url,
    ["Sec-Fetch-Site"] = "same-origin",
    ["Sec-Fetch-Mode"] = "cors",
    ["Sec-Fetch-Dest"] = "empty",
  }

  local function send_update()
    return self:request(base_url .. "/shelf/add_to_shelf", "POST", {
      book_id = book_id,
      name = shelf,
      a = "",
    }, custom_headers)
  end

  local code, resp, response_headers, request_error = send_update()
  if code == 403 and response_headers and response_headers["x-refreshed-cookie"] then
    -- request() already retried with the refreshed cookie. If Goodreads still
    -- rejected that POST, fetch a CSRF token from the refreshed session before
    -- the final shelf-update attempt.
    local refreshed_csrf = self:refreshSession()
    if refreshed_csrf then
      custom_headers["X-CSRF-Token"] = refreshed_csrf
      logger.info("Goodreads: retrying shelf update with refreshed session CSRF token")
      code, resp, response_headers, request_error = send_update()
    end
  end
  self.settings:debugLog("Goodreads: updateUserBook POST response code=" .. tostring(code))

  -- Not saved if it's a 202, which is Goodreads' bot check, or if it ended up
  -- on the sign-in page, which can be a 200.
  if code and code >= 200 and code < 300 and code ~= 202 and not request_error then
    local status, lookup_error = self:findUserBook(book_id)
    if lookup_error and (status_id == 1 or status_id == 2 or status_id == 3) then
      -- Goodreads took the change, only reading it back failed (e.g. its bot
      -- check on the book page). Without the status, progress wouldn't be
      -- sent, so it's taken as set.
      logger.warn("Goodreads: shelf set to " .. shelf .. ", but reading it back failed, assuming it")
      return {
        id = book_id,
        book_id = book_id,
        status_id = status_id,
        shelved = true,
        shelf = shelf,
        book_num_of_pages = 0,
        page_count = 0,
      }
    end
    return status
  end
  logger.warn("Goodreads: shelf update failed - code=" .. tostring(code) .. " error=" .. tostring(request_error))
  self.settings:debugWarn("Goodreads: updateUserBook failed - code=" .. tostring(code)
    .. " response_length=" .. tostring(type(resp) == "string" and #resp or 0))
  return nil
end

-- Unshelves a book entirely (confirmed via HAR of the classic "Edit review"
-- page's remove action -- /review/destroy/{id}, a plain Rails form POST, not
-- the WAF-gated GraphQL unshelveBook mutation the modern shelf grid uses for
-- the same action). The `{id}` here is the book id, not a separate review
-- id: the captured request used the same numeric id as the book's own
-- /book/show/ page and cover image, so there's no distinct review id to look
-- up first.
function GoodreadsApi:removeRead(book_id)
  local csrf = self:refreshSession()
  if not csrf then
    logger.warn("Goodreads: Could not extract CSRF token for remove")
    return nil
  end

  local custom_headers = {
    ["Content-Type"] = "application/x-www-form-urlencoded",
    ["Referer"] = base_url .. "/review/edit/" .. book_id,
    ["Origin"] = base_url,
  }

  local code, _resp, _headers, request_error = self:request(base_url .. "/review/destroy/" .. book_id, "POST", {
    _method = "post",
    authenticity_token = csrf,
  }, custom_headers)

  -- Being sent to the sign-in page is a 200 or 302 too.
  if (code == 200 or code == 302) and not request_error then
    return { id = book_id }
  end
  self.settings:debugWarn("Goodreads: removeRead failed - code=" .. tostring(code))
  return nil
end

-- /user_status.json takes either field directly, so a percentage update
-- doesn't need a known page count to convert against -- unlike the old
-- percentToPage route, this works even for editions where the numPages
-- scrape in findUserBook comes back 0.
function GoodreadsApi:updateProgress(book_id, value, update_type, note)
  local csrf = self:refreshSession()
  if not csrf then
    logger.warn("Goodreads: Could not extract CSRF token for progress update")
    return nil
  end

  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "*/*",
    ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8",
    ["Referer"] = base_url .. "/",
    ["Origin"] = base_url,
    ["Sec-Fetch-Site"] = "same-origin",
    ["Sec-Fetch-Mode"] = "cors",
    ["Sec-Fetch-Dest"] = "empty",
  }

  local progress_field = update_type == "pages" and "user_status[page]" or "user_status[percent]"

  local code, resp, _headers, request_error = self:request(base_url .. "/user_status.json", "POST", {
    ["user_status[book_id]"] = book_id,
    [progress_field] = value,
    ["user_status[body]"] = note or "",
  }, custom_headers)
  self.settings:debugLog("Goodreads: updateProgress POST response code=" .. tostring(code))

  -- 202 is Goodreads' bot check, not the progress being saved. Nor is it if
  -- the request ended up on the sign-in page.
  if code and code >= 200 and code < 300 and code ~= 202 and not request_error then
    logger.info("Goodreads: progress sent")
    return self:findUserBook(book_id)
  end
  logger.warn("Goodreads: progress update failed - code=" .. tostring(code))
  self.settings:debugWarn("Goodreads: updateProgress failed - code=" .. tostring(code)
    .. " response_length=" .. tostring(type(resp) == "string" and #resp or 0))
  return nil
end

-- Pushes KOReader's Book Status star rating (1-5, same scale as Goodreads,
-- no conversion needed). Goodreads still accepts this through its Rails AJAX
-- endpoint even though the review editor itself has moved to Next.js.
-- Quarter stars, 0.25-5, as Goodreads has taken since October 2026.
function GoodreadsApi:setRating(book_id, rating)
  local stars = math.floor((tonumber(rating) or 0) * 4 + 1e-9) / 4
  if stars < 0.25 or stars > 5 then
    self.settings:debugWarn("Goodreads: setRating - rating out of range: " .. tostring(rating))
    return nil
  end

  local csrf = self:refreshSession()
  if not csrf then
    logger.warn("Goodreads: Could not extract CSRF token for rating")
    return nil
  end

  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "*/*",
    ["Referer"] = base_url .. "/review/edit/" .. book_id,
    ["Origin"] = base_url,
  }

  local url = base_url .. "/review/rate/" .. book_id
    .. "?no_lightbox=true&queue=false&stars_click=true&rating=" .. string.format("%g", stars) .. "&ref=undefined"

  local code, resp = self:request(url, "POST", "", custom_headers)
  self.settings:debugLog("Goodreads: setRating POST response code=" .. tostring(code))

  if code and code >= 200 and code < 300 then
    return true
  end
  self.settings:debugWarn("Goodreads: setRating failed - code=" .. tostring(code) .. " resp=" .. tostring(resp))
  return nil
end

-- Sets the review body text through the current Next.js editor's Server Action.
function GoodreadsApi:setReviewText(book_id, text)
  self:refreshSession()

  local edit_url = base_url .. "/review/edit/" .. book_id
  local edit_code, edit_html = self:request(edit_url, "GET")
  if edit_code ~= 200 or not edit_html then
    self.settings:debugWarn("Goodreads: setReviewText - GET /review/edit failed, code=" .. tostring(edit_code))
    return nil
  end
  local state = parse_next_review_state(edit_html)
  if not state then
    self.settings:debugWarn("Goodreads: setReviewText - could not parse the Next.js review editor state")
    return nil, "Could not read the Goodreads review editor state; review text was not saved"
  end
  return submit_next_review_text(self, book_id, text, edit_url, edit_html, state)
end

-- Sets Goodreads' "date read" to the supplied finish time (or today for an
-- immediate finish). The current Next.js editor saves reading sessions with
-- its review Server Action.
function GoodreadsApi:setDateFinished(book_id, finished_at)
  if finished_at ~= nil then finished_at = tonumber(finished_at) else finished_at = os.time() end
  if not finished_at then
    self.settings:debugWarn("Goodreads: setDateFinished - missing finished timestamp")
    return nil, "The finish date is unavailable"
  end

  self:refreshSession()

  local edit_url = base_url .. "/review/edit/" .. book_id
  local edit_code, edit_html = self:request(edit_url, "GET")
  if edit_code ~= 200 or not edit_html then
    self.settings:debugWarn("Goodreads: setDateFinished - GET /review/edit failed, code=" .. tostring(edit_code))
    return nil
  end

  local next_state = parse_next_review_state(edit_html)
  if next_state then
    return submit_next_finished_date(self, book_id, finished_at, edit_url, edit_html, next_state)
  end
  self.settings:debugWarn("Goodreads: setDateFinished - could not parse the Next.js review editor state")
  return nil, "Could not read the Goodreads review editor state; finish date was not saved"
end

-- Goodreads' "status update" (/user_status.json's `body` field) is a short
-- feed-post note attached to a progress update, not a book review, so this
-- is really just updateProgress with a note attached -- there's no richer
-- journal concept to map onto here.
function GoodreadsApi:createJournalEntry(data)
  local book_id = data.book_id
  if not book_id then return nil end

  return self:updateProgress(book_id, tonumber(data.progress) or 0, data.progress_type, data.text)
end

return GoodreadsApi
