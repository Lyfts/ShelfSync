local config_ok, shelfsync_config = pcall(require, "shelfsync_config")
local config = (config_ok and shelfsync_config.storygraph) or {}
local logger = require("shelfsync/lib/common/safe_logger")
local http = require("socket.http")
local ltn12 = require("ltn12")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local NetworkManager = require("ui/network/manager")
local socketutil = require("socketutil")
local htmlparser = require("htmlparser")

local SETTING = require("shelfsync/lib/common/constants/settings")

local base_url = "https://app.thestorygraph.com"
local subprocess_retry_ui_delay = 0.1

-- Trapper can replay the tap that dismissed a subprocess; let the UI handle it
-- before opening the retry, or that same tap may dismiss the retry too.
local function yield_before_subprocess_retry()
  local co, is_main_thread = coroutine.running()
  if not co or is_main_thread then return end

  UIManager:scheduleIn(subprocess_retry_ui_delay, function()
    coroutine.resume(co)
  end)
  coroutine.yield()
end

local function response_cookie(headers, name)
  local values = headers and (headers["set-cookie"] or headers["Set-Cookie"]) or ""
  if type(values) == "table" then values = table.concat(values, ", ") end
  return ("; " .. tostring(values)):match("[;,]%s*" .. name .. "=([^;,\r\n]+)")
end

local StoryGraphApi = {
  enabled = true,
  settings = nil, -- Injected by main.lua
}

local function setting_cookie(self, key, config_key)
  local value = self.settings and self.settings:readSetting(key)
  if not value or value == "" then value = config_key and config[config_key] or "" end
  return value or ""
end

local function cookie_header(self, session_override)
  local session = session_override
  if session == nil then
    session = setting_cookie(self, SETTING.STORYGRAPH.SESSION_COOKIE, "session_cookie")
  end
  local remember = setting_cookie(self, SETTING.STORYGRAPH.REMEMBER_TOKEN, "remember_user_token")
  local header = "remember_user_token=" .. remember .. "; cookies_popup_seen=yes; plus_popup_seen=yes; _storygraph_session=" .. session
  return header
end

local function is_same_origin_redirect(location)
  if type(location) ~= "string" or location == "" then return false end
  if location:sub(1, 1) == "/" then return location:sub(1, 2) ~= "//" end
  return location:match("^https://app%.thestorygraph%.com/") ~= nil
end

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

-- Private helper to build headers with cookies
local function get_headers(self, method, custom_headers)
  local session = setting_cookie(self, SETTING.STORYGRAPH.SESSION_COOKIE, "session_cookie")

  if session == "" then
    logger.warn("StoryGraph: No session cookie found!")
  else
    logger.info("StoryGraph: Using session cookie (length: " .. #session .. ")")
  end

  local is_get = not method or method:upper() == "GET"
  local headers = {
    ["User-Agent"] = "Turbo Native Android Version 39 Mozilla/5.0 (Linux; Android 16; 23090RA98G Build/BP2A.250605.031.A3; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/151.0.7922.200 Mobile Safari/537.36",
    ["Cookie"] = cookie_header(self),
    ["X-Requested-With"] = "com.thestorygraph.thestorygraph",
    ["Sec-Ch-Ua"] = '"Not=A?Brand";v="99", "Android WebView";v="151", "Chromium";v="151"',
    ["Sec-Ch-Ua-Mobile"] = "?1",
    ["Sec-Ch-Ua-Platform"] = '"Android"',
    ["Accept-Language"] = "en-GB,en-US;q=0.9,en;q=0.8",
  }
  if is_get then
    headers["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7"
    headers["Sec-Fetch-Site"] = "none"
    headers["Sec-Fetch-Mode"] = "navigate"
    headers["Sec-Fetch-Dest"] = "document"
    headers["Sec-Fetch-User"] = "?1"
  else
    headers["Accept"] = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml"
    headers["Origin"] = base_url
    headers["Sec-Fetch-Site"] = "same-origin"
    headers["Sec-Fetch-Mode"] = "cors"
    headers["Sec-Fetch-Dest"] = "empty"
  end
  if custom_headers then
    for k, v in pairs(custom_headers) do
      headers[k] = v
    end
  end
  return headers
end

-- Mirrors get_headers()'s session cookie resolution (setting, then legacy
-- config fallback) so callers can check for a usable credential without
-- triggering a network request or the "no session cookie" warning log.
-- remember_user_token is a supplementary refresh cookie, not itself
-- sufficient, so only the session cookie is checked here.
function StoryGraphApi:hasCredential()
  local session = setting_cookie(self, SETTING.STORYGRAPH.SESSION_COOKIE, "session_cookie")
  return session ~= ""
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
  return str:gsub("(&%w+;)", entities):gsub("(&#%d+;)", function(n)
    local code = n:match("%d+")
    local codepoint = tonumber(code)
    if not codepoint or codepoint > 255 then return n end
    return string.char(codepoint)
  end)
end

-- Helper to extract text from a node manually
local function get_node_text(node)
  if not node then return "" end
  if type(node) == "string" then return node end
  
  if type(node) == "table" then
    -- Try the built-in methods of KOReader's htmlparser ElementNode
    if type(node.textonly) == "function" then
      local t = node:textonly()
      if type(t) == "string" then return t end
    elseif type(node.getcontent) == "function" then
      local t = node:getcontent()
      if type(t) == "string" then return t:gsub("<[^>]+>", "") end
    elseif type(node.gettext) == "function" then
      local t = node:gettext()
      if type(t) == "string" then return t:gsub("<[^>]+>", "") end
    end
    
    local text = ""
    -- Try array part
    if #node > 0 then
      for i = 1, #node do
        local child_text = get_node_text(node[i])
        if type(child_text) == "string" then
          text = text .. child_text
        end
      end
    elseif node.nodes then
      -- Try .nodes property
      for _, child in ipairs(node.nodes) do
        local child_text = get_node_text(child)
        if type(child_text) == "string" then
          text = text .. child_text
        end
      end
    end

    if text ~= "" then return text end

    -- Fallbacks if still empty
    if type(node.text) == "string" then
      return node.text
    else
      local s = tostring(node)
      -- Only use tostring if it doesn't return a raw table pointer
      if type(s) == "string" and not s:match("^table:") then
        return s:gsub("<[^>]+>", "")
      end
    end
  end
  
  return ""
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

-- Helper to extract authenticity token from HTML
function StoryGraphApi:extract_csrf(html)
  if not html then return self.last_csrf end
  
  local csrf = html:match('<meta%s+[^>]*name=["\']csrf%-token["\']%s+[^>]*content=["\']([^"\']+)["\']')
            or html:match('<meta%s+[^>]*content=["\']([^"\']+)["\']%s+[^>]*name=["\']csrf%-token["\']')
  
  if not csrf then
    csrf = html:match('<input%s+[^>]*name=["\']authenticity_token["\']%s+[^>]*value=["\']([^"\']+)["\']')
        or html:match('<input%s+[^>]*value=["\']([^"\']+)["\']%s+[^>]*name=["\']authenticity_token["\']')
  end

  if not csrf then
    csrf = html:match('csrf%-token["\']%s+content=["\']([^"\']+)["\']')
  end

  if csrf then
    self.last_csrf = csrf
  end

  return csrf or self.last_csrf
end

-- Keep login cookies local until authentication succeeds. In particular, a
-- failed login must not replace an existing account's session with a guest's.
function StoryGraphApi:login(email, password)
  email = (email or ""):match("^%s*(.-)%s*$")
  if email == "" or not password or password == "" then
    return nil, "Enter your email and password."
  end
  if not NetworkManager:isConnected() or not self.enabled then
    return nil, "Network not connected or StoryGraph disabled."
  end
  if not self.settings then return nil, "StoryGraph settings unavailable." end

  local completed, result = Trapper:dismissableRunInSubprocess(function()
    local function send(method, body, cookie, csrf)
      local sink = {}
      -- Match the Android app's WebView navigation and Turbo form submit
      -- captured in the HAR. Do not inherit desktop client hints or send
      -- Origin/Referer on the initial top-level navigation. This cannot run
      -- Cloudflare's JavaScript challenges, but avoids contradictory headers.
      local headers = {
        ["User-Agent"] = "Turbo Native Android Version 39 Mozilla/5.0 (Linux; Android 16; 23090RA98G Build/BP2A.250605.031.A3; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/151.0.7922.200 Mobile Safari/537.36",
        ["X-Requested-With"] = "com.thestorygraph.thestorygraph",
        ["Sec-Ch-Ua"] = '"Not=A?Brand";v="99", "Android WebView";v="151", "Chromium";v="151"',
        ["Sec-Ch-Ua-Mobile"] = "?1",
        ["Sec-Ch-Ua-Platform"] = '"Android"',
        ["Accept-Language"] = "en-GB,en-US;q=0.9,en;q=0.8",
        ["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
        ["Sec-Fetch-Site"] = "none",
        ["Sec-Fetch-Mode"] = "navigate",
        ["Sec-Fetch-Dest"] = "document",
        ["Sec-Fetch-User"] = "?1",
      }
      if cookie then headers.Cookie = cookie end
      if body then
        headers.Origin = base_url
        headers.Referer = base_url .. "/users/sign_in"
        headers.Accept = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml"
        headers["Sec-Fetch-Site"] = "same-origin"
        headers["Sec-Fetch-Mode"] = "cors"
        headers["Sec-Fetch-Dest"] = "empty"
        headers["Sec-Fetch-User"] = nil
        headers["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8"
        headers["Content-Length"] = tostring(#body)
        headers["X-CSRF-Token"] = csrf
      end
      socketutil:set_timeout(10, 15)
      local ok, code, response_headers = http.request {
        url = base_url .. "/users/sign_in",
        method = method,
        headers = headers,
        redirect = false, -- Capture Set-Cookie on the successful 303.
        source = body and ltn12.source.string(body) or nil,
        sink = socketutil.table_sink(sink),
      }
      socketutil:reset_timeout()
      response_headers = response_headers or {}
      logger.info("StoryGraph: Login " .. method .. " /users/sign_in: HTTP "
        .. tostring(tonumber(code) or "unavailable") .. "; Cloudflare challenge="
        .. tostring(response_headers["cf-mitigated"] == "challenge"))
      return ok and tonumber(code), table.concat(sink), response_headers
    end
    local function failure(stage, code, headers)
      local detail = stage .. " (HTTP " .. tostring(code or "unavailable") .. ")"
      if headers["cf-mitigated"] == "challenge" then
        return "error|Cloudflare challenged " .. detail .. ". Try again later or import browser cookies."
      end
      if code == 403 then
        return "error|StoryGraph blocked " .. detail .. ". Try again later or import browser cookies."
      end
      return "error|Failed during " .. detail .. "."
    end

    local code, html, headers = send("GET")
    if code ~= 200 or headers["cf-mitigated"] == "challenge" then
      return failure("login page load (GET)", code, headers)
    end
    -- A fresh extractor cannot fall back to a previous account's CSRF token.
    local csrf = self.extract_csrf({}, html)
    local session = response_cookie(headers, "_storygraph_session")
    if not csrf or not session then
      return "error|Login page load (GET, HTTP 200) did not return a usable login form and session cookie. Try importing browser cookies."
    end
    csrf = decode_entities(csrf)
    local return_to = html:match([[<input%s+[^>]-name=["']return_to["'][^>]-value=["']([^"']*)["'][^>]*>]])
      or html:match([[<input%s+[^>]-value=["']([^"']*)["'][^>]-name=["']return_to["'][^>]*>]])
    local body = "authenticity_token=" .. urlencode(csrf)
      .. "&user%5Bemail%5D=" .. urlencode(email)
      .. "&user%5Bpassword%5D=" .. urlencode(password)
      .. "&user%5Bremember_me%5D=1"
    if return_to ~= nil then
      body = body .. "&return_to=" .. urlencode(decode_entities(return_to))
    end
    code, html, headers = send("POST", body, "_storygraph_session=" .. session, csrf)
    if headers["cf-mitigated"] == "challenge" then
      return failure("login submission (POST)", code, headers)
    end
    local location = headers.location
    local authenticated_session = response_cookie(headers, "_storygraph_session")
    local remember = response_cookie(headers, "remember_user_token")
    if (code == 303 or code == 302)
        and is_same_origin_redirect(location)
        and authenticated_session and remember then
      return "ok|" .. authenticated_session .. "|" .. remember
    end
    if code == 200 or code == 401 or code == 422
        or (location and location:find("/users/sign_in", 1, true)) then
      return "error|Login submission (POST, HTTP " .. tostring(code)
        .. ") was not accepted. Check your email and password and try again."
    end
    return failure("login submission (POST)", code, headers)
  end, true, true)

  if not completed or not result then return nil, "Login request did not complete." end
  local session, remember = result:match("^ok|([^|]+)|([^|]+)$")
  if not session then return nil, result:match("^error|(.*)$") or "Login failed." end
  self.settings:updateSetting(SETTING.STORYGRAPH.SESSION_COOKIE, session)
  self.settings:updateSetting(SETTING.STORYGRAPH.REMEMBER_TOKEN, remember)
  self.last_csrf = nil
  self.last_auth_warning = nil
  return true
end

function StoryGraphApi:request(url, method, data, custom_headers)
  self.last_failure = nil
  if not NetworkManager:isConnected() or not self.enabled then
    if self.settings then
      self.settings:debugWarn("StoryGraph: request() aborted before sending - NetworkManager connected="
        .. tostring(NetworkManager:isConnected()) .. " enabled=" .. tostring(self.enabled) .. " url=" .. url)
    end
    return nil, "Network not connected"
  end

  local subprocess_fn = function()
    local maxtime = 15
    local timeout = 10
    local sink = {}
    socketutil:set_timeout(timeout, maxtime)
    
    local body = nil
    if data then
      if type(data) == "table" then
        local parts = {}
        for k, v in pairs(data) do
          if type(v) == "table" then
            for _, val in ipairs(v) do
              table.insert(parts, urlencode(k) .. "=" .. urlencode(tostring(val)))
            end
          else
            table.insert(parts, urlencode(k) .. "=" .. urlencode(tostring(v)))
          end
        end
        body = table.concat(parts, "&")
      else
        body = data
      end
    end

    local headers = get_headers(self, method, custom_headers)
    if headers["Cookie"] then
      logger.info("StoryGraph: Final Cookie length: " .. #headers["Cookie"])
    end

    if method == "POST" and body then
      if not headers["Content-Type"] then
        headers["Content-Type"] = "application/x-www-form-urlencoded"
      end
      headers["Content-Length"] = tostring(#body)
      logger.info("StoryGraph: POST request fields=" .. request_field_names(data)
        .. " body_length=" .. #body)
    end

    local request = {
      url = url,
      method = method or "GET",
      headers = headers,
      source = body and ltn12.source.string(body) or nil,
      sink = socketutil.table_sink(sink),
    }

    if method == "POST" then
      logger.info("StoryGraph: POST URL: " .. url)
    end

    local ok, code, _headers, _status = http.request(request)
    socketutil:reset_timeout()

    if type(code) ~= "number" and self.settings then
      -- On failure, LuaSocket's http.request returns (nil, error_message)
      -- rather than (1, status_code, ...) -- that error_message ends up in
      -- `code` here (e.g. "timeout", "closed", "connection refused"), but
      -- gets silently discarded a few lines down since it isn't a number.
      self.settings:debugWarn("StoryGraph: http.request to " .. url .. " failed - ok="
        .. tostring(ok) .. " code=" .. tostring(code))
    end

    local response_body = table.concat(sink)
    if method == "POST" then
      logger.info("StoryGraph: POST response code=" .. tostring(code)
        .. " content_type=" .. tostring(_headers and _headers["content-type"] or "unknown")
        .. " response_length=" .. #response_body
        .. " location=" .. tostring(_headers and _headers["location"] or "none")
        .. " cf_mitigated=" .. tostring(_headers and _headers["cf-mitigated"] or "none"))
    end
    -- Encode headers as a string to pass back through the Trapper
    local header_str = ""
    if _headers then
      for k, v in pairs(_headers) do
        if type(v) == "table" then v = table.concat(v, ", ") end
        header_str = header_str .. k .. "=" .. tostring(v) .. "\n"
      end
    end
    return (code or "error") .. "|" .. header_str .. "|" .. response_body
  end

  -- Subprocess forking occasionally fails to complete on some devices (seen
  -- as "request() subprocess did not complete" with no network-level error),
  -- after which KOReader's Trapper falls back to blocking in-process runs.
  -- One retry recovers most of these transient failures instead of failing
  -- the whole sync outright.
  local completed, content
  for attempt = 1, 2 do
    completed, content = Trapper:dismissableRunInSubprocess(subprocess_fn, true, true)
    if completed then break end
    if self.settings and attempt == 1 then
      self.settings:debugWarn("StoryGraph: request() subprocess did not complete on first attempt for "
        .. url .. ", yielding to UI before retrying once")
    end
    if attempt == 1 then
      yield_before_subprocess_retry()
    end
  end

  if completed and content then
    local code, header_str, response = string.match(content, "^([^|]*)|([^|]*)|(.*)")
    local headers = {}
    if header_str then
      for line in header_str:gmatch("[^\r\n]+") do
        local k, v = line:match("([^=]*)=(.*)")
        if k then headers[k:lower()] = v end
      end
    end
    local code_num = tonumber(code)
    if not code_num then
      self.last_failure = "no_response"
    elseif headers["cf-mitigated"] == "challenge" then
      self.last_failure = "cloudflare"
    elseif code_num == 403 then
      self.last_failure = "blocked"
    end
    if code_num and headers["set-cookie"] then
      local session_val = response_cookie(headers, "_storygraph_session")
      if session_val ~= nil and self.settings then
        logger.info("StoryGraph: Automatically saving refreshed session from response")
        self.settings:updateSetting(SETTING.STORYGRAPH.SESSION_COOKIE, session_val)
      end
    end

    local redirect = (headers["location"] or "") .. " " .. (headers["turbo-location"] or "")
    if code_num == 401 or redirect:match("/users/sign_in") then
      self:notifyAuthFailure()
      return code_num, response, headers, "Unauthorized"
    end

    return code_num, response, headers
  end
  if self.settings then
    self.settings:debugWarn("StoryGraph: request() subprocess did not complete - completed="
      .. tostring(completed) .. " content_present=" .. tostring(content ~= nil) .. " url=" .. url)
  end
  self.last_failure = "no_response"
  return nil, "Request failed"
end

function StoryGraphApi:lastFailureReason()
  if self.last_failure == "cloudflare" then
    return "blocked by StoryGraph's Cloudflare check, try again in a few minutes"
  elseif self.last_failure == "blocked" then
    return "blocked by StoryGraph (HTTP 403), try again in a few minutes"
  elseif self.last_failure == "no_response" then
    return "StoryGraph didn't answer, or the request was interrupted"
  end
end

-- Warn (once per cooldown) that the stored session cookie is dead
function StoryGraphApi:notifyAuthFailure()
  local now = os.time()
  if self.last_auth_warning and now - self.last_auth_warning < 300 then
    return
  end
  self.last_auth_warning = now
  if self.on_error then
    self.on_error("Unauthorized")
  end
end

function StoryGraphApi:me()
  -- If we can't find a user ID, we'll return a generic one to satisfy the plugin
  return { id = "storygraph_user" }
end

function StoryGraphApi:findBooks(title, author, userId)
  local search_url = base_url .. "/browse?search_term=" .. urlencode(title .. " " .. (author or ""))
  local code, html, headers = self:request(search_url, "GET")
  
  if code ~= 200 then
    logger.warn("StoryGraph search failed. code=", code,
      "content_type=", headers and headers["content-type"] or "unknown",
      "cf_mitigated=", headers and headers["cf-mitigated"] or "none",
      "response_length=", html and #html or 0,
      "location=", headers and headers["location"] or "none")
    return {}, self:lastFailureReason() or ("Search failed with code " .. (code or "unknown"))
  end

  local root = htmlparser.parse(html, 10000)
  local book_elements = root:select(".book-title-author-and-series")
  local results = {}
  local seen_books = {}

  for _, el in ipairs(book_elements) do
    local title_el = el:select("a[href^='/books/']")[1]
    local author_el = el:select("a[href^='/authors/']")[1]
    
    if title_el then
      local book_id = title_el.attributes.href:match("/books/([^/%?]+)")
      
      if not seen_books[book_id] then
        seen_books[book_id] = true
        
        local raw_title = get_node_text(title_el)
        local title_text = decode_entities(raw_title):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        
        local author_text = "Unknown Author"
        if author_el then
          local raw_author = get_node_text(author_el)
          author_text = decode_entities(raw_author):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        end

        logger.warn("StoryGraph found book:", book_id)
        -- Cover image
        local cover_el = el.parent and el.parent.parent and el.parent.parent:select("img")[1]
        local cover_url = cover_el and cover_el.attributes.src
        
        -- Page count
        local page_count = 0
        local info_el = el.parent and el.parent:select("p[class*='text-xs']")[1]
        if info_el then
          local info_text = get_node_text(info_el)
          local pages = info_text:match("(%d+) pages")
          if pages then
            page_count = tonumber(pages) or 0
          end
        end
        
        -- Audio Filter
        local is_audio = false
        local pane = el.parent
        if pane then
          -- Try to find edition info specifically for this book_id first
          local edition_info = pane:select(".edition-info[data-book-id='" .. book_id .. "'] p")
          if #edition_info == 0 then
            -- Fallback to any edition info in this pane
            edition_info = pane:select(".edition-info p")
          end

          for _, p in ipairs(edition_info) do
            local t = get_node_text(p)
            if t:match("Format:") then
              local format = t:gsub(".*Format:%s*", ""):gsub("^%s*(.-)%s*$", "%1")
              if format:lower():find("audio") then
                is_audio = true
                break
              end
            end
          end
        end

        if not is_audio then
          table.insert(results, {
            book_id = book_id,
            title = title_text,
            -- Mocking StoryGraph structure
            contributions = { { author = { name = author_text } } },
            cached_image = { url = cover_url },
            book_series = {},
            description = "",
            page_count = page_count,
            pages = page_count, -- Sometimes used interchangeably
            release_date = ""
          })
        end
      end
    end
  end

  return results
end

function StoryGraphApi:findUserBook(book_id, user_id, is_recursion)
  if not book_id then return {} end
  local book_url = base_url .. "/books/" .. book_id
  local code, html, headers = self:request(book_url, "GET")
  
  if code ~= 200 then
    logger.warn("StoryGraph: Book status fetch failed: HTTP " .. tostring(code)
      .. " content_type=" .. tostring(headers and headers["content-type"] or "unknown")
      .. " cf_mitigated=" .. tostring(headers and headers["cf-mitigated"] or "none")
      .. " response_length=" .. tostring(html and #html or 0)
      .. " location=" .. tostring(headers and headers.location or "none"))
    return {}, "Failed to fetch book"
  end

  -- Diagnostics for narrowing down status-parsing issues -- whether the raw
  -- response we actually receive contains a status control at all (auth/
  -- session/rendering problem) versus containing it in a form our regex
  -- just fails to match (a regex problem). Only logged with "Verbose
  -- logging" enabled in settings.
  self.settings:debugLog("StoryGraph: findUserBook book_id=" .. tostring(book_id) .. " html_length=" .. #html)
  local label_pos = html:find("read-status-label", 1, true)
  if not label_pos then
    local sign_in_page = html:find("sign_in", 1, true) ~= nil or html:find("Sign [Ii]n") ~= nil
    logger.info("StoryGraph: Book page has no read-status-label; cf_mitigated="
      .. tostring(headers and headers["cf-mitigated"] or "none")
      .. " sign_in_page=" .. tostring(sign_in_page) .. " response_length=" .. #html)
    self.settings:debugWarn("StoryGraph: 'read-status-label' not found anywhere in response html")
    if sign_in_page then
      logger.warn("StoryGraph: Book page response appears logged out; HTML length=" .. #html)
      self.settings:debugWarn("StoryGraph: response looks like a sign-in/logged-out page")
    end
  else
    self.settings:debugLog("StoryGraph: 'read-status-label' found at byte " .. label_pos .. ", context: "
      .. html:sub(math.max(1, label_pos - 60), label_pos + 300))
  end

  local root = htmlparser.parse(html, 10000)

  -- Check for current status. htmlparser's tree parser is unreliable against
  -- this page's markup (unquoted data-book-id attributes, nested SVGs), so
  -- this is matched directly against the raw HTML rather than via
  -- root:select(...) -- mirrors the existing bar_pct fallback below.
  local status_text_raw = html:match('class="read%-status%-label[^"]*"[^>]*>(.-)</button>')
  if status_text_raw then
    status_text_raw = status_text_raw:gsub('<[^>]->', ''):match('^%s*(.-)%s*$')
  end
  local status_btn = status_text_raw ~= nil
  if label_pos and not status_btn then
    logger.warn("StoryGraph: DEBUG 'read-status-label' substring present but strict regex did not match it")
  end

  -- If no status button on this edition, check if user is reading ANOTHER edition
  if not status_btn and not is_recursion then
    local other_id = nil
    local links = root:select("a")
    for _, link in ipairs(links) do
      local href = link.attributes.href
      if href and href:match("^/books/[^/]+$") then
        local text = decode_entities(get_node_text(link)):lower()
        if text:find("want to read another edition") or text:find("currently reading another edition") then
          other_id = href:match("/books/([^/%?]+)")
          if other_id then break end
        end
      end
    end

    if other_id and other_id ~= book_id then
      logger.info("StoryGraph: Checking another edition for status: " .. other_id)
      local other_res, other_err = self:findUserBook(other_id, user_id, true)
      -- The user does have a status on that edition, so a failed lookup of it
      -- can't be treated as "no status".
      if other_err then
        return {}, other_err
      end
      -- ONLY redirect if the other edition has a status AND is not an audio edition
      if other_res and other_res.status_id and not other_res.is_audio then
        logger.info("StoryGraph: Found valid text edition status for redirection: " .. other_id)
        return other_res
      else
        logger.info("StoryGraph: Another edition was Audio or had no status. Staying with original.")
      end
    end
  end

  local status_text = ""
  if status_btn then
    status_text = decode_entities(status_text_raw):lower()
  end
  
  local status_id = nil
  if status_text:find("currently reading") or status_text:find("rereading") then status_id = 2
  elseif status_text:find("to%-read") or status_text:find("to read") then status_id = 1
  elseif status_text:find("paused") then status_id = 4
  elseif status_text:find("did not finish") then status_id = 5
  elseif status_text == "read" or status_text:find("^read$") or status_text:find(" read$") then status_id = 3
  end

  -- Progress. Matched directly against the raw HTML rather than via a
  -- progress-tracker-pane root:select(...) node, for the same htmlparser
  -- reliability reason as status_text above -- these patterns mirror the
  -- proven ones already used in updatePage/createJournalEntry.
  local last_reached_percent = 0
  local last_reached_pages = 0
  local progress_type = "percentage"

  local total_pages_str = html:match('name="read_status%[book_num_of_pages%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[book_num_of_pages%]"')
    or html:match('class="read%-status%-book%-num%-of%-pages"%s+[^>]*value="([^"]+)"')
  local book_num_of_pages = tonumber(total_pages_str) or 0

  local selected_type = html:match('name="read_status%[progress_type%]"[^>]*>.-<option selected="selected" value="([^"]+)"')
  if selected_type then progress_type = selected_type end

  local progress_button = html:match('class="[^"]*edit%-progress[^"]*"[^>]*>(.-)</button>')
  local bar_pct = (progress_button and progress_button:match('style="width:%s*(%d+)%%'))
    or html:match('edit%-progress[^>]*>%s*<div[^>]*style="width:%s*(%d+)%%"')
  if bar_pct then
    last_reached_percent = tonumber(bar_pct) or 0
    logger.info("StoryGraph: progress from bar = " .. last_reached_percent .. "%")
  else
    local percent_str = html:match('name="read_status%[last_reached_percent%]"%s+[^>]*value="([^"]+)"')
      or html:match('value="([^"]+)"%s+[^>]*name="read_status%[last_reached_percent%]"')
      or html:match('class="read%-status%-last%-reached%-percent"%s+[^>]*value="([^"]+)"')
    if percent_str then
      last_reached_percent = tonumber(percent_str) or 0
      logger.info("StoryGraph: progress from hidden input = " .. last_reached_percent .. "%")
    end
  end

  local pages_str = html:match('name="read_status%[last_reached_pages%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[last_reached_pages%]"')
    or html:match('class="read%-status%-last%-reached%-pages"%s+[^>]*value="([^"]+)"')
  if pages_str then
    last_reached_pages = tonumber(pages_str) or 0
    logger.info("StoryGraph: last reached pages = " .. last_reached_pages)
  end

  -- Extract Edition Format
  local edition_format = ""
  -- Look for edition info that matches the target book id if possible
  local edition_info_node = root:select(".edition-info[data-book-id='" .. book_id .. "']")[1]
  if not edition_info_node then
    edition_info_node = root:select(".edition-info")[1]
  end

  if edition_info_node then
    local info_nodes = edition_info_node:select("p")
    for _, p in ipairs(info_nodes) do
      local t = get_node_text(p)
      if t:match("Format:") then
        edition_format = t:gsub(".*Format:%s*", ""):gsub("^%s*(.-)%s*$", "%1")
        logger.info("StoryGraph: detected format = " .. edition_format)
        break
      end
    end
  end

  local res = {
    id = book_id,
    book_id = book_id,
    status_id = status_id,
    book_num_of_pages = book_num_of_pages,
    page_count = book_num_of_pages,
    last_reached_percent = last_reached_percent,
    last_reached_pages = last_reached_pages,
    percent_finished = last_reached_percent,
    progress_type = progress_type,
    edition_format = edition_format,
    is_audio = edition_format:lower():find("audio") ~= nil,
    user_book_reads = {
      {
        id = book_id .. "_read",
        progress_pages = last_reached_pages,
        started_at = os.date("%Y-%m-%d"),
      }
    },
    is_private = (function()
      local action = html:match('action="(/toggle%-book%-privacy%.js%?[^"]+)"')
      local target = action and action:match('[&;]private=(%a+)')
      if target == "true" then return false end
      if target == "false" then return true end
      return nil
    end)(),
    is_owned = root:select(".remove-from-owned-link")[1] ~= nil,
    is_favorite = root:select(".remove-from-favorites-link")[1] ~= nil,
    can_review = false,
    review_url = nil
  }

  local links = root:select("a")
  for _, link in ipairs(links) do
    local text = get_node_text(link):lower()
    local href = link.attributes.href or ""
    if text:match("see review") or text:match("add a review") or text:match("add review") then
      res.can_review = true
      res.review_url = href
      break
    end
  end

  return res
end

function StoryGraphApi:getReview(review_url)
  if not review_url then return nil end
  if not review_url:match("^http") then
    review_url = base_url .. review_url
  end

  local _, html = self:request(review_url, "GET")
  if not html then return nil end

  local root = htmlparser.parse(html, 10000)
  local review = {
    stars = 0,
    pace = "",
    driven = "",
    development = "",
    loveable = "",
    diverse = "",
    flaws = "",
    themes = "",
    thoughts = "",
    mood_ids = {}
  }

  -- Rating
  local rating_node = root:select(".font-semibold.text-darkerGrey")[1]
  if rating_node then
    review.stars = tonumber(get_node_text(rating_node)) or 0
  end

  -- Moods and Pace
  local moods_div = root:select(".moods-list-reviews")[1]
  if moods_div then
    local moods_list = {
      "adventurous", "challenging", "dark", "emotional", "funny", "hopeful",
      "informative", "inspiring", "lighthearted", "mysterious", "reflective",
      "relaxing", "sad", "tense"
    }
    local spans = moods_div:select("span")
    for _, span in ipairs(spans) do
      local val = get_node_text(span):lower():gsub("%s+", ""):gsub("-", "")
      -- Check moods
      for i, m in ipairs(moods_list) do
        if m == val then
          table.insert(review.mood_ids, i)
        end
      end
      -- Check pace
      if val:match("paced$") then
        review.pace = val:gsub("paced$", "")
      end
    end
  end

  -- Qualitative questions
  local questions = root:select(".review-character-questions-list div")
  local q_map = {
    ["pace:"] = "pace",
    ["storyfocus:"] = "driven",
    ["story-focus:"] = "driven",
    ["plotorcharacterdriven:"] = "driven",
    ["strongcharacterdevelopment:"] = "development",
    ["loveablecharacters:"] = "loveable",
    ["diversecharacters:"] = "diverse",
    ["flawsofcharactersamainfocus:"] = "flaws",
  }
  for _, q_div in ipairs(questions) do
    local spans = q_div:select("span")
    if #spans >= 2 then
      local q_text = get_node_text(spans[1]):lower():gsub("%s+", "")
      local a_text = get_node_text(spans[2]):lower():gsub("^%s+", ""):gsub("%s+$", "")
      local key = q_map[q_text]
      if key then
        if a_text == "n/a" then
          review[key] = "n/a"
        elseif a_text == "complicated" then
          review[key] = "it's complicated"
        elseif key == "driven" then
          review[key] = a_text:gsub("[%- ]?driven", "")
        else
          review[key] = a_text
        end
      end
    end
  end

  -- Thoughts
  local thoughts_div = root:select(".review-explanation")[1]
  if thoughts_div then
    review.thoughts = get_node_text(thoughts_div):gsub("^%s+", ""):gsub("%s+$", "")
  end

  return review
end

function StoryGraphApi:updateUserBook(book_id, status_id)
  local status_map = {
    [1] = "to-read",
    [2] = "currently-reading",
    [3] = "read",
    [4] = "paused",
    [5] = "did-not-finish"
  }
  local status_str = status_map[status_id] or "currently-reading"
  logger.info("StoryGraph: Status update started: " .. status_str)
  
  local book_url = base_url .. "/books/" .. book_id
  local get_code, html, get_resp_headers = self:request(book_url, "GET")
  logger.info("StoryGraph: Status update page GET: HTTP " .. tostring(get_code)
    .. " content_type=" .. tostring(get_resp_headers and get_resp_headers["content-type"] or "unknown")
    .. " cf_mitigated=" .. tostring(get_resp_headers and get_resp_headers["cf-mitigated"] or "none")
    .. " response_length=" .. tostring(html and #html or 0))
  self.settings:debugLog("StoryGraph: updateUserBook GET for CSRF - code=" .. tostring(get_code)
    .. " html_present=" .. tostring(html ~= nil) .. " html_length=" .. tostring(html and #html or 0))

  -- Handle session refresh from GET
  local current_session = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE)
  local new_cookie = get_resp_headers and get_resp_headers["set-cookie"]
  if new_cookie then
    local session_val = new_cookie:match("_storygraph_session=([^;]+)")
    if session_val then
      logger.info("StoryGraph: Refreshed session from GET")
      current_session = session_val
    end
  end

  self.last_csrf = nil
  local csrf = self:extract_csrf(html)

  if not csrf then
    logger.warn("StoryGraph: Could not extract CSRF token for status update")
    self.settings:debugWarn("StoryGraph: extract_csrf failed - last_csrf cached=" .. tostring(self.last_csrf ~= nil))
    return nil, "missing_csrf_token"
  end
  logger.info("StoryGraph: Extracted CSRF token (length: " .. #csrf .. ")")

  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript, application/javascript, application/ecmascript, application/x-ecmascript, */*; q=0.01",
    ["Referer"] = book_url
  }
  if current_session then
    custom_headers["Cookie"] = cookie_header(self, current_session)
  end

  local update_url = base_url .. "/update-status.js?book_id=" .. book_id .. "&status=" .. status_str
  logger.info("StoryGraph: Updating status to " .. status_str .. " for book " .. book_id)
  
  local code, resp, resp_headers = self:request(update_url, "POST", {
    authenticity_token = csrf
  }, custom_headers)
  
  -- If currently-reading fails, try rereading
  if status_str == "currently-reading" and (code == 302 or code == 422) then
    local loc = resp_headers and resp_headers["location"] or ""
    if loc:match("/users/sign_in") or code == 422 then
      logger.info("StoryGraph: currently-reading failed, trying rereading...")
      update_url = base_url .. "/update-status.js?book_id=" .. book_id .. "&status=rereading"
      code, resp, resp_headers = self:request(update_url, "POST", {
        authenticity_token = csrf
      }, custom_headers)
    end
  end
  
  logger.info("StoryGraph: Status update response code: " .. (code or "nil"))
  if code == 302 and resp_headers and resp_headers["location"] then
    logger.info("StoryGraph: Redirected to: " .. resp_headers["location"])
  end
  
  -- Consider 2xx or 302 (redirect back to book) as potential success
  if code and (code >= 200 and code < 300 or code == 302) then
    return self:findUserBook(book_id)
  end
  return nil
end

function StoryGraphApi:updatePage(user_read_id, value, started_at, update_type)
  local book_id = user_read_id:gsub("_read", "")
  
  local book_url = base_url .. "/books/" .. book_id
  local get_code, html, get_resp_headers = self:request(book_url, "GET")
  self.settings:debugLog("StoryGraph: updatePage GET for CSRF - code=" .. tostring(get_code)
    .. " html_present=" .. tostring(html ~= nil) .. " html_length=" .. tostring(html and #html or 0))

  -- Handle session refresh from GET
  local current_session = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE)
  local new_cookie = get_resp_headers and get_resp_headers["set-cookie"]
  if new_cookie then
    local session_val = new_cookie:match("_storygraph_session=([^;]+)")
    if session_val then
      logger.info("StoryGraph: Refreshed session from GET")
      current_session = session_val
    end
  end

  self.last_csrf = nil
  local csrf = self:extract_csrf(html)

  if not csrf then
    logger.warn("StoryGraph: Could not extract CSRF token for progress update")
    self.settings:debugWarn("StoryGraph: extract_csrf failed - last_csrf cached=" .. tostring(self.last_csrf ~= nil))
    logger.warn("StoryGraph: Progress update page response code=" .. tostring(get_code)
      .. " content_type=" .. tostring(get_resp_headers and get_resp_headers["content-type"] or "unknown")
      .. " cf_mitigated=" .. tostring(get_resp_headers and get_resp_headers["cf-mitigated"] or "none")
      .. " response_length=" .. tostring(html and #html or 0))
    return nil, "missing_csrf_token"
  end

  local book_num_of_pages = html:match('name="read_status%[book_num_of_pages%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[book_num_of_pages%]"')
    or html:match('class="read%-status%-book%-num%-of%-pages"%s+[^>]*value="([^"]+)"')
    or "0"

  local update_url = base_url .. "/update-progress"
  update_type = update_type or "percentage"
  logger.info("StoryGraph: Updating progress (" .. update_type .. ") to " .. value .. " for book " .. book_id)

  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript, application/javascript, application/ecmascript, application/x-ecmascript, */*; q=0.01",
    ["Referer"] = book_url
  }
  if current_session then
    custom_headers["Cookie"] = cookie_header(self, current_session)
  end

  local code, resp, resp_headers = self:request(update_url, "POST", {
    ["read_status[progress_number]"] = value,
    ["read_status[progress_type]"] = update_type,
    ["read_status[book_num_of_pages]"] = book_num_of_pages,
    ["book_id"] = book_id,
    ["on_book_page"] = "true",
    ["authenticity_token"] = csrf
  }, custom_headers)
  self.settings:debugLog("StoryGraph: updatePage POST response code=" .. tostring(code))

  if code and (code >= 200 and code < 300 or code == 302) then
    return self:findUserBook(book_id)
  end
  self.settings:debugWarn("StoryGraph: updatePage failed - code=" .. tostring(code)
    .. " content_type=" .. tostring(resp_headers and resp_headers["content-type"] or "unknown")
    .. " response_length=" .. tostring(type(resp) == "string" and #resp or 0)
    .. " location=" .. tostring(resp_headers and resp_headers["location"] or "none"))
  return nil
end

local function mapJournalData(data)
  -- Preserve StoryGraph's progress-with-note request fields at the provider
  -- boundary. Other providers serialize the shared dialog data differently.
  return {
    book_id = data.book_id,
    entry = data.text,
    progress = data.progress,
    progress_type = data.progress_type or "percentage",
    progress_percent = data.progress_percent,
    local_page = data.local_page,
    local_total_pages = data.local_total_pages,
    date = data.date
  }
end

function StoryGraphApi:createJournalEntry(dialog_data)
  local data = mapJournalData(dialog_data)
  local book_id = data.book_id
  local book_url = base_url .. "/books/" .. book_id
  local _, html = self:request(book_url, "GET")
  local csrf = self:extract_csrf(html)
  
  if not csrf then
    logger.warn("StoryGraph: Could not extract CSRF token for journal entry. HTML length: " .. (html and #html or 0))
    return nil
  end

  -- Extract current progress values to send back (required by StoryGraph)
  local last_reached_pages = html:match('name="read_status%[last_reached_pages%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[last_reached_pages%]"')
    or html:match('class="read%-status%-last%-reached%-pages"%s+[^>]*value="([^"]+)"')
    or "0"
  local book_num_of_pages = html:match('name="read_status%[book_num_of_pages%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[book_num_of_pages%]"')
    or html:match('class="read%-status%-book%-num%-of%-pages"%s+[^>]*value="([^"]+)"')
    or "0"
  local last_reached_percent = html:match('name="read_status%[last_reached_percent%]"%s+[^>]*value="([^"]+)"')
    or html:match('value="([^"]+)"%s+[^>]*name="read_status%[last_reached_percent%]"')
    or html:match('class="read%-status%-last%-reached%-percent"%s+[^>]*value="([^"]+)"')
    or "0"

  local update_url = base_url .. "/update-progress-with-note"

  local date = data.date or os.date("*t")
  local post_data = {
    ["authenticity_token"] = csrf,
    ["progress_update_date[day]"] = date.day,
    ["progress_update_date[month]"] = date.month,
    ["progress_update_date[year]"] = date.year,
    ["progress_minutes"] = "",
    ["progress_number"] = data.progress or "0",
    ["progress_type"] = data.progress_type or "percentage",
    ["last_reached_pages"] = last_reached_pages,
    ["book_num_of_pages"] = book_num_of_pages,
    ["last_reached_percent"] = last_reached_percent,
    ["note"] = data.entry or "",
    ["book_id"] = book_id,
    ["return_to"] = "",
    ["button"] = ""
  }

  local code, resp = self:request(update_url, "POST", post_data, {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml"
  })

  logger.info("StoryGraph: Journal entry response code: " .. (code or "nil"))
  
  if code and (code >= 200 and code < 300 or code == 302) then
    return self:findUserBook(book_id)
  end
  return nil
end

function StoryGraphApi:removeRead(user_book_id)
  local book_id = user_book_id:gsub("_read", "")
  local book_url = base_url .. "/books/" .. book_id
  
  local _, html = self:request(book_url, "GET")
  local csrf = self:extract_csrf(html)
  
  local remove_url = base_url .. "/remove-book/" .. book_id .. "?remove_tags=true"
  logger.info("StoryGraph: Removing book " .. book_id)
  
  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript",
    ["Referer"] = book_url,
    ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
  }
  
  local code, resp = self:request(remove_url, "POST", "", custom_headers)
  if code == 200 or code == 302 then
    return { id = book_id }
  end
  return nil
end
-- Set an explicit target rather than toggling blindly when the cached page is stale.
function StoryGraphApi:setPrivate(book_id, private)
  local book_url = base_url .. "/books/" .. book_id
  local code, html = self:request(book_url, "GET")
  if code ~= 200 or not html then return false end
  self.last_csrf = nil
  local csrf = self:extract_csrf(html)
  local action = html:match('action="(/toggle%-book%-privacy%.js%?[^"]+)"')
  local target = action and action:match('[&;]private=(%a+)')
  if not csrf or (target ~= "true" and target ~= "false") then return false end
  if (target == "false") == private then return true end
  local url = base_url .. "/toggle-book-privacy.js?book_id=" .. book_id .. "&private=" .. tostring(private)
  local result = self:request(url, "POST", { authenticity_token = csrf }, {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript",
    ["Referer"] = book_url,
  })
  return result == 200
end

function StoryGraphApi:setOwned(book_id, owned)
  local book_url = base_url .. "/books/" .. book_id
  
  -- Need CSRF for owned status update
  local _, html = self:request(book_url, "GET")
  local csrf = self:extract_csrf(html)
  
  local action = owned and "mark-as-owned" or "remove-owned-book"
  local url = base_url .. "/" .. action .. "?book_id=" .. book_id
  
  logger.info("StoryGraph: Setting owned to " .. tostring(owned) .. " for book " .. book_id)
  
  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript",
    ["Referer"] = book_url
  }
  
  local method = owned and "POST" or "DELETE"
  local code, resp = self:request(url, method, "", custom_headers)
  return code == 200 or code == 302
end
function StoryGraphApi:setFavorite(book_id, favorite)
  local book_url = base_url .. "/books/" .. book_id
  
  -- Need CSRF for favorite status update
  local _, html = self:request(book_url, "GET")
  local csrf = self:extract_csrf(html)
  
  local action = favorite and "add" or "remove"
  local url = base_url .. "/favorites/" .. action .. "/" .. book_id .. "?from_book_page=true"
  
  logger.info("StoryGraph: Setting favorite to " .. tostring(favorite) .. " for book " .. book_id)
  
  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Accept"] = "text/javascript",
    ["Referer"] = book_url
  }
  
  local method = favorite and "POST" or "DELETE"
  local code, resp = self:request(url, method, "", custom_headers)
  return code == 200 or code == 302
end
function StoryGraphApi:findBookByIdentifiers(identifiers, user_id)
  if not identifiers then return nil end

  -- StoryGraph's own slug names an exact book, but there's no single-book
  -- fetch that also returns a title (findUserBook's /books/<id> page is
  -- scraped for reading-status controls, not the title) -- findEditions'
  -- /books/<id>/editions listing already does, and always includes the
  -- queried book itself, so it's reused here instead of adding a second,
  -- untested HTML scrape just for this. Matched case-insensitively since
  -- the slug was lowercased going into `identifiers` (see book.lua) but the
  -- page's own data-book-id attribute wasn't.
  if identifiers.storygraph_slug then
    local editions = self:findEditions(identifiers.storygraph_slug, user_id)
    for _, edition in ipairs(editions) do
      if edition.book_id and edition.book_id:lower() == identifiers.storygraph_slug then
        return edition
      end
    end
  end

  local isbn = identifiers.isbn_13 or identifiers.isbn_10
  if not isbn then return nil end

  local results, err = self:findBooks(isbn, nil, user_id)
  if results and #results > 0 then
    return results[1]
  end
  return nil
end
function StoryGraphApi:findEditions(book_id, user_id)
  local url = base_url .. "/books/" .. book_id .. "/editions"
  local code, html = self:request(url, "GET")
  if code ~= 200 or not html then
    return {}
  end

  local htmlparser = require("htmlparser")
  local get_node_text = function(node)
    if not node then return "" end
    if type(node) == "string" then return node end
    
    if type(node) == "table" then
      if type(node.textonly) == "function" then
        local t = node:textonly()
        if type(t) == "string" then return t end
      end
      
      local text = ""
      if node.nodes then
        for _, child in ipairs(node.nodes) do
          local child_text = get_node_text(child)
          if type(child_text) == "string" then
            text = text .. child_text
          end
        end
      end

      if text ~= "" then return text end
      if type(node.text) == "string" then return node.text end
    end
    return ""
  end

  -- htmlparser has an issue parsing DOCTYPE sometimes, so we clip it
  local html_start = html:find("<!DOCTYPE html>")
  if html_start then html = html:sub(html_start) end

  local root = htmlparser.parse(html, 100000)
  local panes = root:select(".book-pane")
  local editions = {}

  for _, pane in ipairs(panes) do
    local id = pane.attributes["data-book-id"]
    if id then
      local title_node = pane:select(".book-title-author-and-series h3 a")
      local title = title_node and title_node[1] and get_node_text(title_node[1]) or ""
      if decode_entities then
        title = decode_entities(title)
      end
      
      local edition_info = pane:select(".edition-info p")
      local isbn, format, pages = "", "", nil
      local language, pub_year, pub_date, publisher = "", "", "", ""
      
      for _, p in ipairs(edition_info) do
        local t = get_node_text(p)
        if t:match("ISBN/UID:") then isbn = t:gsub(".*ISBN/UID:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
        if t:match("Format:") then format = t:gsub(".*Format:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
        if t:match("Language:") then language = t:gsub(".*Language:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
        if t:match("Original Pub Year:") then pub_year = t:gsub(".*Original Pub Year:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
        if t:match("Edition Pub Date:") then pub_date = t:gsub(".*Edition Pub Date:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
        if t:match("Publisher:") then publisher = t:gsub(".*Publisher:%s*", ""):gsub("^%s*(.-)%s*$", "%1") end
      end
      
      local cover_url = ""
      local img_node = pane:select(".book-cover img")
      if #img_node > 0 then
        cover_url = img_node[1].attributes["src"] or ""
      end

      local p_nodes = pane:select("p.text-xs.font-light")
      local edition_duration = nil
      if #p_nodes > 0 then
        local t = get_node_text(p_nodes[1])
        local pgs = t:match("(%d+)%s*pages")
        if pgs then pages = tonumber(pgs) end
        local dur_h = t:match("(%d+h)")
        local dur_m = t:match("(%d+m)")
        if dur_h or dur_m then
          edition_duration = (dur_h or "") .. (dur_h and dur_m and " " or "") .. (dur_m or "")
        end
      end

      if not format:lower():find("audio") then
        table.insert(editions, {
          book_id = id,
          title = title:gsub("^%s*(.-)%s*$", "%1"),
          edition_format = format,
          pages = pages,
          duration = edition_duration,
          isbn = isbn,
          edition_language = language,
          pub_year = pub_year,
          pub_date = pub_date,
          publisher = publisher,
          cached_image = { url = cover_url },
          contributions = {}, -- keep it empty, the UI can still display title
        })
      end
    end
  end

  return editions
end

function StoryGraphApi:switchEdition(from_book_id, to_book_id)
  local url = base_url .. "/books/" .. from_book_id .. "/editions"
  local code, html, get_headers = self:request(url, "GET")
  if code ~= 200 or not html then
    logger.warn("StoryGraph switchEdition page request failed: code=", code,
      "content_type=", get_headers and get_headers["content-type"] or "unknown",
      "cf_mitigated=", get_headers and get_headers["cf-mitigated"] or "none",
      "response_length=", html and #html or 0,
      "location=", get_headers and get_headers["location"] or "none")
    return false
  end
  self.settings:debugLog("StoryGraph switchEdition page received: content_type=",
    get_headers and get_headers["content-type"] or "unknown", " response_length=", #html)

  -- Update session cookie if server sent a new one
  local new_cookie = get_headers and get_headers["set-cookie"]
  local current_session = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE)
  if new_cookie then
    local session_val = new_cookie:match("_storygraph_session=([^;]+)")
    if session_val then
      current_session = session_val
    end
  end

  local htmlparser = require("htmlparser")
  local html_start = html:find("<!DOCTYPE html>")
  if html_start then html = html:sub(html_start) end
  local root = htmlparser.parse(html, 200000)
  
  local csrf = self:extract_csrf(html)
  if not csrf then
    logger.warn("StoryGraph switchEdition CSRF missing: sign_in_page=",
      tostring(html:find("/users/sign_in", 1, true) ~= nil),
      " switch_form_present=", tostring(html:find("/switch-editions", 1, true) ~= nil),
      " response_length=", #html)
    return false
  end

  local true_from_id = from_book_id
  local form_auth_token = csrf

  local forms = root:select("form[action='/switch-editions']")
  for _, f in ipairs(forms) do
    local to_id_input = f:select("input[name='to_book_id']")
    if to_id_input and #to_id_input > 0 and to_id_input[1].attributes.value == to_book_id then
      local from_id_input = f:select("input[name='from_book_id']")
      if from_id_input and #from_id_input > 0 then
        true_from_id = from_id_input[1].attributes.value or from_book_id
      end
      local auth_inputs = f:select("input[name='authenticity_token']")
      if auth_inputs and #auth_inputs > 0 then
        form_auth_token = auth_inputs[1].attributes.value or csrf
      end
      break
    end
  end

  self.settings:debugLog("StoryGraph switchEdition IDs: from=", true_from_id, " to=", to_book_id,
    " csrf_length=", #csrf)

  local switch_url = base_url .. "/switch-editions"
  local data = {
    ["authenticity_token"] = form_auth_token,
    ["from_book_id"] = true_from_id,
    ["to_book_id"] = to_book_id,
    ["button"] = ""
  }

  -- Use updated session if found
  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["Accept"] = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml",
    ["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8",
    ["Origin"] = "https://app.thestorygraph.com",
    ["Referer"] = url
  }
  if current_session then
    custom_headers["Cookie"] = cookie_header(self, current_session)
  end

  local post_code, response, post_headers = self:request(switch_url, "POST", data, custom_headers)

  logger.warn("StoryGraph switchEdition result: ", post_code, " Location: ", post_headers and post_headers["location"])

  if post_code == 302 or post_code == 303 then
    local loc = post_headers and post_headers["location"] or ""
    if loc:match("/users/sign_in") then
      logger.warn("StoryGraph: Redirected to sign_in! Session likely invalid.")
      return false
    end
    return true
  end

  return post_code == 200
end

function StoryGraphApi:saveReview(book_id, review_data, review_url)
  local url = review_url
  if not url then
    url = base_url .. "/reviews/new?book_id=" .. book_id
  else
    if not url:match("/edit$") then
      url = url .. "/edit"
    end
    if not url:match("^http") then
      url = base_url .. url
    end
  end
  local _, html, headers = self:request(url, "GET")
  local csrf = self:extract_csrf(html)
  
  -- Handle session refresh
  local current_session = self.settings:readSetting(SETTING.STORYGRAPH.SESSION_COOKIE)
  local new_cookie = headers and headers["set-cookie"]
  if new_cookie then
    local session_val = new_cookie:match("_storygraph_session=([^;]+)")
    if session_val then current_session = session_val end
  end

  local stars = tonumber(review_data.stars) or 0
  local stars_total = math.floor(stars * 100 + 0.5)
  local stars_integer = math.floor(stars_total / 100)
  local stars_decimal = stars_total % 100

  local function empty_if_na(val)
    if not val or val == "n/a" then return "" end
    return val
  end

  local function capitalize_if_not_empty(val)
    if not val or val == "" then return "" end
    return val:gsub("^%l", string.upper)
  end

  local data = {
    ["authenticity_token"] = csrf,
    ["stars_integer"] = tostring(stars_integer),
    ["stars_decimal"] = stars_decimal == 0 and "" or tostring(stars_decimal),
    ["review[explanation]"] = review_data.thoughts and ("<div>" .. review_data.thoughts .. "</div>") or "",
    ["review[pace]"] = empty_if_na(review_data.pace),
    ["review[character_or_plot_driven]"] = capitalize_if_not_empty(empty_if_na(review_data.driven)),
    ["review[strong_character_development]"] = capitalize_if_not_empty(empty_if_na(review_data.development)),
    ["review[loveable_characters]"] = capitalize_if_not_empty(empty_if_na(review_data.loveable)),
    ["review[diverse_characters]"] = capitalize_if_not_empty(empty_if_na(review_data.diverse)),
    ["review[flawed_characters]"] = capitalize_if_not_empty(empty_if_na(review_data.flaws)),
    ["review[themes]"] = review_data.themes or "",
    ["review[book_id]"] = book_id,
    ["return_to"] = "/books/" .. book_id,
    ["button"] = ""
  }

  -- Moods
  if review_data.mood_ids and #review_data.mood_ids > 0 then
    data["review[mood_ids][]"] = review_data.mood_ids
  else
    data["review[mood_ids][]"] = {""}
  end

  local post_url = base_url .. "/reviews"
  local is_update = review_url and not review_url:match("/new")
  
  if is_update then
    post_url = review_url
    if not post_url:match("^http") then
      post_url = base_url .. post_url
    end
    data["_method"] = "patch"
  end
  local custom_headers = {
    ["X-CSRF-Token"] = csrf,
    ["Accept"] = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml",
    ["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8",
    ["Origin"] = "https://app.thestorygraph.com",
    ["Referer"] = url
  }
  
  if current_session then
    custom_headers["Cookie"] = cookie_header(self, current_session)
  end

  local code, resp = self:request(post_url, "POST", data, custom_headers)
  logger.info("StoryGraph: Save review response code: " .. (code or "nil"))
  return code == 200 or code == 302 or code == 303
end

return StoryGraphApi
